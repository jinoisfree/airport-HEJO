// 서랍의 공개 결과(보이는 줄과 글자, 부르는 동작, 여닫힘)를 확인한다. 브라우저는 작은 대역으로 채우고 store·ui·swipe는 진짜를 쓴다.
import assert from 'node:assert/strict';
import { test } from 'node:test';

process.env.TZ = 'Asia/Seoul';

const WIDTH = 328;

class FakeNode {
  constructor() { this.childNodes = []; this.parentNode = null; }
  get children() { return this.childNodes.filter((node) => node instanceof FakeElement); }
  get firstChild() { return this.childNodes[0] ?? null; }
  get parentElement() { return this.parentNode instanceof FakeElement ? this.parentNode : null; }
  get nextSibling() { return this.parentNode?.childNodes[this.parentNode.childNodes.indexOf(this) + 1] ?? null; }
  get isConnected() { return document.body.contains(this); }
  contains(node) { for (let item = node; item; item = item.parentNode) if (item === this) return true; return false; }
  insertBefore(node, next) {
    node.remove();
    node.parentNode = this;
    this.childNodes.splice(next ? this.childNodes.indexOf(next) : this.childNodes.length, 0, node);
  }
  append(...nodes) { for (const item of nodes) this.insertBefore(item instanceof FakeNode ? item : new FakeText(item), null); }
  remove() {
    if (this.contains(document.activeElement)) document.activeElement = document.body;
    if (this.parentNode) this.parentNode.childNodes.splice(this.parentNode.childNodes.indexOf(this), 1);
    this.parentNode = null;
  }
  replaceChildren(...nodes) { for (const child of [...this.childNodes]) child.remove(); this.append(...nodes); }
  get textContent() { return this.childNodes.map((node) => node.textContent).join(''); }
  set textContent(value) { this.replaceChildren(new FakeText(value)); }
}
class FakeText extends FakeNode {
  constructor(value) { super(); this.data = String(value); }
  get textContent() { return this.data; }
}
class FakeElement extends FakeNode {
  constructor(tag) {
    super();
    this.tag = tag; this.attributes = {}; this.dataset = {}; this.className = ''; this.listeners = []; this.styles = {}; this.value = ''; this.scrollTop = 0;
    this.scrollWidth = 0; this.clientWidth = 0; this.offsetWidth = WIDTH; this.disabled = false; this.inert = false;
    this.style = { setProperty: (name, value) => { this.styles[name] = value; }, removeProperty: (name) => { delete this.styles[name]; } };
    const names = () => this.className.split(' ').filter(Boolean);
    this.classList = {
      toggle: (name, on) => { this.className = [...names().filter((item) => item !== name), ...(on ? [name] : [])].join(' '); },
      contains: (name) => names().includes(name),
    };
  }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  getAttribute(name) { return this.attributes[name] ?? null; }
  removeAttribute(name) { delete this.attributes[name]; }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(value) { if (value) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  addEventListener(type, fn, options) { this.listeners.push([type, fn, Boolean(options?.capture ?? options)]); }
  removeEventListener(type, fn, options) {
    this.listeners = this.listeners.filter((item) => item[0] !== type || item[1] !== fn || item[2] !== Boolean(options?.capture ?? options));
  }
  matches(selector) {
    return selector.split(',').some((one) => {
      const [, name] = /^([a-z]+)(:not\(:disabled\))?$/.exec(one.trim()) ?? [];
      return name === this.tag && !this.disabled;
    });
  }
  closest(selector) { for (let node = this; node; node = node.parentElement) if (node.matches(selector)) return node; return null; }
  querySelector(selector) { const [, id] = /data-testid="(.+)"/.exec(selector); return [...within(this)].find((node) => node.dataset.testid === id) ?? null; }
  querySelectorAll(selector) { return [...within(this)].filter((node) => node.matches(selector)); }
  getClientRects() { return isShown(this) ? [{}] : []; }
  getBoundingClientRect() { return { left: this.left ?? 0, width: WIDTH }; }
  setPointerCapture() {}
  focus() { if (this.isConnected) document.activeElement = this; }
  blur() { if (document.activeElement === this) document.activeElement = document.body; }
  click() { if (!this.disabled) fire(this, 'click', { detail: 0 }); }
}

function* within(node) {
  for (const child of node.childNodes) if (child instanceof FakeElement) { yield child; yield* within(child); }
}
function isShown(node) {
  for (let item = node; item; item = item.parentNode) if (item.hidden) return false;
  return true;
}

/** 진짜 차례대로 부른다: window부터 내려가고(capture) 다시 올라온다. */
function fire(target, type, more = {}) {
  let isStopped = false;
  const event = {
    type, target, detail: 1, isPrimary: true, button: 0, pointerId: 1, pointerType: 'touch', clientX: 100, clientY: 300, timeStamp: 0, defaultPrevented: false, ...more,
    preventDefault() { event.defaultPrevented = true; }, stopPropagation() { isStopped = true; }, stopImmediatePropagation() { isStopped = true; },
  };
  const path = [];
  for (let node = target; node; node = node.parentNode) path.push(node);
  path.push(document, globalThis.window);
  for (const [nodes, isCapture] of [[[...path].reverse(), true], [path, false]]) {
    for (const node of nodes) {
      if (isStopped) return event;
      event.currentTarget = node;
      for (const [, fn] of node.listeners.filter((item) => item[0] === type && item[2] === isCapture)) if (!isStopped) fn(event);
    }
  }
  return event;
}

globalThis.Node = FakeNode;
globalThis.document = Object.assign(new FakeElement('document'), {
  createElement: (tag) => new FakeElement(tag),
  createTextNode: (value) => new FakeText(value),
  importNode: ({ name }) => Object.assign(new FakeElement('svg'), { dataset: { icon: name } }),
  getElementById: () => ({ content: { querySelector: (selector) => ({ name: /data-icon="(.+)"/.exec(selector)[1] }) } }),
});
document.body = new FakeElement('body');
document.activeElement = document.body;
globalThis.window = Object.assign(new FakeElement('window'), {
  document, setTimeout: () => 0, clearTimeout() {}, getSelection: () => null, getComputedStyle: () => ({ overflowX: 'visible' }),
  requestAnimationFrame: (fn) => { window.frame = fn; return 1; }, cancelAnimationFrame: () => { window.frame = null; },
  matchMedia: () => ({ matches: false }), ResizeObserver: class { observe() {} disconnect() {} },
});

const { badgeOf, mountDrawer, whenText } = await import('../../dashboard/webapp/js/views/drawer.js');
const { createMacPreview } = await import('../../dashboard/webapp/js/views/macpreview.js');
const { mountHeader } = await import('../../dashboard/webapp/js/views/header.js');
const { sheets: { topicmenu } } = await import('../../dashboard/webapp/js/views/chathead.js');
const { sheets: { waiting: waitingSheet } } = await import('../../dashboard/webapp/js/views/topics.js');
const { createStore } = await import('../../dashboard/webapp/js/store.js');
const { createUi } = await import('../../dashboard/webapp/js/ui.js');

// ── 도우미 ──

const NOW = new Date('2026-12-26T12:00:00+09:00');
const ago = (minutes) => new Date(NOW - minutes * 60000).toISOString();
const topic = (id, minutes, more = {}) => ({
  id, project_id: 'head', title: `주제 ${id}`, flight_code: `HJ-${id}`, status: 'DEPARTED', archived: false, created_at: ago(9000), last_message_at: ago(minutes), origin: null, ...more,
});
const PROJECTS = [
  { id: 'head', name: '관제실', kind: 'head', status: 'STANDBY', members: [] },
  { id: 'web', name: '랜딩 페이지', kind: 'team', status: 'STANDBY', members: [] },
];
const FIVE = [topic('a', 0), topic('b', 8, { project_id: 'web' }), topic('c', 20), topic('d', 130), topic('e', 2000)];
const read = (items, more) => ({ items, truncated: false, loaded: true, loading: false, error: null, ...more });

function setup(t, { items = FIVE, ...own } = {}) {
  const calls = [];
  const store = createStore();
  const ui = createUi({ store, setTimeout: () => 0, clearTimeout() {} });
  const patch = (values) => store.update((state) => ({ ...state, ...values }));
  patch({ phase: 'ready', stream: 'live', projects: PROJECTS, projectId: 'head', topicId: 'a', head: { state: 'ready', profile: 'jarvis', projectId: 'head' }, recents: read(items), ...own });

  const waiting = new Map();
  let clock = 0;
  let next = 1;
  const timers = { set(fn, ms) { waiting.set(next, { fn, at: clock + ms }); return next++; }, clear: (id) => waiting.delete(id) };
  const note = (name, run) => (...values) => { calls.push([name, ...values]); return run?.(...values); };
  const session = {
    selectTopic: note('selectTopic', (id) => { patch({ topicId: id }); return Promise.resolve({ ok: true, error: null }); }),
    findTopics: note('findTopics', ({ projectId = null, q = '' }) => patch({ found: { projectId, q, items: [], truncated: false, loading: true, error: null } })),
    clearFound: note('clearFound', () => patch({ found: null })),
    readRecents: note('readRecents'), refreshHead: note('refreshHead'), wake: note('wake'), logout: note('logout'),
    topicOf: (id) => [...store.get().topics.items, ...store.get().recents.items].find((item) => item.id === id) ?? null,
    deleteTopic: note('deleteTopic', async () => ({ ok: true, error: null })),
  };
  const groups = { open: note('openGroups') };
  const room = new FakeElement('div');
  const root = new FakeElement('div');
  const opener = new FakeElement('button');
  opener.dataset.testid = 'header-open';
  opener.addEventListener('click', () => ui.openDrawer());
  room.append(opener);
  document.body.replaceChildren(room, root);
  document.activeElement = document.body;
  const macPreview = createMacPreview({
    session: { request: async (fn) => ({ ok: true, value: await fn() }), onForget: () => () => {} },
    api: { macPreview: note('macPreview', ({ enabled = true }) => ({ enabled })) }, ui, timers, window,
  });
  t.after(macPreview.destroy);
  const unmount = mountDrawer(root, { store, session, groups, ui, timers, now: () => NOW.getTime(), window, macPreview }, { room });

  /** store의 알림은 다음 프레임에 온다. */
  const settle = async () => { for (let count = 0; count < 3; count += 1) await new Promise((resolve) => { setTimeout(resolve); }); };
  const all = (id) => [...within(root)].filter((node) => node.dataset.testid === id && isShown(node));
  const lab = {
    calls, store, ui, session, room, root, opener, settle, patch, all,
    one: (id) => all(id)[0] ?? null,
    layer: root.firstChild,
    get panel() { return lab.one('drawer'); },
    get scroll() { return lab.panel.firstChild; },
    get isVisible() { return 'shown' in lab.layer.dataset && !lab.layer.inert; },
    named: (name) => calls.filter(([key]) => key === name).map(([, ...values]) => values),
    titles: () => all('topic-item').map((node) => node.dataset.topicId).join(''),
    row: (id) => all('topic-item').find((node) => node.dataset.topicId === id),
    async change(values) { patch(values); await settle(); },
    async open(side) { ui.openDrawer(side); await settle(); },
    /** 닫히는 움직임까지 끝낸다. */
    async close() { ui.closeDrawer(); lab.pass(300); await settle(); },
    pass(ms) {
      clock += ms;
      for (const [id, { fn, at }] of [...waiting]) if (at <= clock && waiting.delete(id)) fn();
    },
    type(text) { lab.one('drawer-search').value = text; fire(lab.one('drawer-search'), 'input'); },
    found: (values) => lab.change({ found: { ...store.get().found, loading: false, ...values } }),
  };
  t.after(unmount);
  return lab;
}

// ── 순수 규칙 ──

test('때: 방금, 분, 시간, 어제, 올해의 날짜, 다른 해의 날짜', () => {
  const at = (value, now = NOW) => whenText(value, new Date(now));
  assert.deepEqual([0, 0.9, 1, 59.9, 60, 61, 719].map((minutes) => at(ago(minutes))), ['방금', '방금', '1분 전', '59분 전', '1시간 전', '1시간 전', '11시간 전']);
  assert.equal(at(ago(721)), '어제');
  assert.equal(at('2026-12-24T23:59:00+09:00'), '12월 24일');
  assert.equal(at('2025-12-31T10:00:00+09:00'), '2025. 12. 31.');
  assert.equal(at(ago(-5)), '방금', '서버보다 늦은 시계');
  assert.deepEqual([null, undefined, '', '아님'].map((value) => at(value)), ['', '', '', '']);
});

test('때: 날짜는 이 기기의 시간대로 센다', () => {
  // 협정 세계시로는 같은 날이지만 서울에서는 자정을 넘었다.
  assert.equal(whenText('2026-12-25T14:00:00Z', new Date('2026-12-25T16:30:00Z')), '어제');
  // 협정 세계시로는 다른 날이지만 서울에서는 같은 날이다.
  assert.equal(whenText('2026-12-25T23:00:00Z', new Date('2026-12-26T03:00:00Z')), '4시간 전');
  assert.equal(whenText('2026-12-25T14:50:00Z', new Date('2026-12-25T15:10:00Z')), '20분 전', '자정을 넘겨도 한 시간 안이면 분이다');
});

test('때: 새해 첫날에 본 지난해의 글', () => {
  const now = new Date('2027-01-01T09:00:00+09:00');
  assert.equal(whenText('2026-12-31T20:00:00+09:00', now), '어제');
  assert.equal(whenText('2026-12-30T20:00:00+09:00', now), '2026. 12. 30.');
});

test('알림표: 답할 것이 먼저이고 그다음이 진행 중이다', () => {
  const text = (status, asked = []) => badgeOf(topic('a', 0, { status }), new Set(asked))?.text ?? null;
  assert.deepEqual(['HOLDING', 'PAGING', 'BOARDING', 'DEPARTED', 'DELAYED', 'OPEN'].map((status) => text(status)), ['확인 필요', '확인 필요', '진행 중', null, null, null]);
  assert.equal(text('BOARDING', ['a']), '확인 필요');
  assert.equal(text('DEPARTED', ['b']), null);
});

// ── 최근 대화 ──

test('처음에는 4줄이고 더 보기를 누르면 모두 나온다. 닫았다 열면 다시 4줄이다', async (t) => {
  const lab = setup(t);
  assert.equal(lab.titles(), 'abcd', '열기 전에 이미 그려져 있다');
  assert.equal(lab.isVisible, false);
  await lab.open();
  assert.equal(lab.isVisible, true);
  lab.one('drawer-more').click();
  assert.equal(lab.titles(), 'abcde');
  assert.equal(lab.one('drawer-more'), null);
  await lab.close();
  assert.equal(lab.titles(), 'abcd');
});

test('4줄 이하면 더 보기가 없다', (t) => {
  assert.equal(setup(t, { items: FIVE.slice(0, 4) }).one('drawer-more'), null);
});

const hasDot = (row) => [...within(row)].some((node) => node.classList.contains('drawer-dot-on'));

test('최근 대화와 전체 검색은 개발 지연·위임 실패 중에도 헤드의 답변 진행을 보인다', async (t) => {
  const items = [
    topic('a', 1, { status: 'BOARDING', dev_link: { status: 'delayed' } }),
    topic('b', 2, { status: 'BOARDING', waiting_on: [{ state: 'failed' }] }),
  ];
  const lab = setup(t, { items });
  const badges = () => items.map(({ id }) => lab.row(id).textContent.endsWith('진행 중'));
  const recent = badges();
  await lab.open();
  lab.type('주제');
  lab.pass(250);
  await lab.found({ items });
  assert.deepEqual({ recent, search: badges() }, { recent: [true, true], search: [true, true] });
  for (const item of items) {
    assert.equal(badgeOf(item, new Set([item.id])).text, '확인 필요');
    assert.equal(badgeOf(item, new Set(), true).text, 'DELAYED');
  }
});

test('줄에는 제목, 프로젝트와 때, 알림표, 새 글의 점이 보인다', async (t) => {
  const lab = setup(t, { items: [topic('a', 0, { title: '' }), topic('b', 8, { project_id: 'web', status: 'HOLDING' }), topic('c', 20, { status: 'BOARDING' }), topic('d', 1500, { project_id: 'new' })], unread: { d: { projectId: null } } });
  const text = (id) => lab.row(id).textContent;
  assert.equal(text('a'), '제목 없음관제실 · 방금');
  assert.equal(text('b'), '주제 b랜딩 페이지 · 8분 전확인 필요');
  assert.equal(text('c'), '주제 c관제실 · 20분 전진행 중');
  assert.equal(text('d'), '주제 d어제', '아직 이름을 모르는 프로젝트는 때만 보인다');
  assert.deepEqual(['a', 'b', 'c', 'd'].map((id) => hasDot(lab.row(id))), [false, true, false, true]);
  assert.deepEqual(['a', 'b', 'd'].map((id) => lab.row(id).getAttribute('aria-label')), ['제목 없음, 관제실, 방금', '주제 b, 랜딩 페이지, 8분 전, 확인 필요', '주제 d, 어제, 새 글']);
  assert.equal(lab.row('a').getAttribute('aria-current'), 'true');
  assert.equal(lab.row('b').getAttribute('aria-current'), null);
  await lab.change({ projects: [...PROJECTS, { id: 'new', name: '새 일', status: 'STANDBY', members: [] }] });
  assert.equal(text('d'), '주제 d새 일 · 어제');
});

test('열린 동안 순서는 그대로이고 값만 바뀐다. 다시 열면 새 순서다', async (t) => {
  const lab = setup(t);
  await lab.open();
  const node = lab.row('c');
  await lab.change({ recents: read([topic('new', 0), topic('c', 0, { status: 'BOARDING' }), ...FIVE.filter(({ id }) => id !== 'c')]) });
  assert.equal(lab.titles(), 'abcd', '새로 생긴 주제도 넣지 않는다');
  assert.equal(lab.row('c'), node, '누르던 줄이 갈리지 않는다');
  assert.match(node.textContent, /방금진행 중/);
  await lab.close();
  await lab.open();
  assert.deepEqual(lab.all('topic-item').map((row) => row.dataset.topicId), ['c', 'new', 'a', 'b'], '다시 열면 같은 시각의 새 주제보다 일하는 줄이 앞이다');
});

test('보관하거나 지운 줄은 열린 동안에도 바로 빠진다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.row('b').focus();
  await lab.change({ recents: read(FIVE.filter(({ id }) => id !== 'b')) });
  assert.equal(lab.titles(), 'acde');
  assert.equal(document.activeElement, lab.panel, '초점이 서랍 밖으로 새지 않는다');
});

