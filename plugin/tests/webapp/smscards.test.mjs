// 헤드가 보낼 문자의 확인 카드(계약 6절 **헤드 문자**). 진짜 store·session·api에 말풍선 한 줄을 붙이고 서버와 DOM만 대역으로 채운다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { createApi } from '../../dashboard/webapp/js/api.js';
import { TIMING, errorText } from '../../dashboard/webapp/js/contract.js';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { openSmsSeq, smsView } from '../../dashboard/webapp/js/smscards.js';
import { createStore, waitingCount } from '../../dashboard/webapp/js/store.js';

class FakeNode {
  constructor() { this.childNodes = []; this.parentNode = null; }
  append(...nodes) {
    for (const item of nodes) {
      const node = item instanceof FakeNode ? item : new FakeText(item);
      node.remove();
      node.parentNode = this;
      this.childNodes.push(node);
    }
  }
  remove() {
    if (this.parentNode) this.parentNode.childNodes = this.parentNode.childNodes.filter((node) => node !== this);
    this.parentNode = null;
  }
  replaceWith(node) {
    const { parentNode: parent } = this;
    parent.childNodes[parent.childNodes.indexOf(this)] = node;
    node.parentNode = parent;
    this.parentNode = null;
  }
  replaceChildren(...nodes) { this.childNodes = []; this.append(...nodes); }
  get firstChild() { return this.childNodes[0] ?? null; }
  get lastChild() { return this.childNodes.at(-1) ?? null; }
  get textContent() { return this.childNodes.map((node) => node.textContent).join(''); }
  set textContent(value) { this.replaceChildren(...(value === '' ? [] : [new FakeText(value)])); }
}
class FakeText extends FakeNode {
  constructor(value) { super(); this.data = String(value); }
  get textContent() { return this.data; }
}
class FakeElement extends FakeNode {
  constructor(tag) {
    super();
    Object.assign(this, { nodeName: tag.toUpperCase(), attributes: {}, dataset: {}, listeners: {}, disabled: false, className: '' });
    this.classList = { toggle() {}, add() {}, remove() {} };
  }
  /** 이 시험의 글에는 표가 없다. */
  querySelector() { return null; }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  removeAttribute(name) { delete this.attributes[name]; }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(value) { if (value) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  addEventListener(name, fn) { this.listeners[name] = fn; }
  /** 꺼진 단추는 눌러지지 않는다. */
  click() { if (!this.disabled) this.listeners.click(); }
}
globalThis.Node = FakeNode;
globalThis.document = {
  createElement: (tag) => new FakeElement(tag),
  createTextNode: (value) => new FakeText(value),
  importNode: () => new FakeElement('svg'),
  getElementById: () => ({ content: { querySelector: () => ({}) } }),
};
const { createRow } = await import('../../dashboard/webapp/js/views/chatrow.js');

// ── 도우미 ──

const example = (name) => JSON.parse(readFileSync(new URL(`../../../docs/api-examples/plugin/${name}.json`, import.meta.url), 'utf8'));
const [ASK, ANSWER] = example('messages-list-sms').response.items;
const [CARD] = ANSWER.sms_cards;
const SENT = example('head-sms-card-send-ok').response;
const DENIED = example('head-sms-card-deny-ok').response;
const DONE_TOPIC = SENT.topic;
const TOPIC = { ...DONE_TOPIC, setting_waiting: true };
const PATH = `/head/sms-cards/${CARD.id}`;
const LOCAL = 'https://example.com/api/plugins/hejo_app';
const answerWith = (card, more) => ({ ...ANSWER, sms_cards: [{ ...CARD, ...card }], ...more });

const settle = async () => { for (let i = 0; i < 6; i += 1) await new Promise((resolve) => { setImmediate(resolve); }); };
function deferred() {
  const own = {};
  own.promise = new Promise((resolve, reject) => { Object.assign(own, { resolve, reject }); });
  return own;
}
function* within(node) {
  for (const child of node.childNodes) if (child instanceof FakeElement && !child.hidden) { yield child; yield* within(child); }
}

/** 문자 카드가 기다리는 주제를 연 화면. `on.post`가 카드 요청의 답 [상태, 본문]이고, 던지면 연결이 끊긴 것이다. */
async function setup({ answer = ANSWER, on = {} } = {}) {
  const calls = [];
  const server = { items: [ASK, answer], topic: TOPIC, post: () => [500, {}], messages: null, ...on };
  const page = (list, before = null) => ({ items: list, page: { limit: 30, before, after: null } });
  const routes = [
    [/\/api\/status$/, () => ({ auth_required: true })],
    [/\/api\/auth\/me$/, () => ({ user_id: 'user_example_1', display_name: 'Example User' })],
    [/\/projects$/, () => page([])],
    [/\/projects\/[^/]+$/, () => ({ id: TOPIC.project_id, name: '관제실', kind: 'head', members: [] })],
    [/\/topics$/, () => page([server.topic])],
    [/\/messages$/, (query) => (server.messages ? server.messages(query, page) : page(server.items))],
    [/\/topics\/[^/]+$/, () => server.topic],
    [/\/pending$/, () => ({ items: [], truncated: false, card_topics: server.topic.setting_waiting ? [{ topic_id: TOPIC.id, project_id: TOPIC.project_id }] : [] })],
    [/\/agents$/, () => ({ items: [] })],
    [/\/head$/, () => ({ profile: 'default', project_id: TOPIC.project_id })],
  ];
  const fetch = async (url, { method, body }) => {
    const { pathname, searchParams } = new URL(url);
    calls.push({ method, path: url.replace(LOCAL, ''), body: body && JSON.parse(body) });
    const [status, value] = method === 'POST' ? await server.post() : [200, await routes.find(([pattern]) => pattern.test(pathname))[1](searchParams)];
    return new Response(JSON.stringify(value), { status });
  };
  const store = createStore();
  let stream = null;
  const session = createSession({
    store, api: createApi({ fetch, base: 'https://example.com' }),
    createEventStream: (handlers) => { stream = handlers; return { start() {}, stop() {}, wake() {} }; },
  });
  const toasts = [];
  const row = createRow(ANSWER, {
    store, session, ui: { toast: (text, options) => toasts.push([text, options.tone]) }, now: Date.now, timers: { set() {}, clear() {} },
    window: { matchMedia: () => ({ matches: true }), IntersectionObserver: class { observe() {} disconnect() {} } },
  });
  const env = {
    server, session, store, toasts, row,
    get state() { return store.get(); },
    get answer() { return env.state.chat.items.find(({ id }) => id === ANSWER.id); },
    show(message) {
      const { projects, projectId, smsAnswers } = env.state;
      row.update(message, { projects, projectId, photo: null, buttons: null, isInstagram: false, isLatest: true, isSolo: true, rating: null, deliveries: [], retryable: false, smsAnswers });
    },
    draw() { if (env.answer) env.show(env.answer); },
    async wait() { await settle(); env.draw(); },
    all: (id) => [...within({ childNodes: [row.node] })].filter((node) => node.dataset.testid === id),
    one: (id) => env.all(id)[0] ?? null,
    byClass: (name) => [...within(row.node)].filter((node) => node.className === name).map((node) => node.textContent),
    /** [상태 글, 보이는 단추들] */
    get look() { return [env.one('sms-state').textContent, ['sms-send', 'sms-deny'].flatMap(env.all).map((node) => node.textContent)]; },
    get posts() { return calls.filter(({ method }) => method === 'POST').map(({ path, body }) => [path, body]); },
    get reads() { return calls.filter(({ path }) => path.includes('/messages')).length; },
    async press(id) { env.one(id).click(); env.draw(); await env.wait(); },
    async event(topic) {
      stream.onEvent({ id: null, type: 'topic.updated', data: { topic, previous_status: topic.status, reason: 'status', takeoff: false } });
      await env.wait();
    },
  };
  await session.boot();
  stream.onState('live');
  stream.onReady({ resumed: false });
  await env.wait();
  assert.equal(env.state.topicId, TOPIC.id);
  return env;
}

// ── 표시 ──

test('기다리는 카드에는 받는 사람, 번호, 보낼 글 전체, 덧붙일 말과 단추 둘이 보인다', async () => {
  const text = `첫 줄\n\n  셋째 줄 ${'긴 글 '.repeat(800)}끝`;
  const env = await setup({ answer: answerWith({ text, note: '처음 보내는 번호예요.' }) });
  assert.deepEqual(['sms-name', 'sms-handle', 'sms-text', 'sms-note'].map(env.byClass), [['김하나'], ['+821000000001'], [text], ['처음 보내는 번호예요.']]);
  assert.deepEqual(env.look, ['', ['보내기', '취소']]);
  assert.deepEqual(waitingCount(env.state), { count: 1, isHere: true });
});

test('이름이 번호와 같으면 한 번만, 단체면 대화 이름과 사람 수를 보인다', async () => {
  const env = await setup({ answer: answerWith({ name: CARD.handle }) });
  assert.deepEqual([env.byClass('sms-name'), env.byClass('sms-handle')], [[CARD.handle], []]);
  env.show(answerWith({ name: '가족', handle: '4명', is_group: true }));
  assert.deepEqual([env.byClass('sms-name'), env.byClass('sms-handle')], [['가족'], ['4명']]);
});

test('상태마다 정한 글이 보이고 단추는 기다릴 때만 있다', async () => {
  const env = await setup();
  const texts = {
    waiting: '', sending: '보내는 중', sent: '보냄', denied: '취소함', expired: '시간이 지나 취소됨', stale: '새 카드로 바뀜', failed: '보내지 못함',
    unconfirmed: '보냈는지 확인하지 못함. 메시지 앱에서 확인해 주세요', later: '', constructor: '',
  };
  for (const [state, text] of Object.entries(texts)) {
    env.show(answerWith({ state }));
    assert.deepEqual(env.look, [text, state === 'waiting' ? ['보내기', '취소'] : []], state);
    assert.deepEqual(env.byClass('sms-text'), [CARD.text], state);
  }
});

test('여러 카드는 온 순서로 보이고, 쓰는 중이거나 카드가 없는 답에는 보이지 않는다', async () => {
  const env = await setup();
  const old = { ...CARD, id: 'smc_example_2', state: 'stale' };
  env.show({ ...ANSWER, sms_cards: [old, CARD] });
  assert.deepEqual(env.all('sms-card').map(({ dataset }) => [dataset.cardId, dataset.state]), [[old.id, 'stale'], [CARD.id, 'waiting']]);
  env.show({ ...ANSWER, state: 'streaming' });
  assert.equal(env.one('sms-card'), null);
  env.show({ ...ANSWER, sms_cards: undefined });
  assert.equal(env.one('sms-card'), null);
});

test('이름, 번호, 글, 덧붙일 말의 꺾쇠는 글자로 남는다', async () => {
  const tag = '<img src=x onerror=a()>';
  const env = await setup({ answer: answerWith({ name: tag, handle: `${tag}2`, text: `${tag}**굵게**`, note: tag }) });
  assert.deepEqual(['sms-name', 'sms-handle', 'sms-text', 'sms-note'].map(env.byClass), [[tag], [`${tag}2`], [`${tag}**굵게**`], [tag]]);
  assert.ok(![...within(env.row.node)].some((node) => node.nodeName === 'IMG'));
});

test('글이 [SILENT]뿐이어도 카드는 보이고 그 글자와 복사 단추는 보이지 않는다', async () => {
  const env = await setup({ answer: answerWith({}, { text: '[SILENT]' }) });
  assert.deepEqual([env.row.pieces, env.one('message-text'), env.one('message-copy')], [[], null, null]);
  assert.ok(!env.row.node.textContent.includes('SILENT'));
  assert.deepEqual(env.look, ['', ['보내기', '취소']]);
  env.show(ANSWER);
  assert.equal(env.one('message-text').textContent, ANSWER.text);
  assert.ok(env.one('message-copy'));
});

test('상태가 바뀔 카드는 기다리는 것과 보내는 중인 것이다', () => {
  for (const state of ['waiting', 'sending']) assert.equal(openSmsSeq([ASK, answerWith({ state })]), ANSWER.seq, state);
  for (const state of ['sent', 'denied', 'expired', 'stale', 'failed', 'unconfirmed', 'later']) assert.equal(openSmsSeq([ASK, answerWith({ state })]), Infinity, state);
  assert.deepEqual([smsView(CARD, 'send').status, smsView(CARD, 'deny').status], ['보내는 중', '']);
});

// ── 답하기 ──

test('보내기: 응답의 카드로 바꾸고 내 답 필요에서 뺀다', async () => {
  const env = await setup();
  env.server.post = () => { env.server.topic = DONE_TOPIC; return [200, SENT]; };
  const { reads } = env;
  await env.press('sms-send');
  assert.deepEqual(env.posts, [[PATH, { action: 'send' }]]);
  assert.deepEqual(env.look, ['보냄', []]);
  assert.deepEqual(waitingCount(env.state), { count: 0, isHere: false });
  assert.deepEqual([env.state.smsAnswers, env.toasts, env.reads], [{}, [], reads]);
});

test('취소: 보내는 중이라고 하지 않고 취소함으로 바뀐다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.post = () => held.promise;
  await env.press('sms-deny');
  assert.deepEqual([env.one('sms-state').textContent, env.one('sms-send').disabled, env.one('sms-deny').disabled], ['', true, true]);
  held.resolve([200, DENIED]);
  await env.wait();
  assert.deepEqual([env.posts, env.look], [[[PATH, { action: 'deny' }]], ['취소함', []]]);
});

