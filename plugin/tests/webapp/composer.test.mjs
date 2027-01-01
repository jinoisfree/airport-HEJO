import assert from 'node:assert/strict';
import { test } from 'node:test';
import { LIMITS } from '../../dashboard/webapp/js/contract.js';
import { draftKey } from '../../dashboard/webapp/js/newtopic.js';
import { createStore } from '../../dashboard/webapp/js/store.js';
import { bindSend } from '../../dashboard/webapp/js/dom.js';
import {
  blockReason, createTyping, isTypingMention, mentionsIn, mountComposer, pastTexts, pastedFiles, placeholderFor, recipientsOf, sendState, startProject,
} from '../../dashboard/webapp/js/views/composer.js';

const ATLAS = { profile: 'atlas', display_name: '아틀라스' };
const NOVA = { profile: 'nova', display_name: '노바' };
const NOVA2 = { profile: 'nova2', display_name: null };
const TOPIC = { id: 't1', project_id: 'p1', default_recipient: { profile: 'atlas' }, archived: false };
const NO_HEAD = { state: 'missing', projectId: null, profile: null };

test('열린 토픽의 프로젝트만 새 토픽을 받는다. 고객·보관·읽기 전용과 선택이 바뀐 순간은 제외한다', () => {
  const state = { topicId: 't1', projectId: 'p2', projects: [{ id: 'p1' }, { id: 'p2' }], head: NO_HEAD };
  assert.equal(startProject(state, TOPIC), 'p1');
  assert.equal(startProject(state, null), null);
  assert.equal(startProject(state, { ...TOPIC, archived: true }), null);
  assert.equal(startProject(state, { ...TOPIC, origin: { kind: 'customer' } }), null);
  assert.equal(startProject({ ...state, topicId: 't2' }, TOPIC), null);
  assert.equal(startProject({ ...state, head: { ...NO_HEAD, projectId: 'p1' } }, TOPIC), null);
});

const stateWith = (members) => ({ projects: [{ id: 'p1', members }] });
const receive = (text, { to = [], members = [ATLAS, NOVA, NOVA2], topic = TOPIC } = {}) => recipientsOf(stateWith(members), topic, { text, to });
const reasonFor = (text, { topic = TOPIC, head = NO_HEAD, owner, ...rest } = {}) => (
  blockReason({ text, topic, recipients: receive(text, { topic, ...rest }), head, owner }));

/** textarea 흉내. onBlur는 초점을 잃을 때 브라우저가 조합을 확정하는 방식이다. */
function fakeField(text = '', onBlur = () => {}) {
  return {
    value: text,
    selectionStart: text.length,
    isFocused: true,
    setSelectionRange(start) { this.selectionStart = start; },
    blur() {
      this.isFocused = false;
      onBlur(this);
    },
    focus() { this.isFocused = true; },
  };
}

// -- 보내기 버튼 --

test('쉬는 중에는 보내기만 서고, 보낼 글이 있어야 눌린다', () => {
  const idle = { isRunning: false, isBlocked: false, isReady: true, isCommand: false };
  assert.deepEqual(sendState({ ...idle, text: '' }), { canSend: false, showsSend: true, showsStop: false, mode: 'send' });
  assert.equal(sendState({ ...idle, text: ' \n ' }).canSend, false);
  assert.equal(sendState({ ...idle, text: '안녕' }).canSend, true);
  assert.equal(sendState({ ...idle, text: '안녕', isBlocked: true }).canSend, false);
  assert.equal(sendState({ ...idle, text: '안녕', isReady: false }).canSend, false, '첨부를 올리는 중');
});

test('답하는 중에는 공백이면 정지, 글이 있으면 전송 가능 여부와 무관하게 보내기만 보인다', () => {
  const running = { isRunning: true, isBlocked: false, isReady: true, isCommand: false };
  assert.deepEqual(sendState({ ...running, text: '' }), { canSend: false, showsSend: false, showsStop: true, mode: 'queue' });
  assert.deepEqual(sendState({ ...running, text: '이어서' }), { canSend: true, showsSend: true, showsStop: false, mode: 'queue' });
  assert.equal(sendState({ ...running, text: '  ', isReady: false }).showsStop, true);
  assert.deepEqual(sendState({ ...running, text: '이어서', isReady: false }),
    { canSend: false, showsSend: true, showsStop: false, mode: 'queue' });
});

