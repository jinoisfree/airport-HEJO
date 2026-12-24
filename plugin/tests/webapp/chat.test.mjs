// 새 글이 왔을 때 대화 목록이 보는 자리를 확인한다. 줄의 높이는 시험이 정하고, 배치는 위에서 아래로 쌓기만 하는 작은 대역이 맡는다.
import assert from 'node:assert/strict';
import { test } from 'node:test';

const VIEW = 500;     // 스크롤 칸의 높이
const TOP = 6;        // 본문의 위 여백과 줄 사이 간격(chat.css)
const GAP = 8;
const heights = new Map();   // 메시지 id → 줄 높이
let observers = [];          // 만든 순서대로 불리는 ResizeObserver

class FakeNode {
  static TEXT_NODE = 3;
  constructor() { this.childNodes = []; this.parentNode = null; }
  get firstChild() { return this.childNodes[0] ?? null; }
  get lastChild() { return this.childNodes.at(-1) ?? null; }
  get firstElementChild() { return this.firstChild; }
  get parentElement() { return this.parentNode; }
  get nextSibling() { return this.parentNode?.childNodes[this.parentNode.childNodes.indexOf(this) + 1] ?? null; }
  insertBefore(node, next) {
    node.remove();
    node.parentNode = this;
    this.childNodes.splice(next ? this.childNodes.indexOf(next) : this.childNodes.length, 0, node);
  }
  append(...nodes) { for (const item of nodes) this.insertBefore(item instanceof FakeNode ? item : new FakeText(item), null); }
  remove() {
    if (this.parentNode) this.parentNode.childNodes.splice(this.parentNode.childNodes.indexOf(this), 1);
    this.parentNode = null;
  }
  replaceWith(node) { this.parentNode.insertBefore(node, this); this.remove(); }
  replaceChildren(...nodes) { for (const child of [...this.childNodes]) child.remove(); this.append(...nodes); }
  get textContent() { return this.childNodes.map((node) => node.textContent).join(''); }
  set textContent(value) { this.replaceChildren(new FakeText(value)); }
}
class FakeText extends FakeNode {
  constructor(value) { super(); this.data = String(value); this.nodeType = 3; this.nodeName = '#text'; }
  get textContent() { return this.data; }
  appendData(value) { this.data += value; }
}
class FakeElement extends FakeNode {
  constructor(tag) {
    super();
    this.nodeName = tag.toUpperCase(); this.nodeType = 1; this.attributes = {}; this.dataset = {}; this.className = ''; this.listeners = {}; this.top = 0;
    this.style = { setProperty() {} };
    const names = () => this.className.split(' ').filter(Boolean);
    this.classList = {
      add: (name) => { this.className = [...new Set([...names(), name])].join(' '); },
      remove: (name) => { this.className = names().filter((item) => item !== name).join(' '); },
      toggle: (name, on) => this.classList[on ? 'add' : 'remove'](name),
      contains: (name) => names().includes(name),
    };
  }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  getAttribute(name) { return this.attributes[name] ?? null; }
  getAttributeNames() { return Object.keys(this.attributes); }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(value) { if (value) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  addEventListener(name, fn) { (this.listeners[name] ??= []).push(fn); }
  removeEventListener(name, fn) { this.listeners[name] = (this.listeners[name] ?? []).filter((item) => item !== fn); }
  fire(name) { for (const fn of this.listeners[name] ?? []) fn({ target: this, currentTarget: this }); }
  querySelector() { return null; }
  animate() { return { playState: 'finished', pause() {}, play() {} }; }

  // ── 배치 ──
  get offsetHeight() { return heights.get(this.dataset.messageId) ?? 0; }
  get offsetTop() { return this.classList.contains('chat-list') ? TOP : 0; }
  get clientHeight() { return VIEW; }
  get scrollHeight() {
    const rows = find(this, 'chat-list').childNodes;
    return Math.max(VIEW, TOP + rows.reduce((total, row) => total + row.offsetHeight + GAP, 0));
  }
  get scrollTop() { return Math.min(this.top, this.scrollHeight - VIEW); }
  set scrollTop(value) { this.top = Math.max(0, Math.min(value, this.scrollHeight - VIEW)); }
  /** 줄과 목록의 위치는 서로 뺀 값만 쓰이므로 목록의 위를 0으로 둔다. */
  getBoundingClientRect() {
    let top = 0;
    if (this.dataset.messageId) for (const row of this.parentNode.childNodes) { if (row === this) break; top += row.offsetHeight + GAP; }
    return { top, bottom: top + this.offsetHeight };
  }
}
function find(node, name) {
  for (const child of node.childNodes) {
    if (!(child instanceof FakeElement)) continue;
    const found = child.classList.contains(name) ? child : find(child, name);
    if (found) return found;
  }
  return null;
}

const dock = new FakeElement('div');
dock.append(new FakeElement('div'));
dock.children = dock.childNodes;
globalThis.Node = FakeNode;
globalThis.window = { matchMedia: () => ({ matches: false }) };
globalThis.document = {
  visibilityState: 'visible', addEventListener() {}, removeEventListener() {},
  createElement: (tag) => new FakeElement(tag),
  createTextNode: (value) => new FakeText(value),
  importNode: () => new FakeElement('svg'),
  getElementById: (id) => (id === 'dock' ? dock : { content: { querySelector: () => ({}) } }),
};
globalThis.requestAnimationFrame = () => 1;
globalThis.cancelAnimationFrame = () => {};
globalThis.ResizeObserver = class { constructor(fn) { observers.push(fn); } observe() {} unobserve() {} disconnect() {} };
globalThis.IntersectionObserver = class { observe() {} unobserve() {} disconnect() {} };

const { mountChat } = await import('../../dashboard/webapp/js/views/chat.js');
const { applyChatEvent, emptyChat } = await import('../../dashboard/webapp/js/store.js');

// ── 도우미 ──

const PROJECTS = [{ id: 'head', name: '관제실', kind: 'head', members: [{ profile: 'jarvis', display_name: '자비스' }] }];
const MESSAGE = {
  topic_id: 't1', state: 'completed', recipients: ['jarvis'], cleared: false, error: null, delivery_id: 'd1',
  created_at: '2026-12-23T13:00:00Z', completed_at: '2026-12-23T13:00:09Z', activities: [], attachments: [], artifacts: [], card: null,
};
const mine = (id, seq) => ({ ...MESSAGE, id, seq, author_kind: 'user', author_profile: null, text: '부탁해' });
const agent = (id, seq, more) => ({ ...MESSAGE, id, seq, author_kind: 'agent', author_profile: 'jarvis', text: '했어요', ...more });
const writing = (id, seq) => agent(id, seq, { state: 'streaming', completed_at: null });

/** 지난 글 둘과 높이가 `height`인 쓰는 중인 답을 맨 아래에서 보고 있는 대화. */
function setup(t, { height }) {
  heights.clear();
  for (const [id, value] of [['m1', 200], ['m2', 400], ['m3', height], ['m4', 40]]) heights.set(id, value);
  observers = [];
  let render = null;
  let state = {
    topicId: 't1', projectId: 'head', projects: PROJECTS, photos: {}, ratings: {}, deliveries: {}, focusPending: null, unread: {}, sheet: null,
    head: { state: 'ready', projectId: 'head' }, stream: 'open', topics: { items: [], loading: false, error: null }, artifact: null, confirm: null, expired: false,
    chat: { ...emptyChat('t1'), loading: false, items: [mine('m1', 1), agent('m2', 2), writing('m3', 3)] },
  };
  const root = new FakeElement('div');
  new FakeElement('div').append(root);
  const unmount = mountChat(root, {
    store: { get: () => state, subscribe: (fn) => { render = fn; return () => {}; } }, session: { onForget: () => () => {}, markSeen() {} }, ui: {}, api: {},
    now: () => Date.parse(MESSAGE.created_at), timers: { set: () => 1, clear() {} }, window: globalThis.window,
  });
  t.after(unmount);
  const scroller = find(root, 'chat-scroll');
  const lab = {
    /** 줄의 자리를 배치한 뒤 크기가 바뀐 소식을 보낸다. */
    layout() { for (const fn of observers) fn(); },
    receive(message, moved) {
      state = { ...state, chat: applyChatEvent(state.chat, { type: 'message.created', data: { topic_id: 't1', message, ...(moved && { moved }) } }) };
      render();
      lab.layout();
    },
    grow(value) { heights.set('m3', value); lab.layout(); },
    scroll(top) { scroller.scrollTop = top; scroller.fire('scroll'); },
    get order() { return find(root, 'chat-list').childNodes.map((row) => row.dataset.messageId); },
    get isAtBottom() { return scroller.scrollTop === scroller.scrollHeight - VIEW; },
    get bottom() { return scroller.scrollHeight - VIEW; },
    get hasButton() { return !find(root, 'chat-latest').hidden; },
    /** 화면 위에서 그 줄까지의 거리. */
    topOf: (id) => TOP + find(root, 'chat-list').childNodes.find((row) => row.dataset.messageId === id).getBoundingClientRect().top - scroller.scrollTop,
  };
  lab.layout();
  assert.ok(lab.isAtBottom, '처음에는 맨 아래를 본다');
  return lab;
}

const MOVED = [{ message_id: 'm3', seq: 5 }];

// ── 내 글이 왔을 때 ──

test('쓰는 중인 답 앞에 끼어든 내 글은 맨 아래로 내려가지 않고 그 글에 맞춘다', (t) => {
  const lab = setup(t, { height: 900 });
  lab.receive(mine('m4', 4), MOVED);
  assert.deepEqual(lab.order, ['m1', 'm2', 'm4', 'm3']);
  assert.equal(lab.topOf('m4'), 6);
  assert.ok(lab.hasButton, '아래에 이어지는 답으로 갈 수 있다');

  lab.grow(1400);
  assert.equal(lab.topOf('m4'), 6, '답이 자라도 자리를 지킨다');

  lab.scroll(lab.bottom);
  assert.equal(lab.hasButton, false);
  lab.grow(1600);
  assert.ok(lab.isAtBottom, '맨 아래로 내리면 평소처럼 따라간다');
});

test('위로 올려 읽는 중에 끼어든 내 글에도 맞춘다', (t) => {
  const lab = setup(t, { height: 900 });
  lab.scroll(100);
  lab.receive(mine('m4', 4), MOVED);
  assert.equal(lab.topOf('m4'), 6);
});

test('끼어든 내 글 뒤의 답이 짧아 함께 보이면 맨 아래를 따라간다', (t) => {
  const lab = setup(t, { height: 60 });
  lab.receive(mine('m4', 4), MOVED);
  assert.ok(lab.isAtBottom);
  assert.ok(lab.topOf('m4') > 0);
  assert.equal(lab.hasButton, false);
  lab.grow(300);
  assert.ok(lab.isAtBottom);
});

test('마지막 줄인 내 글은 지금처럼 맨 아래로 간다', (t) => {
  const lab = setup(t, { height: 900 });
  lab.scroll(100);
  assert.ok(lab.hasButton);
  lab.receive(mine('m4', 4));
  assert.deepEqual(lab.order, ['m1', 'm2', 'm3', 'm4']);
  assert.ok(lab.isAtBottom);
  assert.equal(lab.hasButton, false);
});