test('보내는 동안 두 단추를 잠그고, 거듭 눌러도 한 번만 보낸다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.post = () => held.promise;
  const [send, deny] = [env.one('sms-send'), env.one('sms-deny')];
  send.click();
  send.click();                        // 다시 그리기 전이라 아직 켜져 있다
  deny.click();
  await env.wait();
  assert.deepEqual([env.posts.length, send.disabled, deny.disabled, env.one('sms-state').textContent], [1, true, true, '보내는 중']);
  held.resolve([200, SENT]);
  await env.wait();
  assert.deepEqual([env.posts.length, env.look], [1, ['보냄', []]]);
});

test('연결이 끊기면 다시 보내지 않고, 대화를 다시 읽을 때까지 잠갔다가 실제 상태를 보인다', async () => {
  const env = await setup();
  const { reads } = env;
  const held = deferred();
  env.server.post = () => { throw new TypeError('fetch failed'); };
  env.server.messages = async (_query, page) => { await held.promise; return page([ASK, answerWith({ state: 'sent' })]); };
  await env.press('sms-send');
  assert.deepEqual([env.toasts, env.reads], [[[errorText({ kind: 'network' }), 'error']], reads + 1]);
  assert.deepEqual([env.one('sms-send').disabled, env.one('sms-deny').disabled], [true, true]);
  held.resolve();
  await env.wait();
  assert.deepEqual([env.posts.length, env.look, env.state.smsAnswers], [1, ['보냄', []], {}]);
});