test('명령은 받는 직원이나 첨부가 막아도 실행하고 대기로 보내지 않는다', () => {
  const state = sendState({ text: '/new', isRunning: true, isBlocked: true, isReady: false, isCommand: true });
  assert.deepEqual([state.canSend, state.mode], [true, 'send']);
});

// -- 조합과 범위 삽입 --

test('조합 중이 아니면 초점을 건드리지 않고 고른 범위만 바꾼다', () => {
  let blurs = 0;
  const field = fakeField('앞 @아 뒤', () => { blurs += 1; });
  createTyping(field).replace([2, 4], '@아틀라스');
  assert.deepEqual([field.value, field.selectionStart, blurs], ['앞 @아틀라스 뒤', 7, 0]);
});

test('조합 중에 고르면 글자를 확정하고 한 번만 바꾸며 초점을 돌려준다', () => {
  const field = fakeField('@아');
  const typing = createTyping(field);
  typing.start();
  typing.replace([0, 2], '@아틀라스 ');
  assert.deepEqual([field.value, field.selectionStart, field.isFocused], ['@아틀라스 ', 6, true]);
});

test('확정하면서 글자 수가 달라져도 범위 뒤의 글을 지키고 조각을 남기지 않는다', () => {
  const grown = fakeField('@ㅇ 뒤', (field) => { field.value = '@ㅇㅏ 뒤'; });
  const growing = createTyping(grown);
  growing.start();
  growing.replace([0, 2], '@노바');
  assert.equal(grown.value, '@노바 뒤');

  const shrunk = fakeField('@아ㅌ 뒤', (field) => { field.value = '@아 뒤'; });
  const shrinking = createTyping(shrunk);
  shrinking.start();
  shrinking.replace([0, 3], '@노바');
  assert.equal(shrunk.value, '@노바 뒤');
});

test('늦게 다시 들어온 확정 글자는 버리고 바꾼 글로 되돌린다', () => {
  const field = fakeField('안녕');
  const typing = createTyping(field);
  typing.start();
  typing.commit();
  assert.equal(field.value, '안녕', '보낼 글에는 조합 중이던 글자가 들어 있다');
  typing.write('');
  for (const inputType of ['insertFromComposition', 'insertCompositionText']) {
    field.value = '녕';
    typing.input(inputType);
    assert.equal(field.value, '', inputType);
  }
});

test('보낸 뒤 새로 시작한 조합과 보통 입력은 되돌리지 않는다', () => {
  const field = fakeField('안녕');
  const typing = createTyping(field);
  typing.start();
  typing.commit();
  typing.write('');
  typing.start();
  field.value = '다';
  typing.input('insertCompositionText');
  assert.equal(field.value, '다');

  typing.commit();
  typing.write('');
  field.value = 'a';
  typing.input('insertText');
  field.value = 'a나';
  typing.input('insertCompositionText');
  assert.equal(field.value, 'a나', '보통 입력이 오면 되돌리기를 그친다');
});

test('조합이 끝난 뒤의 확정은 아무것도 하지 않고, 주제를 옮길 때는 초점을 돌려주지 않는다', () => {
  let blurs = 0;
  const field = fakeField('안녕', () => { blurs += 1; });
  const typing = createTyping(field);
  typing.start();
  typing.end();
  typing.commit();
  assert.equal(blurs, 0);
  typing.start();
  typing.commit({ keepsFocus: false });
  assert.deepEqual([blurs, field.isFocused], [1, false]);
});

// -- 받는 직원 --

test('본문의 @직원은 이름과 표시 이름으로 찾고 조사가 붙어도 알아본다', () => {
  const members = [ATLAS, NOVA, NOVA2];
  assert.deepEqual(mentionsIn('@아틀라스에게 그리고 @NOVA, 확인', members), { profiles: ['atlas', 'nova'], unknown: [] });
  assert.deepEqual(mentionsIn('@nova2 먼저', members).profiles, ['nova2'], '더 긴 이름이 먼저다');
  assert.deepEqual(mentionsIn('@novax @atlas @atlas', members), { profiles: ['atlas'], unknown: ['novax'] });
  assert.deepEqual(mentionsIn('메일 me@atlas (@atlas)', members), { profiles: [], unknown: [] }, '공백 뒤의 @만 부르는 말이다');
});

test('고른 직원과 본문의 @직원을 합치고, 없으면 기본 받는 직원에게 맡긴다', () => {
  const picked = receive('@노바 봐 줘', { to: ['atlas', 'gone'] });
  assert.deepEqual([picked.to, picked.title, picked.profile], [['atlas', 'nova'], '아틀라스, 노바', 'atlas']);
  const plain = receive('안녕');
  assert.deepEqual([plain.to, plain.title, plain.profile, plain.missing], [[], '아틀라스', 'atlas', false]);
});