test('열 때마다 목록을 다시 읽고, 연결이 끊긴 동안에는 읽지 않는다', async (t) => {
  const lab = setup(t);
  const count = () => lab.named('readRecents').length;
  await lab.open();
  assert.equal(count(), 1);
  await lab.change({ unread: { a: { projectId: 'head' } } });
  assert.equal(count(), 1, '열린 동안의 변화로 되풀이하지 않는다');
  await lab.close();
  assert.equal(count(), 1);
  await lab.change({ stream: 'reconnecting' });
  await lab.open();
  assert.equal(count(), 1);
  await lab.close();
  await lab.change({ stream: 'live' });
  await lab.open();
  assert.equal(count(), 2);
});

test('읽는 중, 실패, 비어 있음을 구분하고 실패해도 있던 줄은 남긴다', async (t) => {
  const lab = setup(t, { recents: read([], { loaded: false, loading: true }) });
  await lab.open();
  assert.match(lab.scroll.textContent, /불러오는 중/);
  await lab.change({ recents: read([], { loaded: false, error: { kind: 'network', code: null } }) });
  assert.match(lab.scroll.textContent, /최근 대화를 읽지 못했어요\.서버에 연결하지 못했어요/);
  const before = lab.named('readRecents').length;
  lab.one('drawer-reload').click();
  assert.equal(lab.named('readRecents').length, before + 1);
  await lab.change({ recents: read(FIVE) });
  assert.equal(lab.titles(), 'abcd', '열린 채로 처음 읽은 목록은 바로 보인다');
  await lab.change({ recents: read(FIVE, { error: { kind: 'server', code: null } }) });
  assert.equal(lab.titles(), 'abcd');
  assert.ok(lab.one('drawer-reload'));
  await lab.change({ recents: read([]) });
  assert.equal(lab.one('drawer-empty').textContent, '최근 대화가 없어요.');
});

