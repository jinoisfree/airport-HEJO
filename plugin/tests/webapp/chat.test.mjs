// 새 글이 왔을 때 대화 목록이 보는 자리를 확인한다. 줄의 높이는 시험이 정하고, 배치는 위에서 아래로 쌓기만 하는 작은 대역이 맡는다.
import assert from 'node:assert/strict';
import { test } from 'node:test';

const VIEW = 500;     // 스크롤 칸의 처음 높이
let view = VIEW;      // 지금 높이. 키보드가 닫히면 커진다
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
  fire(name, more) { for (const fn of this.listeners[name] ?? []) fn({ target: this, currentTarget: this, ...more }); }
  querySelector() { return null; }
  animate() { return { playState: 'finished', pause() {}, play() {} }; }

  // ── 배치 ──
  get offsetHeight() { return heights.get(this.dataset.messageId) ?? 0; }
  get offsetTop() { return this.classList.contains('chat-list') ? TOP : 0; }
  get clientHeight() { return view; }
  get scrollHeight() {
    const rows = find(this, 'chat-list').childNodes;
    return Math.max(view, TOP + rows.reduce((total, row) => total + row.offsetHeight + GAP, 0));
  }
  get scrollTop() { return Math.min(this.top, this.scrollHeight - view); }
  set scrollTop(value) { this.top = Math.max(0, Math.min(value, this.scrollHeight - view)); }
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
  view = VIEW;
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
    resize(value) { view = value; lab.layout(); },
    touch(isDown) { scroller.fire(isDown ? 'touchstart' : 'touchend', { targetTouches: isDown ? [{}] : [] }); lab.layout(); },
    /** 받아 둔 글이 `items`인 주제를 보인다. 같은 주제면 글만 바뀐다. */
    open(topicId, items) {
      state = { ...state, topicId, chat: { ...emptyChat(topicId), loading: false, items } };
      lab.frame();
    },
    /** 나눠 그리는 줄을 한 번 더 붙인다. */
    frame() { render(); lab.layout(); },
    get order() { return find(root, 'chat-list').childNodes.map((row) => row.dataset.messageId); },
    get isAtBottom() { return scroller.scrollTop === scroller.scrollHeight - view; },
    get bottom() { return scroller.scrollHeight - view; },
    get top() { return scroller.scrollTop; },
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

test('답이 화면을 조금 넘는 상태로 끼어든 뒤 화면이 커지면 버튼이 사라지고 맨 아래를 따라간다', (t) => {
  const lab = setup(t, { height: 500 });
  lab.receive(mine('m4', 4), MOVED);
  assert.equal(lab.topOf('m4'), 6);
  assert.ok(lab.hasButton);

  lab.resize(600);
  assert.equal(lab.hasButton, false);
  assert.ok(lab.isAtBottom);
  lab.grow(900);
  assert.ok(lab.isAtBottom, '답이 자라도 따라간다');
});

test('손이 닿아 있는 동안 끼어든 글이 와도 화면이 움직이지 않는다', (t) => {
  const lab = setup(t, { height: 900 });
  lab.scroll(100);
  lab.touch(true);
  lab.receive(mine('m4', 4), MOVED);
  assert.deepEqual(lab.order, ['m1', 'm2', 'm4', 'm3']);
  assert.equal(lab.top, 100);
  lab.grow(1000);
  assert.equal(lab.top, 100);

  lab.touch(false);
  assert.ok(lab.isAtBottom, '손을 떼면 평소처럼 따라간다');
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

// ── 읽던 자리 ──

test('위로 올려 읽는 중에 화면이 커져도 아래에 글이 남아 있으면 자리를 지킨다', (t) => {
  const lab = setup(t, { height: 900 });
  lab.scroll(100);
  lab.resize(700);
  assert.equal(lab.top, 100);
  assert.ok(lab.hasButton);
});

test('주제를 다시 열어 아래를 나눠 그리는 동안 읽던 자리를 잃지 않는다', (t) => {
  const lab = setup(t, { height: 60 });
  const rows = Array.from({ length: 20 }, (_, index) => agent(`r${index + 1}`, index + 1));
  for (const { id } of rows) heights.set(id, 30);
  lab.open('t2', rows);
  lab.frame();
  lab.frame();
  lab.scroll(10);
  lab.open('t1', []);

  lab.open('t2', rows);
  assert.equal(lab.order.length, 12, '처음 그린 줄은 화면보다 짧다');
  lab.frame();
  lab.frame();
  assert.equal(lab.order.length, 20);
  assert.equal(lab.top, 10);
  assert.ok(lab.hasButton);
});

test('읽던 글을 아직 받지 못한 동안 읽던 자리를 잃지 않는다', (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const lab = setup(t, { height: 60 });
  lab.scroll(10);
  t.mock.timers.tick(120); // 관성이 끝나야 앞의 글을 붙인다
  lab.open('t2', []);

  lab.open('t1', [writing('m3', 3)]);
  assert.deepEqual(lab.order, ['m3']);
  lab.open('t1', [mine('m1', 1), agent('m2', 2), writing('m3', 3)]);
  assert.deepEqual(lab.order, ['m1', 'm2', 'm3']);
  assert.equal(lab.top, 10);
  assert.ok(lab.hasButton);
});