test('기본 받는 직원이 없으면 하나뿐인 직원에게 가고, 여럿이면 고르게 한다', () => {
  const topic = { ...TOPIC, default_recipient: null };
  assert.deepEqual(receive('안녕', { topic, members: [NOVA] }).to, ['nova']);
  const many = receive('안녕', { topic });
  assert.deepEqual([many.to, many.missing, many.profile], [[], true, null]);
});

test('목록에 없는 주제는 고른 대로 보내고 서버 규칙에 맡긴다', () => {
  const found = recipientsOf({ projects: [] }, TOPIC, { text: '@모름', to: ['nova'] });
  assert.deepEqual([found.known, found.to, found.unknown, found.missing], [false, ['nova'], [], false]);
  assert.equal(blockReason({ text: '@모름', topic: null, recipients: found, head: NO_HEAD }), '');
});

test('안내 글은 받는 직원을 부르고, 보관된 주제와 받을 직원이 없는 때를 알린다', () => {
  assert.equal(placeholderFor(TOPIC, receive(''), NO_HEAD), '아틀라스에게 메시지');
  assert.equal(placeholderFor(null, recipientsOf({ projects: [] }, null, { text: '', to: [] }), NO_HEAD), '메시지');
  assert.equal(placeholderFor({ ...TOPIC, archived: true }, receive(''), NO_HEAD), '보관된 주제예요');
  assert.equal(placeholderFor(TOPIC, receive('', { topic: { ...TOPIC, default_recipient: null } }), NO_HEAD), '받을 직원이 없어요 · @직원으로 지정하세요');
});

test('폰의 안내 글은 이어 쓰는 쪽임을 알리고, 보낼 수 없는 까닭이 있으면 그것이 먼저다', () => {
  const phone = (topic, recipients, head = NO_HEAD) => placeholderFor(topic, recipients, head, true);
  assert.equal(phone(TOPIC, receive('')), '이어서 대화하기');
  assert.equal(phone({ ...TOPIC, origin: { kind: 'customer' } }, receive('')), '이어서 대화하기', '새 주제로 바꿀 수 없는 주제');
  assert.equal(phone(null, recipientsOf({ projects: [] }, null, { text: '', to: [] })), '이어서 대화하기');
  assert.equal(phone({ ...TOPIC, archived: true }, receive('')), '보관된 주제예요');
  assert.equal(phone(TOPIC, receive('', { topic: { ...TOPIC, default_recipient: null } })), '받을 직원이 없어요 · @직원으로 지정하세요');
  assert.equal(phone(TOPIC, receive('', { members: [] }), { state: 'missing', projectId: 'p1', profile: null }),
    '헤드가 지정되지 않아 보낼 수 없어요 · 지난 대화는 볼 수 있어요');
});

test('헤드를 해제해 남은 관제실은 읽기 전용이다', () => {
  const head = { state: 'missing', projectId: 'p1', profile: null };
  assert.equal(placeholderFor(TOPIC, receive('', { members: [] }), head), '헤드가 지정되지 않아 보낼 수 없어요 · 지난 대화는 볼 수 있어요');
  assert.equal(reasonFor('안녕', { head, members: [] }), '헤드가 없어 관제실은 읽기 전용이에요');
  assert.equal(reasonFor('안녕', { head: { ...head, projectId: 'p2' } }), '', '다른 프로젝트에는 보낼 수 있다');
  assert.equal(reasonFor('안녕', { head: { ...head, state: 'loading' } }), '', '아직 읽지 못한 헤드로 막지 않는다');
});

test('직원 이름을 쓰는 중에는 모르는 직원으로 치지 않는다', () => {
  const members = [ATLAS, NOVA];
  assert.equal(isTypingMention('봐 @아틀', 5, members), true);
  assert.equal(isTypingMention('@AT', 3, members), true);
  assert.equal(isTypingMention('@없는', 3, members), false);
  assert.equal(isTypingMention('@아틀 봐', 5, members), false, '커서가 이름을 벗어났다');
  assert.equal(isTypingMention('@', 1, members), false);
});

// -- 보낼 수 없는 이유 --