test('프로젝트가 하나도 없으면 맥 앱에서 만들라고 알린다', (t) => {
  const lab = setup(t, { items: [], projects: [], projectId: null, topicId: null });
  assert.equal(lab.one('drawer-empty').textContent, '프로젝트가 없어요. 맥 앱에서 먼저 만들어 주세요.');
});

test('줄을 누르면 그 주제를 열고 서랍을 닫는다. 답할 것이 있으면 그 자리로 간다', async (t) => {
  const lab = setup(t, { cardTopicIds: ['b'] });
  await lab.open();
  lab.row('b').click();
  assert.equal(lab.store.get().drawer, false);
  lab.row('c').click();
  assert.deepEqual(lab.named('selectTopic'), [['b', { focusPending: true }]], '닫히는 중에 누른 줄은 열지 않는다');
  await lab.close();
  await lab.open();
  lab.row('c').click();
  assert.deepEqual(lab.named('selectTopic').at(-1), ['c']);
});

test('지워진 주제라 열리지 않으면 이유를 알린다', async (t) => {
  const lab = setup(t);
  lab.session.selectTopic = () => Promise.resolve({ ok: false, error: { kind: 'not_found', code: 'topic_not_found' } });
  await lab.open();
  lab.row('b').click();
  await lab.settle();
  assert.deepEqual([lab.store.get().toast.text, lab.store.get().toast.tone], ['대상을 찾지 못했어요. 지워졌을 수 있어요.', 'error']);
});

// ── 길게 누르기 ──

test('0.5초 누르면 주제 관리가 열리고 손을 뗄 때 주제는 열리지 않는다', async (t) => {
  const lab = setup(t);
  await lab.open();
  const row = lab.row('b');
  fire(row, 'pointerdown');
  lab.pass(499);
  assert.equal(lab.store.get().sheet, null);
  lab.pass(1);
  assert.deepEqual(lab.store.get().sheet, { name: 'topicmenu', arg: { topicId: 'b', from: row } });
  assert.equal(fire(row, 'contextmenu').defaultPrevented, true);
  fire(row, 'pointerup');
  assert.equal(fire(row, 'click').defaultPrevented, true);
  assert.deepEqual(lab.named('selectTopic'), []);
  lab.ui.close();
  fire(row, 'pointerdown');
  fire(row, 'pointerup');
  fire(row, 'click');
  assert.deepEqual(lab.named('selectTopic'), [['b']], '다음 누름은 막지 않는다');
});

test('10px 넘게 움직이거나 먼저 떼면 길게 누르기가 아니다', async (t) => {
  const lab = setup(t);
  await lab.open();
  const row = lab.row('b');
  fire(row, 'pointerdown');
  fire(row, 'pointermove', { clientY: 311 });
  lab.pass(500);
  assert.equal(lab.store.get().sheet, null);
  for (const type of ['pointerup', 'pointercancel']) {
    fire(row, 'pointerdown');
    fire(row, type);
    lab.pass(500);
    assert.equal(lab.store.get().sheet, null, type);
  }
  fire(row, 'pointerdown');
  fire(row, 'pointermove', { clientY: 310 });
  lab.pass(500);
  assert.equal(lab.store.get().sheet?.name, 'topicmenu', '10px까지는 떨림이다');
});

test('마우스 오른쪽과 자판의 메뉴 키로도 같은 창이 열린다', async (t) => {
  const lab = setup(t);
  await lab.open();
  assert.equal(fire(lab.row('c'), 'contextmenu').defaultPrevented, true);
  assert.equal(lab.store.get().sheet.arg.topicId, 'c');
});

// ── 프로젝트 ──

test('새 글이 있는 프로젝트의 줄에 점이 보인다. 최근 대화에 없는 주제의 것도, 연결이 끊긴 동안에도 보인다 (AC-3.1)', async (t) => {
  const lab = setup(t, { unread: { customer: { projectId: 'web' }, unknown: { projectId: null } } });
  await lab.open();
  const rows = lab.all('project-item');
  const look = () => rows.map((row) => [hasDot(row), row.getAttribute('aria-label')]);
  assert.deepEqual(look(), [[false, '관제실'], [true, '랜딩 페이지, 새 글']]);
  const [dot] = [...within(rows[1])].filter((node) => node.classList.contains('drawer-dot'));
  assert.equal(dot.getAttribute('aria-hidden'), 'true');
  assert.equal(dot.nextSibling.dataset.icon, 'chevron-right');
  await lab.change({ stream: 'reconnecting' });
  assert.deepEqual(look(), [[false, '관제실'], [true, '랜딩 페이지, 새 글']]);
  await lab.change({ stream: 'live', cardTopicIds: ['x'], cardProjects: { x: 'web' } });
  assert.deepEqual(look()[1], [true, '랜딩 페이지, 확인 필요, 새 글']);
  await lab.change({ pendingInfo: { loaded: true, truncated: false } });
  assert.deepEqual(look()[1], [true, '랜딩 페이지, 확인 필요 1, 새 글']);
  await lab.change({ unread: { a: { projectId: 'head' } } });
  assert.deepEqual(look(), [[true, '관제실, 새 글'], [false, '랜딩 페이지, 확인 필요 1']]);
  assert.deepEqual(lab.all('project-item'), rows, '줄은 그대로다');
});

test('프로젝트를 누르면 그 안의 주제가 나오고 뒤로 가면 원래 목록과 스크롤 자리다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.one('drawer-more').click();
  lab.scroll.scrollTop = 240;
  lab.all('project-item')[1].click();
  assert.deepEqual(lab.named('findTopics'), [[{ projectId: 'web' }]]);
  assert.match(lab.scroll.textContent, /불러오는 중/);
  await lab.found({ items: [topic('x', 3, { project_id: 'web' }), topic('b', 8, { project_id: 'web' })] });
  assert.equal(lab.titles(), 'xb');
  assert.equal(lab.row('x').textContent, 'HJ-x주제 xDEPARTED');
  assert.equal(lab.scroll.scrollTop, 0);
  await lab.found({ items: [topic('y', 0, { project_id: 'web' }), topic('b', 0, { project_id: 'web' }), topic('x', 3, { project_id: 'web' })] });
  assert.equal(lab.titles(), 'xb', '여기서도 순서를 지킨다');
  lab.one('drawer-new').click();
  assert.deepEqual(lab.store.get().sheet, { name: 'newtopic', arg: { projectId: 'web' } });
  lab.ui.close();
  await lab.settle();
  lab.one('drawer-back').click();
  assert.equal(lab.titles(), 'abcde', '펼친 것도 그대로다');
  assert.equal(lab.scroll.scrollTop, 240);
  assert.equal(lab.store.get().found, null);
  assert.equal(lab.store.get().drawer, 'left');
});

test('Esc는 검색, 프로젝트 화면, 서랍 순으로 하나씩 닫는다', async (t) => {
  const lab = setup(t);
  await lab.open();
  const escape = () => fire(document.activeElement, 'keydown', { key: 'Escape' });
  lab.all('project-item')[1].click();
  lab.type('보고');
  lab.pass(250);
  escape();
  assert.deepEqual(lab.named('findTopics').at(-1), [{ projectId: 'web' }]);
  assert.ok(lab.one('drawer-back'));
  escape();
  assert.equal(lab.one('drawer-back'), null);
  assert.equal(lab.store.get().drawer, 'left');
  escape();
  assert.equal(lab.store.get().drawer, false);
});

test('위에 창이 있으면 자판을 그 창에 맡긴다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.ui.open('notify');
  fire(lab.panel, 'keydown', { key: 'Escape' });
  assert.equal(lab.store.get().drawer, 'left');
});

test('보던 프로젝트가 지워지면 처음 화면으로 돌아온다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.all('project-item')[1].click();
  await lab.change({ projects: PROJECTS.slice(0, 1) });
  assert.equal(lab.titles(), 'abcd');
});

