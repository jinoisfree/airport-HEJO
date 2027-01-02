// 새 글이 왔을 때 대화 목록이 보는 자리를 확인한다. 줄의 높이는 시험이 정하고, 배치는 위에서 아래로 쌓기만 하는 작은 대역이 맡는다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { registerHooks } from 'node:module';
import { test } from 'node:test';

const VIEW = 500;     // 스크롤 칸의 처음 높이
let view = VIEW;      // 지금 높이. 키보드가 닫히면 커진다
const TOP = 192;      // 본문의 위 여백(펼친 머리만큼)과 줄 사이 간격(chat.css)
const GAP = 14;
const DAY = 16;       // 날짜 줄의 높이(chat.css)
const HEAD = 58;      // 머리가 가린 높이(chat.css의 scroll-margin-top)
let head = HEAD;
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
    this.style = { setProperty() {}, removeProperty() {} };
    const names = () => this.className.split(' ').filter(Boolean);
    this.classList = {
      add: (name) => { this.className = [...new Set([...names(), name])].join(' '); },
      remove: (name) => { this.className = names().filter((item) => item !== name).join(' '); },
      toggle: (name, on) => this.classList[on ? 'add' : 'remove'](name),
      contains: (name) => names().includes(name),
    };
  }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  removeAttribute(name) { delete this.attributes[name]; }
  getAttribute(name) { return this.attributes[name] ?? null; }
  getAttributeNames() { return Object.keys(this.attributes); }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(value) { if (value) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  addEventListener(name, fn) { (this.listeners[name] ??= []).push(fn); }
  removeEventListener(name, fn) { this.listeners[name] = (this.listeners[name] ?? []).filter((item) => item !== fn); }
  fire(name, more) { for (const fn of this.listeners[name] ?? []) fn({ target: this, currentTarget: this, ...more }); }
  querySelector(selector) { return selector?.startsWith('.') ? find(this, selector.slice(1)) : null; }
  showModal() { this.open = true; }
  close() { this.open = false; }
  focus() {}
  closest(selector) {
    for (let node = this; node; node = node.parentNode) if (selector === `#${node.attributes.id}`) return node;
    return null;
  }
  animate() { return { playState: 'finished', pause() {}, play() {} }; }

  // ── 배치 ──
  get offsetHeight() { return this.classList.contains('chat-day') ? DAY : heights.get(this.dataset.messageId) ?? 0; }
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
globalThis.getComputedStyle = () => ({ scrollMarginTop: `${head}px` });
let sight = null;            // 답이 보이는지 지켜보는 마지막 IntersectionObserver
globalThis.IntersectionObserver = class {
  constructor(fn, options) { this.fn = fn; this.margin = options.rootMargin; this.target = null; sight = this; }
  observe(node) { this.target = node; }
  unobserve() { this.target = null; }
  disconnect() {}
};

// chat.js가 줄에 넘긴 값만 엿본다. 줄의 모양은 chatrow.test.mjs가 본다.
const given = globalThis.givenToRows = new Map();   // 메시지 id → 마지막으로 넘긴 값
const ROW = new URL('../../dashboard/webapp/js/views/chatrow.js', import.meta.url).href;
const SPY = `import * as real from ${JSON.stringify(ROW)};
export const { nameOf, openTopicOf } = real;
export function createRow(first, deps) {
  const row = real.createRow(first, deps);
  const { update } = row;
  row.update = (message, context) => { globalThis.givenToRows.set(message.id, context); update(message, context); };
  return row;
}`;
registerHooks({
  resolve: (name, context, next) => (name === './chatrow.js' && context.parentURL?.endsWith('/views/chat.js')
    ? { url: `data:text/javascript,${encodeURIComponent(SPY)}`, shortCircuit: true } : next(name, context)),
});

const { mountChat } = await import('../../dashboard/webapp/js/views/chat.js');
const { createMacPreview } = await import('../../dashboard/webapp/js/views/macpreview.js');
const { applyChatEvent, applyDeliveryEvent, emptyChat, holdStreams, mergeMessagePage } = await import('../../dashboard/webapp/js/store.js');

// ── 도우미 ──

const PROJECTS = [{ id: 'head', name: '관제실', kind: 'head', members: [{ profile: 'jarvis', display_name: '자비스' }] }];
const MESSAGE = {
  topic_id: 't1', state: 'completed', recipients: ['jarvis'], cleared: false, error: null, delivery_id: 'd1',
  created_at: '2026-12-23T13:00:00Z', completed_at: '2026-12-23T13:00:09Z', activities: [], attachments: [], artifacts: [], card: null,
};
const mine = (id, seq) => ({ ...MESSAGE, id, seq, author_kind: 'user', author_profile: null, text: '부탁해' });
const agent = (id, seq, more) => ({ ...MESSAGE, id, seq, author_kind: 'agent', author_profile: 'jarvis', text: '했어요', ...more });
const writing = (id, seq) => agent(id, seq, { state: 'streaming', completed_at: null });

test('보낸 글의 대기와 실행을 구분하고 연결이 끊기면 확인 중으로 표시한다', (t) => {
  const lab = setup(t, { height: 80 });
  lab.open('t1', [mine('u1', 1), mine('u2', 2), mine('u3', 3), mine('u4', 4)]);
  const delivery = (messageId, state, profile = 'jarvis') => ({ id: `d-${messageId}`, recipient_profile: profile, message_id: messageId, state });
  const statuses = () => lab.seen('message-delivery-status').map((node) => node.textContent);
  const waiting = {
    u1: [delivery('u1', 'running')], u2: [delivery('u2', 'queued')],
    u3: [delivery('u3', 'queued', 'atlas')], u4: [delivery('u4', 'queued')],
  };
  lab.change({ stream: 'live', deliveries: waiting });
  assert.deepEqual(statuses(), ['자비스 · 답하는 중', '자비스 · 대기 중', 'atlas · 대기 중', '자비스 · 대기 중']);

  lab.change({ stream: 'reconnecting' });
  assert.deepEqual(statuses(), ['자비스 · 전달 상태 확인 중', '자비스 · 전달 상태 확인 중', 'atlas · 전달 상태 확인 중', '자비스 · 전달 상태 확인 중']);
  lab.apply({
    type: 'message.completed', data: { topic_id: 't1', message: agent('done', 5, { delivery_id: 'd-u1' }), delivery: delivery('u1', 'done') },
  });
  lab.apply({
    type: 'message.completed', data: {
      topic_id: 't1', message: agent('cancelled', 6, { state: 'cancelled', delivery_id: 'd-u2' }), delivery: delivery('u2', 'failed'),
    },
  });
  lab.apply({
    type: 'message.created', data: {
      topic_id: 't1', message: { ...writing('new-answer', 7), author_profile: 'atlas', delivery_id: 'd-u3' }, deliveries: [],
    },
  });
  lab.resumeStream();
  assert.deepEqual(statuses(), ['자비스 · 전달하지 못했어요', 'atlas · 전달 상태 확인 중', '자비스 · 전달 상태 확인 중']);
  lab.latest();
  assert.deepEqual(statuses(), ['자비스 · 전달하지 못했어요', 'atlas · 답하는 중', '자비스 · 대기 중']);
});

test('받는 직원이 여럿이면 잘려도 보이게 전달 실패를 앞에 놓는다', (t) => {
  const lab = setup(t, { height: 80 });
  lab.open('t1', [mine('u1', 1)]);
  const delivery = (id, profile, state) => ({ id, recipient_profile: profile, message_id: 'u1', state });
  lab.change({ stream: 'reconnecting', deliveries: { u1: [delivery('d1', 'jarvis', 'running'), delivery('d2', 'atlas', 'failed')] } });
  assert.deepEqual(lab.seen('message-delivery-status').map((node) => node.textContent),
    ['atlas · 전달하지 못했어요 / 자비스 · 전달 상태 확인 중']);
});

test('서버 대기열 순서만 세션별 순위로 보이고 새 스냅숏에서 빠진 대기는 사라진다', (t) => {
  const lab = setup(t, { height: 80 });
  lab.open('t1', [mine('u1', 1), mine('u2', 2), mine('u3', 3), mine('u4', 4)]);
  lab.change({ stream: 'live' });
  const row = (id, message, session, recipient, state = 'queued') => ({
    id, message_id: message, topic_session_id: session, recipient_profile: recipient, state,
  });
  const running = row('active', 'u1', 'a', 'jarvis', 'running');
  const earlier = row('z', 'u4', 'a', 'jarvis');
  const later = row('a', 'u2', 'a', 'jarvis');
  const other = row('b', 'u3', 'b', 'atlas');
  const statuses = () => lab.seen('message-delivery-status').map((node) => node.textContent);
  lab.change({ deliveries: { u4: [earlier] } });

  lab.latest(undefined, [running, earlier, other, later]);
  assert.deepEqual(statuses(), ['자비스 · 답하는 중', '자비스 · 대기 2번째', 'atlas · 대기 1번째', '자비스 · 대기 1번째']);
  lab.resumeStream();
  assert.deepEqual(statuses(), ['자비스 · 전달 상태 확인 중']);
  lab.latest(undefined, [other, later]);
  assert.deepEqual(statuses(), ['자비스 · 대기 1번째', 'atlas · 대기 1번째']);
  lab.latest(undefined, []);
  assert.deepEqual(statuses(), []);
  lab.latest();
  assert.deepEqual(statuses(), ['자비스 · 전달 상태 확인 중']);
});

test('일반 큐에서 빠져도 진행 중인 답을 공유하는 끼워 넣기 전달은 따로 남는다', (t) => {
  const lab = setup(t, { height: 80 });
  const reply = { ...writing('live-reply', 4), delivery_id: 'ordinary' };
  lab.open('t1', [mine('u1', 1), mine('u2', 2), mine('u3', 3), reply]);
  lab.change({ stream: 'live' });
  const primary = {
    id: 'ordinary', message_id: 'u1', topic_session_id: 'session', recipient_profile: 'jarvis',
    state: 'running', reply_message_id: reply.id,
  };
  lab.change({ deliveries: {
    u2: [{ ...primary, id: 'steer', message_id: 'u2' }],
    u3: [{ ...primary, id: 'cancelled', message_id: 'u3', state: 'queued', reply_message_id: null }],
  } });
  const statuses = () => lab.seen('message-delivery-status').map((node) => node.textContent);
  lab.latest(undefined, [primary]);
  assert.deepEqual(statuses(), ['자비스 · 답하는 중', '자비스 · 답하는 중']);

  lab.latest([mine('u1', 1), mine('u2', 2), mine('u3', 3), { ...reply, state: 'completed' }], []);
  assert.deepEqual(statuses(), []);
});

test('일반 답과 후속 답의 완료·최신 페이지·중복 이벤트가 겹쳐도 서버 순서로 한 번씩 보인다', (t) => {
  const lab = setup(t, { height: 80 });
  const earlier = mine('u1', 1);
  const own = mine('u2', 2);
  const ordinary = agent('m4', 4, { delivery_id: 'ordinary' });
  const followup = agent('m3', 3, { delivery_id: 'background', follow_up: true });
  const failedFollowup = agent('m5', 5, { delivery_id: 'background-failed', follow_up: true, state: 'failed' });
  const completion = (message, userId, state = 'done') => ({
    type: 'message.completed', data: {
      topic_id: 't1', message,
      delivery: { id: message.delivery_id, message_id: userId, recipient_profile: 'jarvis', state, reply_message_id: message.id },
    },
  });
  lab.open('t1', [earlier, own]);
  lab.change({ stream: 'reconnecting' });
  lab.apply(completion(ordinary, own.id));
  lab.latest([earlier, own, followup, ordinary]);
  lab.apply(completion(followup, earlier.id));
  lab.change({ stream: 'live' });
  lab.apply(completion(ordinary, own.id));
  lab.apply(completion(followup, earlier.id));
  lab.apply(completion(failedFollowup, own.id, 'failed'));
  lab.apply(completion(failedFollowup, own.id, 'failed'));

  assert.deepEqual(lab.order, ['u1', 'u2', 'm3', 'm4', 'm5']);
  assert.equal(lab.seen('message-delivery-status').length, 0);
});

/** 지난 글 둘과 높이가 `height`인 쓰는 중인 답을 맨 아래에서 보고 있는 대화. */
function setup(t, { height, now = MESSAGE.created_at, macPreview = { destroy() {} } }) {
  view = VIEW;
  head = HEAD;
  given.clear();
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
  const seenTopics = [];
  let olderCalls = 0;
  let drawerCalls = 0;
  let lab = null;
  const root = new FakeElement('div');
  const card = new FakeElement('main');
  card.append(root);
  const unmount = mountChat(root, {
    macPreview,
    store: { get: () => state, subscribe: (fn) => { render = fn; return () => {}; } }, ui: { openDrawer() { drawerCalls++; } }, api: {},
    session: { onForget: () => () => {}, setReading() {}, markSeen: (id) => seenTopics.push(id), currentTopic: () => lab?.unlisted ?? null, loadOlder() { olderCalls++; } },
    // 진짜 outbox처럼 바로 대기줄에 넣는다. 화면은 다음 프레임에야 다시 그린다.
    outbox: { send: (topicId, item) => { sent.push([topicId, item]); state = { ...state, sends: [...state.sends, { ...item, topicId, state: 'sending' }] }; } },
    now: () => Date.parse(lab?.now ?? now), timers: { set: () => 1, clear() {} }, window: globalThis.window,
  });
  t.after(unmount);
  const scroller = find(root, 'chat-scroll');
  lab = {
    get olderCalls() { return olderCalls; },
    get drawerCalls() { return drawerCalls; },
    unmount, seenTopics,
    sent, unlisted: null,   // 목록에는 없지만 session이 가진 열린 주제
    now,                    // 지금 시각. 켜 둔 채 날이 지난 것처럼 바꿀 수 있다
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
    apply(event) {
      lab.change(applyDeliveryEvent({ ...state, chat: applyChatEvent(state.chat, event) }, event));
    },
    resumeStream() { lab.change({ stream: 'live', chat: holdStreams(state.chat) }); },
    latest(items = state.chat.items, queue) {
      const value = { items, page: { limit: 30, before: null, after: null }, ...(queue !== undefined && { delivery_queue: queue }) };
      lab.change(mergeMessagePage(state, state.topicId, value, 'latest'));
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
    list: find(root, 'chat-list'),
    get order() { return lab.list.childNodes.map((row) => row.dataset.messageId).filter(Boolean); },
    /** 그려진 차례. 글은 id이고 날짜 줄은 그 글자다. */
    get lines() { return lab.list.childNodes.map((row) => row.dataset.messageId ?? row.textContent); },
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

// 미니 모니터: 장치 대신 합성 JPEG 표식과 고정 크기 비트맵을 주고 캔버스에서 그린 위치를 관측한다.
const topic = { id: 't1', project_id: 'head', origin: null };
const running = { id: 'activity1', kind: 'tool', name: 'computer_use', label: 'computer_use', state: 'running' };
const picture = (step = 1, motion = 'click', pointer = { x: .25, y: .5 }) => ({
  state: 'visible', frame: '/9j/2Q==', step, motion, pointer,
});
const settled = () => new Promise((resolve) => setImmediate(resolve));
function monitor(t, replies, { reduced = false, decode } = {}) {
  const reads = [], paints = [], closed = [], timers = new Map(), animations = new Map();
  let clock = 0, next = 0, forget;
  const bitmap = () => ({ width: 960, height: 540, close() { closed.push(true); } });
  const device = Object.assign(new FakeElement('window'), {
    performance: { now: () => clock }, matchMedia: () => ({ matches: reduced }),
    requestAnimationFrame(fn) { animations.set(++next, fn); return next; },
    cancelAnimationFrame(id) { animations.delete(id); },
    createImageBitmap: decode ?? bitmap,
  });
  const macPreview = createMacPreview({
    window: device, ui: { toast() {} },
    api: { macPreview(body, signal) { reads.push({ body, signal }); return replies.shift(); } },
    timers: { set(fn, ms) { timers.set(++next, { fn, at: clock + ms }); return next; }, clear(id) { timers.delete(id); } },
    session: {
      onForget(fn) { forget = fn; return () => {}; },
      async request(call) {
        const value = await call();
        return value instanceof Error ? { ok: false, error: value } : { ok: true, value };
      },
    },
  });
  const lab = setup(t, { height: 100, macPreview });
  const slot = macPreview.slot;
  const view = find(slot, 'mac-preview-view');
  const [image, mouse] = view.childNodes;
  for (const node of [image, mouse]) {
    const context = {};
    for (const key of ['beginPath', 'moveTo', 'lineTo', 'closePath', 'clearRect', 'roundRect', 'drawImage', 'fillText',
      'arc', 'translate', 'scale', 'save', 'restore', 'fill', 'stroke']) context[key] = (...values) => paints.push([key, ...values]);
    node.getContext = () => context;
  }
  const ready = {
    phase: 'ready', user: { user_id: 'user' }, head: { state: 'ready', profile: 'jarvis', projectId: 'head' },
    stream: 'live', topics: { items: [topic] }, secure: { topicId: null, items: [] },
  };
  lab.change(ready);
  return {
    lab, device, image, mouse, reads, paints, animations, closed, bitmap, slot, view, ready, forget, timers,
    get box() { return lab.seen('mac-preview')[0]; },
    click(name) { lab.seen('mac-preview-' + name)[0].fire('click'); },
    activity(item) { lab.open('t1', [{ ...writing('m3', 3), activities: [item] }]); },
    async see(isIntersecting = true) { sight.fn([{ target: slot, isIntersecting }]); await settled(); },
    async tick(ms) {
      clock += ms;
      for (const [id, fn] of [...animations]) if (animations.delete(id)) fn(clock);
      for (const [id, { at, fn }] of [...timers]) if (at <= clock && timers.delete(id)) fn();
      await settled();
    },
  };
}

test('미니 모니터는 보이는 헤드 답에서만 확인하고 화면 전환·다른 직원·비밀·고객 주제를 뺀다', async (t) => {
  const m = monitor(t, [picture()]);
  assert.equal(m.slot.parentNode.dataset.messageId, 'm3');
  assert.equal(m.reads.length, 0);
  await m.see();
  assert.deepEqual(m.reads[0].body, { action: 'read', topic_id: 't1', delivery_id: 'd1' });
  assert.match(m.box.textContent, /화면 전체를 보여 주는 중/);
  assert.doesNotMatch(m.lab.said, /9j|화면 전체/);
  for (const blocked of [{ stream: 'reconnecting' }, { expired: true }, { user: null }, { sheet: {} }, { drawer: true },
    { secureScreen: {} }, { artifact: {} }, { phase: 'login' }, { head: { ...m.ready.head, profile: 'other' } },
    { topics: { items: [{ ...topic, secret: true }] } }, { topics: { items: [{ ...topic, origin: { kind: 'customer' } }] } }]) {
    m.lab.change(blocked);
    assert.equal(m.slot.parentNode, null);
    assert.equal(m.image.width, 0);
    m.lab.change({ ...m.ready, expired: false, sheet: null, drawer: false, artifact: null, secureScreen: null });
    assert.ok(m.slot.parentNode);
  }
  m.lab.open('t1', [agent('m3', 3)]);
  assert.equal(m.slot.parentNode, null);
  await m.tick(5000);
  assert.equal(m.reads.length, 1);
});

test('일반 프로젝트에서 헤드가 답하는 동안에도 표시하고 금융과 고객 채널은 비운다', async (t) => {
  const m = monitor(t, [picture()]);
  const project = { ...PROJECTS[0], id: 'general', kind: 'general' };
  m.lab.change({ projectId: project.id, projects: [project], topics: { items: [{ ...topic, project_id: project.id }] } });
  await m.see();
  assert.equal(m.image.width, 960);
  for (const privateProject of [{ ...project, kind: 'finance' }, { ...project, customer_channel: {} }]) {
    m.lab.change({ projects: [privateProject] });
    assert.equal(m.slot.parentNode, null);
    assert.equal(m.image.width, 0);
    m.lab.change({ projects: [project] });
  }
});

test('도구 시작 전 초당 한 번, 동작 중 최대 세 번, 활동이 끝나면 즉시 비운다', async (t) => {
  const m = monitor(t, [{ state: 'idle', frame: null }, picture(), picture(2), picture(3)]);
  await m.see();
  await m.tick(999);
  assert.equal(m.reads.length, 1);
  await m.tick(1);
  assert.equal(m.image.width, 960);
  m.activity(running);
  await m.tick(333);
  assert.equal(m.reads.length, 2);
  await m.tick(1);
  assert.equal(m.reads.length, 3);
  await m.tick(334);
  assert.equal(m.reads.length, 4);
  m.activity({ ...running, state: 'done' });
  assert.equal(m.box, undefined);
  assert.equal(m.image.width, 0);
  assert.equal(m.mouse.width, 0);
  assert.equal(m.animations.size, 0);
});

test('같은 화면에서 클릭 물결은 한 번만, 다음 클릭은 앞 자리에서 출발하고 드래그 선은 확인된 두 점을 잇는다', async (t) => {
  const m = monitor(t, [picture(), picture(), picture(2, 'click', { x: .75, y: .5 }),
    picture(3, 'drag', { from_x: .2, from_y: .3, x: .8, y: .4 }), picture(4, 'click', null), picture(5, 'down', null)]);
  const calls = (key) => m.paints.filter(([name]) => key === name).map(([, ...args]) => args);
  m.activity(running);
  await m.see();
  assert.deepEqual(calls('translate').at(-1), [240, 270]);
  assert.equal(calls('arc').length, 1);
  await m.tick(334);
  assert.equal(calls('arc').length, 1);
  await m.tick(334);
  await m.tick(120);
  assert.deepEqual(calls('translate').at(-1), [480, 270]);
  await m.tick(120);
  assert.deepEqual(calls('translate').at(-1), [720, 270]);
  assert.equal(calls('arc').length, 2);
  await m.tick(94);
  await m.tick(210);
  assert.deepEqual(calls('moveTo').at(-2), [192, 162]);
  assert.deepEqual(calls('lineTo').at(-4), [480, 189]);
  await m.tick(124);
  assert.equal(m.mouse.width, 0);
  assert.match(m.box.textContent, /누르는 중/);
  await m.tick(334);
  assert.match(m.box.textContent, /↓ 아래로 스크롤/);
  assert.equal(m.closed.length, 6);
});

test('동작 줄이기는 즉시 이동하고, 화면을 눌러도 확대만 한다. 가리거나 꺼지면 위치도 없앤다', async (t) => {
  const m = monitor(t, [picture(), { state: 'blocked', frame: null }, { state: 'terminal', frame: null }, { state: 'off', frame: null }], { reduced: true });
  await m.see();
  assert.equal(m.animations.size, 0);
  assert.ok(!m.paints.some(([kind]) => kind === 'arc'));
  m.view.fire('click');
  assert.equal(find(m.slot, 'mac-preview-dialog').open, true);
  assert.equal(m.reads.length, 1);
  await m.tick(1000);
  assert.equal(find(m.slot, 'mac-preview-dialog').open, false);
  assert.match(m.box.textContent, /macOS가 화면 촬영을 차단했어요/);
  assert.deepEqual([m.mouse.width, m.image.width], [0, 0]);
  await m.tick(1000);
  assert.match(m.box.textContent, /터미널/);
  await m.tick(1000);
  assert.equal(m.box, undefined);
});

test('수동 AI 차단과 감지 상태를 구별하고, 손을 떼도 자동 차단이면 계속 알린다', async (t) => {
  const m = monitor(t, [
    { ...picture(1, 'type', null), shield: 'limited' }, { manual: true },
    { state: 'idle', frame: null, manual: true, shield: 'protected' }, { manual: false },
    { ...picture(2, 'type', null), shield: 'protected' }, { enabled: false },
  ]);
  await m.see();
  assert.match(m.box.textContent, /입력 중/);
  assert.match(m.box.textContent, /AI 차단 미확인/);
  assert.equal(m.image.width, 960);
  m.click('shield');
  await settled();
  assert.match(m.box.textContent, /차단 확인 중/);
  assert.doesNotMatch(m.box.textContent, /AI는 볼 수 없음/);
  await m.tick(1000);
  assert.match(m.box.textContent, /이어서 하기/);
  assert.equal(m.image.width, 0);
  m.click('shield');
  await settled();
  await m.tick(1000);
  assert.match(m.box.textContent, /AI 눈 가리기/);
  assert.match(m.box.textContent, /나만 보는 중 · AI는 볼 수 없음/);
  m.click('stop');
  assert.equal(m.image.width, 0);
  await m.tick(4000);
  assert.deepEqual(m.reads.filter(({ body }) => body.action !== 'read').map(({ body }) => body), [
    { action: 'shield', enabled: true, topic_id: 't1', delivery_id: 'd1' },
    { action: 'shield', enabled: false, topic_id: 't1', delivery_id: 'd1' },
    { action: 'set', enabled: false },
  ]);
  assert.equal(m.reads.length, 6);
});

const failedRead = (kind, code) => Object.assign(new Error('합성 오류'), { kind, code });

for (const [name, failure] of [
  ['빈 응답', null], ['시간 초과', failedRead('network', 'timeout')], ['연결 오류', failedRead('network', 'connection_failed')],
]) {
  test('수동 보호 직후 ' + name + ' 때에도 이어서 하기와 저속 조회를 유지한다', async (t) => {
    const m = monitor(t, [picture(), { manual: true }, failure,
      { state: 'idle', frame: null, manual: true, shield: 'limited' }, { manual: false }]);
    m.activity(running);
    await m.see();
    m.click('shield');
    await settled();
    await m.tick(334);
    assert.equal(m.image.width, 0);
    assert.equal(m.mouse.width, 0);
    assert.equal(m.lab.seen('mac-preview-shield')[0]?.textContent, '이어서 하기');
    assert.match(m.box.textContent, /AI 차단 미확인/);
    assert.doesNotMatch(m.box.textContent, /AI는 볼 수 없음|화면 전체를 보여 주는 중/);
    await m.tick(999);
    assert.equal(m.reads.length, 3);
    await m.tick(1001);
    assert.equal(m.reads.length, 4);
    assert.equal(m.reads.at(-1).body.action, 'read');
    m.click('shield');
    await settled();
    assert.deepEqual(m.reads.at(-1).body, { action: 'shield', enabled: false, topic_id: 't1', delivery_id: 'd1' });
  });
}

test('도구 종료와 읽기 실패가 겹쳐도 수동 보호를 직접 풀 수 있다', async (t) => {
  const m = monitor(t, [{ ...picture(), shield: 'protected', manual: true }, failedRead('server'), { manual: false }]);
  m.activity(running);
  await m.see();
  m.activity({ ...running, state: 'done' });
  await m.tick(1000);
  assert.equal(m.lab.seen('mac-preview-shield')[0]?.textContent, '이어서 하기');
  m.click('shield');
  await settled();
  assert.equal(m.reads.at(-1).body.enabled, false);
  assert.equal(m.box, undefined);
});

test('화면을 읽지 못했다는 안내는 AI 차단을 확인했다는 뜻을 담지 않는다', async (t) => {
  const m = monitor(t, [{ state: 'hidden', frame: null, shield: 'limited' }]);
  await m.see();
  assert.match(m.box.textContent, /화면을 불러오지 못했어요/);
  assert.match(m.box.textContent, /AI 차단 미확인/);
  assert.doesNotMatch(m.box.textContent, /보호된 화면|AI는 볼 수 없음/);
});

test('수동 보호 중 잘못된 shield는 그림과 차단 확답을 지우고, 확인이 끝날 때까지 조회를 겹치지 않는다', async (t) => {
  let finish;
  const m = monitor(t, [{ ...picture(), manual: true, shield: 'protected' },
    { ...picture(2), manual: false, shield: 'unknown' }, new Promise((resolve) => { finish = resolve; })]);
  await m.see();
  assert.match(m.box.textContent, /나만 보는 중/);
  await m.tick(1000);
  assert.equal(m.image.width, 0);
  assert.equal(m.mouse.width, 0);
  assert.equal(m.lab.seen('mac-preview-shield')[0]?.textContent, '이어서 하기');
  assert.match(m.box.textContent, /AI 차단 미확인/);
  assert.doesNotMatch(m.box.textContent, /AI는 볼 수 없음/);
  await m.tick(2000);
  await m.see();
  await m.tick(30000);
  assert.equal(m.reads.length, 3);
  finish({ state: 'idle', frame: null, manual: false });
  await settled();
  assert.equal(m.box, undefined);
});

test('탭을 숨기면 예약된 확인을 취소하고 돌아오기 전에는 다시 읽지 않는다', async (t) => {
  const listeners = new Set();
  t.mock.method(document, 'addEventListener', (key, fn) => { if (key === 'visibilitychange') listeners.add(fn); });
  t.mock.method(document, 'removeEventListener', (key, fn) => { if (key === 'visibilitychange') listeners.delete(fn); });
  t.after(() => { document.visibilityState = 'visible'; });
  const setTab = (state) => { document.visibilityState = state; for (const notify of listeners) notify(); };
  const m = monitor(t, [{ ...picture(), manual: true, shield: 'protected' }, failedRead('network'), picture(2)]);
  await m.see();
  await m.tick(1000);
  setTab('hidden');
  assert.equal(m.box, undefined);
  assert.equal(m.timers.size, 0);
  await m.tick(30000);
  assert.equal(m.reads.length, 2);
  setTab('visible');
  await settled();
  assert.equal(m.image.width, 960);
  m.lab.unmount();
  assert.equal(m.image.width, 0);
  assert.equal(m.mouse.width, 0);
  assert.equal(m.animations.size, 0);
  assert.equal(m.timers.size, 0);
  assert.equal(listeners.size, 0);
});

test('수동 보호 중 권한 거절은 확인 단추와 읽기를 모두 중단한다', async (t) => {
  const m = monitor(t, [{ ...picture(), manual: true, shield: 'protected' }, failedRead('forbidden')]);
  await m.see();
  await m.tick(1000);
  assert.equal(m.box, undefined);
  assert.equal(m.image.width, 0);
  await m.tick(30000);
  assert.equal(m.reads.length, 2);
});

test('수동 설정만 확인됐으면 차단은 미확인이며, 해제 요청 실패를 자동 재전송하지 않는다', async (t) => {
  const m = monitor(t, [{ state: 'idle', frame: null, manual: true }, failedRead('network'),
    { state: 'idle', frame: null, manual: true, shield: 'protected' }]);
  await m.see();
  assert.match(m.box.textContent, /AI 차단 미확인/);
  assert.doesNotMatch(m.box.textContent, /AI는 볼 수 없음/);
  m.click('shield');
  await settled();
  assert.equal(m.lab.seen('mac-preview-shield')[0]?.textContent, '이어서 하기');
  await m.tick(2000);
  assert.deepEqual(m.reads.map(({ body }) => body.action), ['read', 'shield', 'read']);
  assert.match(m.box.textContent, /AI는 볼 수 없음/);
});

test('동시 요청을 쌓지 않고 화면 이탈 뒤 도착한 그림과 디코드 결과를 모두 폐기한다', async (t) => {
  let done, decoded;
  const pending = new Promise((resolve) => { done = resolve; });
  const m = monitor(t, [pending, picture()], { decode: () => new Promise((resolve) => { decoded = resolve; }) });
  await m.see();
  await m.tick(1000);
  assert.equal(m.reads.length, 1);
  await m.see(false);
  assert.equal(m.reads[0].signal.aborted, true);
  done(picture());
  await settled();
  assert.equal(decoded, undefined);
  await m.see();
  m.device.fire('pagehide');
  assert.equal(m.timers.size, 0);
  decoded(m.bitmap());
  await settled();
  assert.deepEqual(m.closed, [true]);
  assert.equal(m.paints.length, 0);
  assert.equal(m.box, undefined);
});

test('잘못된 서버 응답과 연결 단절·로그아웃은 화면을 즉시 닫는다', async (t) => {
  const m = monitor(t, [picture(), picture(2, 'click', { x: 1.1, y: .4 }), picture(), picture()]);
  await m.see();
  await m.tick(1000);
  assert.equal(m.box, undefined);
  await m.see(false);
  await m.see(true);
  await m.tick(1000);
  assert.equal(m.image.width, 960);
  m.device.fire('offline');
  assert.equal(m.image.width, 0);
  m.device.fire('online');
  await m.tick(1000);
  assert.equal(m.image.width, 960);
  m.forget();
  assert.equal(m.image.width, 0);
  assert.equal(m.mouse.width, 0);
});

test('다른 창을 닫고 같은 동작을 다시 볼 때 클릭 물결을 되풀이하지 않는다', async (t) => {
  const m = monitor(t, [picture(), picture()]);
  await m.see();
  m.lab.change({ sheet: {} });
  m.lab.change({ sheet: null });
  await m.see();
  await m.tick(1000);
  assert.equal(m.image.width, 960);
  assert.equal(m.paints.filter(([kind]) => kind === 'arc').length, 1);
});

test('잘못된 차단 상태를 보호 중으로 알리지 않는다', async (t) => {
  const m = monitor(t, [{ ...picture(), shield: ['protected'] }]);
  await m.see();
  assert.equal(m.box, undefined);
  assert.equal(m.paints.length, 0);
});

test('다음 그림을 오래 풀지 못해도 직전 보호 표시와 그림이 남지 않는다', async (t) => {
  let finish, first = true;
  const m = monitor(t, [{ ...picture(), shield: 'protected' }, picture(2)], {
    decode() {
      if (first) { first = false; return m.bitmap(); }
      return new Promise((resolve) => { finish = resolve; });
    },
  });
  await m.see();
  assert.equal(m.image.width, 960);
  await m.tick(1000);
  await m.tick(2000);
  assert.equal(m.image.width, 0);
  finish(m.bitmap());
  await settled();
  assert.equal(m.closed.length, 2);
  assert.equal(m.box, undefined);
});

test('끄는 순간 읽기를 취소하고, 다른 기기에서 설정을 다시 켜면 다음 답에서는 새로 확인한다', async (t) => {
  let complete;
  const m = monitor(t, [picture(), new Promise((resolve) => { complete = resolve; }), { enabled: false }, picture()]);
  await m.see();
  await m.tick(1000);
  m.click('stop');
  assert.equal(m.reads[1].signal.aborted, true);
  complete(picture(2));
  await m.tick(1000);
  assert.equal(m.image.width, 0);
  assert.equal(m.reads.length, 3);
  m.lab.open('t1', [{ ...writing('m4', 4), delivery_id: 'd2' }]);
  await m.see();
  assert.equal(m.image.width, 960);
  assert.equal(m.reads.at(-1).body.delivery_id, 'd2');
});

test('활동 사이의 빈 화면과 화면 확인을 거쳐도 10초 안에 확인한 점에서만 이동한다', async (t) => {
  const m = monitor(t, [picture(), { state: 'idle', frame: null }, picture(2, 'watch', null),
    picture(3, 'click', { x: .75, y: .5 }), { state: 'idle', frame: null }, picture(4)]);
  const last = () => m.paints.filter(([key]) => key === 'translate').at(-1).slice(1);
  m.activity(running);
  await m.see();
  m.activity({ ...running, state: 'done' });
  assert.deepEqual([m.image.width, m.mouse.width], [0, 0]);
  await m.tick(1000);
  m.activity({ ...running, id: 'watch' });
  await m.tick(334);
  assert.equal(m.mouse.width, 0);
  m.activity({ ...running, id: 'watch', state: 'done' });
  m.activity({ ...running, id: 'click' });
  await m.tick(334);
  await m.tick(120);
  assert.deepEqual(last(), [480, 270]);
  m.activity({ ...running, id: 'click', state: 'done' });
  await m.tick(10000);
  m.activity({ ...running, id: 'late' });
  await m.tick(334);
  assert.deepEqual(last(), [240, 270]);
});

test('위치 미확인·입력·가림·보호 중에는 앞 위치를 재사용하지 않는다', async (t) => {
  const barriers = [picture(2, 'click', null), picture(2, 'type', null), { state: 'hidden', frame: null },
    { ...picture(2), shield: 'pending' }, { ...picture(2), manual: true }];
  const m = monitor(t, barriers.flatMap((item, i) => [picture(i * 3 + 1), { ...item, step: i * 3 + 2 }, picture(i * 3 + 3, 'click', { x: 1, y: 1 })]));
  await m.see();
  for (const [index] of barriers.entries()) {
    if (index > 0) await m.tick(1000);
    await m.tick(1000);
    assert.equal(m.mouse.width, 0);
    await m.tick(1000);
    assert.deepEqual(m.paints.filter(([key]) => key === 'translate').at(-1).slice(1), [960, 540]);
  }
});

const guardText = (m) => m.lab.seen('mac-preview-shield')[0]?.textContent;
const zoomed = (m) => Boolean(find(m.slot, 'mac-preview-dialog').open);

test('자동으로 막힌 답도 이어서 하기로 풀고 풀린 뒤에는 단추를 지운다', async (t) => {
  const m = monitor(t, [{ state: 'idle', frame: null, manual: false, auto: true, shield: 'protected' }, { manual: false },
    { state: 'idle', frame: null, manual: false, shield: 'clear' }]);
  await m.see();
  assert.equal(guardText(m), '이어서 하기');
  assert.match(m.box.textContent, /AI는 볼 수 없음/);
  m.click('shield');
  await settled();
  assert.deepEqual(m.reads.at(-1).body, { action: 'shield', enabled: false, topic_id: 't1', delivery_id: 'd1' });
  assert.equal(m.box, undefined);
  await m.tick(1000);
  assert.equal(m.box, undefined);
});

test('도우미가 없으면 경고 없이 그 답에서는 다시 읽지 않고 다음 답에서 한 번 더 확인한다', async (t) => {
  const none = { state: 'idle', frame: null, available: false };
  const m = monitor(t, [none, none]);
  await m.see();
  m.activity(running);
  await m.tick(30000);
  m.activity({ ...running, state: 'done' });
  await m.tick(30000);
  assert.equal(m.reads.length, 1);
  assert.equal(m.box, undefined);
  m.lab.open('t1', [{ ...writing('m4', 4), delivery_id: 'd2' }]);
  await m.see();
  assert.equal(m.reads.length, 2);
});

test('다른 기기에서 끈 동안에도 남은 보호를 풀 단추를 보이고 5초에 한 번만 확인한다', async (t) => {
  const off = { state: 'off', frame: null };
  const m = monitor(t, [off, { ...off, manual: true, shield: 'limited' }, { manual: false }, off, picture()]);
  m.activity(running);
  await m.see();
  assert.equal(m.box, undefined);
  await m.tick(4999);
  assert.equal(m.reads.length, 1);
  await m.tick(1);
  assert.equal(guardText(m), '이어서 하기');
  assert.equal(m.lab.seen('mac-preview-stop').length, 0);
  assert.equal(m.image.width, 0);
  m.click('shield');
  await settled();
  assert.equal(m.reads.at(-1).body.enabled, false);
  assert.equal(m.box, undefined);
  await m.tick(5000);
  assert.equal(m.box, undefined);
  await m.tick(5000);
  assert.equal(m.image.width, 960);
});

for (const [name, saved] of [['저장된', { enabled: false }], ['저장하지 못한', failedRead('network')]]) {
  test('바로 끄기를 ' + name + ' 뒤에도 수동 보호를 풀 단추는 남고 그림은 다시 나오지 않는다', async (t) => {
    const m = monitor(t, [{ ...picture(), manual: true, shield: 'protected' }, saved, { manual: false }, picture(2)]);
    await m.see();
    m.click('stop');
    assert.equal(m.image.width, 0);
    assert.equal(guardText(m), '이어서 하기');
    await settled();
    assert.equal(guardText(m), '이어서 하기');
    // 서랍을 열었다 닫아도 같은 답의 단추는 남는다.
    if (saved instanceof Error) {
      m.lab.change({ drawer: true });
      assert.equal(m.box, undefined);
      m.lab.change({ drawer: false });
      await m.see();
      assert.equal(guardText(m), '이어서 하기');
      await m.tick(30000);
      assert.equal(m.reads.length, 2);
    }
    m.click('shield');
    await settled();
    assert.equal(m.reads[2].body.enabled, false);
    assert.equal(m.box, undefined);
    assert.equal(m.image.width, 0);
  });
}

test('화면으로 돌아온 직후 첫 읽기에 실패해도 풀 단추를 되살린다', async (t) => {
  const m = monitor(t, [{ ...picture(), manual: true, shield: 'protected' }, failedRead('network')]);
  await m.see();
  await m.see(false);
  assert.equal(m.box, undefined);
  await m.tick(1000);
  await m.see();
  assert.equal(guardText(m), '이어서 하기');
});

test('확대하면 작게 보기에 초점을 두고 닫으면 누른 곳으로 돌려준다', async (t) => {
  const m = monitor(t, [picture()]);
  const focused = [];
  t.mock.method(FakeElement.prototype, 'focus', function focus() { focused.push(this); });
  await m.see();
  const zoom = m.lab.seen('mac-preview-zoom')[0];
  m.view.fire('click');
  assert.equal(focused.at(-1), zoom);
  assert.equal(zoom.textContent, '작게 보기');
  zoom.fire('click');
  assert.equal(focused.at(-1), m.view);
});

test('도구 호출 사이의 빈틈에는 확대를 잠깐 유지하되 그림은 바로 지운다', async (t) => {
  const idle = { state: 'idle', frame: null };
  const m = monitor(t, [picture(), picture(2), ...Array(8).fill(idle)]);
  m.activity(running);
  await m.see();
  m.view.fire('click');
  m.activity({ ...running, state: 'done' });
  assert.deepEqual([m.image.width, m.mouse.width, zoomed(m)], [0, 0, true]);
  assert.match(m.box.textContent, /다음 화면을 기다리는 중/);
  assert.equal(m.lab.seen('mac-preview-zoom').length, 1, '기다리는 동안에도 직접 닫을 수 있다');
  m.activity({ ...running, id: 'next' });
  await m.tick(334);
  assert.deepEqual([m.image.width, zoomed(m)], [960, true]);
  m.activity({ ...running, id: 'next', state: 'done' });
  for (let i = 0; i < 4; i++) await m.tick(1000);
  assert.equal(zoomed(m), true);
  await m.tick(1000);
  assert.equal(zoomed(m), false);
  assert.equal(m.box, undefined);
});

for (const [name, leave] of [['끄기', (m) => m.click('stop')], ['답 종료', (m) => m.lab.open('t1', [agent('m3', 3)])],
  ['연결 끊김', (m) => m.device.fire('offline')], ['서랍', (m) => m.lab.change({ drawer: true })]]) {
  test('확대는 ' + name + '에서 바로 닫힌다', async (t) => {
    const m = monitor(t, [{ ...picture(), manual: true, shield: 'protected' }, { enabled: false }]);
    await m.see();
    m.view.fire('click');
    assert.equal(zoomed(m), true);
    leave(m);
    assert.equal(zoomed(m), false);
    assert.equal(m.image.width, 0);
  });
}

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
  assert.equal(lab.topOf('m4'), HEAD, '머리 바로 아래에 온다');
  assert.ok(lab.hasButton, '아래에 이어지는 답으로 갈 수 있다');

  lab.grow(1400);
  assert.equal(lab.topOf('m4'), HEAD, '답이 자라도 자리를 지킨다');

  lab.scroll(lab.bottom);
  assert.equal(lab.hasButton, false);
  lab.grow(1600);
  assert.ok(lab.isAtBottom, '맨 아래로 내리면 평소처럼 따라간다');
});

test('위로 올려 읽는 중에 끼어든 내 글에도 맞춘다', (t) => {
  const lab = setup(t, { height: 900 });
  lab.scroll(100);
  lab.receive(mine('m4', 4), MOVED);
  assert.equal(lab.topOf('m4'), HEAD);
});

test('화면을 돌려 접힌 머리의 높이가 바뀌면 다음에 끼어든 글과 보임 판정이 그 높이를 쓴다', (t) => {
  const lab = setup(t, { height: 900 });
  assert.equal(sight.margin, `-${HEAD}px 0px -0px 0px`);
  head = 117;
  lab.resize(400);
  assert.equal(sight.margin, '-117px 0px -0px 0px');
  lab.receive(mine('m4', 4), MOVED);
  assert.equal(lab.topOf('m4'), 117);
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
  assert.equal(lab.topOf('m4'), HEAD);
  assert.ok(lab.hasButton);

  lab.resize(700);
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
  for (const { id } of rows) heights.set(id, 10);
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

test('머리 뒤에 가린 줄이 자라도 보이는 첫 줄은 제자리다', (t) => {
  const lab = setup(t, { height: 900 });
  lab.scroll(TOP + DAY + GAP + 200 - HEAD + 10); // m1의 아래 끝이 접힌 머리보다 10px 위에 있다
  const before = lab.topOf('m2');
  heights.set('m1', 260);
  lab.layout();
  assert.equal(lab.topOf('m2'), before);
});

test('서랍이나 창이 열렸다 닫혀도 따라가기와 읽던 자리가 그대로다', (t) => {
  for (const [key, open, shut] of [['drawer', true, false], ['sheet', { name: 'x', arg: null }, null]]) {
    const lab = setup(t, { height: 900 });
    lab.change({ [key]: open });
    lab.grow(1000);
    assert.ok(lab.isAtBottom, `${key}: 덮인 동안에도 따라간다`);
    lab.change({ [key]: shut });
    lab.grow(1100);
    assert.ok(lab.isAtBottom, key);
    lab.scroll(300);
    lab.change({ [key]: open });
    lab.resize(700);   // 키보드가 닫힌다
    lab.change({ [key]: shut });
    assert.deepEqual([lab.top, lab.hasButton], [300, true], key);
  }
});

const UNREAD = { t1: { projectId: 'head' } };

test('다른 것에 덮인 답은 그것을 닫아야, 앱이 뒤에 있으면 앞으로 와야 본 것이 된다 (AC-3.4)', (t) => {
  t.after(() => { document.visibilityState = 'visible'; });
  for (const [key, open, shut] of [['drawer', true, false], ['sheet', { name: 'x', arg: null }, null], ['confirm', {}, null], ['artifact', {}, null], ['expired', true, false]]) {
    const lab = setup(t, { height: 60 });
    sight.fn([{ target: sight.target, isIntersecting: true }]);
    lab.change({ [key]: open, unread: UNREAD });
    assert.deepEqual(lab.seenTopics, [], key);
    lab.change({ [key]: shut });
    assert.deepEqual(lab.seenTopics, ['t1'], key);
  }
  const lab = setup(t, { height: 60 });
  sight.fn([{ target: sight.target, isIntersecting: true }]);
  document.visibilityState = 'hidden';
  lab.change({ unread: UNREAD });
  assert.deepEqual(lab.seenTopics, [], '앱이 뒤에 있음');
  document.visibilityState = 'visible';
  lab.change({ stream: 'live' });
  assert.deepEqual(lab.seenTopics, ['t1'], '앱이 앞에 있음');
});

test('전달이 없는 고객 카드와 예약 결과도 마지막 글이 보이면 본 것이 된다 (AC-3.4)', (t) => {
  for (const more of [{ card: CARD, text: CARD.markdown }, { text: '아침 보고' }]) {
    const lab = setup(t, { height: 60 });
    lab.change({ unread: UNREAD });
    lab.receive(agent('m4', 4, { delivery_id: null, ...more }));
    assert.equal(sight.target.dataset.messageId, 'm4');
    sight.fn([{ target: sight.target, isIntersecting: false }]);
    assert.deepEqual(lab.seenTopics, [], '아직 화면 밖');
    sight.fn([{ target: sight.target, isIntersecting: true }]);
    assert.deepEqual(lab.seenTopics, ['t1']);
  }
});

test('다른 주제에 다녀와도 읽던 자리로 돌아온다', (t) => {
  const lab = setup(t, { height: 900 });
  const items = [mine('m1', 1), agent('m2', 2), writing('m3', 3)];
  lab.open('t1', items);
  lab.scroll(300);
  lab.open('t2', []);
  lab.open('t1', items);
  assert.equal(lab.top, 300);
});

// ── 날짜 줄 ──

const { cases: DAY_CASES } = JSON.parse(readFileSync(new URL('../../../docs/chat-day-cases.json', import.meta.url), 'utf8'));

for (const { name, tz, now, messages, expected } of DAY_CASES) {
  test(`날짜 줄: ${name} (AC-2.1, AC-2.3, AC-2.5)`, (t) => {
    const { TZ } = process.env;
    t.after(() => { if (TZ === undefined) delete process.env.TZ; else process.env.TZ = TZ; });
    process.env.TZ = tz;
    const lab = setup(t, { height: 60, now });
    lab.open('t2', messages.map(({ id, at, silent }, index) => ({
      ...(index % 2 && !silent ? mine : agent)(id, index + 1), created_at: at, ...(silent && { text: '[SILENT]' }),
    })));
    assert.deepEqual(lab.lines, expected);
  });
}

// 하루씩 떨어진 같은 시각이라 어느 시간대에서도 날짜가 다르다.
const on = (day, message) => ({ ...message, created_at: `2026-12-${day}T05:00:00Z` });
/** 그려진 차례에서 날짜 줄은 자리만 본다. */
const marks = (lab) => lab.lines.map((line) => (line.includes('월') ? '날짜' : line));

test('움직이는 중에 이전 글이 와도 스크롤 자리와 날짜 줄이 그대로이고, 멈춘 뒤 붙을 때 줄이 그날 첫 글 앞으로 간다 (AC-2.4)', (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const items = [on(24, mine('m1', 11)), on(24, agent('m2', 12)), on(24, agent('m3', 13))];
  const sameDay = [on(24, mine('o2', 9)), on(24, agent('o3', 10))];
  const older = [on(23, agent('o1', 8)), ...sameDay];
  for (const [name, move, stop] of [
    ['스크롤 직후', () => {}, () => t.mock.timers.tick(120)],
    ['손을 댄 동안', (lab) => { t.mock.timers.tick(120); lab.touch(true); }, (lab) => lab.touch(false)],
  ]) {
    for (const [received, expected] of [[sameDay, ['날짜', 'o2', 'o3']], [older, ['날짜', 'o1', '날짜', 'o2', 'o3']]]) {
      const lab = setup(t, { height: 900 });
      for (const [id, value] of [['o1', 300], ['o2', 120], ['o3', 80]]) heights.set(id, value);
      lab.open('t2', items);
      lab.scroll(300);
      move(lab);
      const before = lab.topOf('m2');
      lab.open('t2', [...received, ...items]);
      lab.frame();
      assert.deepEqual([lab.top, marks(lab)], [300, ['날짜', 'm1', 'm2', 'm3']], name);

      stop(lab);
      lab.frame();
      assert.deepEqual(marks(lab), [...expected, 'm1', 'm2', 'm3'], name);
      assert.ok(Math.abs(lab.topOf('m2') - before) <= 1, `${name}: 보던 글이 움직이지 않는다`);
    }
  }
});

test('내용만 바뀐 갱신에서는 글도 날짜 줄도 다시 끼우지 않는다 (AC-2.4)', (t) => {
  const lab = setup(t, { height: 60 });
  const items = [on(22, mine('m1', 1)), on(23, agent('m2', 2)), on(23, writing('m3', 3))];
  lab.open('t1', items);
  let count = 0;
  lab.list.insertBefore = (...nodes) => { count += 1; FakeNode.prototype.insertBefore.apply(lab.list, nodes); };
  lab.open('t1', [...items.slice(0, 2), { ...items[2], text: '이어서 쓴 답' }]);
  assert.equal(lab.seen('message-text').at(-1).textContent, '이어서 쓴 답');
  assert.equal(count, 0);

  lab.receive(on(23, mine('m4', 4)));
  assert.equal(count, 1, '새 글만 끼운다');
  lab.receive(on(24, mine('m5', 5)));
  assert.equal(count, 3, '날이 바뀌면 줄과 글을 끼운다');
  assert.deepEqual(marks(lab), ['날짜', 'm1', '날짜', 'm2', 'm3', 'm4', '날짜', 'm5']);
});

test('그날의 유일한 글이 조용한 답으로 끝나면 날짜 줄도 사라지고, 켜 둔 채 해가 바뀌면 지난해 날짜에 해가 붙는다 (AC-2.1, AC-2.3)', (t) => {
  const { TZ } = process.env;
  t.after(() => { if (TZ === undefined) delete process.env.TZ; else process.env.TZ = TZ; });
  process.env.TZ = 'Asia/Seoul';
  const lab = setup(t, { height: 60, now: '2026-12-31T06:00:00Z' });
  const first = on(30, mine('m1', 1));
  lab.open('t1', [first, on(31, writing('m2', 2))]);
  assert.deepEqual(lab.lines, ['12월 30일 수요일', 'm1', '12월 31일 목요일', 'm2']);
  lab.open('t1', [first, on(31, agent('m2', 2, { text: '[SILENT]' }))]);
  assert.deepEqual(lab.lines, ['12월 30일 수요일', 'm1']);

  lab.now = '2027-01-01T06:00:00Z';
  lab.receive({ ...agent('m4', 4), created_at: '2027-01-01T05:00:00Z' });
  assert.deepEqual(lab.lines, ['2026년 12월 30일 수요일', 'm1', '1월 1일 금요일', 'm4']);
});

// ── 줄에 넘기는 값 ──

const flags = (name) => [...given].filter(([, context]) => context[name]).map(([id]) => id);

test('멤버가 한 명인 프로젝트에서 그 직원의 글만 혼자 쓴 글이다', (t) => {
  const lab = setup(t, { height: 60 });
  assert.deepEqual(flags('isSolo'), ['m2', 'm3']);
  lab.receive(agent('m4', 4, { author_profile: 'friday' }));
  assert.deepEqual(flags('isSolo'), ['m2', 'm3'], '다른 직원의 글');
  const [project] = PROJECTS;
  lab.change({ projects: [{ ...project, members: [...project.members, { profile: 'friday', display_name: '프라이데이' }] }] });
  assert.deepEqual(flags('isSolo'), [], '직원이 둘');
  lab.change({ projects: [] });
  assert.deepEqual(flags('isSolo'), [], '프로젝트를 모름');
});

test('마지막 답은 하나뿐이고, 새 답이 끝나면 앞의 답도 다시 그린다', (t) => {
  const lab = setup(t, { height: 60 });
  assert.deepEqual(flags('isLatest'), ['m2'], '쓰는 중인 글은 아직 답이 아니다');
  lab.open('t1', [mine('m1', 1), agent('m2', 2), agent('m3', 3)]);
  assert.deepEqual(flags('isLatest'), ['m3']);
  lab.receive(mine('m4', 4));
  assert.deepEqual(flags('isLatest'), ['m3'], '내 글이 뒤에 와도 그대로다');
  lab.receive(agent('m5', 5, { text: '[silent]' }));
  assert.deepEqual(flags('isLatest'), ['m3'], '숨은 답은 세지 않는다');
});

test('시크릿 주제의 답에는 평가 버튼이 없다. 글이 먼저 오고 주제가 나중에 와도 그때 사라진다 (AC-3.3)', (t) => {
  const lab = setup(t, { height: 60 });
  const topicOf = (more) => ({ topics: { items: [{ id: 't1', project_id: 'head', origin: null, ...more }], loading: false, error: null } });
  lab.open('t1', [mine('m1', 1), agent('m2', 2)]);
  lab.change(topicOf({}));
  assert.deepEqual([lab.seen('rate-good').length, lab.seen('message-copy').length, flags('isSecret')], [1, 1, []]);
  lab.change(topicOf({ secret: true }));
  assert.deepEqual([lab.seen('rate-good').length, lab.seen('message-copy').length, flags('isSecret')], [0, 1, ['m1', 'm2']]);
});

test('열린 주제가 없으면 주제 고르기가 서랍을 연다', (t) => {
  const lab = setup(t, { height: 60 });
  lab.change({ topicId: null, chat: emptyChat(null) });
  const [button] = [...lab.seen('chat-empty')[0].childNodes].filter((node) => node.textContent === '주제 고르기');
  button.fire('click');
  assert.equal(lab.drawerCalls, 1);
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

test('문자 카드는 답 아래에 보이고, 글이 그대로여도 누른 상태가 바뀌면 다시 그린다', (t) => {
  const { items } = JSON.parse(readFileSync(new URL('../../../docs/api-examples/plugin/messages-list-sms.json', import.meta.url), 'utf8')).response;
  const lab = setup(t, { height: 60 });
  lab.change({ settingAnswers: {}, smsAnswers: {} });
  lab.open('t1', items);
  const look = () => [lab.seen('sms-send')[0].disabled, lab.seen('sms-state')[0].textContent];
  assert.deepEqual(look(), [false, '']);
  lab.change({ smsAnswers: { smc_example_1: 'send' } });
  assert.deepEqual(look(), [true, '보내는 중']);
});

test('같은 글의 고르기 카드 둘은 뒤에 새 답이 와도 남고 누른 카드의 단추만 잠근다', (t) => {
  const { items } = JSON.parse(readFileSync(new URL('../../../docs/api-examples/plugin/messages-list-choice.json', import.meta.url), 'utf8')).response;
  const lab = setup(t, { height: 60 });
  lab.change({ choiceAnswers: {} });
  lab.open('t1', [...items, agent('next', 2)]);
  const options = () => lab.seen('choice-option').map((node) => node.disabled);
  assert.equal(lab.seen('choice-card').length, 2);
  assert.deepEqual(options(), Array(8).fill(false));
  lab.change({ choiceAnswers: { chc_example_1: 'sending' } });
  assert.deepEqual(options(), [true, true, true, true, true, false, false, false]);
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
  assert.deepEqual(lab.sent, [['t1', { text: '승인', to: [], mode: 'queue', id: 'card-m3-0', customerCardId: 'm3' }]]);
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