test('보낼 수 있는 글에는 이유가 없고, 막힌 글에는 이유가 있다', () => {
  assert.equal(reasonFor('안녕'), '');
  assert.equal(reasonFor('/usr/local'), '');
  assert.equal(reasonFor('@없음 봐'), '멤버가 아님');
  assert.equal(reasonFor('안녕', { members: [] }), '받는 직원 없음');
  assert.equal(reasonFor('안녕', { topic: { ...TOPIC, default_recipient: null } }), '받는 직원 없음');
  const archived = { ...TOPIC, archived: true };
  assert.deepEqual([reasonFor('', { topic: archived }), reasonFor('글', { topic: archived })], ['', '보관된 주제에는 보낼 수 없어요.']);
});

test('글자 수는 서버처럼 코드 포인트로 센다', () => {
  const limit = LIMITS.sendTextChars;
  assert.equal(reasonFor('😀'.repeat(limit)), '');
  assert.match(reasonFor('가'.repeat(limit + 1)), new RegExp(`지금 ${(limit + 1).toLocaleString('ko')}자예요`));
});

test('초안을 쓰는 사이 헤드가 바뀌면 새 헤드를 직접 골라야 보낸다', () => {
  const head = { projectId: 'p1', profile: 'nova' };
  assert.match(reasonFor('안녕', { head, owner: 'atlas' }), /헤드가 바뀌었어요.*@nova/);
  assert.match(reasonFor('안녕', { head, owner: 'atlas', to: ['atlas'] }), /헤드가 바뀌었어요/);
  assert.equal(reasonFor('안녕', { head, owner: 'atlas', to: ['nova'] }), '');
  assert.equal(reasonFor('안녕', { head, owner: 'nova' }), '');
  assert.equal(reasonFor('안녕', { head: { ...head, projectId: 'p2' }, owner: 'atlas' }), '', '다른 프로젝트의 헤드');
});

// -- 지난 글과 붙여넣기 --

test('지난 글은 내가 쓴 것만, 이어진 같은 글은 하나로, 최근 50개까지', () => {
  const mine = (text) => ({ author_kind: 'user', text });
  assert.deepEqual(pastTexts([mine('가'), mine(' 가 '), { author_kind: 'agent', text: '답' }, mine(''), mine('나'), mine('가')]), ['가', '나', '가']);
  const many = pastTexts(Array.from({ length: 60 }, (_, index) => mine(`글 ${index}`)));
  assert.deepEqual([many.length, many[0], many.at(-1)], [50, '글 10', '글 59']);
});

test('붙여넣은 파일은 첨부하고, 글과 함께 온 그림은 글로 둔다', () => {
  const clipboard = (files, text = '') => ({ files, getData: () => text });
  const image = new File(['x'], 'image.png', { type: 'image/png' });
  const pdf = new File(['x'], '회의록.pdf', { type: 'application/pdf' });
  assert.deepEqual(pastedFiles(clipboard([image])).map(({ name, type }) => [name, type]), [['붙여넣은 이미지.png', 'image/png']]);
  assert.deepEqual(pastedFiles(clipboard([image], '표의 글')), []);
  assert.deepEqual(pastedFiles(clipboard([pdf], '회의록.pdf')), [pdf]);
  assert.deepEqual([pastedFiles(clipboard([], '글')), pastedFiles(null)], [[], []]);
});

// -- 더하기 목록 --

/** 이벤트를 듣고 부모로 올려 보낸다. document도 이것이다. */
class FakeTarget {
  constructor() { this.heard = []; this.parent = null; }
  addEventListener(type, fn, options) { this.heard.push({ type, fn, capture: options === true || Boolean(options?.capture) }); }
  removeEventListener(type, fn) { this.heard = this.heard.filter((item) => item.type !== type || item.fn !== fn); }
}

/** 입력창이 쓰는 만큼만 흉내 낸 노드. */
class FakeNode extends FakeTarget {
  constructor(tag, text = '') {
    super();
    Object.assign(this, { tag, text, children: [], dataset: {}, attributes: {}, className: '', disabled: false, value: '', selectionStart: 0 });
    this.classList = { add() {}, remove() {}, toggle() {} };
    this.style = { setProperty() {}, removeProperty() {} };
  }
  get textContent() { return this.text + this.children.map((child) => child.textContent).join(''); }
  set textContent(text) { this.replaceChildren(); this.text = text; }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(isHidden) { if (isHidden) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  get firstChild() { return this.children[0] ?? null; }
  get isConnected() { return this === page.root || Boolean(this.parent?.isConnected); }
  append(...nodes) { for (const node of nodes) { node.remove(); node.parent = this; this.children.push(node); } }
  prepend(node) { node.remove(); node.parent = this; this.children.unshift(node); }
  replaceChildren(...nodes) { for (const child of [...this.children]) child.remove(); this.append(...nodes); }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter((child) => child !== this); this.parent = null; }
  setAttribute(name, value) { this.attributes[name] = value; }
  getAttribute(name) { return this.attributes[name] ?? null; }
  removeAttribute(name) { delete this.attributes[name]; }
  contains(node) { return node === this || this.children.some((child) => child.contains(node)); }
  closest() { return null; }
  setSelectionRange(start) { this.selectionStart = start; }
  focus() { page.activeElement = this; }
  blur() { page.activeElement = null; }
  click() { fire(this, 'click'); }
  ids(testid) { return [...(this.dataset.testid === testid ? [this] : []), ...this.children.flatMap((child) => child.ids(testid))]; }
}