test('새 주제가 만들어지면 닫히고, 취소하거나 다른 기기 때문에 주제가 바뀌면 그대로다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.one('drawer-new').click();
  assert.deepEqual(lab.store.get().sheet.arg, { projectId: 'head' });
  lab.ui.close();
  await lab.settle();
  assert.equal(lab.store.get().drawer, 'left', '취소');
  await lab.change({ topicId: 'c' });
  assert.equal(lab.store.get().drawer, 'left', '다른 기기');
  lab.one('drawer-new').click();
  await lab.settle();
  lab.ui.close();
  await lab.change({ topicId: 'made' });
  assert.equal(lab.store.get().drawer, false, '만들어짐');
});

// ── 검색 ──

test('입력이 0.25초 멈추면 모든 프로젝트에서 한 번 찾는다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.all('project-item')[1].click();
  lab.type('보');
  lab.pass(200);
  lab.type(' 보고 ');
  lab.pass(249);
  assert.equal(lab.named('findTopics').length, 1);
  lab.pass(1);
  assert.deepEqual(lab.named('findTopics').slice(1), [[{ q: '보고' }]]);
  assert.match(lab.scroll.textContent, /찾는 중/);
  await lab.found({ items: [topic('b', 8, { project_id: 'web' })] });
  assert.equal(lab.row('b').textContent, '주제 b랜딩 페이지 · 8분 전');
  await lab.found({ items: [] });
  assert.equal(lab.one('drawer-empty').textContent, '검색 결과가 없어요.');
  await lab.found({ items: [], error: { kind: 'server', code: null } });
  lab.one('drawer-reload').click();
  assert.deepEqual(lab.named('findTopics').at(-1), [{ q: '보고' }]);
});

test('자모가 풀린 붙여넣기도 모아서 찾고, 모두 지우면 바로 원래 목록이다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.type('보고'.normalize('NFD'));
  lab.pass(250);
  assert.deepEqual(lab.named('findTopics'), [[{ q: '보고' }]]);
  lab.type('');
  assert.equal(lab.titles(), 'abcd');
  lab.type('   ');
  lab.pass(250);
  assert.equal(lab.named('findTopics').length, 1, '빈칸만으로는 찾지 않는다');
});

test('검색어를 넣은 동안에는 새 주제 단추가 없고, 지우면 보던 프로젝트의 것으로 다시 나온다', async (t) => {
  const lab = setup(t);
  await lab.open();
  const names = () => lab.all('drawer-new').map((node) => node.getAttribute('aria-label'));
  assert.deepEqual(names(), ['관제실에 새 주제']);
  lab.type('보고');
  lab.pass(250);
  assert.deepEqual(names(), []);
  await lab.found({ items: [topic('b', 8, { project_id: 'web' })] });
  assert.deepEqual(names(), [], '결과가 와도 없다');
  lab.type('');
  assert.deepEqual(names(), ['관제실에 새 주제']);
  lab.all('project-item')[1].click();
  lab.type('보고');
  lab.pass(250);
  assert.deepEqual(names(), []);
  lab.type('');
  assert.deepEqual(names(), ['랜딩 페이지에 새 주제']);
  lab.type('보고');
  lab.pass(250);
  await lab.close();
  await lab.open();
  assert.deepEqual(names(), ['관제실에 새 주제'], '검색한 채 닫았다 다시 열었다');
});

test('Enter는 첫 결과를 연다. 한글 조합을 끝내는 Enter는 무시한다', async (t) => {
  const lab = setup(t);
  await lab.open();
  const enter = (more) => fire(lab.one('drawer-search'), 'keydown', { key: 'Enter', ...more });
  lab.type('보고');
  enter({ isComposing: true });
  enter({ keyCode: 229 });
  assert.equal(lab.named('findTopics').length, 0);
  enter();
  assert.equal(lab.named('findTopics').length, 1, '기다리지 않고 바로 찾는다');
  lab.pass(250);
  assert.equal(lab.named('findTopics').length, 1);
  await lab.found({ items: [topic('c', 20), topic('b', 30)] });
  enter({ keyCode: 229 });
  assert.equal(lab.named('selectTopic').length, 0);
  enter();
  assert.deepEqual(lab.named('selectTopic'), [['c']]);
});

test('닫으면 검색과 기다리던 입력을 버린다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.type('보고');
  lab.pass(250);
  lab.type('보고서');
  lab.ui.closeDrawer();
  lab.pass(300);
  await lab.settle();
  assert.equal(lab.one('drawer-search').value, '');
  assert.equal(lab.store.get().found, null);
  lab.pass(1000);
  assert.equal(lab.named('findTopics').length, 1);
  assert.equal(lab.titles(), 'abcd');
});

// ── 여닫기 ──

test('열면 초점이 서랍에, 닫으면 연 단추에 간다. 다 닫힌 뒤에 숨긴다', async (t) => {
  const lab = setup(t);
  fire(lab.opener, 'click');
  assert.equal(document.activeElement, lab.panel);
  fire(lab.one('drawer-shade'), 'click');
  assert.equal(document.activeElement, lab.opener);
  assert.equal(lab.isVisible, true);
  lab.pass(300);
  assert.equal(lab.isVisible, false);
});

const drag = (target, x, timeStamp) => fire(target, 'pointermove', { clientX: x, timeStamp });

test('밀면 키보드를 닫고 손가락을 따라오며, 취소되면 상태는 그대로이고 제자리로 간다', async (t) => {
  const lab = setup(t);
  const field = new FakeElement('textarea');
  lab.room.append(field);
  field.focus();
  lab.panel.left = -WIDTH;
  fire(lab.room, 'pointerdown');
  drag(lab.room, 111, 20);
  drag(lab.room, 111 + WIDTH / 2, 40);
  window.frame();
  assert.equal(document.activeElement, document.body);
  assert.equal(lab.isVisible, true);
  assert.equal(lab.titles(), 'abcd');
  assert.equal(lab.panel.styles.transform, 'translateX(-50%)');
  assert.equal(lab.one('drawer-shade').styles.opacity, '0.5');
  assert.equal(lab.store.get().drawer, false);
  fire(lab.room, 'pointercancel');
  assert.equal(lab.panel.styles.transform, undefined);
  assert.equal(lab.store.get().drawer, false);
  lab.pass(300);
  assert.equal(lab.isVisible, false);
});

test('여닫히는 중에 다시 잡으면 보이던 자리에서 이어진다', async (t) => {
  const lab = setup(t);
  await lab.open();
  lab.panel.left = -WIDTH * 0.25;
  fire(lab.panel, 'pointerdown', { clientX: 300 });
  drag(lab.panel, 289, 20);
  window.frame();
  assert.equal(lab.panel.styles.transform, 'translateX(-25%)');
  drag(lab.panel, 289 - WIDTH / 4, 40);
  window.frame();
  assert.equal(lab.panel.styles.transform, 'translateX(-50%)');
});

test('아주 빨리 튕겨 끄는 소식 없이 끝나도 열린다', async (t) => {
  const lab = setup(t);
  fire(lab.room, 'pointerdown');
  drag(lab.room, 160, 20);
  fire(lab.room, 'pointerup', { clientX: 180, timeStamp: 30 });
  assert.equal(lab.store.get().drawer, 'left');
  assert.equal(lab.isVisible, true);
});

test('보안 화면에서는 밀어서 열리지 않고, 열린 서랍은 밀어서 닫힌다. 통화 중에는 밀어서 연다', async (t) => {
  const lab = setup(t);
  const { voice } = lab.store.get();
  for (const values of [{ secureScreen: { id: 's' } }, { expired: true }, { artifact: {} }]) {
    lab.patch({ secureScreen: null, expired: false, artifact: null, ...values });
    fire(lab.room, 'pointerdown');
    drag(lab.room, 160, 20);
    fire(lab.room, 'pointerup', { clientX: 180, timeStamp: 30 });
    assert.equal(lab.store.get().drawer, false, Object.keys(values)[0]);
  }
  lab.patch({ artifact: null, voice: { ...voice, phase: 'listening' } });
  fire(lab.room, 'pointerdown');
  drag(lab.room, 160, 20);
  fire(lab.room, 'pointerup', { clientX: 180, timeStamp: 30 });
  assert.equal(lab.store.get().drawer, 'left');
  lab.patch({ secureScreen: { id: 's' } });
  await lab.settle();
  fire(lab.panel, 'pointerdown', { clientX: 300 });
  drag(lab.panel, 240, 20);
  fire(lab.panel, 'pointerup', { clientX: 220, timeStamp: 30 });
  assert.equal(lab.store.get().drawer, false);
});

test('밀기가 시작되면 길게 누르기를 버린다', async (t) => {
  const lab = setup(t);
  await lab.open();
  const row = lab.row('b');
  fire(row, 'pointerdown');
  drag(lab.panel, 89, 20);
  window.frame();
  lab.pass(500);
  assert.equal(lab.store.get().sheet, null);
});

// ── 오른쪽 서랍: 지금 프로젝트의 주제 ──

const listed = (items) => ({ items, after: null, loading: false, error: null, complete: true });
const CUSTOMERS = [topic('x', 50, { project_id: 'web' }), topic('y', 5, { project_id: 'web' }), topic('z', 30, { project_id: 'web' })];
const right = (t, own) => setup(t, { projectId: 'web', topicId: 'y', topics: listed(CUSTOMERS), ...own });