test('실패한 뒤 읽은 카드가 아직 기다리면 다시 누를 수 있다', async () => {
  const env = await setup();
  const { status, response } = example('head-sms-card-not-found');
  for (const [post, error] of [[() => [503, { error: { code: 'hermes_unavailable', message: '서버의 글' } }], 'hermes_unavailable'], [() => [status, response], response.error.code]]) {
    const { reads } = env;
    env.server.post = post;
    await env.press('sms-send');
    assert.deepEqual([env.toasts.pop(), env.reads, env.one('sms-send').disabled], [[errorText({ code: error }), 'error'], reads + 1, false]);
  }
  assert.equal(env.posts.length, 2);
});

test('문자 카드는 서버가 도우미를 기다리는 30초보다 오래 기다린다', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const fetch = (_url, { signal }) => new Promise((_resolve, reject) => { signal.addEventListener('abort', () => reject(new DOMException('', 'AbortError'))); });
  let error = null;
  const asking = createApi({ fetch, base: 'https://example.com' }).answerSmsCard(CARD.id, 'send').catch((reason) => { error = reason; });
  t.mock.timers.tick(TIMING.smsMs - 1);
  await Promise.resolve();
  assert.ok(TIMING.smsMs > 30000);
  assert.equal(error, null);
  t.mock.timers.tick(1);
  await asking;
  assert.deepEqual([error.kind, error.code], ['network', 'timeout']);
});