const page = Object.assign(new FakeTarget(), {
  root: new FakeNode('div'), activeElement: null,
  createElement: (tag) => new FakeNode(tag),
  createTextNode: (text) => new FakeNode('#text', text),
  importNode: (node) => node,
  getElementById: (id) => (id === 'icons' ? { content: { querySelector: () => new FakeNode('svg') } } : page.root),
});
globalThis.Node = FakeNode;
globalThis.document = page;
globalThis.ResizeObserver = class { observe() {} disconnect() {} };

function fire(target, type, more = {}) {
  let stopped = false;
  const event = { type, target, prevented: false, preventDefault() { event.prevented = true; }, stopPropagation() { stopped = true; }, ...more };
  for (const { type: name, fn, capture } of [...page.heard]) if (name === type && capture) fn(event);
  for (let node = target; node && !stopped; node = node.parent) for (const { type: name, fn } of [...node.heard]) if (name === type) fn(event);
  return event;
}

const LIVE = { ...NO_HEAD, state: 'ready' };
const mine = (id, text) => ({ id, author_kind: 'user', text });

function composer({ topic = TOPIC, members = [ATLAS], items = [mine('m1', '첫 글'), mine('m2', '둘째 글')], head = LIVE, ready = () => true } = {}) {
  const store = createStore();
  const log = { reads: [], opened: [], picks: 0, sent: [], modes: [], offers: [] };
  store.update((state) => ({
    ...state, phase: 'ready', topicId: topic.id, projects: [{ id: 'p1', members }], head,
    topics: { ...state.topics, items: [topic] }, chat: { ...state.chat, topicId: topic.id, items },
    settings: {
      't1/atlas': {
        value: { model: { value: null }, reasoning: { value: 'High' }, permission: { value: 'Smart' } },
        loading: false, saving: false, error: null, notice: null,
      },
    },
  }));
  const root = new FakeNode('div');
  page.root.replaceChildren(root);
  const read = (name) => (...args) => { log.reads.push([name, ...args.slice(0, 2)]); };
  const view = mountComposer(root, {
    store,
    session: {
      currentTopic: () => null,
      onContinuation(fn) { log.follow = fn; return () => { delete log.follow; }; },
      setDraft: (id, draft) => store.update((state) => ({ ...state, drafts: { ...state.drafts, [id]: draft } })),
    },
    outbox: { retry: id => { log.retry = id; }, send: (id, { text, offers, mode }) => { log.modes.push(mode); log.sent.push(text); log.offers.push(offers); } },
    attach: { ready, add: (id, files) => { log.attached = [id, files.length]; }, take: () => [], onRefuse: () => () => {} },
    commands: { run() {} },
    ui: { open: (name, arg) => log.opened.push([name, arg]) },
    settings: { load: read('load'), loadModels: read('models'), loadContext: read('context') },
  });
  const get = (testid) => root.ids(testid)[0];
  get('attach-input').addEventListener('click', () => { log.picks += 1; });
  const input = get('composer-input');
  input.focus();
  const press = (node) => {
    const down = fire(node, 'pointerdown', { button: 0 });
    fire(node, 'mousedown');
    if (!node.disabled) node.click();
    return down;
  };
  return {
    store, log, view, input, get, press,
    list: get('composer-attach').parent,
    key: (key, target = page.activeElement) => fire(target, 'keydown', { key }),
    write(text) { Object.assign(input, { value: text, selectionStart: text.length }); fire(input, 'input', { inputType: 'insertText' }); },
  };
}