test('진행 중과 새 답은 함께 최근순으로 맨 위에, 나머지도 최근순으로 놓는다', async (t) => {
  const items = [
    topic('a', 1), topic('b', 2, { dev_link: { status: 'departed' } }),
    topic('c', 3, { waiting_on: [{ state: 'working' }] }), topic('d', 4),
    topic('e', 5, { status: 'BOARDING' }), topic('f', 6, { dev_link: { status: 'boarding' } }),
    topic('g', 7, { status: 'DELAYED' }), topic('h', 8, { status: 'PAGING' }),
    topic('i', 9, { status: 'HOLDING' }), topic('j', 10, { last_message_at: null, created_at: ago(0) }),
  ];
  const lab = setup(t, { items, topics: listed(items), unread: { d: { projectId: 'head' } } });
  await lab.open();
  assert.equal(lab.titles(), 'cdef');
  await lab.close();
  await lab.open('right');
  assert.equal(lab.titles(), 'cdefghijab');
  await lab.found({ items });
  assert.equal(lab.titles(), 'cdefghijab');
  await lab.change({ unread: {} });
  assert.equal(lab.titles(), 'cdefghijab');
  await lab.close();
  await lab.open();
  lab.all('project-item')[0].click();
  await lab.found({ items });
  assert.equal(lab.titles(), 'cefghijabd');
});

test('임시 목록의 줄을 누르는 사이 응답이 와도 그 줄이 움직이지 않는다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  const node = lab.row('z');
  fire(node, 'pointerdown');
  await lab.found({ items: [topic('n', 1, { project_id: 'web', status: 'BOARDING' }), ...CUSTOMERS] });
  assert.equal(lab.all('topic-item')[1], node);
  fire(node, 'pointerup');
  node.click();
  assert.deepEqual(lab.named('selectTopic'), [['z']]);
});

test('누르는 동안 도착한 새 줄은 손을 떼면 다시 열지 않아도 보인다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  const node = lab.row('z');
  fire(node, 'pointerdown');
  await lab.found({ items: [topic('n', 1, { project_id: 'web', status: 'BOARDING' }), ...CUSTOMERS] });
  assert.equal(lab.all('topic-item')[1], node);
  fire(node, 'pointerup');
  lab.pass(1);
  await lab.settle();
  assert.equal(lab.titles(), 'nyzx');
  assert.equal(lab.row('z'), node);
});

test('이미 읽은 목록을 누르는 동안 다시 읽어도 새로 도착한 우선 주제를 놓치지 않는다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  await lab.found({ items: CUSTOMERS });
  const node = lab.row('z');
  fire(node, 'pointerdown');
  await lab.found({ items: [topic('n', 120, { project_id: 'web', status: 'BOARDING' }), ...CUSTOMERS] });
  assert.equal(lab.all('topic-item')[1], node);
  fire(node, 'pointercancel');
  lab.pass(1);
  await lab.settle();
  assert.equal(lab.titles(), 'nyzx');
});

test('누르는 동안 값만 바뀌면 손을 떼도 순서는 그대로다', async (t) => {
  const items = [topic('a', 1), topic('b', 2), topic('c', 3), topic('d', 4)];
  const lab = setup(t, { items });
  await lab.open();
  const node = lab.row('b');
  fire(node, 'pointerdown');
  await lab.change({ recents: read([items[0], items[1], { ...items[2], status: 'BOARDING', last_message_at: ago(0) }, items[3]]) });
  assert.match(lab.row('c').textContent, /진행 중/);
  fire(node, 'pointerup');
  lab.pass(1);
  await lab.settle();
  assert.equal(lab.titles(), 'abcd');
  await lab.close();
  await lab.open();
  assert.equal(lab.titles(), 'cabd', '다시 열면 새 순서다');
});

test('최근 대화를 아직 읽지 못했어도 프로젝트 안에서 누르는 동안 값만 바뀌면 순서는 그대로다', async (t) => {
  const lab = right(t, { recents: { items: [], truncated: false, loaded: false, loading: true, error: null } });
  await lab.open('right');
  await lab.found({ items: CUSTOMERS });
  const node = lab.row('z');
  fire(node, 'pointerdown');
  await lab.found({ items: CUSTOMERS.map((item) => (item.id === 'x' ? { ...item, status: 'BOARDING' } : item)) });
  fire(node, 'pointerup');
  lab.pass(1);
  await lab.settle();
  assert.equal(lab.titles(), 'yzx');
});

test('응답 한도에서 잘린 임시 줄을 누르고 있으면 손을 뗄 때까지 남긴다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  const node = lab.row('z');
  fire(node, 'pointerdown');
  await lab.found({ items: [topic('n', 1, { project_id: 'web' }), CUSTOMERS[1]], truncated: true });
  assert.equal(lab.all('topic-item')[1], node);
  fire(node, 'pointercancel');
  lab.pass(1);
  await lab.settle();
  assert.equal(lab.titles(), 'ny');
});

test('최근 목록에서 잘린 진행 중·새 답 주제도 이 프로젝트에서 이미 읽은 줄이면 남긴다', async (t) => {
  const active = topic('o', 60, { project_id: 'web', status: 'BOARDING' });
  const lab = right(t, { topics: listed([...CUSTOMERS, active]), unread: { x: { projectId: 'web' } } });
  await lab.open('right');
  await lab.found({ items: CUSTOMERS.slice(1), truncated: true });
  assert.equal(lab.titles(), 'xoyz');
  assert.match(lab.panel.textContent, /주제 4개를 보여요\. 오래된 주제는 왼쪽 서랍에서 검색해 주세요\./);
  const node = lab.row('z');
  await lab.change({ topics: listed([...CUSTOMERS, { ...active, status: 'DEPARTED' }]), unread: {} });
  assert.equal(lab.titles(), 'xoyz', '추가한 줄은 일이 끝나거나 다른 기기에서 읽어도 자리를 지킨다');
  assert.equal(lab.all('topic-item')[3], node);
  assert.doesNotMatch(lab.row('o').textContent, /진행 중/);
  await lab.change({ topics: listed(CUSTOMERS) });
  assert.equal(lab.titles(), 'xyz', '목록에서 사라지면 뺀다');
});

test('고정한 주제는 지금 볼 것 다음에 고정 순으로 두고 다른 기기에서 풀면 갱신한다', async (t) => {
  const items = [topic('a', 0), topic('b', 2, { status: 'DELAYED' }), topic('c', 30, { pin_order: 8 }), topic('d', 50, { pin_order: 4 })];
  const lab = setup(t, { items, topics: listed(items) });
  await lab.open();
  assert.equal(lab.titles(), 'bdca');
  const pinned = () => lab.all('topic-item').filter((row) => [...within(row)].some((node) => node.dataset.icon === 'pin' && isShown(node)))
    .map((row) => row.dataset.topicId);
  assert.deepEqual(pinned(), ['d', 'c'], '고정한 줄에만 핀이 보인다');
  assert.match(lab.row('d').getAttribute('aria-label'), /고정됨/);
  assert.doesNotMatch(lab.row('b').getAttribute('aria-label'), /고정/);
  assert.doesNotMatch(lab.row('d').textContent, /고정/);
  await lab.change({ recents: read([...items.slice(0, 3), topic('d', 50)]) });
  assert.equal(lab.titles(), 'bcad');
  assert.deepEqual(pinned(), ['c']);
  assert.doesNotMatch(lab.row('d').getAttribute('aria-label'), /고정/);
  await lab.close();
  await lab.open('right');
  await lab.found({ items });
  assert.equal(lab.titles(), 'bdca');
});

test('주제 관리 메뉴에서 고정과 해제를 요청하고 한도 초과를 알린다', async (t) => {
  const lab = setup(t);
  const body = new FakeElement('div');
  const calls = [];
  lab.session.pinTopic = async (...args) => {
    calls.push(args);
    return { ok: false, error: { kind: 'conflict', code: 'topic_pin_limit' } };
  };
  const close = topicmenu.mount(body, { topicId: 'a' }, { ...lab, window });
  t.after(close);
  const [pin] = byTestid(body, 'topicmenu-pin');
  assert.equal(pin.textContent, '고정');
  pin.click();
  await lab.settle();
  assert.match(lab.store.get().toast.text, /프로젝트.*3개/);
  await lab.change({ recents: read([topic('a', 0, { pin_order: 9 })]) });
  assert.equal(pin.textContent, '고정 해제');
  pin.click();
  assert.deepEqual(calls, [['a', true], ['a', false]]);
  await lab.change({ recents: read([topic('a', 0, { archived: true })]) });
  assert.equal(pin.disabled, true);
});

test('다른 기기에서 막 고정한 주제에 고정을 눌러도 반대로 풀리지 않는다', (t) => {
  const lab = setup(t);
  const body = new FakeElement('div');
  const calls = [];
  lab.session.pinTopic = async (...args) => { calls.push(args); return { ok: true }; };
  t.after(topicmenu.mount(body, { topicId: 'a' }, { ...lab, window }));
  const [pin] = byTestid(body, 'topicmenu-pin');
  lab.patch({ recents: read([topic('a', 0, { pin_order: 4 })]) });
  assert.equal(pin.textContent, '고정', '목록 알림이 오기 전이다');
  pin.click();
  assert.deepEqual(calls, [['a', true]]);
});

test('오른쪽 서랍에는 지금 프로젝트의 이름, 새 주제, 주제만 있다. 읽는 동안에도 가진 주제를 최근순으로 보인다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  assert.deepEqual(lab.named('findTopics'), [[{ projectId: 'web' }]]);
  assert.equal(lab.layer.dataset.side, 'right');
  assert.equal(lab.titles(), 'yzx');
  assert.match(lab.panel.textContent, /^랜딩 페이지/);
  assert.equal(lab.panel.getAttribute('aria-label'), '랜딩 페이지 주제');
  for (const id of ['project-item', 'drawer-search', 'drawer-back', 'drawer-account', 'drawer-stream']) assert.equal(lab.one(id), null, id);
  assert.doesNotMatch(lab.panel.textContent.replace(/검색 결과/g, ''), /불러오는 중/);
  assert.equal(lab.row('y').getAttribute('aria-current'), 'true');
  await lab.found({ items: [topic('n', 1, { project_id: 'web' }), CUSTOMERS[1], CUSTOMERS[2], CUSTOMERS[0]] });
  assert.equal(lab.titles(), 'nyzx');
  lab.one('drawer-new').click();
  assert.deepEqual(lab.store.get().sheet, { name: 'newtopic', arg: { projectId: 'web' } });
});

