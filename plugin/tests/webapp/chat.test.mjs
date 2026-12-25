// 새 글이 왔을 때 대화 목록이 보는 자리를 확인한다. 줄의 높이는 시험이 정하고, 배치는 위에서 아래로 쌓기만 하는 작은 대역이 맡는다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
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

/** 보이는 노드 가운데 testid가 같은 것. 감춘 노드의 안쪽은 보지 않는다. */
function* shownIn(node, id) {
  for (const child of node.childNodes) {
    if (!(child instanceof FakeElement) || child.hidden) continue;
    if (child.dataset.testid === id) yield child;
    yield* shownIn(child, id);
  }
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
    chat: { ...emptyChat('t1'), loading: false, items: [mine('m1', 1), agent('m2', 2), writing('m3', 3)] }, sends: [], sentSeq: {},
  };
  const sent = [];
  let olderCalls = 0;
  let lab = null;
  const root = new FakeElement('div');
  new FakeElement('div').append(root);
  const unmount = mountChat(root, {
    store: { get: () => state, subscribe: (fn) => { render = fn; return () => {}; } }, ui: {}, api: {},
    session: { onForget: () => () => {}, markSeen() {}, currentTopic: () => lab?.unlisted ?? null, loadOlder() { olderCalls++; } },
    // 진짜 outbox처럼 바로 대기줄에 넣는다. 화면은 다음 프레임에야 다시 그린다.
    outbox: { send: (topicId, item) => { sent.push([topicId, item]); state = { ...state, sends: [...state.sends, { ...item, topicId, state: 'sending' }] }; } },
    now: () => Date.parse(MESSAGE.created_at), timers: { set: () => 1, clear() {} }, window: globalThis.window,
  });
  t.after(unmount);
  const scroller = find(root, 'chat-scroll');
  lab = {
    get olderCalls() { return olderCalls; },
    sent, unlisted: null,   // 목록에는 없지만 session이 가진 열린 주제
    /** 글 목록 밖의 상태를 바꾼다. */
    change(values) { state = { ...state, ...values }; lab.frame(); },
    /** 글 목록은 그대로 두고 대화를 읽는 중인지만 바꾼다. */
    read(loading) { lab.change({ chat: { ...state.chat, loading } }); },
    seen: (id) => [...shownIn(root, id)],
    get said() { return find(root, 'chat-live').textContent; },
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

test('최근 페이지가 모두 숨은 답이면 앞 페이지를 읽고, 앞 페이지가 없을 때만 빈 대화로 보인다', (t) => {
  const lab = setup(t, { height: 60 });
  const chat = { ...emptyChat('t1'), loading: false, items: [agent('m3', 3, { text: '[silent]' })] };
  lab.change({ chat: { ...chat, before: 'cursor', error: { kind: 'network' } } });
  assert.equal(lab.olderCalls, 0);
  assert.equal(lab.seen('chat-reload').length, 1);
  lab.change({ chat: { ...chat, before: 'cursor' } });
  assert.deepEqual(lab.order, []);
  assert.equal(lab.olderCalls, 1);
  assert.equal(lab.seen('chat-empty').length, 0);
  lab.change({ chat });
  assert.equal(lab.seen('chat-empty').length, 1);
  assert.equal(lab.olderCalls, 1);
});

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

// ── 설정 카드 ──

test('설정 카드는 답 아래에 보이고, 글이 그대로여도 체크와 보내는 상태가 바뀌면 다시 그린다', (t) => {
  const { items } = JSON.parse(readFileSync(new URL('../../../docs/api-examples/plugin/messages-list-setting.json', import.meta.url), 'utf8')).response;
  const lab = setup(t, { height: 60 });
  lab.change({ settingAnswers: {} });
  lab.open('t1', items);
  const look = () => [lab.seen('change-check').map(({ checked }) => checked), lab.seen('change-apply')[0].textContent, lab.seen('change-apply')[0].disabled];
  assert.deepEqual([lab.seen('change-line').length, look()], [2, [[true, true], '모두 바꾸기', false]]);
  const answer = { skipped: ['set_example_4'], sending: false, undoSent: false };
  lab.change({ settingAnswers: { scd_example_1: answer } });
  assert.deepEqual(look(), [[true, false], '고른 것만 바꾸기', false]);
  lab.change({ settingAnswers: { scd_example_1: { ...answer, sending: true } } });
  assert.equal(look()[2], true);
});

// ── 고객 카드 ──

const { card: CARD } = JSON.parse(readFileSync(new URL('../../../docs/api-examples/plugin/messages-list-card.json', import.meta.url), 'utf8')).response.items[1];
const LABELS = ['승인', '거절', '의견', '종결'];
const TOPIC = { id: 't1', project_id: 'head', archived: false, origin: { kind: 'customer', source: 'instagram' } };
const listed = (...items) => ({ topics: { items, loading: false, error: null } });
const posted = (id, seq, more) => agent(id, seq, { delivery_id: null, card: CARD, text: CARD.markdown, ...more });

/** 마지막 글이 고객 카드이고 버튼이 켜진 대화. */
function setupCard(t) {
  const lab = setup(t, { height: 60 });
  lab.open('t1', [mine('m1', 1), agent('m2', 2), posted('m3', 3)]);
  lab.change({ stream: 'live', ...listed(TOPIC) });
  assert.deepEqual(look(lab), LABELS.map((label) => [label, true]));
  return lab;
}
const look = (lab) => lab.seen('card-next').map((button) => [button.textContent, !button.disabled]);
/** 네 버튼이 모두 켜졌는가. 하나라도 다르거나 보이지 않으면 실패한다. */
function isOn(lab) {
  const buttons = look(lab);
  assert.deepEqual(buttons.map(([label]) => label), LABELS);
  assert.equal(new Set(buttons.map(([, on]) => on)).size, 1);
  return buttons[0][1];
}

test('글 목록이 그대로여도 연결·읽기·보관·전송이 바뀌면 카드 버튼이 꺼지고 켜진다', (t) => {
  const lab = setupCard(t);
  const other = { id: 'x', topicId: 't2', state: 'sending' };
  for (const [name, off, on] of [
    ['연결', () => lab.change({ stream: 'reconnecting' }), () => lab.change({ stream: 'live' })],
    ['읽는 중', () => lab.read(true), () => lab.read(false)],
    ['보관', () => lab.change(listed({ ...TOPIC, archived: true })), () => lab.change(listed(TOPIC))],
    ['보내는 글', () => lab.change({ sends: [other, { ...other, topicId: 't1', state: 'failed' }] }), () => lab.change({ sends: [other] })],
    ['보낸 글의 순번', () => lab.change({ sentSeq: { t1: 4 } }), () => lab.change({ sentSeq: { t1: 3, t2: 9 } })],
  ]) {
    off();
    assert.equal(isOn(lab), false, name);
    on();
    assert.equal(isOn(lab), true, name);
  }
});

test('글이 먼저 오고 주제가 나중에 오면 그때 버튼이 켜지고 미리보기가 보인다', (t) => {
  const lab = setup(t, { height: 60 });
  lab.open('t1', [posted('m3', 3)]);
  lab.change({ stream: 'live' });
  assert.equal(isOn(lab), false);
  assert.equal(lab.seen('card-reply').length, 0);

  lab.unlisted = TOPIC; // 목록에 없는 주제는 session만 안다
  lab.frame();
  assert.equal(isOn(lab), true);
  assert.equal(lab.seen('card-reply').length, 1);
  lab.unlisted = { ...TOPIC, archived: true };
  lab.frame();
  assert.equal(isOn(lab), false);
});

test('답장 미리보기는 인스타그램 고객 주제에만 있다', (t) => {
  const lab = setupCard(t);
  assert.equal(lab.seen('card-reply').length, 1);
  for (const origin of [{ kind: 'customer', source: 'naver_talk' }, { kind: 'other', source: 'instagram' }, null, undefined]) {
    lab.change(listed({ ...TOPIC, origin }));
    assert.equal(lab.seen('card-reply').length, 0, JSON.stringify(origin));
    assert.equal(isOn(lab), true);
  }
});

test('새 글이 오면 앞 카드의 버튼은 사라지고 카드는 남는다', (t) => {
  for (const next of [mine('m4', 4), agent('m4', 4), posted('m4', 4, { card: { ...CARD, next: [] } })]) {
    const lab = setupCard(t);
    lab.receive(next);
    assert.deepEqual(look(lab), []);
    assert.equal(lab.seen('card-reply').length, next.card ? 2 : 1);
    assert.ok(lab.isAtBottom, '버튼 줄이 사라져도 맨 아래를 따라간다');
  }
  const lab = setupCard(t);
  lab.receive(posted('m4', 4));
  assert.equal(isOn(lab), true, '버튼은 마지막 카드에만 있다');
});

test('카드 버튼을 연달아 눌러도 글자 그대로 한 번만 보내고 모든 버튼이 꺼진다', (t) => {
  const lab = setupCard(t);
  const [approve, reject] = lab.seen('card-next');
  for (const button of [approve, approve, reject]) button.fire('click');
  assert.deepEqual(lab.sent, [['t1', { text: '승인', to: [], mode: 'queue', id: 'card-m3-0' }]]);
  lab.frame();
  assert.equal(isOn(lab), false);
});

test('버튼의 값이 그대로면 연결이나 전송이 바뀌어도 줄을 다시 그리지 않는다', (t) => {
  const lab = setupCard(t);
  const rows = lab.seen('message');
  const names = rows.slice(1).map((row) => find(row, 'chatrow-name'));
  for (const name of names) name.textContent = '손댄 이름';
  lab.change({ sends: [{ id: 'x', topicId: 't2', state: 'sending' }], sentSeq: { t2: 9 } });
  lab.change(listed({ ...TOPIC }));
  assert.deepEqual(names.map((name) => name.textContent), ['손댄 이름', '손댄 이름']);

  lab.change({ stream: 'reconnecting' });
  assert.deepEqual(names.map((name) => name.textContent), ['손댄 이름', '자비스'], '마지막 카드만 다시 그린다');
});

test('글이 빈 카드도 새로 오면 화면 낭독기에 한 줄로 알린다', (t) => {
  const lab = setup(t, { height: 60 });
  lab.receive(posted('m4', 4, { text: '' }));
  assert.match(lab.said, /^자비스: 고객 카드, 인스타그램 DM · 고객 A, 승인 대기/);
});