test('답 중 한 번 탭하면 일반 대화만 끼워 넣고 양쪽 모두 키보드를 닫는다', () => {
  for (const [origin, expected] of [[null, 'steer'], [{ kind: 'customer' }, 'queue']]) {
    const { get, write, log, view } = composer({
      topic: { ...TOPIC, origin }, items: [{ id: 'm1', author_kind: 'agent', state: 'streaming', text: '답' }],
    });
    try {
      write('추가');
      fire(get('composer-send'), 'click', { pointerType: 'touch', detail: 1 });
      assert.deepEqual(log.modes, [expected]);
      assert.equal(page.activeElement?.attributes.role, 'group');
    } finally {
      view.destroy();
    }
  }
});

test('사파리의 mouse 클릭은 같은 누름의 터치만 이어받는다', () => {
  const button = new FakeNode('button');
  const seen = [];
  bindSend(button, (touch) => seen.push(touch));
  const down = (pointerType) => fire(button, 'pointerdown', { pointerType });
  const click = () => fire(button, 'click', { pointerType: 'mouse', detail: 1 });
  down('touch');
  click();
  click();
  down('touch');
  down('mouse');
  click();
  down('touch');
  fire(button, 'pointercancel');
  click();
  down('touch');
  fire(button, 'click', { detail: 0 });
  assert.deepEqual(seen, [true, false, false, false, false]);
});

test('첨부를 읽는 중이거나 길게 눌러 목록만 열었을 때는 초점을 유지하고 끼워 넣으면 자판을 닫는다', (t) => {
  let loaded = false;
  const { get, write, input, log, view } = composer({
    ready: () => loaded, items: [{ id: 'm1', author_kind: 'agent', state: 'streaming', text: '' }],
  });
  t.after(() => view.destroy());
  write('한 번만');
  fire(get('composer-send'), 'click', { pointerType: 'touch' });
  assert.equal(page.activeElement === input, true);
  loaded = true;
  write('한 번만');
  fire(get('composer-send'), 'contextmenu');
  assert.equal(get('composer-steer').hidden, false);
  assert.equal(page.activeElement === input, true);
  const steer = get('composer-steer');
  fire(steer, 'pointerdown', { pointerType: 'touch' });
  fire(steer, 'click', { detail: 1 });
  assert.deepEqual(log.sent, ['한 번만']);
  assert.equal(page.activeElement?.attributes.role, 'group');
});

test('실제로 보낸 터치만 입력을 마치고 늦은 조합 글자는 비운 칸에 남지 않는다', (t) => {
  const { get, input, write, log, view } = composer();
  t.after(() => view.destroy());
  const send = get('composer-send');
  const tap = (pointerType) => fire(send, 'click', { pointerType, detail: 1 });
  tap('touch');
  assert.equal(page.activeElement === input, true);
  write('마우스');
  tap('mouse');
  assert.equal(page.activeElement === input, true);
  fire(input, 'compositionstart');
  write('한글');
  tap('touch');
  assert.deepEqual(log.sent, ['마우스', '한글']);
  assert.equal(page.activeElement?.attributes.role, 'group');
  input.value = '글';
  fire(input, 'input', { inputType: 'insertCompositionText' });
  assert.equal(input.value, '');
});

test('더하기를 누르면 첨부와 지난 글이 나오고 초점은 입력칸에 남는다', () => {
  const { list, get, press, input, view } = composer();
  const plus = get('composer-plus');
  assert.deepEqual([list.hidden, plus.attributes['aria-haspopup'], plus.attributes['aria-expanded']], [true, 'menu', 'false']);
  assert.equal(press(plus).prevented, true, '누를 때 초점이 빠지지 않는다');
  assert.deepEqual([list.hidden, list.attributes.role, plus.attributes['aria-expanded'], page.activeElement === input], [false, 'menu', 'true', true]);
  assert.deepEqual(list.children.map((row) => [row.dataset.testid, row.attributes.role, row.textContent, row.disabled]), [
    ['composer-attach', 'menuitem', '파일 첨부', false], ['composer-recall', 'menuitem', '지난 글 불러오기', false],
  ]);
  press(plus);
  assert.deepEqual([list.hidden, plus.attributes['aria-expanded']], [true, 'false']);
  view.destroy();
  assert.equal(page.heard.length, 0);
});

test('파일 첨부는 누른 그 동작 안에서 고르기를 열고 목록을 닫는다', () => {
  const { list, get, press, log } = composer();
  press(get('composer-plus'));
  press(get('composer-attach'));
  assert.deepEqual([log.picks, list.hidden], [1, true]);
});