test('오른쪽 서랍에서 고르면 닫히고, 다시 열면 보던 자리다. 프로젝트가 바뀌면 처음부터다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  await lab.found({ items: CUSTOMERS });
  lab.scroll.scrollTop = 120;
  lab.row('z').click();
  assert.deepEqual(lab.named('selectTopic'), [['z']]);
  assert.equal(lab.store.get().drawer, false);
  lab.pass(300);
  await lab.settle();
  assert.equal(lab.store.get().found, null);

  await lab.open(); // 왼쪽 서랍은 전처럼 처음 화면이다
  assert.equal(lab.layer.dataset.side, 'left');
  assert.equal(lab.titles(), 'abcd');
  assert.equal(lab.all('project-item').length, 2);
  assert.notEqual(lab.one('drawer-search'), null);
  assert.equal(lab.scroll.scrollTop, 0);
  await lab.close();

  await lab.open('right');
  assert.equal(lab.scroll.scrollTop, 120);
  await lab.close();
  await lab.change({ projectId: 'head', topicId: 'a', topics: listed([topic('a', 0)]) });
  await lab.open('right');
  assert.equal(lab.scroll.scrollTop, 0);
  assert.equal(lab.titles(), 'a');
});

test('오른쪽 서랍: 읽지 못해도 가진 주제와 다시 읽기가 있고, 비면 비었다고, 넘치면 어디서 찾는지 알린다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  await lab.found({ error: { code: 'network', kind: 'network' } });
  assert.equal(lab.titles(), 'yzx');
  assert.match(lab.panel.textContent, /주제를 읽지 못했어요/);
  lab.one('drawer-reload').click();
  assert.equal(lab.named('findTopics').length, 2);
  await lab.found({ items: CUSTOMERS, truncated: true });
  assert.match(lab.panel.textContent, /최근 3개만 보여요\. 오래된 주제는 왼쪽 서랍에서 검색해 주세요\./);
  await lab.change({ topics: listed([]) });
  await lab.found({ items: [], truncated: false });
  assert.match(lab.one('drawer-empty').textContent, /주제가 없어요/);
});

test('오른쪽 서랍은 Esc 한 번이나 프로젝트가 지워지면 닫힌다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  fire(lab.panel, 'keydown', { key: 'Escape' });
  assert.equal(lab.store.get().drawer, false);
  await lab.close();
  await lab.open('right');
  await lab.change({ projects: [PROJECTS[0]] });
  assert.equal(lab.store.get().drawer, false);
});

test('왼쪽으로 밀면 오른쪽에서 따라 나오고 오른쪽으로 밀면 닫힌다', async (t) => {
  const lab = right(t);
  lab.panel.left = WIDTH; // 화면의 폭도 WIDTH인 대역이라 오른쪽 바깥이다
  fire(lab.room, 'pointerdown', { clientX: 390 });
  drag(lab.room, 379, 20);
  drag(lab.room, 379 - WIDTH / 2, 40);
  window.frame();
  assert.equal(lab.panel.styles.transform, 'translateX(50%)');
  assert.equal(lab.one('drawer-shade').styles.opacity, '0.5');
  assert.equal(lab.titles(), 'yzx');
  fire(lab.room, 'pointerup', { clientX: 379 - WIDTH / 2, timeStamp: 200 });
  assert.equal(lab.store.get().drawer, 'right');
  lab.panel.left = 0;
  fire(lab.panel, 'pointerdown', { clientX: 100, timeStamp: 1000 });
  drag(lab.panel, 111, 1020);
  drag(lab.panel, 111 + WIDTH / 2, 1040);
  window.frame();
  assert.equal(lab.panel.styles.transform, 'translateX(50%)');
  fire(lab.panel, 'pointerup', { clientX: 111 + WIDTH / 2, timeStamp: 1200 });
  assert.equal(lab.store.get().drawer, false);
});

test('한쪽이 닫히는 사이에 다른 쪽을 열면 그쪽 내용으로 바뀐다', async (t) => {
  const lab = right(t);
  await lab.open('right');
  lab.ui.closeDrawer();
  await lab.open('left');
  assert.deepEqual([lab.layer.dataset.side, lab.titles()], ['left', 'abcd']);
  lab.pass(300);
  assert.equal(lab.isVisible, true); // 앞의 닫힘이 새로 연 것을 숨기지 않는다
  lab.ui.closeDrawer();
  await lab.open('right');
  assert.deepEqual([lab.layer.dataset.side, lab.titles()], ['right', 'yzx']);
});

test('열린 프로젝트가 없으면 왼쪽으로 밀어도 나오지 않는다', (t) => {
  const lab = right(t, { projectId: null, topicId: null, topics: listed([]) });
  fire(lab.room, 'pointerdown', { clientX: 390 });
  drag(lab.room, 300, 20);
  fire(lab.room, 'pointerup', { clientX: 200, timeStamp: 40 });
  assert.deepEqual([lab.store.get().drawer, lab.isVisible], [false, false]);
});

// ── 아래 줄 ──

test('연결 상태와 다시 연결, 알림의 켜짐, 헤드 읽기 실패를 보인다', async (t) => {
  const lab = setup(t, { head: { state: 'error', profile: null, projectId: null } });
  assert.equal(lab.one('drawer-stream').textContent, '연결됨');
  assert.equal(lab.one('drawer-reconnect'), null);
  assert.equal(lab.one('drawer-notify').getAttribute('aria-label'), '알림, 꺼짐');
  assert.equal(lab.named('refreshHead').length, 0);
  await lab.open();
  assert.equal(lab.named('refreshHead').length, 1);
  assert.match(lab.panel.textContent, /헤드를 확인하지 못했어요/);
  await lab.change({ stream: 'reconnecting', push: { ...lab.store.get().push, enabled: true } });
  assert.equal(lab.one('drawer-stream').textContent, '재연결 중');
  assert.equal(lab.one('drawer-notify').getAttribute('aria-label'), '알림, 켜짐');
  lab.one('drawer-reconnect').click();
  assert.equal(lab.named('wake').length, 1);
  assert.equal(lab.store.get().toast.text, '다시 연결하고 있어요.');
});

test('계정을 열 때만 미니 모니터 설정을 읽고 끄거나 다시 켠다', async (t) => {
  const lab = setup(t);
  await lab.open();
  assert.deepEqual(lab.named('macPreview'), []);
  lab.one('drawer-account').click();
  await lab.settle();
  const setting = lab.one('mac-preview-setting');
  assert.equal(setting.getAttribute('aria-pressed'), 'true');
  setting.click();
  await lab.settle();
  assert.equal(setting.getAttribute('aria-pressed'), 'false');
  setting.click();
  await lab.settle();
  assert.equal(setting.getAttribute('aria-pressed'), 'true');
  assert.deepEqual(lab.named('macPreview'), [[{ action: 'get' }], [{ action: 'set', enabled: false }], [{ action: 'set', enabled: true }]]);
});

test('계정을 누르면 이름과 로그아웃이 나오고, 로그아웃하면 개인 내용이 바로 사라진다', async (t) => {
  const lab = setup(t, { user: { user_id: 'user', display_name: '사용자' } });
  await lab.open();
  assert.equal(lab.one('logout'), null);
  lab.one('drawer-account').click();
  assert.equal(lab.one('drawer-user').textContent, '사용자');
  assert.equal(lab.one('drawer-account').getAttribute('aria-expanded'), 'true');
  assert.equal(lab.one('drawer-passkey').textContent, '이 아이폰에서 푸시 허용');
  lab.one('drawer-passkey').click();
  assert.equal(lab.store.get().sheet.name, 'passkey');
  lab.ui.close();
  lab.one('logout').click();
  lab.one('logout').click();
  assert.equal(lab.named('logout').length, 1);
  await lab.change({ phase: 'login', epoch: 1, drawer: false, user: null, projects: [], projectId: null, topicId: null, recents: read([], { loaded: false }) });
  assert.equal(lab.isVisible, false);
  assert.doesNotMatch(lab.root.textContent, /주제 a|관제실관제실|랜딩 페이지|사용자/);
  lab.one('drawer-account').click();
  assert.equal(lab.one('logout').disabled, false);
  assert.equal(lab.one('logout').textContent, '로그아웃');
});

// ── 시크릿 대화 ──

const LONG = '아주 긴 주제 이름 '.repeat(8).trim();
const byTestid = (node, id) => [...within(node)].filter((item) => item.dataset.testid === id && isShown(item));

test('서랍: 시크릿 주제의 줄에만 제목 옆과 접근성 이름에 "시크릿"이 있다 (AC-7.3)', async (t) => {
  const items = [topic('a', 0, { title: LONG, secret: true }), topic('b', 8), topic('c', 20, { secret: true, status: 'HOLDING' })];
  const lab = setup(t, { items });
  const mark = (id) => [...within(lab.row(id))].filter((node) => node.classList.contains('drawer-secret') && isShown(node)).map((node) => node.textContent);
  assert.deepEqual(['a', 'b', 'c'].map(mark), [['시크릿'], [], ['시크릿']]);
  assert.deepEqual(['a', 'b', 'c'].map((id) => lab.row(id).getAttribute('aria-label')),
    [`${LONG}, 시크릿, 관제실, 방금`, '주제 b, 관제실, 8분 전', '주제 c, 시크릿, 관제실, 20분 전, 확인 필요']);
  await lab.open('right');
  await lab.found({ items });
  assert.deepEqual(['a', 'b', 'c'].map(mark), [['시크릿'], [], ['시크릿']], '프로젝트 안의 목록');
});