test('주제가 지워졌으면 topic이 null이고 화면에서도 빠진다', async () => {
  const env = await setup();
  env.server.post = () => [200, { ...DENIED, topic: null }];
  env.one('sms-deny').click();
  await settle();
  assert.deepEqual([env.state.topicId, env.state.topics.items, env.state.cardTopicIds], [null, [], []]);
});

test('로그아웃한 뒤에 온 응답은 버린다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.post = () => held.promise;
  env.one('sms-send').click();
  env.server.post = () => [200, {}];
  await env.session.logout();
  const { reads } = env;
  held.resolve([200, SENT]);
  await settle();
  assert.deepEqual([env.state.phase, env.state.smsAnswers, env.toasts, env.reads], ['login', {}, [], reads]);
});

// ── 다시 읽기 ──

test('topic.updated: 기다리거나 보내는 중인 카드가 있을 때만 다시 읽는다', async () => {
  const env = await setup();
  const { reads } = env;
  env.server.items = [ASK, answerWith({ state: 'sending' })];
  await env.event(TOPIC);
  assert.deepEqual([env.reads, env.look], [reads + 1, ['보내는 중', []]]);
  await env.event({ ...TOPIC, id: 'topic_example_41' });
  assert.equal(env.reads, reads + 1, '다른 주제의 소식이다');
  env.server.items = [ASK, answerWith({ state: 'unconfirmed' })];
  await env.event(DONE_TOPIC);
  assert.deepEqual([env.reads, env.look[0]], [reads + 2, '보냈는지 확인하지 못함. 메시지 앱에서 확인해 주세요']);
  await env.event(DONE_TOPIC);
  assert.equal(env.reads, reads + 2, '모두 끝났으면 읽지 않는다');
});

test('먼저 떠난 옛 페이지가 응답보다 늦게 와도 단추가 되살아나지 않는다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.messages = async (_query, page) => { await held.promise; return page([ASK, ANSWER]); };
  await env.event(TOPIC);
  env.server.post = () => [200, SENT];
  await env.press('sms-send');
  held.resolve();
  await env.wait();
  assert.deepEqual(env.look, ['보냄', []]);
});