test('지난 글은 목록을 연 채 이어 눌러 더 앞의 글로 간다. 쓰기 시작하면 목록이 닫힌다', () => {
  const { list, get, press, input, write } = composer();
  press(get('composer-plus'));
  const seen = [];
  for (let count = 0; count < 3; count += 1) {
    press(get('composer-recall'));
    seen.push([input.value, list.hidden, page.activeElement === input]);
  }
  assert.deepEqual(seen, [['둘째 글', false, true], ['첫 글', false, true], ['', false, true]]);
  write('새 글');
  assert.equal(list.hidden, true);
  press(get('composer-plus'));
  assert.equal(get('composer-recall').disabled, true, '쓰던 글을 덮지 않는다');
});

test('모델·추론 칩은 그 직원의 설정 창을 열고 더하기 목록을 닫는다', () => {
  const { list, get, press, log } = composer();
  press(get('composer-plus'));
  press(get('setting-model'));
  assert.deepEqual(log.opened, [['agent', { topicId: 't1', profile: 'atlas' }]]);
  assert.equal(list.hidden, true);
  assert.deepEqual(log.reads, [['load', 't1', 'atlas'], ['context', 't1', 'atlas'], ['models', 'atlas']], '설정은 한 번만 읽는다');
  assert.deepEqual([get('setting-model').textContent, get('setting-model').attributes['aria-label']], ['모델 · High', '모델 모델, 추론 High, 허용 Smart']);
});

test('바깥을 누르거나 Esc를 누르거나 주제가 바뀌면 닫힌다. 목록의 여백을 누르면 그대로다', () => {
  const { list, get, press, key, store, input, view } = composer();
  press(get('composer-plus'));
  press(list);
  assert.equal(list.hidden, false);
  press(page.root);
  assert.equal(list.hidden, true);
  press(get('composer-plus'));
  assert.deepEqual([key('Escape').prevented, list.hidden, page.activeElement === input], [true, true, true]);
  assert.equal(key('Escape').prevented, false, '닫힌 뒤의 키는 가로채지 않는다');
  press(get('composer-plus'));
  store.update((state) => ({ ...state, topicId: 't2' }));
  view.setText('');
  assert.equal(list.hidden, true);
});

test('키보드로 열면 첫 줄로 가고 화살표는 막힌 줄을 건너뛰며, 닫으면 초점이 있던 곳으로 돌아온다', () => {
  const focused = () => page.activeElement.dataset.testid;
  const walk = (options) => {
    const { list, get, key } = composer(options);
    const plus = get('composer-plus');
    plus.focus();
    plus.click();
    const seen = [focused()];
    for (const name of ['ArrowDown', 'ArrowDown', 'ArrowUp']) {
      key(name);
      seen.push(focused());
    }
    key('Tab');
    assert.deepEqual([list.hidden, focused()], [true, 'composer-plus']);
    return seen;
  };
  assert.deepEqual(walk(), ['composer-attach', 'composer-recall', 'composer-attach', 'composer-recall']);
  assert.deepEqual(walk({ items: [] }), Array(4).fill('composer-attach'), '지난 글이 없으면 그 줄은 막혀 있다');
});

test('보관된 주제와 받을 직원이 없는 주제에서는 할 수 없는 줄만 막힌다', () => {
  const blocked = (options) => {
    const { list, get, press } = composer(options);
    press(get('composer-plus'));
    return [...list.children, get('setting-model')].filter((row) => row.disabled).map((row) => row.dataset.testid);
  };
  assert.deepEqual(blocked({ topic: { ...TOPIC, archived: true } }), ['composer-attach', 'composer-recall']);
  assert.deepEqual(blocked({ items: [] }), ['composer-recall']);
  assert.deepEqual(blocked({ topic: { ...TOPIC, default_recipient: null }, members: [ATLAS, NOVA] }), ['setting-model']);
  assert.deepEqual(blocked({ head: { state: 'missing', projectId: 'p1', profile: null } }), ['composer-attach']);
});

test('보내는 글에는 누른 순간 그 주제에 보이던 푸시 승인 기록이 함께 간다', () => {
  const offers = [{ approval_id: 'apr_1', kind: 'push' }];
  const { store, log, get, press, write } = composer();
  const show = (topic) => store.update((state) => ({ ...state, topics: { ...state.topics, items: [topic] } }));
  write('안녕');
  press(get('composer-send'));
  show({ ...TOPIC, offers });
  write('그거 푸시해');
  press(get('composer-send'));
  show(TOPIC);
  assert.deepEqual([log.sent, log.offers], [['안녕', '그거 푸시해'], [undefined, offers]]);
});