test('대화 머리: 시크릿 주제의 상태 글과 접근성 이름에 "시크릿"이 있고, 일반 주제로 옮기면 사라진다 (AC-7.3)', async (t) => {
  const web = { project_id: 'web' };
  const lab = setup(t, { items: [topic('a', 0, { title: LONG, secret: true }), topic('b', 8), topic('c', 20, { ...web, secret: true, status: 'BOARDING' }), topic('d', 20, web)] });
  const [bar, tools, call] = [0, 1, 2].map(() => new FakeElement('div'));
  t.after(mountHeader({ bar, tools, call }, { ...lab, window }, { office: { onStatus(fn) { fn({ text: '커피 마시는 중', motion: 'coffee' }); return () => {}; } } }));
  const look = () => [byTestid(bar, 'stream-state')[0].textContent, byTestid(bar, 'header-open')[0].getAttribute('aria-label')];
  assert.deepEqual(look(), ['시크릿 · 커피 마시는 중', `${LONG}, 시크릿 · 커피 마시는 중. 대화 목록 열기`]);
  await lab.change({ stream: 'reconnecting' });
  assert.equal(look()[0], '시크릿 · 재연결 중', '연결이 끊겨도 남는다');
  await lab.change({ stream: 'live', topicId: 'b' });
  assert.deepEqual(look(), ['커피 마시는 중', '주제 b, 커피 마시는 중. 대화 목록 열기']);
  await lab.change({ projectId: 'web', topicId: 'c' });
  assert.equal(look()[0], '랜딩 페이지 · 시크릿 · 작업 중');
  await lab.change({ topicId: 'd' });
  assert.equal(look()[0], '랜딩 페이지 · 쉬는 중');
});

test('확인 필요 목록: 읽은 주제와 다른 프로젝트의 줄 모두 시크릿이면 "시크릿"이 있다 (AC-7.3)', (t) => {
  const away = topic('c', 20, { project_id: 'web', secret: true });
  const lab = setup(t, {
    items: [away], topics: { ...listed([topic('a', 0, { status: 'HOLDING', secret: true }), topic('b', 8, { status: 'HOLDING' })]) },
    cardTopicIds: ['a', 'b', 'c'], cardProjects: { a: 'head', b: 'head', c: 'web' },
  });
  const body = new FakeElement('div');
  t.after(waitingSheet.mount(body, null, lab));
  assert.deepEqual(byTestid(body, 'pending-topic').map((node) => node.getAttribute('aria-label')),
    ['주제 a, 시크릿, HJ-a, HOLDING', '주제 b, HJ-b, HOLDING', '랜딩 페이지, 시크릿, 답할 것이 있어요']);
  assert.match(byTestid(body, 'pending-topic')[0].textContent, /^주제 a시크릿 · HJ-a/);
});

test('삭제 확인 글: 시크릿 주제는 Hermes 기록까지 지운다고, 일반 주제는 원본이 남는다고 말한다 (AC-7.4)', async (t) => {
  const lab = setup(t, { items: [topic('a', 0, { secret: true }), topic('b', 8)] });
  const askedBody = (topicId) => {
    const body = new FakeElement('div');
    const close = topicmenu.mount(body, { topicId }, { ...lab, window });
    byTestid(body, 'topicmenu-delete')[0].click();
    close();
    return lab.store.get().confirm.body;
  };
  const kept = 'Hermes·Paseo 원본과 작업 폴더는 그대로 남습니다.';
  const erased = 'Hermes에 있는 대화 기록까지 지웁니다. Hermes가 꺼져 있으면 다시 연결될 때 지웁니다. AI 모델 회사에 남는 기록은 지울 수 없습니다.';
  const secret = askedBody('a');
  assert.ok(secret.includes(erased));
  assert.ok(!secret.includes('그대로 남습니다'));
  lab.ui.answer(true);
  await lab.settle();
  assert.deepEqual(lab.named('deleteTopic'), [['a']]);
  const plain = askedBody('b');
  assert.ok(plain.includes(kept));
  assert.ok(!plain.includes('기록까지 지웁니다'));
  lab.ui.answer(false);
});

// ── 프로젝트 안의 묶음 ──

const GROUPS = [{ id: 'g1', name: '그림 작업', color_key: 'clay', position: 0, count: 0 }, { id: 'g2', name: '앱 개발', color_key: 'violet', position: 1, count: 0 }];
const grouped = (rows, more = {}) => ({ projectId: 'web', supported: true, revision: 1, groups: GROUPS, ungrouped: 0, eligible: 0, job: null, rows, after: null, complete: true, loading: false, error: null, ...more });
const web = (id, minutes, more) => topic(id, minutes, { project_id: 'web', group_id: null, ...more });
const MIXED = [
  web('a', 1), web('b', 2, { group_id: 'g1', status: 'BOARDING' }), web('c', 3, { group_id: 'g1', pin_order: 1 }), web('d', 4, { group_id: 'g2' }),
  web('e', 60, { group_id: 'g2', pin_order: 2 }), web('f', 70, { group_id: 'g1' }), web('s', 80, { group_id: undefined, secret: true }),
];
async function inside(t, rows = MIXED, own = {}) {
  const lab = right(t, { topics: listed(rows), grouping: grouped(rows), ...own });
  await lab.open('right');
  await lab.found({ items: rows });
  lab.box = (name) => [...within(lab.panel)].find((node) => node.classList.contains(name));
  lab.in = (name) => [...within(lab.box(name))].filter((node) => node.dataset.testid === 'topic-item').map((node) => node.dataset.topicId).join('');
  lab.tab = (id) => [...within(lab.panel)].find((node) => node.dataset.testid === 'group-tab' && node.dataset.group === id);
  lab.filter = (id) => lab.all('group-filter').find((node) => node.dataset.filter === id);
  lab.counts = () => lab.all('group-filter').map((node) => node.textContent);
  lab.seek = (text) => { lab.one('group-seek')?.click(); lab.one('group-search').value = text; fire(lab.one('group-search'), 'input'); };
  return lab;
}

test('묶음: 지금 볼 것, 고정, 나머지의 세 칸이고 위로 간 고정 주제는 한 번만 보이며 핀을 지킨다', async (t) => {
  const rows = MIXED.map((item) => (item.id === 'e' ? { ...item, status: 'PAGING' } : item));
  const lab = await inside(t, rows, { unread: { f: { projectId: 'web' } } });
  assert.deepEqual([lab.in('drawer-now'), lab.in('drawer-pins'), lab.in('drawer-rest')], ['bef', 'c', 'ads']);
  assert.match(lab.box('drawer-now').textContent, /^지금 볼 것/);
  assert.match(lab.row('e').getAttribute('aria-label'), /^앱 개발, 주제 e, 고정됨/);
  await lab.close();
  await lab.change({ grouping: grouped(MIXED), topics: listed(MIXED), unread: {} });
  await lab.open('right');
  await lab.found({ items: MIXED });
  assert.deepEqual([lab.in('drawer-now'), lab.in('drawer-pins'), lab.in('drawer-rest')], ['b', 'ce', 'adfs'], '끝나면 고정 자리로 돌아간다');
});

test('묶음: 줄의 소속은 화면 읽기로만 안내한다', async (t) => {
  const lab = await inside(t);
  for (const [id, group] of [['b', '그림 작업'], ['d', '앱 개발'], ['a', '미분류'], ['s', null]]) {
    const row = lab.row(id);
    assert.equal(row.parentNode.dataset.tint, undefined);
    if (group) assert.equal(row.getAttribute('aria-label').split(', ')[0], group);
    else assert.doesNotMatch(row.getAttribute('aria-label'), /그림 작업|앱 개발|미분류/);
    assert.doesNotMatch(row.textContent, /그림 작업|앱 개발|미분류/);
    assert.equal([...within(row)].some((node) => node.classList.contains('drawer-flight')), true);
  }
});