test('받는 직원 고르기, 끼워 넣기, 명령 목록은 더하기 목록과 함께 열리지 않는다', () => {
  const { list, get, press, write, log } = composer({
    members: [ATLAS, NOVA], items: [mine('m1', '첫 글'), { id: 'm2', author_kind: 'agent', author_profile: 'atlas', state: 'streaming', text: '' }],
  });
  const pill = () => get('composer-plus').parent.parent.ids('recipient').find((node) => !node.hidden);
  press(pill());
  assert.equal(pill().attributes['aria-expanded'], 'true');
  press(get('composer-plus'));
  assert.deepEqual([pill().attributes['aria-expanded'], list.hidden], ['false', false]);
  press(pill());
  assert.deepEqual([pill().attributes['aria-expanded'], list.hidden], ['true', true]);

  write('이어서');
  press(get('composer-plus'));
  fire(get('composer-send'), 'contextmenu');
  assert.deepEqual([get('composer-steer').hidden, list.hidden], [false, true]);
  press(get('composer-plus'));
  assert.deepEqual([get('composer-steer').hidden, list.hidden], [true, false]);
  press(get('composer-send'));
  assert.deepEqual([log.sent, list.hidden], [['이어서'], true]);

  write('@아');
  assert.ok(get('menu'));
  press(get('composer-plus'));
  assert.deepEqual([get('menu'), list.hidden], [undefined, false]);
});

for (const side of ['chat', 'new']) {
  test('관제실 이관 직후 그리기 전에 입력한 글과 첨부가 같은 칸에 남는다 · ' + side, async () => {
    const { store, log, input, get, view } = composer();
    const previous = globalThis.matchMedia;
    globalThis.matchMedia = () => ({ matches: true });
    try {
      if (side === 'new') {
        const find = node => node.tag === 'button' && node.dataset.side === 'new' ? node : node.children.map(find).find(Boolean);
        find(page.root).click();
      }
      const field = side === 'new' ? get('newtopic-input') : input;
      const key = side === 'new' ? draftKey('p1') : 't2';
      store.update(state => ({ ...state, topicId: 't2', topics: { ...state.topics, items: [{ ...TOPIC, id: 't2' }] } }));
      log.follow?.('t1');
      field.value = '첫';
      fire(field, 'input', { inputType: 'insertText' });
      fire(field, 'paste', { clipboardData: { files: [new File(['a'], 'a.txt')], getData: () => '' } });
      await new Promise(resolve => setTimeout(resolve, 5));
      assert.equal(store.get().drafts[key]?.text, '첫');
      assert.deepEqual(log.attached, [key, 1]);
      assert.equal(get(side === 'new' ? 'newtopic-input' : 'composer-input'), field);
      assert.equal(field.value, '첫');
    } finally {
      globalThis.matchMedia = previous;
      view.destroy();
    }
  });
}

test('이관 뒤 이전 대화의 전송 실패는 원래 대상으로 재시도한다', async () => {
  const { store, log, get, view } = composer();
  try {
    const send = { id: 'original', topicId: 't1', text: '원본', state: 'sending' };
    store.update(state => ({ ...state, topicId: 't2', sends: [send] }));
    log.follow?.('t1');
    store.update(state => ({ ...state, sends: [{ ...send, state: 'failed', error: { kind: 'network' } }] }));
    await new Promise(resolve => setTimeout(resolve, 5));
    get('outbox-retry').click();
    assert.equal(log.retry, 'original');
  } finally { view.destroy(); }
});

test('이관 전에 실패한 글은 후속 입력칸에 본문을 옮기지 않고 이전 대화임을 표시한다', async () => {
  const { store, log, get, view } = composer();
  try {
    const send = { id: 'failed', topicId: 't1', text: '원본 본문', state: 'failed', error: { kind: 'network' } };
    store.update(state => ({ ...state, sends: [send] }));
    await new Promise(resolve => setTimeout(resolve, 5));
    assert.match(get('outbox-item').textContent, /원본 본문/);
    store.update(state => ({ ...state, topicId: 't2' }));
    log.follow?.('t1');
    assert.match(get('outbox-item').textContent, /이전 대화/);
    assert.doesNotMatch(get('outbox-item').textContent, /원본 본문/);
    store.update(state => ({ ...state, topicId: 't3' }));
    await new Promise(resolve => setTimeout(resolve, 5));
    assert.equal(get('outbox-item'), undefined);
  } finally { view.destroy(); }
});