test('묶음: 탭을 고르면 그 안에서 같은 순서로 보이고 개수도 그 안에서 센다. 열린 대화와 읽음은 그대로다', async (t) => {
  const lab = await inside(t, MIXED, { unread: { y: { projectId: 'web' } } });
  assert.deepEqual(lab.counts(), ['ALL 7', 'ACTIVE 1', 'DONE 6']);
  lab.tab('g1').click();
  assert.equal(lab.titles(), 'bcf');
  assert.equal(lab.tab('g1').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(lab.counts(), ['ALL 3', 'ACTIVE 1', 'DONE 2']);
  lab.filter('done').click();
  assert.equal(lab.titles(), 'cf');
  lab.tab('ungrouped').click();
  assert.equal(lab.titles(), 'a', '탭을 옮기면 필터는 처음으로 돌아간다');
  assert.deepEqual([lab.store.get().topicId, lab.named('selectTopic').length, lab.store.get().unread], ['y', 0, { y: { projectId: 'web' } }]);
});

test('묶음: 찾기는 입력마다 바로 거르고 서버를 부르지 않는다. 없으면 지우기를, 필터에 없으면 해제를 준다', async (t) => {
  const lab = await inside(t);
  const before = lab.calls.length;
  for (const text of ['그', '그림', '그림작', '그림 작업']) lab.seek(text);
  assert.equal(lab.titles(), 'bcf');
  lab.seek('hj-D');
  assert.equal(lab.titles(), 'd');
  lab.seek('없는 말');
  assert.match(lab.panel.textContent, /일치하는 주제가 없어요/);
  lab.one('drawer-note-action').click();
  assert.deepEqual([lab.titles(), lab.one('group-search').value], ['bceadfs', '']);
  lab.seek('주제 d');
  lab.filter('active').click();
  assert.match(lab.panel.textContent, /이 필터에 맞는 주제가 없어요/);
  lab.one('drawer-note-action').click();
  assert.equal(lab.titles(), 'd');
  assert.equal(lab.calls.length, before, '요청 0회');
  fire(lab.one('group-search'), 'keydown', { key: 'Escape' });
  assert.deepEqual([lab.one('group-search'), lab.titles(), lab.store.get().drawer], [null, 'bceadfs', 'right'], 'Esc는 찾기부터 닫는다');
});

test('묶음: 읽는 중이면 있는 줄을 보이고, 이어 온 줄은 누르고 있는 줄을 움직이지 않고 손을 떼면 끼운다', async (t) => {
  const rows = [web('a', 1), web('c', 30)];
  const lab = await inside(t, rows, { topics: { ...listed([]), complete: false }, grouping: grouped(rows, { complete: false, loading: true, after: '2' }) });
  assert.match(lab.panel.textContent, /더 찾는 중/);
  const node = lab.row('c');
  fire(node, 'pointerdown');
  const more = [...rows, web('b', 10), web('d', 50)];
  await lab.change({ grouping: grouped(more) });
  assert.equal(lab.all('topic-item')[1], node);
  fire(node, 'pointerup');
  lab.pass(1);
  await lab.settle();
  assert.equal(lab.titles(), 'abcd');
  assert.doesNotMatch(lab.panel.textContent, /더 찾는 중/);
});

test('묶음: 옛 서버와 금융에서는 탭과 필터 없이 전처럼 보이고 찾기는 된다', async (t) => {
  const lab = await inside(t, MIXED, { grouping: grouped(MIXED, { supported: false, groups: [] }) });
  assert.deepEqual([lab.one('group-shelf'), lab.one('group-filter'), lab.one('group-choose')], [null, null, null]);
  assert.equal(lab.titles(), 'bceadfs');
  assert.equal(lab.row('b').parentNode.dataset.tint, undefined);
  lab.seek('주제 f');
  assert.equal(lab.titles(), 'f');
});

test('묶음: 여러 개 고르면 줄을 눌러도 열리지 않고, 고른 것만 옮긴다. 묶지 않는 주제는 고를 수 없다', async (t) => {
  const lab = await inside(t);
  lab.one('group-choose').click();
  assert.equal(lab.row('s').disabled, true);
  lab.row('a').click();
  lab.row('d').click();
  lab.row('d').click();
  assert.deepEqual([lab.named('selectTopic').length, lab.row('a').getAttribute('aria-pressed'), lab.one('drawer-new')], [0, 'true', null]);
  assert.match(lab.panel.textContent, /1개 선택/);
  lab.one('bulk-all').click();
  assert.match(lab.panel.textContent, /6개 선택/);
  lab.one('bulk-move').click();
  const { name, arg } = lab.store.get().sheet;
  assert.deepEqual([name, arg.projectId, arg.topicIds.toSorted().join('')], ['movetopics', 'web', 'abcdef']);
  lab.ui.close();
  arg.done();
  assert.equal(lab.one('bulk-move'), null);
});

test('묶음: 여러 개를 고정하면 보이는 차례대로 하고, 3개를 넘으면 하나도 바꾸지 않는다', async (t) => {
  const lab = await inside(t);
  const pins = [];
  lab.session.pinTopic = async (...args) => { pins.push(args); return { ok: true, error: null }; };
  lab.one('group-choose').click();
  lab.row('f').click();
  lab.row('a').click();
  lab.one('bulk-pin').click();
  await lab.settle();
  assert.deepEqual(pins, []);
  assert.match(lab.store.get().toast.text, /3개까지/);
  lab.row('a').click();
  lab.one('bulk-pin').click();
  await lab.settle();
  assert.deepEqual(pins, [['f', true]]);
  lab.row('e').parentNode.childNodes[1].firstChild.click(); // 줄 도구의 고정
  await lab.settle();
  assert.deepEqual(pins.at(-1), ['e', false]);
  assert.equal(lab.named('selectTopic').length, 0, '도구를 눌러도 주제는 열리지 않는다');
});

test('묶음: 길게 누른 메뉴에서 옮기기와 여러 개 고르기로 간다. 묶지 않는 주제에는 옮기기가 없다', async (t) => {
  const lab = await inside(t);
  fire(lab.row('d'), 'contextmenu');
  const { arg } = lab.store.get().sheet;
  const open = (value) => { const body = new FakeElement('div'); t.after(topicmenu.mount(body, value, { ...lab, window })); return byTestid(body, 'topicmenu-move')[0]; };
  const move = open(arg);
  assert.equal(move.textContent, '묶음 옮기기 · 앱 개발');
  move.click();
  assert.deepEqual(lab.store.get().sheet, { name: 'movetopics', arg: { projectId: 'web', topicIds: ['d'] } });
  assert.equal(open({ topicId: 's' }), undefined);
  arg.choose();
  assert.equal(lab.row('d').getAttribute('aria-pressed'), 'true');
});

test('개발 토픽은 연결이 있을 때만 상태 칸과 같은 블록을 한 번 안내한다', async (t) => {
  const rows = ['BOARDING', 'PAGING', 'DEPARTED', 'DELAYED', 'DEPARTED', 'HOLDING'].map((status, n) =>
    web(String(n), n, { status, dev_link: { status: 'departed' } }));
  const lab = await inside(t, [...rows, web('x', 8, { title: '개발 토픽' })], { unread: { 2: { projectId: 'web' } } });
  const blocks = (row) => [...within(row)].filter((node) => node.classList.contains('dev-blocks'));
  assert.equal(blocks(lab.row('x')).length, 0);
  for (const [n, kind] of ['boarding', 'paging', 'arrived', 'error', 'departed', 'paging'].entries()) {
    const row = lab.row(String(n));
    const [mark] = blocks(row);
    assert.equal(mark.dataset.kind, kind);
    assert.equal(mark.getAttribute('aria-hidden'), 'true');
    assert.equal(row.getAttribute('aria-label').match(/개발 토픽/g)?.length, 1);
    assert.equal([...within(row)].find((node) => node.classList.contains('drawer-badge')).dataset.kind, kind);
    assert.equal(mark.classList.contains('switch-off'), false);
  }
});

test('맡긴 일과 개발 작업은 원래 주제 상태를 바꾸지 않고 글자와 블록에 같은 상태를 표시한다', async (t) => {
  const running = { status: 'boarding' };
  const delayed = { status: 'delayed' };
  const failed = [{ state: 'failed' }];
  const cases = [
    [{ dev_link: running }, '진행 중', 'boarding'],
    [{ dev_link: delayed }, 'DELAYED', 'error'],
    [{ waiting_on: [{ state: 'working' }] }, '진행 중', 'boarding'],
    [{ waiting_on: failed, status: 'BOARDING' }, 'DELAYED', 'error'],
    [{ dev_link: running, waiting_on: failed }, 'DELAYED', 'error'],
    [{ dev_link: { ...delayed, attention: 'start' } }, '확인 필요', 'paging'],
    [{ dev_link: delayed, status: 'HOLDING' }, '확인 필요', 'paging'],
    [{ dev_link: delayed, status: 'PAGING' }, '확인 필요', 'paging'],
    [{ dev_link: { status: 'departed' } }, 'ARRIVED', 'arrived'],
    [{ dev_link: delayed }, '확인 필요', 'paging'],
  ];
  const rows = cases.map(([data], i) => web(String(i), i, data));
  const lab = await inside(t, rows, {
    unread: { 0: { projectId: 'web' }, 1: { projectId: 'web' }, 8: { projectId: 'web' } },
    pending: [{ topic_id: 'staff', project_id: 'other', origin: { topic_id: '9', project_id: 'web' } }],
  });
  const actual = rows.map(({ id }) => {
    const nodes = [...within(lab.row(id))];
    const badge = nodes.find((node) => node.classList.contains('drawer-badge'));
    const blocks = nodes.find((node) => node.classList.contains('dev-blocks'));
    return [badge.textContent, badge.dataset.kind, blocks?.dataset.kind];
  });
  assert.deepEqual(actual, cases.map(([data, text, kind]) => [text, kind, data.dev_link ? kind : undefined]));
  assert.equal(rows[0].status, 'DEPARTED');
  assert.equal(badgeOf({ ...rows[0], archived: true }, new Set(['0'])), null);
});

test('다른 프로젝트에서 관제실을 누르면 바로 대화를 열고 뒤로 가면 목록을 연다', async (t) => {
  const lab = setup(t, { projectId: 'web', topicId: 'b' });
  const opened = [];
  lab.session.selectProject = (id) => { opened.push(id); lab.patch({ projectId: id }); };
  window.history = { pushState() {} };
  t.after(() => { delete window.history; });
  await lab.open();
  lab.all('project-item')[0].click();
  assert.deepEqual(opened, ['head']);
  assert.equal(lab.store.get().drawer, false);
  await lab.close();
  fire(window, 'popstate');
  await lab.settle();
  assert.equal(lab.store.get().drawer, 'right');
});
