import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { createHash } from 'node:crypto';
import assert from 'node:assert/strict';
import { ApiError, createApi } from '../../dashboard/webapp/js/api.js';
import { LIMITS } from '../../dashboard/webapp/js/contract.js';
import { buttonState } from '../../dashboard/webapp/js/customercard.js';
import { createEventStream } from '../../dashboard/webapp/js/events.js';
import { createOutbox } from '../../dashboard/webapp/js/outbox.js';
import { createPush } from '../../dashboard/webapp/js/push.js';
import { createSession, watchVersion } from '../../dashboard/webapp/js/session.js';
import { createSigning } from '../../dashboard/webapp/js/signing.js';
import { answerTopic, createStore } from '../../dashboard/webapp/js/store.js';
import { createUi } from '../../dashboard/webapp/js/ui.js';

const settle = async () => { for (let i = 0; i < 3; i += 1) await new Promise((resolve) => { setImmediate(resolve); }); };
const fail = (kind, code = null) => new ApiError({ kind, code });
const page = (items, { before = null, after = null } = {}) => ({ items, page: { limit: 30, before, after } });
const member = { profile: 'atlas', display_name: 'Atlas', role: null, status: 'STANDBY' };
const project = (id, extra = {}) => ({ id, name: id, kind: 'general', lead_profile: 'atlas', status: 'DEPARTED', topic_count: 1, members: [member], ...extra });
const topic = (id, projectId, no) => ({
  id, project_id: projectId, title: id, flight_no: no, flight_code: `HJ${no}`, status: 'DEPARTED', archived: false, default_recipient: null, pending_count: 0,
});
const message = (topicId, seq, extra = {}) => ({
  id: `${topicId}_${seq}`, topic_id: topicId, seq, author_kind: 'agent', author_profile: 'atlas', text: `글 ${seq}`, state: 'completed',
  created_at: '2026-01-01T00:00:00Z', activities: [], ...extra,
});
const approval = (id, topicId, projectId, extra = {}) => ({ id, kind: 'approval', project_id: projectId, topic_id: topicId, flight_code: 'HJ1', profile: 'atlas', choices: ['allow_once', 'deny'], ...extra });
const rows = (...items) => ({ items, truncated: false });
const at = (minute) => `2026-01-01T00:${String(minute).padStart(2, '0')}:00Z`;
const talked = (id, projectId, minute, extra = {}) => ({ ...topic(id, projectId, Number(id.slice(1))), created_at: at(0), last_message_at: at(minute), origin: null, ...extra });
const pendings = (...items) => ({ items, count: items.length, truncated: false, card_topics: [] });

/** 대역. `on.이름`을 바꾸면 그 호출의 답이 바뀐다. `makeUi`를 주면 확인 창을 대역 대신 그것으로 띄운다. */
function setup(overrides = {}, makeUi = null, storage) {
  const calls = [];
  const on = {
    status: () => ({ auth_required: true }),
    providers: () => ({ providers: [{ name: 'sso', supports_password: false }, { name: 'pw', supports_password: true }] }),
    login: () => ({ ok: true }),
    me: () => ({ user_id: 'user_1', display_name: 'Example User', email: 'user@example.com' }),
    logout: () => undefined,
    projects: () => [project('p1'), project('p2')],
    project: (id) => project(id),
    head: () => ({ profile: '', project_id: null }),
    agents: () => ({ items: [] }),
    topics: (id) => page(id === 'p1' ? [topic('t2', 'p1', 2), topic('t1', 'p1', 1)] : [topic('t9', 'p2', 9)]),
    topic: (id) => topic(id, id === 't9' ? 'p2' : 'p1', Number(id.slice(1))),
    messages: (id) => page([message(id, 1)]),
    pending: () => pendings(),
    recentTopics: () => rows(),
    unreadTopics: () => ({ items: [] }),
    markRead: (id, seq) => ({ topic_id: id, seq }),
    respond: () => ({ state: 'resolved' }),
    renameTopic: (id, title) => ({ ...topic(id, 'p1', Number(id.slice(1))), title }),
    archiveTopic: (id) => ({ ...topic(id, 'p1', Number(id.slice(1))), archived: true }),
    deleteTopic: (id) => ({ id, deleted: true }),
    interrupt: () => ({ interrupted: [] }),
    retryDelivery: () => ({ deliveries: [] }),
    rate: (_id, rating) => ({ rating }),
    ...overrides,
  };
  const api = Object.fromEntries(Object.keys(on).map((name) => [name, async (...args) => {
    calls.push([name, ...args]);
    return on[name](...args);
  }]));
  const streams = [];
  const asked = [];
  const copied = [];
  const clipboard = { writeText: async (text) => { copied.push(text); } };
  const store = createStore();
  const ui = makeUi ? makeUi(store) : {
    /** 확인 창. `agree()`나 `refuse()`로 답한다. */
    confirm: (question) => new Promise((resolve) => { asked.push({ ...question, agree: () => resolve(true), refuse: () => resolve(false) }); }),
    toast: () => {},
  };
  const document = Object.assign(new EventTarget(), { visibilityState: 'visible' });
  const session = createSession({
    api, store, ui,
    window: { document, navigator: { clipboard, locks: storage?.locks }, localStorage: storage },
    createEventStream(handlers) {
      const stream = { handlers, log: [], start() { this.log.push('start'); }, stop() { this.log.push('stop'); }, wake() { this.log.push('wake'); }, lastId: () => null };
      streams.push(stream);
      return stream;
    },
  });
  const env = {
    api, on, calls, store, ui, session, streams, asked, copied, clipboard, document,
    get state() { return store.get(); },
    get stream() { return streams.at(-1); },
    count: (name) => calls.filter((call) => call[0] === name).length,
    emit: (type, data) => env.stream.handlers.onEvent({ id: null, type, data }),
    async live(resumed = false) {
      env.stream.handlers.onState('live');
      env.stream.handlers.onReady({ resumed });
      await settle();
    },
    async ready() {
      await session.boot();
      await env.live();
      return env;
    },
  };
  return env;
}

function deferred() {
  let resolve; let reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}
const delta = (topicId, seq, index, text) => ['message.delta', { topic_id: topicId, message_id: `${topicId}_${seq}`, index, text }];
const created = (item) => ['message.created', { topic_id: item.topic_id, message: item, deliveries: [] }];
const seqs = (env) => env.state.chat.items.map((item) => item.seq);
const range = (id, from, to) => Array.from({ length: to - from + 1 }, (_, i) => message(id, from + i));

test('boot: 막힌 이유를 가르고 다시 부르면 다시 시도한다', async () => {
  const cases = [
    [{ status: () => ({ auth_required: false }) }, 'blocked', 'gate_off'],
    [{ status: () => { throw fail('network'); } }, 'blocked', 'network'],
    [{ projects: () => { throw fail('plugin_off'); } }, 'blocked', 'plugin_off'],
    [{ me: () => { throw fail('server'); } }, 'blocked', 'server'],
    [{ me: () => { throw fail('unauthorized'); } }, 'login', null],
  ];
  for (const [overrides, phase, reason] of cases) {
    const env = setup(overrides);
    await env.session.boot();
    assert.deepEqual([env.state.phase, env.state.blockedReason], [phase, reason]);
    assert.equal(env.streams.length, 0);
  }
  const env = setup({ status: () => { throw fail('network'); } });
  await env.session.boot();
  env.on.status = () => ({ auth_required: true });
  await Promise.all([env.session.boot(), env.session.boot()]);
  assert.deepEqual([env.state.phase, env.state.blockedReason, env.streams.length], ['ready', null, 1]);
});

test('첫 바이트 뒤에 읽고 첫 프로젝트의 첫 주제를 연다', async () => {
  const env = setup();
  await env.session.boot();
  assert.equal(env.count('pending') + env.count('topics'), 0);
  await env.live();
  assert.deepEqual([env.state.projectId, env.state.topicId, seqs(env)], ['p1', 't2', [1]]);
  assert.deepEqual(env.state.topics.items.map((item) => item.id), ['t2', 't1']);
});

test('헤드는 맨 앞에 두고, 미지정이거나 실패해도 일반 프로젝트는 동작한다 (AC10)', async () => {
  const head = project('ph', { kind: 'head' });
  const good = await setup({ head: () => ({ profile: 'atlas', project_id: 'ph' }), project: () => head }).ready();
  assert.deepEqual([good.state.projects.map((item) => item.id), good.state.head], [['ph', 'p1', 'p2'], { state: 'ready', profile: 'atlas', projectId: 'ph' }]);
  for (const [answer, state] of [[() => ({ profile: '', project_id: null }), 'missing'], [() => { throw fail('server'); }, 'error']]) {
    const env = await setup({ head: answer }).ready();
    assert.deepEqual([env.state.projects.map((item) => item.id), env.state.head, env.state.projectId], [['p1', 'p2'], { state, profile: null, projectId: null }, 'p1']);
    await env.session.selectTopic('t1');
    assert.deepEqual(seqs(env), [1]);
  }
});

test('빠르게 주제를 바꾸면 늦은 응답을 버리고, 새 주제의 이벤트는 잃지 않는다', async () => {
  const waits = { t1: deferred(), t2: deferred() };
  const env = await setup({ messages: (id) => waits[id].promise }).ready();
  env.session.selectTopic('t1');
  env.session.selectTopic('t2');
  env.emit(...created(message('t2', 2, { state: 'streaming', text: '' })));
  env.emit(...delta('t2', 2, 0, '안녕'));
  waits.t2.resolve(page([message('t2', 1)]));
  await settle();
  waits.t1.resolve(page([message('t1', 7)]));
  await settle();
  assert.deepEqual(env.state.chat.items.map((item) => item.text), ['글 1', '안녕']);
  assert.deepEqual([env.state.topicId, env.state.chat.loading], ['t2', false]);
});

test('다른 프로젝트의 대기 주제를 열면 프로젝트를 맞춘다', async () => {
  const env = await setup({ pending: () => pendings(approval('pnd', 't9', 'p2')) }).ready();
  await env.session.selectTopic('t9');
  assert.deepEqual([env.state.projectId, env.state.topicId, env.state.topics.items.map((item) => item.id)], ['p2', 't9', ['t9']]);
});

test('알림이 가리킨 맡긴 대화를 열면 그 프로젝트로 옮긴다 (AC-10)', async () => {
  const origin = { topic_id: 't9', project_id: 'p2', message_id: 't9_1' };
  const env = await setup({ pending: () => pendings(approval('pnd', 't1', 'p1', { origin })) }).ready();
  assert.equal(env.state.projectId, 'p1');
  const opened = env.session.openFromLink({ topicId: 't9' });
  assert.deepEqual([env.state.topicId, env.state.projectId], ['t9', 'p2'], '주제를 따로 읽기 전에 대기로 안다');
  await opened;
  assert.deepEqual([env.state.projectId, env.state.topicId, env.state.pending.length], ['p2', 't9', 1]);
});

test('맡긴 대화를 지운 뒤에는 늦게 온 대기도 직원 주제의 것이다', async () => {
  const waiting = approval('pnd', 't9', 'p2', { origin: { topic_id: 't2', project_id: 'p1', message_id: 't2_1' } });
  const env = await setup({ pending: () => pendings(waiting) }).ready();
  await env.session.deleteTopic('t2');
  const targets = () => env.state.pending.map((item) => [item.id, answerTopic(item).topicId]);
  assert.deepEqual(targets(), [['pnd', 't9']]);
  env.emit('approval.requested', { pending: { ...waiting, id: 'late' } });
  assert.deepEqual(targets(), [['pnd', 't9'], ['late', 't9']]);
  await env.live(true);
  assert.deepEqual(targets(), [['pnd', 't9']]);
});

test('프로젝트를 바꾸면 그 프로젝트의 첫 주제를 열고, 열린 주제와 프로젝트는 늘 맞는다 (AC3)', async () => {
  const env = await setup().ready();
  await env.session.selectTopic('t1');
  env.store.update((state) => ({ ...state, sheet: { name: 'project', arg: null } }));
  const moved = env.session.selectProject('p2');
  // 새 목록이 오기 전에 앞 프로젝트의 대화가 남아 있지 않다.
  assert.deepEqual([env.state.projectId, env.state.topicId, env.state.chat.items, env.state.topics.items, env.state.topics.loading], ['p2', null, [], [], true]);
  await moved;
  assert.deepEqual([env.state.topicId, env.state.chat.items[0].topic_id, env.state.sheet.name], ['t9', 't9', 'project']);
  await env.session.selectProject('p1');
  assert.deepEqual([env.state.projectId, env.state.topicId, env.state.topics.items.map((item) => item.id)], ['p1', 't2', ['t2', 't1']]);
});

test('주제가 하나도 없으면 topicId는 null이고, 생기면 연다', async () => {
  const env = await setup({ topics: () => page([]) }).ready();
  assert.deepEqual([env.state.projectId, env.state.topicId, env.state.chat.loading, env.state.topics.complete], ['p1', null, false, true]);
  env.emit('topic.updated', { topic: topic('t3', 'p1', 3), previous_status: null, reason: 'created' });
  await settle();
  assert.deepEqual([env.state.topicId, seqs(env)], ['t3', [1]]);
});

test('이미 고른 프로젝트를 다시 고르면 열린 주제를 두고 목록만 다시 읽는다', async () => {
  const env = await setup().ready();
  await env.session.selectTopic('t1');
  const { chat } = env.state;
  env.on.topics = () => page([topic('t3', 'p1', 3), topic('t1', 'p1', 1)]);
  await env.session.selectProject('p1');
  assert.deepEqual([env.state.topicId, env.state.topics.items.map((item) => item.id)], ['t1', ['t3', 't1']]);
  assert.equal(env.state.chat, chat);
});

test('지워진 주제를 열면 오류를 돌려주고 첫 주제로 간다. 하나도 남지 않으면 null이다', async () => {
  const gone = () => { throw fail('not_found', 'topic_not_found'); };
  const env = await setup({ messages: (id) => (id === 't1' ? gone() : page([message(id, 1)])) }).ready();
  const { ok, error } = await env.session.selectTopic('t1');
  assert.deepEqual([ok, error, env.state.chat.loading], [false, { kind: 'not_found', code: 'topic_not_found' }, false]);
  await settle();
  assert.deepEqual([env.state.topicId, seqs(env), env.state.topics.items.map((item) => item.id)], ['t2', [1], ['t2']]);
  assert.deepEqual(await env.session.selectTopic('t1'), { ok: false, error: { kind: 'not_found', code: 'topic_not_found' } });
  assert.equal(env.state.topicId, 't2');

  const none = await setup({ messages: gone, topic: gone }).ready();
  assert.deepEqual([none.state.topicId, none.state.topics.items, none.state.chat.items, none.state.chat.loading], [null, [], [], false]);
});

test('번호가 건너뛴 조각은 최신 페이지를 한 번에 하나씩 다시 읽어 맞춘다', async () => {
  const env = await setup({ messages: () => page([message('t1', 1, { state: 'streaming', text: '' })]) }).ready();
  await env.session.selectTopic('t1');
  const wait = deferred();
  env.on.messages = () => wait.promise;
  const before = env.count('messages');
  env.emit(...delta('t1', 1, 0, '가'));
  env.emit(...delta('t1', 1, 2, '다'));
  env.emit(...delta('t1', 1, 4, '마'));
  assert.equal(env.count('messages'), before + 1);
  env.on.messages = () => page([message('t1', 1, { state: 'streaming', text: '가나다라마' })]);
  wait.resolve(page([message('t1', 1, { state: 'streaming', text: '가나다' })]));
  await settle();
  assert.equal(env.count('messages'), before + 2);
  assert.equal(env.state.chat.items[0].text, '가나다라마');
});

test('이어받은 뒤에는 열린 대화와 대기를 다시 읽어 멈춘 답을 맞춘다 (AC3)', async () => {
  const env = await setup({ messages: () => page([message('t1', 1, { state: 'streaming', text: '가' })]) }).ready();
  await env.session.selectTopic('t1');
  const topics = env.count('topics');
  env.on.messages = () => page([message('t1', 1, { state: 'streaming', text: '가나다' })]);
  env.on.pending = () => pendings(approval('pnd', 't1', 'p1'));
  env.stream.handlers.onReady({ resumed: true });
  env.emit(...delta('t1', 1, 2, '다'));
  env.emit(...delta('t1', 1, 3, '라'));
  assert.equal(env.state.chat.items[0].text, '가');
  await settle();
  assert.equal(env.state.chat.items[0].text, '가나다라');
  assert.equal(env.state.pending.length, 1);
  assert.equal(env.count('topics'), topics + 1, '삭제는 이벤트로 오지 않아 목록도 다시 읽는다');
});

for (const state of ['streaming', 'completed']) {
  test(`재연결 때 앞 답이 페이지 밖이면 두 구간을 함께 읽는다 (${state})`, async () => {
    const old = message('t1', 2, { delivery_id: 'd', text: '앞부분', state: 'streaming' });
    const part = { ...old, id: 'part', reply_part: true, state: 'completed' };
    const next = { ...old, seq: 32, text: '뒤', state };
    const middle = range('t1', 3, 31);
    const env = await setup({ messages: () => page([old, ...middle]) }).ready();
    await env.session.selectTopic('t1');
    const older = deferred();
    env.on.messages = (_, { before }) => before ? older.promise : page([...middle, next], { before: 'c3' });
    const reads = env.count('messages');
    await env.live(true);
    assert.equal(env.count('messages') - reads, 2);
    const texts = () => env.state.chat.items.filter(m => m.delivery_id === 'd').map(m => m.text);
    assert.deepEqual(texts(), ['앞부분']);
    older.resolve(page([part]));
    await settle();
    assert.deepEqual(texts(), ['앞부분', '뒤']);
    env.emit(...created(part));
    assert.deepEqual(texts(), ['앞부분', '뒤']);
  });
}

test('410 뒤 분리 신호가 먼저 오면 앞 답까지 다시 읽은 뒤 한꺼번에 교체한다', async () => {
  const old = message('t1', 2, { delivery_id: 'd', text: '앞부분', state: 'streaming' });
  const part = { ...old, id: 'part', reply_part: true, state: 'completed' };
  const next = { ...old, seq: 32, text: '뒤' };
  const middle = range('t1', 3, 31);
  const env = await setup({ messages: () => page([message('t1', 1), old, ...middle]) }).ready();
  await env.session.selectTopic('t1');
  const latest = deferred(), older = deferred();
  env.on.messages = (_, { before }) => before ? older.promise : latest.promise;
  env.stream.handlers.onReady({ resumed: false });
  env.stream.handlers.onReset();
  await settle();
  env.emit(...created(part));
  env.emit('message.completed', { topic_id: 't1', message: { ...next, text: '' } });
  env.emit(...delta('t1', 2, 0, '뒤'));
  const texts = () => env.state.chat.items.filter(m => m.delivery_id === 'd').map(m => m.text);
  assert.deepEqual(texts(), ['앞부분', '뒤']);
  latest.resolve(page([...middle, next], { before: 'c3' }));
  await settle();
  assert.deepEqual(texts(), ['앞부분', '뒤']);
  older.resolve(page([part])); // 서버에서 지워진 1번은 남기지 않는다.
  await settle();
  assert.deepEqual(texts(), ['앞부분', '뒤']);
  assert.equal(seqs(env)[0], 2);
  assert.equal(env.state.chat.before, null);
});

test('끊긴 동안의 빈틈은 이전 페이지로 메우고, 너무 크면 교체한다', async () => {
  const env = await setup({ messages: (id) => page(range(id, 1, 3)) }).ready();
  await env.session.selectTopic('t1');
  env.on.messages = (id, { before }) => (before ? page(range(id, 2, 5), { before: 'c2' }) : page(range(id, 6, 8), { before: 'c6' }));
  await env.live(true);
  assert.deepEqual([seqs(env), env.state.chat.before], [[1, 2, 3, 4, 5, 6, 7, 8], null]);

  env.on.messages = (id, { before }) => {
    const first = before ? Number(before.slice(1)) - 2 : 100;
    return page(range(id, first, first + 1), { before: `c${first}` });
  };
  await env.live(true);
  assert.deepEqual([seqs(env), env.state.chat.before], [[94, 95, 96, 97, 98, 99, 100, 101], 'c94']);
});

const steered = (item, moved, clientId) => ['message.created', {
  topic_id: item.topic_id, message: item, deliveries: [], ...(moved && { moved }), ...(clientId && { client_message_id: clientId }),
}];
const idsOf = (env) => env.state.chat.items.map((item) => item.id);

test('이동으로 빈 번호 때문에 이전 글을 버리거나 다시 읽기를 되풀이하지 않는다', async () => {
  // 답 10이 40으로 옮겨져 최신 페이지는 11에서 시작한다.
  const answer = (seq) => message('t1', seq, { id: 'answer', state: 'streaming', text: '가' });
  const before40 = [...range('t1', 1, 9), answer(10), ...range('t1', 11, 38)];
  const env = await setup({ messages: () => page(before40, { before: 'c1' }) }).ready();
  await env.session.selectTopic('t1');
  const latest = [...range('t1', 11, 39), answer(40)];
  env.on.messages = (id, { before }) => (before ? page(range(id, 1, 9), { before: 'c1' }) : page(latest, { before: 'c11' }));
  let reads = env.count('messages');
  env.emit(...steered(message('t1', 39, { author_kind: 'user' }), [{ message_id: 'answer', seq: 40 }]));
  await settle();
  assert.equal(env.count('messages'), reads);
  await env.live(true);
  assert.deepEqual([env.count('messages'), seqs(env).length, seqs(env)[0], idsOf(env).at(-1), env.state.chat.before], [reads + 1, 39, 1, 'answer', 'c1']);

  // 이동을 모른 채 9까지만 가졌으면 빠진 글과 구분할 수 없어 이전 쪽을 한 번 더 읽고 잇는다.
  const other = await setup({ messages: () => page(range('t1', 1, 9), { before: 'c1' }) }).ready();
  await other.session.selectTopic('t1');
  other.on.messages = env.on.messages;
  reads = other.count('messages');
  await other.live(true);
  assert.deepEqual([other.count('messages'), seqs(other).length, other.state.chat.before], [reads + 2, 39, 'c1']);
});

test('페이지를 읽는 중에 끼워 넣어도 늦은 응답이 순서를 되돌리지 않는다', async () => {
  const first = message('t1', 1, { author_kind: 'user' });
  const answer = (seq) => message('t1', seq, { id: 't1_2', state: 'streaming', text: '' });
  for (const opened of [true, false]) {
    const wait = deferred();
    const env = await setup({ messages: () => page([first, answer(2)]) }).ready();
    if (opened) await env.session.selectTopic('t1');
    env.on.messages = () => wait.promise;
    if (opened) env.session.reload(); else env.session.selectTopic('t1');
    env.emit(...steered(message('t1', 3, { author_kind: 'user' }), [{ message_id: 't1_2', seq: 4 }]));
    env.emit(...delta('t1', 2, 0, '이어진 답'));
    const reads = env.count('messages');
    wait.resolve(page([first, answer(2)]));
    await settle();
    assert.deepEqual([idsOf(env), seqs(env), env.state.chat.items[2].text], [['t1_1', 't1_3', 't1_2'], [1, 3, 4], '이어진 답'], `opened ${opened}`);
    assert.equal(env.count('messages'), reads);
  }
});

test('보낸 글의 응답과 이벤트는 어느 쪽이 먼저 와도 대화와 대기 글이 같다', async () => {
  for (const order of [['response', 'event'], ['event', 'response']]) {
    const waits = [];
    const env = await setup({
      messages: () => page([message('t1', 1, { author_kind: 'user' }), message('t1', 2, { state: 'streaming', text: '' })]),
      send: () => { waits.push(deferred()); return waits.at(-1).promise; },
    }).ready();
    await env.session.selectTopic('t1');
    let count = 0;
    const outbox = createOutbox({ api: env.api, store: env.store, session: env.session, now: () => 0, newId: () => `c${(count += 1)}`, onUnauthorized() {}, onSent() {} });
    outbox.send('t1', { text: '같은 글', to: [] });
    outbox.send('t1', { text: '같은 글', to: [] });
    const sent = message('t1', 3, { author_kind: 'user', text: '같은 글' });
    const moved = [{ message_id: 't1_2', seq: 4 }];
    const steps = {
      event: () => env.emit(...steered(sent, moved, 'c1')),
      response: () => waits[0].resolve({ message: sent, deliveries: [], moved }),
    };
    for (const step of order) { steps[step](); await settle(); }
    assert.deepEqual(idsOf(env), ['t1_1', 't1_3', 't1_2'], order[0]);
    assert.deepEqual(env.state.sends.map((item) => [item.id, item.maybeDelivered]), [['c2', false]], order[0]);
  }
});

test('onReset은 한 번의 읽기로 교체하고, 새 응답 전까지 내용을 둔다', async () => {
  const env = await setup({ messages: (id) => page(range(id, 1, 3)) }).ready();
  await env.session.selectTopic('t1');
  const wait = deferred();
  env.on.messages = () => wait.promise;
  const before = env.count('messages');
  env.stream.handlers.onReady({ resumed: false });
  env.stream.handlers.onReset();
  await settle();
  assert.deepEqual([env.count('messages'), seqs(env)], [before + 1, [1, 2, 3]]);
  env.emit(...created(message('t1', 5)));
  wait.resolve(page([message('t1', 4)], { before: 'c4' }));
  await settle();
  assert.deepEqual([seqs(env), env.state.chat.before], [[4, 5], 'c4']);
});

test('요청 중에 온 대기·주제 이벤트를 뒤늦은 응답이 되돌리지 않는다', async () => {
  const env = await setup({ pending: () => pendings(approval('old', 't1', 'p1')) }).ready();
  const waits = { pending: deferred(), topics: deferred() };
  env.on.pending = () => waits.pending.promise;
  env.on.topics = () => waits.topics.promise;
  await env.live(false);
  env.emit('approval.resolved', { pending_id: 'old' });
  env.emit('approval.requested', { pending: approval('new', 't1', 'p1') });
  env.emit('topic.updated', { topic: { ...topic('t1', 'p1', 1), title: '새 제목' }, previous_status: 'DEPARTED', reason: 'renamed' });
  waits.pending.resolve(pendings(approval('old', 't1', 'p1')));
  waits.topics.resolve(page([topic('t1', 'p1', 1)]));
  await settle();
  assert.deepEqual(env.state.pending.map((item) => item.id), ['new']);
  assert.deepEqual(env.state.topics.items.map((item) => item.title), ['새 제목']);
});

test('이전 페이지를 붙이고, 커서가 만료되면 최신 페이지로 바꾼다', async () => {
  const env = await setup({ messages: (id) => page(range(id, 5, 6), { before: 'c5' }) }).ready();
  await env.session.selectTopic('t1');
  env.on.messages = (id) => page(range(id, 3, 4), { before: 'c3' });
  await env.session.loadOlder();
  assert.deepEqual([seqs(env), env.state.chat.before], [[3, 4, 5, 6], 'c3']);
  env.on.messages = (id, { before }) => {
    if (before) throw fail('expired', 'cursor_expired');
    return page(range(id, 6, 7), { before: 'c6' });
  };
  await env.session.loadOlder();
  assert.deepEqual([seqs(env), env.state.chat.before, env.state.chat.loadingOlder, env.state.chat.error], [[6, 7], 'c6', false, null]);
});

async function expiredEnv() {
  const env = await setup().ready();
  await env.session.selectTopic('t1');
  env.session.setDraft('t1', { text: '쓰던 글', to: ['atlas'] });
  env.on.messages = () => { throw fail('unauthorized'); };
  await env.session.reload();
  return env;
}

test('만료되면 화면과 쓰던 글을 두고, 같은 계정이면 스트림을 이어 간다 (AC5)', async () => {
  const env = await expiredEnv();
  assert.deepEqual([env.state.phase, env.state.expired, env.state.chat.error], ['ready', true, null]);
  assert.deepEqual([seqs(env), env.state.drafts.t1.text], [[1], '쓰던 글']);
  assert.equal(env.stream.log.at(-1), 'stop');
  let lives = 0;
  env.session.onLive(() => { lives += 1; });
  env.on.messages = (id) => page(range(id, 1, 2));
  await env.session.login({ username: 'user@example.com', password: 'pw' });
  assert.deepEqual(env.calls.find((call) => call[0] === 'login'), ['login', { provider: 'pw', username: 'user@example.com', password: 'pw' }]);
  assert.deepEqual([env.state.expired, env.streams.length, env.stream.log.at(-1), lives], [false, 1, 'start', 0]);
  await env.live(true);
  assert.deepEqual([seqs(env), env.state.drafts.t1.text, lives], [[1, 2], '쓰던 글', 1]);
});

test('다른 계정으로 로그인하면 모두 버리고 새 스트림으로 시작한다 (AC5)', async () => {
  const env = await expiredEnv();
  const { epoch } = env.state;
  env.on.me = () => ({ user_id: 'user_2', display_name: 'Other' });
  await env.session.login({ username: 'a', password: 'b' });
  assert.deepEqual([env.state.user.user_id, env.state.topicId, env.state.drafts, env.state.expired], ['user_2', null, {}, false]);
  assert.deepEqual([env.state.epoch, env.streams.length], [epoch + 1, 2]);
});

test('로그인 실패는 던지고 상태를 그대로 둔다', async () => {
  const env = await expiredEnv();
  env.on.login = () => { throw fail('invalid', 'invalid_credentials'); };
  await assert.rejects(env.session.login({ username: 'a', password: 'b' }), { code: 'invalid_credentials' });
  assert.deepEqual([env.state.expired, env.state.drafts.t1.text], [true, '쓰던 글']);
});

test('로그아웃은 먼저 비우고, 늦은 응답과 이벤트는 되살리지 못한다 (R10)', async () => {
  const env = await setup({ pending: () => pendings(approval('pnd', 't1', 'p1')) }).ready();
  const waits = { messages: deferred(), respond: deferred(), logout: deferred() };
  for (const name of Object.keys(waits)) env.on[name] = () => waits[name].promise;
  env.session.selectTopic('t1');
  env.session.respond('pnd', { choice: 'deny' });
  const old = env.stream;
  const leaving = env.session.logout();
  const cleared = env.state;
  assert.deepEqual([cleared.phase, cleared.epoch, cleared.topicId, cleared.projects, cleared.pending, old.log.at(-1)], ['login', 1, null, [], [], 'stop']);
  waits.messages.resolve(page([message('t1', 1)]));
  waits.respond.reject(fail('conflict', 'already_resolved'));
  old.handlers.onEvent({ type: 'approval.requested', data: { pending: approval('late', 't1', 'p1') } });
  old.handlers.onReady({ resumed: true });
  old.handlers.onState('live');
  await settle();
  assert.equal(env.state, cleared);
  waits.logout.reject(fail('network'));
  await leaving;
  assert.equal(env.state.logoutUnconfirmed, true);
  env.on.logout = () => undefined;
  await env.session.logout();
  assert.equal(env.state.logoutUnconfirmed, false);
});

async function respondEnv(respond) {
  const env = await setup({ pending: () => pendings(approval('pnd', 't1', 'p1')), respond }).ready();
  await env.session.selectTopic('t1');
  return env;
}
const cards = (env) => [env.state.pending.map((item) => item.id), env.state.responding, env.state.notices];

test('응답은 한 번만 보내고 성공하면 카드를 조용히 닫는다', async () => {
  const wait = deferred();
  const env = await respondEnv(() => wait.promise);
  const first = env.session.respond('pnd', { choice: 'deny' });
  env.session.respond('pnd', { choice: 'allow_once' });
  await settle();
  assert.deepEqual([env.count('respond'), env.state.responding], [1, { pnd: true }]);
  wait.resolve({ state: 'resolved' });
  await first;
  assert.deepEqual(cards(env), [[], {}, {}]);
});

test('다른 기기가 먼저 답했으면 카드를 닫고 알린다 (AC12)', async () => {
  const env = await respondEnv(() => { throw fail('conflict', 'already_resolved'); });
  await env.session.respond('pnd', { choice: 'deny' });
  assert.deepEqual(cards(env), [[], {}, { pnd: '이미 처리됐어요.' }]);
  env.session.dismissNotice('pnd');
  assert.deepEqual(env.state.notices, {});
});

test('누르지 않은 카드가 다른 곳에서 처리되면 알리지 않는다', async () => {
  const env = await respondEnv();
  env.emit('approval.resolved', { pending_id: 'pnd' });
  assert.deepEqual(cards(env), [[], {}, {}]);
});

test('응답을 잃으면 다시 보내지 않고 대기 목록으로 확인한다', async () => {
  const lost = () => { throw fail('network'); };
  const kept = await respondEnv(lost);
  await kept.session.respond('pnd', { choice: 'deny' });
  assert.deepEqual(cards(kept), [['pnd'], {}, { pnd: '응답이 전달되지 않았어요. 확인하고 다시 눌러 주세요.' }]);

  const done = await respondEnv(lost);
  done.on.pending = () => pendings();
  await done.session.respond('pnd', { choice: 'deny' });
  assert.deepEqual(cards(done), [[], {}, { pnd: '전달됐는지 확인했어요. 이미 처리됐어요.' }]);
  assert.deepEqual([kept.count('respond'), done.count('respond')], [1, 1]);

  const offline = await respondEnv(lost);
  offline.on.pending = lost;
  await offline.session.respond('pnd', { choice: 'deny' });
  assert.deepEqual(cards(offline), [['pnd'], {}, { pnd: '전달됐는지 확인하지 못했어요. 연결되면 다시 확인할게요.' }]);
  offline.on.pending = () => pendings();
  await offline.live(true);
  assert.deepEqual(cards(offline), [[], {}, { pnd: '전달됐는지 확인했어요. 이미 처리됐어요.' }]);
});

const art = (id, version = 1) => ({ id, version, title: `제목 ${id}`, kind: 'document' });
const content = (id, version) => ({ artifact_id: id, version, kind: 'document', content: `${id} ${version}판` });

test('결과물: 그 판을 읽고, 닫거나 다른 것을 연 뒤에 온 응답은 버린다', async () => {
  const waits = [];
  const env = await setup({ artifact: () => { waits.push(deferred()); return waits.at(-1).promise; } }).ready();
  const seen = () => [env.state.artifact?.id, env.state.artifact?.content?.content];
  await env.session.selectTopic('t1');
  env.session.openArtifact(art('a', 2));
  assert.deepEqual([env.calls.at(-1), seen()], [['artifact', 'a', 2], ['a', undefined]]);
  env.session.openArtifact(art('b'));
  waits[1].resolve(content('b', 1));
  await settle();
  waits[0].resolve(content('a', 2));
  await settle();
  assert.deepEqual(seen(), ['b', 'b 1판']);

  env.session.openArtifact(art('c'));
  env.session.closeArtifact();
  waits[2].resolve(content('c', 1));
  await settle();
  assert.equal(env.state.artifact, null);
});

test('결과물: 주제를 바꾸거나 로그아웃하거나 다른 계정이 들어오면 버리고, 늦은 응답도 되살리지 못한다', async () => {
  const leave = {
    topic: (env) => env.session.selectTopic('t2'),
    logout: (env) => env.session.logout(),
    user: async (env) => {
      env.session.onUnauthorized();
      env.on.me = () => ({ user_id: 'user_2', display_name: 'Other User' });
      await env.session.login({ username: 'u', password: 'p' });
    },
  };
  for (const [name, go] of Object.entries(leave)) {
    for (const loaded of [true, false]) {
      const wait = deferred();
      const env = await setup({ artifact: () => wait.promise }).ready();
      await env.session.selectTopic('t1');
      env.session.openArtifact(art('a'));
      if (loaded) { wait.resolve(content('a', 1)); await settle(); }
      await go(env);
      assert.equal(env.state.artifact, null, name);
      wait.resolve(content('a', 1));
      await settle();
      assert.equal(env.state.artifact, null, name);
    }
  }
});

test('결과물: 실패를 남기고, 만료는 로그인 창을 띄운 뒤 같은 계정이면 이어서 읽는다', async () => {
  const env = await setup({ artifact: () => { throw fail('not_found', 'artifact_version_not_found'); } }).ready();
  await env.session.openArtifact(art('a', 9));
  assert.deepEqual(env.state.artifact.error, { kind: 'not_found', code: 'artifact_version_not_found' });
  assert.equal(env.state.expired, false);

  env.on.artifact = () => { throw fail('unauthorized'); };
  await env.session.openArtifact(env.state.artifact);
  assert.deepEqual([env.state.expired, env.state.artifact.id], [true, 'a']);
  env.on.artifact = content;
  await env.session.login({ username: 'u', password: 'p' });
  await settle();
  assert.deepEqual([env.state.expired, env.state.artifact.error, env.state.artifact.content.content], [false, null, 'a 9판']);
});

test('파일 사본: 한 번에 하나만 받고, 보기가 바뀌었으면 넘기지 않는다', async () => {
  let wait = deferred();
  const env = await setup({ artifact: content, artifactFile: () => wait.promise }).ready();
  await env.session.openArtifact(art('f', 3));
  const first = env.session.readArtifactFile();
  assert.deepEqual([env.state.artifact.saving, await env.session.readArtifactFile()], [true, null]);
  wait.resolve({ name: 'a.csv' });
  assert.deepEqual(await first, { name: 'a.csv' });
  assert.deepEqual(env.calls.filter(([name]) => name === 'artifactFile'), [['artifactFile', 'f', 3]]);
  assert.deepEqual([env.state.artifact.saving, env.state.artifact.saveError], [false, null]);

  for (const leave of [() => env.session.closeArtifact(), () => env.session.openArtifact(art('g')), () => env.session.logout()]) {
    wait = deferred();
    await env.session.openArtifact(art('f', 3));
    const late = env.session.readArtifactFile();
    await leave();
    wait.resolve({ name: 'late.csv' });
    assert.equal(await late, null);
    assert.notEqual(env.state.artifact?.id, 'f');
  }
});

test('파일 사본: 실패는 읽은 내용을 남긴 채 알린다', async () => {
  const env = await setup({ artifact: content, artifactFile: () => { throw fail('network'); } }).ready();
  await env.session.openArtifact(art('f'));
  assert.equal(await env.session.readArtifactFile(), null);
  assert.deepEqual([env.state.artifact.saveError.kind, env.state.artifact.saving, env.state.artifact.content.content], ['network', false, 'f 1판']);
});

test('onLive는 다시 읽기가 끝난 뒤 부르고 해제할 수 있다', async () => {
  const wait = deferred();
  const env = setup({ pending: () => wait.promise });
  let lives = 0;
  const off = env.session.onLive(() => { lives += 1; });
  await env.ready();
  assert.equal(lives, 0);
  wait.resolve(pendings());
  await settle();
  assert.equal(lives, 1);
  off();
  await env.live(true);
  assert.equal(lives, 1);
});

// ---- 헤드 ----

const HEAD = { profile: 'atlas', project_id: 'ph' };
const headProject = (extra) => project('ph', { kind: 'head', ...extra });
const withHead = (overrides = {}, storage) => setup({
  head: () => HEAD,
  project: (id) => (id === 'ph' ? headProject() : project(id)),
  topics: (id) => page(id === 'ph' ? [topic('t6', 'ph', 6), topic('t5', 'ph', 5)] : [topic('t2', 'p1', 2), topic('t1', 'p1', 1)]),
  ...overrides,
}, null, storage);

test('헤드 프로젝트의 첫 주제로 시작하고 직원 사진의 판을 읽는다 (AC3)', async () => {
  const env = await withHead({ agents: () => ({ items: [{ profile: 'atlas', avatar_version: 'v1' }, { profile: 'mira', avatar_version: null }] }) }).ready();
  assert.deepEqual([env.state.projectId, env.state.topicId, seqs(env)], ['ph', 't6', [1]]);
  assert.deepEqual(env.state.photos, { atlas: 'v1', mira: null });
  assert.deepEqual([env.count('project'), env.count('topics')], [1, 1]);
  const { photos } = env.state;
  await env.session.reload();
  await settle();
  assert.equal(env.state.photos, photos);
});

test('헤드는 이어받을 때와 화면이 다시 보일 때 다시 읽고, 그동안 알던 값을 둔다', async () => {
  const env = await withHead().ready();
  const { head } = env.state;
  const heads = () => env.count('head');
  const wait = deferred();
  env.on.head = () => wait.promise;
  const before = heads();
  env.session.wake();
  env.session.wake();
  assert.deepEqual([heads(), env.state.head], [before + 1, head]);
  wait.reject(fail('network'));
  await settle();
  assert.equal(env.state.head, head);

  env.on.head = () => ({ profile: 'mira', project_id: 'ph' });
  env.on.project = () => headProject({ lead_profile: 'mira' });
  await env.live(true);
  assert.deepEqual([heads(), env.state.head.profile, env.state.projects[0].lead_profile], [before + 2, 'mira', 'mira']);
  assert.equal(env.state.topicId, 't6');
  env.on.head = () => ({ profile: '', project_id: 'ph' });
  assert.deepEqual(await env.session.refreshHead(), { state: 'missing', profile: null, projectId: 'ph' });
});

test('겹친 헤드 읽기는 먼저 보낸 요청의 늦은 답이 새 답을 되돌리지 않는다', async () => {
  const env = await withHead().ready();
  const waits = [deferred(), deferred()];
  let at = 0;
  env.on.head = () => waits[at++].promise;
  const old = env.session.refreshHead();
  const fresh = env.session.refreshHead();
  waits[1].resolve({ profile: 'mira', project_id: 'ph' });
  assert.equal((await fresh).profile, 'mira');
  waits[0].resolve(HEAD);
  assert.equal((await old).profile, 'mira');
});

test('보던 프로젝트가 지워지면 시작 프로젝트로 가고, 목록에 없을 뿐이면 그대로 둔다', async () => {
  const env = await withHead().ready();
  await env.session.selectProject('p1');
  env.on.projects = () => [project('p2')];
  await env.session.reload();
  assert.deepEqual([env.state.projectId, env.state.projects.map((item) => item.id)], ['p1', ['ph', 'p2', 'p1']]);
  env.on.project = (id) => { if (id === 'p1') throw fail('not_found', 'project_not_found'); return headProject(); };
  await env.session.reload();
  await settle();
  assert.deepEqual([env.state.projectId, env.state.topicId, env.state.projects.map((item) => item.id)], ['ph', 't6', ['ph', 'p2']]);
});

// ---- 주제 목록 ----

/** 쪽마다 주제 하나. 커서는 다음 쪽 번호다. */
const paged = (total) => (id, { after }) => {
  const at = Number(after ?? 0);
  return page([topic(`t${total - at}`, id, total - at)], { after: at + 1 < total ? String(at + 1) : null });
};

test('주제 목록은 첫 쪽에서 바로 열고 끝까지 읽어야 complete다 (AC4)', async () => {
  const rest = deferred();
  const all = paged(4);
  const env = await setup({ topics: async (id, options) => { if (options.after === '2') await rest.promise; return all(id, options); } }).ready();
  assert.deepEqual([env.state.topicId, env.state.topics.items.length], ['t4', 1]);
  assert.deepEqual([env.state.topics.complete, env.state.topics.loading], [false, true]);
  rest.resolve();
  await settle();
  assert.deepEqual([env.state.topics.items.map((item) => item.flight_no), env.state.topics.complete, env.state.topics.loading], [[4, 3, 2, 1], true, false]);
});

test('주제 목록은 정한 쪽까지만 스스로 읽고, 더 보기는 한 쪽씩 읽는다 (AC4)', async () => {
  const env = await setup({ topics: paged(LIMITS.topicPages + 2) }).ready();
  assert.deepEqual([env.count('topics'), env.state.topics.items.length, env.state.topics.complete], [LIMITS.topicPages, LIMITS.topicPages, false]);
  await env.session.loadMoreTopics();
  assert.deepEqual([env.count('topics'), env.state.topics.complete], [LIMITS.topicPages + 1, false]);
  await env.session.loadMoreTopics();
  await env.session.loadMoreTopics();
  assert.deepEqual([env.count('topics'), env.state.topics.complete], [LIMITS.topicPages + 2, true]);
});

test('이어 읽다 실패하면 읽은 것은 두고 개수는 확정하지 않는다. 다시 읽으면 끝까지 읽는다 (AC4)', async () => {
  const all = paged(3);
  const env = await setup({ topics: (id, options) => { if (options.after === '2') throw fail('network'); return all(id, options); } }).ready();
  assert.deepEqual([env.state.topics.items.length, env.state.topics.complete, env.state.topics.loading, env.state.topics.error.kind], [1, false, false, 'network']);
  env.on.topics = all;
  await env.session.reload();
  assert.deepEqual([env.state.topics.items.length, env.state.topics.complete, env.state.topics.error], [3, true, null]);
});

test('다 읽은 목록을 다시 읽는 동안 개수가 깜박이지 않고, 끝까지 읽은 뒤 한 번에 바뀐다', async () => {
  const env = await setup({ topics: paged(3) }).ready();
  const last = deferred();
  const all = paged(4);
  env.on.topics = async (id, options) => { if (options.after === '3') await last.promise; return all(id, options); };
  const { topics } = env.state;
  const done = env.session.reload();
  await settle();
  assert.equal(env.state.topics, topics);
  env.emit('topic.updated', { topic: { ...topic('t2', 'p1', 2), title: '새 제목' }, previous_status: 'DEPARTED', reason: 'renamed' });
  last.resolve();
  await done;
  assert.deepEqual(env.state.topics.items.map((item) => item.title), ['t4', 't3', '새 제목', 't1']);
});

test('프로젝트를 바꾸면 앞 목록을 이어 읽지 않는다', async () => {
  const wait = deferred();
  const all = paged(5);
  const env = await setup({ topics: async (id, options) => { if (id === 'p2') return page([topic('t9', 'p2', 9)]); if (options.after === '1') await wait.promise; return all(id, options); } }).ready();
  await env.session.selectProject('p2');
  wait.resolve();
  await settle();
  assert.deepEqual(env.calls.filter(([name, id]) => name === 'topics' && id === 'p1').length, 2);
  assert.deepEqual([env.state.topics.items.map((item) => item.id), env.state.topics.complete], [['t9'], true]);
});

test('다시 읽기는 주제 목록과 대기를 새로 읽고 열린 주제를 둔다', async () => {
  const env = await setup().ready();
  await env.session.selectTopic('t1');
  const before = [env.count('topics'), env.count('pending')];
  env.on.pending = () => pendings(approval('pnd', 't1', 'p1'));
  await env.session.reload();
  assert.deepEqual([env.count('topics'), env.count('pending')], before.map((count) => count + 1));
  assert.deepEqual([env.state.topicId, env.state.pending.length, seqs(env)], ['t1', 1, [1]]);
});

test('대기를 읽었는지와 잘렸는지를 알리고, 읽지 못하면 모르는 것으로 둔다 (AC4)', async () => {
  const cards = [{ topic_id: 't7', project_id: 'p2', created_at: '2026-01-01T00:00:00Z' }];
  const env = setup({ pending: () => ({ ...pendings(), truncated: true, card_topics: cards }) });
  await env.session.boot();
  assert.deepEqual(env.state.pendingInfo, { loaded: false, truncated: false });
  await env.live();
  assert.deepEqual([env.state.pendingInfo, env.state.cardTopicIds, env.state.cardProjects], [{ loaded: true, truncated: true }, ['t7'], { t7: 'p2' }]);
  env.on.pending = () => { throw fail('network'); };
  await env.live(true);
  assert.deepEqual([env.state.pendingInfo.loaded, env.state.cardTopicIds], [false, ['t7']]);
  await env.session.logout();
});

test('확인 필요에서 열면 초점을 부탁하고, 이미 열린 주제여도 그렇다', async () => {
  const env = await setup().ready();
  env.session.openArtifact(art('a'));
  await env.session.selectTopic('t2', { focusPending: true });
  assert.deepEqual([env.state.focusPending, env.state.artifact], ['t2', null]);
  env.session.clearFocus('t1');
  assert.equal(env.state.focusPending, 't2');
  env.session.clearFocus('t2');
  assert.equal(env.state.focusPending, null);
  await env.session.selectTopic('t1', { focusPending: true });
  assert.equal(env.state.focusPending, 't1');
  await env.session.selectTopic('t2');
  assert.equal(env.state.focusPending, null);
});

// ---- 최근 주제의 대화 ----

test('다시 연 주제는 마지막 화면이 바로 보이고, 그동안의 이벤트가 반영돼 있으며, 뒤에서 새로 읽는다', async () => {
  const env = await setup({ messages: (id) => page([message(id, 1), message(id, 2, { state: 'streaming', text: '가', delivery_id: 'd2' })]) }).ready();
  await env.session.selectTopic('t1');
  await env.session.selectTopic('t2');
  env.emit(...delta('t1', 2, 1, '나'));
  env.emit('message.completed', { topic_id: 't1', message: message('t1', 2, { text: '가나다', delivery_id: 'd2' }) });
  env.emit(...created(message('t1', 3)));
  const wait = deferred();
  env.on.messages = () => wait.promise;
  const reopened = env.session.selectTopic('t1');
  assert.deepEqual(env.state.chat.items.map((item) => item.text), ['글 1', '가나다', '글 3']);
  assert.equal(env.state.chat.loading, false);
  wait.resolve(page([...range('t1', 1, 4)]));
  await reopened;
  assert.deepEqual(seqs(env), [1, 2, 3, 4]);
});

test('메모리에 둔 주제에도 끼워 넣은 글의 이동이 반영되고, 늦은 페이지가 되돌리지 않는다', async () => {
  const items = [message('t1', 1, { author_kind: 'user' }), message('t1', 2, { state: 'streaming', text: '가' })];
  const env = await setup({ messages: (id) => page(id === 't1' ? items : [message(id, 1)]) }).ready();
  await env.session.selectTopic('t1');
  await env.session.selectTopic('t2');
  env.emit(...steered(message('t1', 3, { author_kind: 'user' }), [{ message_id: 't1_2', seq: 4 }]));
  env.emit(...delta('t1', 2, 1, '나'));
  const wait = deferred();
  env.on.messages = () => wait.promise;
  const reopened = env.session.selectTopic('t1');
  const expected = [['t1_1', 't1_3', 't1_2'], [1, 3, 4], '가나'];
  assert.deepEqual([idsOf(env), seqs(env), env.state.chat.items[2].text], expected);
  wait.resolve(page(items));
  await reopened;
  assert.deepEqual([idsOf(env), seqs(env), env.state.chat.items[2].text], expected);
});

test('메모리에는 정한 수의 주제만 두고, 로그아웃하면 모두 버린다 (AC18)', async () => {
  const total = LIMITS.recentTopics + 2;
  const all = Array.from({ length: total }, (_, i) => topic(`t${total - i}`, 'p1', total - i));
  const env = await setup({ topics: () => page(all) }).ready();
  for (const { id } of all) await env.session.selectTopic(id);
  env.on.messages = () => new Promise(() => {});
  const shown = (id) => { env.session.selectTopic(id); return env.state.chat.items.length; };
  // 처음 본 것이 밀려났고 그다음부터는 남아 있다.
  assert.deepEqual([shown(all[0].id), shown(all[2].id)], [0, 1]);

  env.on.messages = (id) => page([message(id, 1)]);
  await env.session.logout();
  await env.session.login({ username: 'u', password: 'p' });
  env.on.messages = () => new Promise(() => {});
  await env.live();
  assert.deepEqual([env.state.topicId, env.state.chat.items], [all[0].id, []]);
});

test('위치를 잃고 다시 연결하면 메모리의 대화를 믿지 않는다', async () => {
  const env = await setup().ready();
  await env.session.selectTopic('t1');
  env.stream.handlers.onReady({ resumed: false });
  env.stream.handlers.onReset();
  await settle();
  env.on.messages = () => new Promise(() => {});
  env.session.selectTopic('t2');
  assert.deepEqual([env.state.chat.items, env.state.chat.loading], [[], true]);
});

// ---- 주제와 답의 동작 ----

test('제목 바꾸기는 제목만 고치고, 그 사이 이벤트로 온 상태를 되돌리지 않는다 (AC9)', async () => {
  const wait = deferred();
  const env = await setup({ renameTopic: () => wait.promise }).ready();
  const done = env.session.renameTopic('t2', '새 제목');
  env.emit('topic.updated', { topic: { ...topic('t2', 'p1', 2), status: 'BOARDING' }, previous_status: 'DEPARTED', reason: 'status' });
  wait.resolve({ ...topic('t2', 'p1', 2), title: '새 제목' });
  assert.deepEqual(await done, { ok: true, error: null });
  const [first] = env.state.topics.items;
  assert.deepEqual([first.title, first.status], ['새 제목', 'BOARDING']);
  env.on.renameTopic = () => { throw fail('invalid', 'invalid_request'); };
  assert.deepEqual(await env.session.renameTopic('t2', ''), { ok: false, error: { kind: 'invalid', code: 'invalid_request' } });
});

test('고정·해제는 같은 주제의 세 목록에 반영하며 편명 순서와 열린 대화는 유지한다', async () => {
  const wait = deferred();
  const env = await setup({
    recentTopics: () => rows(talked('t1', 'p1', 10)),
    pinTopic: () => wait.promise,
  }).ready();
  await env.session.findTopics({ projectId: 'p1' });
  assert.deepEqual(env.calls.at(-1), ['recentTopics', { projectId: 'p1', q: '', limit: 100, priority: true }]);
  const orders = () => [env.state.topics, env.state.recents, env.state.found].map((list) => list.items.find((item) => item.id === 't1').pin_order);
  const done = env.session.pinTopic('t1', true);
  env.emit(...updated(talked('t1', 'p1', 11, { status: 'DELAYED' })));
  wait.resolve(talked('t1', 'p1', 10, { pin_order: 7 }));
  assert.deepEqual(await done, { ok: true, error: null });
  assert.deepEqual(orders(), [7, 7, 7]);
  assert.deepEqual([env.state.topicId, rowIds(env.state.topics), env.session.topicOf('t1').status], ['t2', ['t2', 't1'], 'DELAYED']);
  env.on.pinTopic = () => talked('t1', 'p1', 11);
  await env.session.pinTopic('t1', false);
  assert.deepEqual(orders(), [undefined, undefined, undefined]);
  assert.deepEqual(env.calls.filter(([name]) => name === 'pinTopic'), [['pinTopic', 't1', true], ['pinTopic', 't1', false]]);
  env.on.pinTopic = () => { throw fail('conflict', 'topic_pin_limit'); };
  assert.deepEqual(await env.session.pinTopic('t1', true), { ok: false, error: { kind: 'conflict', code: 'topic_pin_limit' } });
  assert.deepEqual(orders(), [undefined, undefined, undefined]);
});

test('고정한 뒤 다른 기기에서 푼 것을 늦은 고정 응답이 되돌리지 않는다', async () => {
  const wait = deferred();
  const env = await setup({ pinTopic: () => wait.promise }).ready();
  const done = env.session.pinTopic('t1', true);
  const pinned = talked('t1', 'p1', 10, { pin_order: 7 });
  env.emit(...updated(pinned));
  env.emit(...updated(talked('t1', 'p1', 10)));
  wait.resolve(pinned);
  await done;
  assert.equal(env.session.topicOf('t1').pin_order, undefined);
});

test('고정한 주제를 보관하면 이벤트를 기다리지 않고 고정도 풀린다', async () => {
  const env = await setup({ topics: () => page([{ ...topic('t2', 'p1', 2), pin_order: 7 }, topic('t1', 'p1', 1)]) }).ready();
  env.on.archiveTopic = (id) => ({ ...topic(id, 'p1', 2), archived: true });
  assert.equal(env.session.topicOf('t2').pin_order, 7);
  await env.session.archiveTopic('t2');
  const { archived, pin_order: order } = env.session.topicOf('t2');
  assert.deepEqual([archived, order], [true, undefined]);
});

test('보관하면 목록에서 빠지고 첫 주제가 열린다. 진행 중이면 그대로다 (AC9)', async () => {
  const env = await setup().ready();
  env.on.archiveTopic = () => { throw fail('conflict', 'topic_busy'); };
  assert.deepEqual(await env.session.archiveTopic('t2'), { ok: false, error: { kind: 'conflict', code: 'topic_busy' } });
  assert.equal(env.state.topicId, 't2');
  env.on.archiveTopic = (id) => ({ ...topic(id, 'p1', 2), archived: true });
  const before = env.count('archiveTopic');
  const [first] = await Promise.all([env.session.archiveTopic('t2'), env.session.archiveTopic('t2')]);
  assert.deepEqual([first.ok, env.count('archiveTopic')], [true, before + 1]);
  assert.deepEqual([env.state.topicId, env.state.topics.items.map((item) => item.id)], ['t1', ['t1']]);
});

test('삭제하면 어디서나 빠지고, 늦은 목록과 이벤트가 되살리지 못한다 (AC9)', async () => {
  const env = await setup({ pending: () => ({ ...pendings(approval('pnd', 't2', 'p1')), card_topics: [{ topic_id: 't2', project_id: 'p1' }] }) }).ready();
  env.session.setDraft('t2', { text: '쓰던 글', to: [] });
  const gone = [];
  env.session.onTopicGone((id) => gone.push(id));
  env.emit('message.completed', { topic_id: 't2', message: message('t2', 5, { delivery_id: 'd5' }) });
  const list = deferred();
  env.on.topics = () => list.promise;
  const reloading = env.session.reload();
  await settle();
  assert.deepEqual(await env.session.deleteTopic('t2'), { ok: true, error: null });
  list.resolve(page([topic('t2', 'p1', 2), topic('t1', 'p1', 1)]));
  await reloading;
  env.emit('topic.updated', { topic: topic('t2', 'p1', 2), previous_status: 'BOARDING', reason: 'status' });
  await env.live(true);
  assert.deepEqual([env.state.topicId, env.state.topics.items.map((item) => item.id)], ['t1', ['t1']]);
  assert.deepEqual([env.state.pending, env.state.cardTopicIds, env.state.cardProjects, env.state.drafts, env.state.unread], [[], [], {}, {}, {}]);
  assert.deepEqual(gone, ['t2'], '상태 밖에 가진 것(첨부)을 지울 수 있게 한 번 알린다');
  assert.deepEqual(env.asked, [], '스스로 지운 주제의 글은 다시 묻지 않는다');
});

test('다른 기기에서 지워진 주제에 쓰던 글과 못 보낸 글은 한 번 보이고, 누르면 복사한다', async () => {
  const gone = () => { throw fail('not_found', 'topic_not_found'); };
  const env = await setup().ready();
  env.session.setDraft('t2', { text: '쓰던 글', to: [] });
  env.store.update((state) => ({ ...state, sends: [{ id: 's1', topicId: 't2', text: '못 보낸 글' }, { id: 's2', topicId: 't9', text: '남의 글' }] }));
  env.on.messages = (id) => (id === 't2' ? gone() : page([message(id, 1)]));
  await env.live(true);
  await env.live(true);
  assert.equal(env.asked.length, 1);
  const [{ title, body, action, agree }] = env.asked;
  assert.deepEqual([title, action], ['주제가 지워졌어요', '쓰던 글 복사']);
  assert.ok(body.endsWith('\n\n못 보낸 글\n\n쓰던 글'), body);
  assert.deepEqual([env.state.topicId, env.state.drafts, env.copied], ['t1', {}, []]);
  agree();
  await settle();
  assert.deepEqual([env.copied, env.asked.length], [['못 보낸 글\n\n쓰던 글'], 1]);
});

test('쓰던 글을 복사하지 못하면 그 글을 다시 보인다', async () => {
  const env = await setup().ready();
  env.session.setDraft('t2', { text: '쓰던 글', to: [] });
  env.on.interrupt = () => { throw fail('not_found', 'topic_not_found'); };
  await env.session.interrupt('t2');
  const { writeText } = env.clipboard;
  env.clipboard.writeText = async () => { throw new Error('막힘'); };
  env.asked[0].agree();
  await settle();
  assert.deepEqual([env.asked.length, env.asked[1].body, env.copied], [2, env.asked[0].body, []]);
  env.clipboard.writeText = writeText;
  env.asked[1].agree();
  await settle();
  assert.deepEqual([env.asked.length, env.copied], [2, ['쓰던 글']]);
});

test('지워진 주제에 쓰던 글이 없으면 묻지 않고, 닫으면 복사하지 않는다', async () => {
  const gone = () => { throw fail('not_found', 'topic_not_found'); };
  const env = await setup().ready();
  env.session.setDraft('t2', { text: ' \n', to: [] });
  env.on.messages = gone;
  await env.live(true);
  assert.deepEqual([env.state.topicId, env.asked], [null, []]);

  const other = await setup().ready();
  other.session.setDraft('t2', { text: '쓰던 글', to: [] });
  other.on.interrupt = gone;
  await other.session.interrupt('t2');
  other.asked[0].refuse();
  await settle();
  assert.deepEqual([other.asked.length, other.copied], [1, []]);
});

const realUi = (store) => createUi({ store, setTimeout: () => 0, clearTimeout() {} });

async function reconnectWithDeletedDraft(env) {
  env.session.setDraft('t2', { text: '임시 글', to: [] });
  env.on.messages = (id) => {
    if (id === 't2') throw fail('not_found', 'topic_not_found');
    return page([message(id, 1)]);
  };
  await env.live(true);
  assert.equal(env.state.drafts.t2, undefined);
}

test('다른 주제의 삭제 안내는 푸시 확인을 닫지 않고 사용자가 답한 뒤에 뜬다', async () => {
  const origin = 'https://example.com';
  const env = await setup({ studioConsent: () => ({ devices: [{ kind: 'passkey', origin }] }) }, realUi).ready();
  const signing = createSigning({ ...env, window: { location: { origin } }, now: () => 0 });
  const record = { kind: 'push', approval_id: 'a', commit: '1234567', branch: 'main', title: '시험' };
  signing.remember({ topicId: 't1', offers: [record] }, 'm');
  const signed = { ...topic('t1', 'p1', 1), sign_request: { message_id: 'm', approval_id: 'a' } };
  env.on.topics = () => page([topic('t2', 'p1', 2), signed]);
  const opened = deferred();
  const off = env.ui.onChange(({ confirm }) => { if (confirm) opened.resolve(confirm); });
  env.emit('topic.updated', { topic: signed, reason: 'status', previous_status: 'DEPARTED' });
  const question = await opened.promise;
  off();
  assert.equal(question.action, '푸시');
  await reconnectWithDeletedDraft(env);
  assert.equal(env.state.confirm, question);
  assert.equal(env.state.toast, null);
  env.ui.answer(false);
  await settle();
  assert.equal(env.state.confirm.action, '쓰던 글 복사');
  env.ui.answer(true);
  await settle();
  assert.deepEqual(env.copied, ['임시 글']);
});

test('다른 확인이 끝나기를 기다리던 복구 안내는 로그아웃하면 사라진다', async () => {
  const env = await setup({}, realUi).ready();
  const first = env.ui.confirm({ title: '확인할까요?', action: '확인' });
  await reconnectWithDeletedDraft(env);
  assert.equal(env.state.confirm.action, '확인');
  await env.session.logout();
  assert.equal(await first, false);
  await settle();
  assert.deepEqual([env.state.confirm, env.copied], [null, []]);
});

async function openDuringRecovery() {
  const env = await setup({}, realUi).ready();
  await reconnectWithDeletedDraft(env);
  const recovery = env.state.confirm;
  assert.match(recovery.body, /임시 글/);
  let receive; let turn;
  const serviceWorker = { async getRegistration() {}, addEventListener(name, fn) { if (name === 'message') receive = fn; } };
  const document = { visibilityState: 'hidden', addEventListener(name, fn) { if (name === 'visibilitychange') turn = fn; } };
  const window = { navigator: { serviceWorker }, document, location: { hash: '' }, addEventListener() {} };
  const push = createPush({ ...env, window, timers: { clear() {}, set() {} }, now: () => 0 });
  push.start();
  receive({ data: { type: 'open', topicId: 't9' }, ports: [] });
  assert.equal(env.state.confirm, recovery);
  assert.deepEqual([env.state.topicId, env.state.push.banner.kind, env.state.push.banner.topicId], ['t1', 'open', 't9']);
  return { env, push, show() { document.visibilityState = 'visible'; turn(); } };
}

test('복구 중 워커 알림을 열면 글을 복사한 뒤 배너로 이동할 수 있다', async () => {
  const { env, push } = await openDuringRecovery();
  env.ui.answer(true);
  await settle();
  assert.deepEqual(env.copied, ['임시 글']);
  push.openBanner();
  await settle();
  assert.equal(env.state.topicId, 't9');
});

for (const open of [true, false]) {
  test(`복구 중 늦게 온 고객 카드는 열기 대기 배너를 ${open ? '연' : '닫은'} 뒤에 보인다`, async () => {
    const { env, push, show } = await openDuringRecovery();
    show();
    await settle();
    const card = { cards: [], next: ['승인'] };
    env.emit(...created(message('t3', 2, { delivery_id: null, card, completed_at: at(1) })));
    await settle();
    assert.equal(env.state.push.banner?.id, 'open:t9');
    env.ui.answer(true);
    await settle();
    assert.equal(env.state.push.banner?.id, 'open:t9');
    if (open) push.openBanner();
    else push.dismissBanner();
    await settle();
    assert.equal(env.state.topicId, open ? 't9' : 't1');
    assert.equal(env.state.push.banner?.id, 'card:t3_2');
  });
}

for (const failed of [true, false]) {
  test(`로그아웃 뒤 늦은 복사 ${failed ? '실패' : '성공'} 결과가 이전 계정의 글이나 안내를 띄우지 않는다`, async () => {
    const env = await setup({}, realUi).ready();
    const job = deferred();
    const started = deferred();
    env.clipboard.writeText = (text) => { started.resolve(text); return job.promise; };
    await reconnectWithDeletedDraft(env);
    env.ui.answer(true);
    assert.equal(await started.promise, '임시 글');
    await env.session.logout();
    assert.equal(env.state.confirm, null);
    if (failed) job.reject(new Error('복사 실패'));
    else job.resolve();
    await settle();
    assert.deepEqual([env.state.confirm, env.state.toast], [null, null]);
  });
}

test('지워진 주제의 글 창은 새 판 안내나 다른 지워진 주제가 겹쳐도 글을 잃지 않는다', async () => {
  const env = await setup({}, (store) => createUi({ store, setTimeout: () => 0, clearTimeout() {} })).ready();
  let version = '"1"';
  watchVersion({ store: env.store, session: env.session, ui: env.ui, readVersion: async () => version, reopen: () => {} });
  await settle();
  env.session.setDraft('t1', { text: '첫째 글', to: [] });
  env.session.setDraft('t2', { text: '둘째 글', to: [] });
  env.on.topics = () => page([topic('t3', 'p1', 3)]);
  env.on.topic = env.on.messages = (id) => { if (id === 't3') return page([message(id, 1)]); throw fail('not_found', 'topic_not_found'); };
  version = '"2"';
  await env.live(true);
  assert.equal(env.state.confirm.title, '주제가 지워졌어요');
  for (const text of ['첫째 글', '둘째 글']) assert.equal(env.state.confirm.body.split(text).length, 2, env.state.confirm.body);
  env.ui.answer(true);
  await settle();
  assert.deepEqual([env.copied.length, env.state.confirm, env.state.drafts], [1, null, {}]);
  for (const text of ['첫째 글', '둘째 글']) assert.ok(env.copied[0].includes(text));
  await env.live(true);
  assert.equal(env.state.confirm.title, '새 판이 있어요', '미룬 안내는 다음에 이어질 때 묻는다');
});

test('열려 있지 않은 주제가 목록에서 빠지면 쓰던 글이 있을 때만 지워졌는지 읽어 본다', async () => {
  const env = await setup().ready();
  env.session.setDraft('t1', { text: '쓰던 글', to: [] });
  env.on.topics = () => page([topic('t2', 'p1', 2)]);
  env.on.topic = (id) => ({ ...topic(id, 'p1', 1), archived: true });
  await env.live(true);
  assert.deepEqual([env.state.topicId, env.asked, env.state.drafts.t1.text], ['t2', [], '쓰던 글'], '보관한 주제의 글은 그대로 둔다');
  env.on.topic = () => { throw fail('not_found', 'topic_not_found'); };
  await env.live(true);
  assert.deepEqual([env.asked.length, env.state.topicId, env.state.drafts], [1, 't2', {}]);
  assert.ok(env.asked[0].body.endsWith('\n\n쓰던 글'));
  const reads = env.count('topic');
  await env.live(true);
  assert.equal(env.count('topic'), reads, '쓰던 글이 없으면 읽지 않는다');
});

test('새 주제 카드에 쓰던 초안은 주제가 아니라서 목록을 다시 읽어도 조회하거나 지우지 않는다', async () => {
  const env = await setup().ready();
  const draft = { text: '새로 시작할 일', to: [], secret: true };
  env.session.setDraft('new:p1', draft);
  env.on.topic = () => { throw fail('not_found', 'topic_not_found'); };
  const reads = env.count('topics');
  await env.live(true);
  assert.ok(env.count('topics') > reads);
  assert.deepEqual([env.count('topic'), env.asked, env.state.drafts], [0, [], { 'new:p1': draft }]);
});

test('서버의 판이 바뀌면 다시 이어질 때 판마다 한 번 묻고, 같거나 읽지 못하면 묻지 않는다', async () => {
  const env = setup();
  let version = '"1"';
  let reopened = 0;
  watchVersion({ store: env.store, session: env.session, ui: env.ui, readVersion: async () => version, reopen: () => { reopened += 1; } });
  await env.ready();
  await env.live(true);
  version = null;
  await env.live(true);
  version = '"1"';
  await env.live(true);
  assert.deepEqual(env.asked, []);

  version = '"2"';
  await env.live(true);
  await env.live(true);
  assert.equal(env.asked.length, 1);
  assert.deepEqual([env.asked[0].title, env.asked[0].action], ['새 판이 있어요', '다시 열기']);
  env.asked[0].refuse();
  await env.live(true);
  assert.deepEqual([env.asked.length, reopened], [1, 0], '닫으면 다음 판까지 묻지 않는다');

  version = '"3"';
  await env.live(true);
  assert.equal(env.asked.length, 2);
  env.asked[1].agree();
  await settle();
  assert.equal(reopened, 1);
});

test('처음에 판을 읽지 못했으면 그 뒤 처음 읽은 판을 기준으로 삼는다', async () => {
  const env = setup();
  let version = null;
  watchVersion({ store: env.store, session: env.session, ui: env.ui, readVersion: async () => version, reopen: () => {} });
  await env.ready();
  version = '"1"';
  await env.live(true);
  assert.deepEqual(env.asked, []);
  version = '"2"';
  await env.live(true);
  assert.equal(env.asked.length, 1);
});

test('삭제의 응답을 잃으면 다시 보내지 않고 남아 있는지 읽어 본다 (AC9)', async () => {
  const lost = () => { throw fail('network'); };
  const kept = await setup({ deleteTopic: lost }).ready();
  assert.deepEqual(await kept.session.deleteTopic('t2'), { ok: false, error: { kind: 'network', code: null } });
  assert.equal(kept.state.topicId, 't2');
  const gone = await setup({ deleteTopic: lost, topic: () => { throw fail('not_found', 'topic_not_found'); } }).ready();
  assert.equal((await gone.session.deleteTopic('t2')).ok, true);
  assert.equal(gone.state.topicId, 't1');
  const busy = await setup({ deleteTopic: () => { throw fail('conflict', 'topic_busy'); } }).ready();
  assert.equal((await busy.session.deleteTopic('t2')).error.code, 'topic_busy');
  assert.deepEqual([kept, gone, busy].map((env) => [env.count('deleteTopic'), env.count('topic')]), [[1, 1], [1, 1], [1, 0]]);
});

test('정지는 겹쳐 눌러도 한 번 보낸다 (AC9)', async () => {
  const env = await setup().ready();
  assert.deepEqual(await Promise.all([env.session.interrupt('t2'), env.session.interrupt('t2')]), [{ ok: true, error: null }, { ok: true, error: null }]);
  assert.deepEqual(env.calls.filter(([name]) => name === 'interrupt'), [['interrupt', 't2']]);
});

const mine = (topicId, seq, extra = {}) => message(topicId, seq, { author_kind: 'user', author_profile: null, ...extra });
const delivery = (id, messageId, state = 'queued', extra = {}) => ({ id, message_id: messageId, recipient_profile: 'atlas', state, reply_message_id: null, error: null, ...extra });
const states = (env, id) => env.state.deliveries[id]?.map((item) => [item.id, item.state]);

test('전달은 응답·이벤트·페이지에서 모으고 뒤로 가지 않는다 (AC9)', async () => {
  const env = await setup().ready();
  env.emit('message.created', { topic_id: 't2', message: mine('t2', 2), deliveries: [delivery('d1', 't2_2')] });
  assert.deepEqual(states(env, 't2_2'), [['d1', 'queued']]);
  env.emit(...created(message('t2', 3, { state: 'streaming', text: '', delivery_id: 'd1' })));
  env.session.noteDeliveries([delivery('d1', 't2_2')]);
  assert.deepEqual(env.state.deliveries.t2_2.map((item) => [item.state, item.reply_message_id]), [['running', 't2_3']]);
  env.emit('message.completed', { topic_id: 't2', message: message('t2', 3, { delivery_id: 'd1' }), delivery: delivery('d1', 't2_2', 'done', { reply_message_id: 't2_3' }) });
  assert.deepEqual(states(env, 't2_2'), [['d1', 'done']]);

  // 끊긴 동안 놓친 시작은 페이지의 답으로 맞춘다.
  env.session.noteDeliveries([delivery('d2', 't2_4')]);
  env.on.messages = () => page([...range('t2', 1, 3), mine('t2', 4), message('t2', 5, { delivery_id: 'd2' })]);
  await env.live(true);
  assert.deepEqual(states(env, 't2_4'), [['d2', 'done']]);
});

test('이번에 열기 전의 글은 대기·실패·다시 시도로 기록을 만들지 않는다 (AC9)', async () => {
  const env = await setup().ready();
  const done = (state) => env.emit('message.completed', { topic_id: 't2', message: message('t2', 9, { delivery_id: 'd9' }), delivery: delivery('d9', 't2_8', state) });
  done('failed');
  assert.equal(states(env, 't2_8'), undefined);
  done('done');
  assert.deepEqual(states(env, 't2_8'), [['d9', 'done']]);
  env.emit('message.created', { topic_id: 't5', message: mine('t5', 1), deliveries: [delivery('d7', 't5_1')] });
  assert.equal(states(env, 't5_1'), undefined, '본 적 없는 주제');
});

test('다시 시도는 성공하면 같은 전달을 또 보내지 않고, 실패하면 다시 누를 수 있다 (AC9)', async () => {
  const env = await setup({ retryDelivery: () => { throw fail('network'); } }).ready();
  env.session.noteDeliveries([delivery('d1', 't2_1', 'failed')]);
  assert.deepEqual(await env.session.retryDelivery('d1'), { ok: false, error: { kind: 'network', code: null } });
  env.on.retryDelivery = () => ({ deliveries: [delivery('d2', 't2_1'), delivery('d3', 'old')] });
  assert.equal((await env.session.retryDelivery('d1')).ok, true);
  assert.equal((await env.session.retryDelivery('d1')).ok, true);
  assert.equal(env.count('retryDelivery'), 2);
  assert.deepEqual([states(env, 't2_1'), states(env, 'old')], [[['d1', 'failed'], ['d2', 'queued']], undefined]);
});

test('평가: 저장 중이거나 방금 저장한 값을 늦은 페이지가 되돌리지 않고, 그 뒤 페이지는 서버 값을 따른다 (AC9)', async () => {
  const rated = (rating) => page([message('t2', 1, { rating })]);
  const env = await setup({ messages: () => rated(null) }).ready();
  const waits = { late: deferred(), rate: deferred() };
  env.on.messages = () => waits.late.promise;
  const reading = env.session.reload();
  env.on.rate = () => waits.rate.promise;
  const saving = env.session.rate('t2_1', 'good');
  assert.deepEqual(env.state.ratings, { t2_1: { value: 'good', saving: true, error: null } });
  assert.deepEqual(await env.session.rate('t2_1', 'bad'), { ok: false, error: null });
  waits.rate.resolve({ rating: 'good' });
  assert.deepEqual(await saving, { ok: true, error: null });
  waits.late.resolve(rated(null));
  await reading;
  assert.deepEqual([env.state.ratings.t2_1, env.state.chat.items[0].rating], [{ value: 'good', saving: false, error: null }, null]);
  assert.equal(env.count('rate'), 1);

  env.on.messages = () => rated('good');
  await env.session.reload();
  assert.deepEqual([env.state.ratings, env.state.chat.items[0].rating], [{}, 'good']);
  // 다른 기기가 바꾼 값도 그대로 보인다.
  env.on.messages = () => rated('bad');
  await env.session.reload();
  assert.deepEqual([env.state.ratings, env.state.chat.items[0].rating], [{}, 'bad']);
});

test('평가: 저장하는 동안 읽은 새 페이지도 고른 값을 지우지 않고, 실패하면 앞의 선택으로 돌아간다 (AC9)', async () => {
  const env = await setup({ messages: () => page([message('t2', 1, { rating: 'bad' })]) }).ready();
  const wait = deferred();
  env.on.rate = () => wait.promise;
  const saving = env.session.rate('t2_1', null);
  await env.session.reload();
  assert.deepEqual(env.state.ratings.t2_1, { value: null, saving: true, error: null });
  wait.reject(fail('server', 'internal_error'));
  assert.deepEqual(await saving, { ok: false, error: { kind: 'server', code: 'internal_error' } });
  assert.deepEqual(env.state.ratings.t2_1, { value: 'bad', saving: false, error: { kind: 'server', code: 'internal_error' } });
});

// ---- 새 글 ----

const P1 = { projectId: 'p1' };
const P2 = { projectId: 'p2' };
const news = (...items) => ({ items: items.map(([id, projectId, seq]) => ({ topic_id: id, project_id: projectId, seq })) });
const replied = (id, seq, extra = {}) => ['message.completed', { topic_id: id, message: message(id, seq, { delivery_id: `d${seq}`, ...extra }) }];
const sentReads = (env) => env.calls.filter(([name]) => name === 'markRead').map(([, id, seq]) => [id, seq]);
const calling = (env, phase) => env.store.update((state) => ({ ...state, voice: { ...state.voice, phase, topicId: 't1' } }));

test('하위 작업이 둘인 주제도 안 읽은 대화 한 건이고 읽어도 작업 줄은 남는다', async () => {
  const file = new URL('../../../docs/api-examples/plugin/event-topic-updated-dev.json', import.meta.url);
  const { subtasks } = JSON.parse(readFileSync(file, 'utf8')).owner_topic_fields;
  const row = { ...topic('t1', 'p1', 1), subtasks };
  const env = setup({
    topics: () => page([topic('t2', 'p1', 2), row]),
    unreadTopics: () => news(['t1', 'p1', 3]),
    messages: id => page([message(id, 3, { delivery_id: 'd3' })]),
  });
  const badges = [];
  const navigator = {
    async setAppBadge(n) { badges.push(n); },
    async clearAppBadge() { badges.push(0); },
  };
  const window = { navigator, document: env.document, location: { hash: '' }, addEventListener() {} };
  createPush({ ...env, window, timers: { clear() {}, set() {} }, now: () => 0 }).start();
  await env.ready();
  await new Promise(resolve => setTimeout(resolve, 0));
  const tasks = () => env.state.topics.items.find(item => item.id === row.id)?.subtasks;
  assert.deepEqual(tasks(), subtasks);
  assert.equal(badges.at(-1), 1);
  await env.session.selectTopic(row.id);
  env.session.markSeen(row.id);
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(badges.at(-1), 0);
  assert.deepEqual(tasks(), subtasks);
});

test('새 글: 끝난 직원 답만 세고, 화면에 보이면 지우며, 늦게 온 완료가 되살리지 않는다', async () => {
  const env = await setup().ready();
  const reply = (...args) => env.emit(...replied(...args));
  reply('t1', 2, { state: 'failed' });
  reply('t1', 3, { state: 'cancelled' });
  reply('t1', 5, { text: ' NO_REPLY ' });
  assert.deepEqual(env.state.unread, {});
  reply('t1', 6);
  assert.deepEqual(env.state.unread, { t1: P1 });
  // 여는 것만으로는 읽은 것이 아니다. 다른 주제의 화면이 지우지도 못한다.
  env.session.markSeen('t1');
  env.on.messages = () => page([message('t1', 1), message('t1', 6, { delivery_id: 'd6' })]);
  await env.session.selectTopic('t1');
  assert.deepEqual([env.state.unread, sentReads(env)], [{ t1: P1 }, []]);
  env.session.markSeen('t1');
  assert.deepEqual(env.state.unread, {});
  reply('t1', 6);
  assert.deepEqual(env.state.unread, {});
  env.session.markSeen('t1');
  assert.deepEqual(sentReads(env), [['t1', 6]], '읽은 자리가 앞으로 갈 때만 보낸다');
  reply('t1', 7);
  assert.deepEqual(env.state.unread, { t1: P1 });
  env.session.markSeen('t1');
  assert.deepEqual(sentReads(env), [['t1', 6], ['t1', 7]]);
});

test('새 글: 끝난 채로 만들어진 글(고객 채널, 예약 결과)도 세고, 쓰기 시작한 글과 침묵 표시는 세지 않는다', async () => {
  const env = await setup().ready();
  env.emit(...created(message('t1', 2, { state: 'streaming', text: '', delivery_id: 'd2' })));
  env.emit(...created(message('t1', 3, { text: '[SILENT]', delivery_id: null })));
  assert.deepEqual(env.state.unread, {});
  env.emit(...created(message('t1', 4, { delivery_id: null, card: { cards: [], next: ['의견', '종결'] } })));
  assert.deepEqual(env.state.unread, { t1: P1 });
});

test('새 글: 뒤에 사용자 글이 있어도 화면에서 보지 않은 답은 새 글이다', async () => {
  const env = await setup().ready();
  const mine = (seq) => env.emit(...created(message('t1', seq, { author_kind: 'user', author_profile: null })));
  env.emit(...replied('t1', 2));
  mine(3); // 헤드가 대신 넣은 글도 사용자 글이다
  assert.deepEqual([env.state.unread, sentReads(env)], [{ t1: P1 }, []]);

  const queued = await setup().ready();
  queued.emit(...created(message('t1', 3, { author_kind: 'user', author_profile: null })));
  queued.emit(...replied('t1', 2)); // 답을 쓰는 중에 다음 글을 보냈다
  assert.deepEqual(queued.state.unread, { t1: P1 });
});

test('새 글: 연결할 때마다 목록을 읽어, 닫은 사이 온 글은 보이고 다른 기기에서 읽은 글은 사라진다 (AC-3.3, AC-3.6)', async () => {
  const env = await setup({ unreadTopics: () => news(['t9', 'p2', 5], ['t1', 'p1', 3]) }).ready();
  assert.deepEqual([env.count('unreadTopics'), env.state.unread], [1, { t9: P2, t1: P1 }]);
  env.on.unreadTopics = () => news(['t9', 'p2', 5]);
  await env.live(true);
  assert.deepEqual([env.count('unreadTopics'), env.state.unread], [2, { t9: P2 }]);
  env.on.unreadTopics = () => news();
  await env.session.readRecents();
  assert.deepEqual([env.count('unreadTopics'), env.state.unread, sentReads(env)], [3, {}, []], '다른 기기가 읽은 것을 다시 알리지 않는다');
  env.emit(...replied('t9', 6));
  assert.deepEqual(Object.keys(env.state.unread), ['t9']);
});

test('새 글 조회 실패는 연결 중에 한 번씩 다시 시도하고 성공하면 멈춘다', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const env = await setup({ unreadTopics: () => { throw fail('network'); } }).ready();
  assert.equal(env.count('unreadTopics'), 1);
  t.mock.timers.tick(4999);
  await settle();
  assert.equal(env.count('unreadTopics'), 1);
  t.mock.timers.tick(1);
  await settle();
  assert.equal(env.count('unreadTopics'), 2);
  env.on.unreadTopics = () => news(['t9', 'p2', 5]);
  t.mock.timers.tick(5000);
  await settle();
  t.mock.timers.tick(5000);
  await settle();
  assert.deepEqual([env.count('unreadTopics'), env.state.unreadLoaded, env.state.unread], [3, true, { t9: P2 }]);
});

test('새 글 재시도는 5초부터 1분까지 간격을 늘리고 성공하면 초기화한다', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const offline = () => { throw fail('network'); };
  const env = await setup({ unreadTopics: offline }).ready();
  for (const delay of [5000, 10000, 20000, 40000, 60000, 60000]) {
    const before = env.count('unreadTopics');
    t.mock.timers.tick(delay - 1);
    await settle();
    assert.equal(env.count('unreadTopics'), before);
    t.mock.timers.tick(1);
    await settle();
    assert.equal(env.count('unreadTopics'), before + 1);
  }
  env.on.unreadTopics = () => news();
  await env.session.readRecents();
  env.on.unreadTopics = offline;
  await env.session.readRecents();
  env.on.unreadTopics = () => news();
  t.mock.timers.tick(5000);
  await settle();
  assert.equal(env.state.unreadLoaded, true);
});

test('숨긴 동안 새 글 재시도를 멈추고 화면 복귀 때 한 번만 읽는다', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const env = await setup({ unreadTopics: () => { throw fail('network'); } }).ready();
  env.document.visibilityState = 'hidden';
  t.mock.timers.tick(60000);
  await settle();
  env.session.wake(); // 숨긴 채 네트워크만 돌아왔다.
  await settle();
  assert.equal(env.count('unreadTopics'), 1);
  env.document.visibilityState = 'visible';
  env.on.unreadTopics = () => news(['t9', 'p2', 5]);
  env.session.wake();
  env.session.wake();
  await settle();
  t.mock.timers.tick(60000);
  await settle();
  assert.deepEqual([env.count('unreadTopics'), env.state.unread], [2, { t9: P2 }]);
});

function hideAndReturn(env) {
  env.document.visibilityState = 'hidden';
  env.document.dispatchEvent(new Event('visibilitychange'));
  env.document.visibilityState = 'visible';
  env.document.dispatchEvent(new Event('visibilitychange'));
  env.session.wake();
}

test('복귀 조회 중 여러 번 숨겼다가 돌아오면 끝난 뒤 새 글을 한 번만 더 읽는다', async () => {
  const env = await setup({ unreadTopics: () => news(['t9', 'p2', 5]) }).ready();
  const first = deferred();
  const latest = deferred();
  env.on.unreadTopics = () => first.promise;
  hideAndReturn(env);
  env.on.unreadTopics = () => latest.promise;
  hideAndReturn(env);
  hideAndReturn(env);
  env.session.wake();
  await settle();
  assert.equal(env.count('unreadTopics'), 2);
  first.resolve(news(['t9', 'p2', 5]));
  await settle();
  assert.equal(env.count('unreadTopics'), 3);
  env.session.wake();
  latest.resolve(news());
  await settle();
  assert.deepEqual([env.count('unreadTopics'), env.state.unreadLoaded, env.state.unread], [3, true, {}]);
});

test('로그아웃하거나 사용자가 바뀌면 앞 사용자의 복귀 조회를 이어 읽지 않는다', async () => {
  for (const logout of [true, false]) {
    const env = await setup().ready();
    const old = deferred();
    env.on.unreadTopics = () => old.promise;
    hideAndReturn(env);
    hideAndReturn(env);
    if (logout) await env.session.logout();
    else {
      env.stream.handlers.onUnauthorized();
      env.on.me = () => ({ user_id: 'user_2', display_name: 'Other' });
      await env.session.login({ username: 'a', password: 'b' });
      assert.equal(env.state.user.user_id, 'user_2');
    }
    old.resolve(news(['t9', 'p2', 5]));
    await settle();
    assert.deepEqual([env.count('unreadTopics'), env.state.unread], [2, {}]);
  }
});

test('화면 복귀는 진행 중인 새 글 조회와 합치고 시간 초과 뒤 최신 목록을 받는다', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const env = await setup({ unreadTopics: () => news(['t9', 'p2', 5]) }).ready();
  let requests = 0;
  const api = createApi({ base: 'https://example.com', timeoutMs: 20000, fetch: async (_, { signal }) => {
    if (++requests > 1) return new Response(JSON.stringify(news()));
    return new Promise((_, reject) => signal.addEventListener('abort', () => reject(signal.reason)));
  } });
  env.on.unreadTopics = api.unreadTopics;
  const reading = env.session.readRecents();
  env.session.wake();
  env.session.wake();
  await settle();
  assert.equal(requests, 1);
  t.mock.timers.tick(20000);
  await reading;
  assert.deepEqual([requests, env.state.unreadLoaded, env.state.unread], [2, true, {}]);
});

test('화면 복귀 중 대기 중인 재시도를 취소하고 다른 기기의 읽음을 반영한다', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const env = await setup({ unreadTopics: () => news(['t9', 'p2', 5]) }).ready();
  assert.equal(env.state.unreadLoaded, true);
  env.on.unreadTopics = () => { throw fail('network'); };
  await env.session.readRecents();
  assert.equal(env.state.unreadLoaded, false);
  env.on.unreadTopics = () => news();
  env.session.wake();
  env.session.wake();
  await settle();
  t.mock.timers.tick(5000);
  await settle();
  assert.deepEqual([env.count('unreadTopics'), env.state.unreadLoaded, env.state.unread], [3, true, {}]);
});

test('새 글: 목록과 최근 대화는 서로의 실패와 느린 응답에 매이지 않고, 실패하면 있던 표시를 둔다 (AC-3.5)', async () => {
  const env = await setup({ unreadTopics: () => news(['t9', 'p2', 5]) }).ready();
  env.on.unreadTopics = () => { throw fail('network'); };
  env.on.recentTopics = () => rows(talked('t1', 'p1', 10));
  await env.session.readRecents();
  assert.deepEqual([env.state.unread, rowIds(env.state.recents), env.state.recents.error, env.state.toast], [{ t9: P2 }, ['t1'], null, null]);

  env.on.unreadTopics = () => news(['t1', 'p1', 3]);
  env.on.recentTopics = () => { throw fail('server'); };
  await env.session.readRecents();
  assert.deepEqual([env.state.unread, env.state.recents.error.kind], [{ t1: P1 }, 'server']);

  const slow = await setup({ unreadTopics: () => new Promise(() => {}) }).ready();
  assert.deepEqual([slow.state.topicId, seqs(slow), slow.state.recents.loaded], ['t2', [1], true], '대화를 여는 일은 기다리지 않는다');
});

test('새 글: 목록을 읽는 사이 온 글의 점을 늦은 응답이 지우지 않고, 한 번 더 읽어 맞춘다 (AC-3.5)', async () => {
  const env = await setup({ unreadTopics: () => news(['t1', 'p1', 3]) }).ready();
  const waits = [deferred(), deferred()];
  env.on.unreadTopics = () => waits[0].promise;
  const reading = env.session.readRecents();
  env.emit(...replied('t2', 4));
  env.on.unreadTopics = () => waits[1].promise;
  waits[0].resolve(news());
  await settle();
  assert.deepEqual([env.state.unread, env.count('unreadTopics')], [{ t2: P1 }, 3], '읽기 전부터 있던 t1만 지운다');
  // 이어받으며 다시 받은 이벤트의 글을 다른 기기가 벌써 읽었을 수도 있다.
  waits[1].resolve(news());
  await reading;
  assert.deepEqual([env.state.unread, env.count('unreadTopics')], [{}, 3]);
});

test('새 글: 읽는 중에 다시 부르면 끝난 뒤 한 번만 더 읽고, 다시 연결하면 앞의 응답을 버린다', async () => {
  const env = await setup().ready();
  const wait = deferred();
  env.on.unreadTopics = () => wait.promise;
  env.session.readRecents();
  env.session.readRecents();
  const reading = env.session.readRecents();
  assert.equal(env.count('unreadTopics'), 2);
  env.on.unreadTopics = () => news(['t9', 'p2', 5]);
  wait.resolve(news());
  await reading;
  assert.deepEqual([env.count('unreadTopics'), env.state.unread], [3, { t9: P2 }]);

  const old = deferred();
  env.on.unreadTopics = () => old.promise;
  env.session.readRecents();
  env.on.unreadTopics = () => news(['t1', 'p1', 3]);
  await env.live(true);
  old.resolve(news(['t9', 'p2', 5]));
  await settle();
  assert.deepEqual(env.state.unread, { t1: P1 });
});

test('새 글: 읽음을 보내다 실패하면 점을 되살리지 않고, 다음에 목록을 읽을 때 다시 보낸다 (AC-3.5)', async () => {
  for (const error of [fail('network'), fail('not_found', 'topic_not_found')]) {
    const env = await setup({
      unreadTopics: () => news(['t1', 'p1', 1]), markRead: () => { throw error; },
    }).ready();
    await env.session.selectTopic('t1');
    env.session.markSeen('t1');
    await settle();
    assert.deepEqual([env.state.unread, sentReads(env), env.state.topicId], [{}, [['t1', 1]], 't1'], error.kind);
    assert.deepEqual(env.state.topics.items.map((item) => item.id), ['t2', 't1'], '읽음의 404로는 대화를 지우지 않는다');
    env.on.markRead = () => ({});
    await env.session.readRecents();
    assert.deepEqual([env.state.unread, sentReads(env)], [{}, [['t1', 1], ['t1', 1]]]);
    env.on.unreadTopics = () => news();
    await env.session.readRecents();
    assert.equal(sentReads(env).length, 2);
    // 읽은 자리 뒤의 글은 다시 새 글이다.
    env.on.unreadTopics = () => news(['t1', 'p1', 2]);
    await env.session.readRecents();
    assert.deepEqual([env.state.unread, sentReads(env).length], [{ t1: P1 }, 2]);
  }
});

test('새 글: 읽음의 401은 로그인 만료로 처리한다', async () => {
  const env = await setup({ markRead: () => { throw fail('unauthorized'); } }).ready();
  env.session.markSeen('t2');
  await settle();
  assert.equal(env.state.expired, true);
});

test('새 글: 통화 중에 들은 답은 읽었다고 알려 다시 읽은 뒤에도 점이 없고, 소리로 읽지 않는 글은 센다 (AC-3.4)', async () => {
  const env = await setup().ready();
  calling(env, 'speaking');
  env.on.markRead = () => { throw fail('network'); };
  env.emit(...replied('t1', 2));
  assert.deepEqual([env.state.unread, sentReads(env)], [{}, [['t1', 2]]]);
  await settle();
  env.on.markRead = () => ({});
  env.on.unreadTopics = () => news(['t1', 'p1', 2]);
  await env.session.readRecents();
  assert.deepEqual([env.state.unread, sentReads(env)], [{}, [['t1', 2], ['t1', 2]]]);

  env.emit(...replied('t2', 3));
  assert.deepEqual(env.state.unread, { t2: P1 }, '통화하는 주제가 아니다');
  env.emit(...replied('t1', 3, { follow_up: true }));
  assert.deepEqual(env.state.unread, { t1: P1, t2: P1 });
  env.on.messages = (id) => page(range(id, 1, 3));
  await env.session.selectTopic('t1');
  env.session.markSeen('t1');
  assert.deepEqual(env.state.unread, { t2: P1 });
  env.emit(...created(message('t1', 4, { delivery_id: null })));
  assert.deepEqual(env.state.unread, { t1: P1, t2: P1 }, '예약 결과는 소리로 읽지 않는다');
  env.session.markSeen('t1');
  calling(env, 'idle');
  env.emit(...replied('t1', 5));
  assert.deepEqual([env.state.unread, sentReads(env).at(-1)], [{ t1: P1, t2: P1 }, ['t1', 4]]);
});

test('새 글: 이벤트로 켠 점은 1초 모아 서버에 확인해, 모르는 프로젝트를 알고 다른 기기에서 읽은 지난 글의 점은 끈다', async (t) => {
  const env = await setup().ready();
  t.mock.timers.enable({ apis: ['setTimeout'] });
  env.on.unreadTopics = () => news(['t9', 'p2', 5]);
  env.emit(...replied('t9', 4));
  env.emit(...replied('t9', 5));
  assert.deepEqual(env.state.unread, { t9: { projectId: null } });
  t.mock.timers.tick(999);
  assert.equal(env.count('unreadTopics'), 1);
  t.mock.timers.tick(1);
  await settle();
  assert.deepEqual([env.count('unreadTopics'), env.state.unread], [2, { t9: P2 }]);
  // 이어받은 연결에서는 목록을 읽은 뒤에도 지난 이벤트가 다시 올 수 있다.
  const recents = env.count('recentTopics');
  env.emit(...replied('t1', 6));
  assert.deepEqual(env.state.unread, { t9: P2, t1: P1 });
  t.mock.timers.tick(1000);
  await settle();
  assert.deepEqual([env.count('unreadTopics'), env.state.unread, env.count('recentTopics')], [3, { t9: P2 }, recents]);
  t.mock.timers.tick(5000);
  await settle();
  assert.equal(env.count('unreadTopics'), 3);
});

test('새 글: 열린 대화의 답은 화면이 읽음을 알리므로 목록을 다시 읽지 않는다', async (t) => {
  const env = await setup().ready();
  await env.session.selectTopic('t1');
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const before = env.count('unreadTopics');
  env.emit(...replied('t1', 6));
  assert.deepEqual(env.state.unread, { t1: P1 });
  t.mock.timers.tick(1000);
  await settle();
  assert.equal(env.count('unreadTopics'), before);
});

test('새 글: 보관하면 바로 빼고 늦은 응답도 되살리지 못하며, 풀리면 다시 읽어 읽지 않은 것만 보인다 (AC-3.6)', async (t) => {
  const env = await setup({ unreadTopics: () => news(['t9', 'p2', 5], ['t1', 'p1', 3]) }).ready();
  const wait = deferred();
  env.on.unreadTopics = () => wait.promise;
  const reading = env.session.readRecents();
  env.emit(...updated({ ...topic('t9', 'p2', 9), archived: true }, 'archived'));
  assert.deepEqual(env.state.unread, { t1: P1 });
  await env.session.archiveTopic('t1');
  assert.deepEqual(env.state.unread, {});
  wait.resolve(news(['t9', 'p2', 5], ['t1', 'p1', 3]));
  await reading;
  assert.deepEqual(env.state.unread, {});

  t.mock.timers.enable({ apis: ['setTimeout'] });
  env.on.unreadTopics = () => news(['t9', 'p2', 5]);
  const before = env.count('unreadTopics');
  env.emit(...updated(topic('t9', 'p2', 9), 'unarchived'));
  t.mock.timers.tick(1000);
  await settle();
  assert.deepEqual([env.count('unreadTopics'), env.state.unread, sentReads(env)], [before + 1, { t9: P2 }, []], '읽지 않은 글을 읽었다고 보내지 않는다');
});

test('새 글: 다른 기기에서 읽은 것으로 안 뒤에도, 서버가 다시 새 글이라고 하면 믿는다', async () => {
  const env = await setup({ unreadTopics: () => news(['t9', 'p2', 5]) }).ready();
  env.on.unreadTopics = () => news();
  await env.session.readRecents();
  env.on.unreadTopics = () => news(['t9', 'p2', 5]);
  await env.session.readRecents();
  assert.deepEqual([env.state.unread, sentReads(env)], [{ t9: P2 }, []]);
});

test('새 글: 보관한 주제에 온 글은 세지 않는다', async () => {
  const env = await setup().ready();
  env.on.topic = () => ({ ...topic('t7', 'p1', 7), archived: true });
  await env.session.selectTopic('t7');
  await env.session.selectTopic('t1');
  env.emit(...created(message('t7', 5, { delivery_id: null })));
  assert.deepEqual(env.state.unread, {});
});

test('새 글: 지운 주제는 늦은 목록이 되살리지 못하고, 로그아웃하면 모두 버린다 (AC-3.6)', async () => {
  const env = await setup({ unreadTopics: () => news(['t1', 'p1', 3], ['t9', 'p2', 5]) }).ready();
  let wait = deferred();
  env.on.unreadTopics = () => wait.promise;
  let reading = env.session.readRecents();
  await env.session.deleteTopic('t1');
  assert.deepEqual(env.state.unread, { t9: P2 });
  wait.resolve(news(['t1', 'p1', 3], ['t9', 'p2', 5]));
  await reading;
  assert.deepEqual([env.state.unread, sentReads(env)], [{ t9: P2 }, []]);

  wait = deferred();
  reading = env.session.readRecents();
  await env.session.logout();
  assert.deepEqual(env.state.unread, {});
  wait.resolve(news(['t9', 'p2', 5]));
  await reading;
  const reads = env.count('unreadTopics');
  await env.session.readRecents();
  assert.deepEqual([env.state.unread, env.count('unreadTopics')], [{}, reads]);
});

// ---- 알림에서 열기 ----

test('알림: 로그인 전이면 기억했다가 그 주제로 시작하고, 프로젝트도 맞춘다', async () => {
  const env = withHead({ me: () => { throw fail('unauthorized'); } });
  env.session.openFromLink({ topicId: 't9' });
  await env.session.boot();
  assert.deepEqual([env.state.phase, env.state.topicId], ['login', null]);
  env.on.me = () => ({ user_id: 'user_1', display_name: 'Example User' });
  await env.session.login({ username: 'u', password: 'p' });
  await env.live();
  assert.deepEqual([env.state.projectId, env.state.topicId, seqs(env)], ['p2', 't9', [1]]);
});

test('알림: 이미 열린 주제여도 결과물을 닫고, 만료됐으면 같은 사용자가 돌아온 뒤 연다', async () => {
  const env = await setup().ready();
  env.session.openArtifact(art('a'));
  assert.deepEqual(await env.session.openFromLink({ topicId: 't2' }), { ok: true, error: null });
  assert.deepEqual([env.state.topicId, env.state.artifact], ['t2', null]);

  env.session.onUnauthorized();
  env.session.openFromLink({ topicId: 't1' });
  assert.equal(env.state.topicId, 't2');
  await env.session.login({ username: 'u', password: 'p' });
  await env.live(true);
  assert.equal(env.state.topicId, 't1');

  env.session.onUnauthorized();
  env.session.openFromLink({ topicId: 't2' });
  env.on.me = () => ({ user_id: 'user_2', display_name: 'Other User' });
  env.on.topics = () => page([topic('t8', 'p1', 8)]);
  await env.session.login({ username: 'u', password: 'p' });
  await env.live();
  assert.equal(env.state.topicId, 't8', '다른 사용자에게는 넘기지 않는다');
});

test('알림: 지워진 주제로 시작하면 헤드의 첫 주제로 간다', async () => {
  const gone = (id) => { if (id === 't9') throw fail('not_found', 'topic_not_found'); };
  const env = withHead({ messages: (id) => gone(id) ?? page([message(id, 1)]), topic: (id) => gone(id) ?? topic(id, 'ph', 6) });
  env.session.openFromLink({ topicId: 't9' });
  await env.ready();
  assert.deepEqual([env.state.projectId, env.state.topicId], ['ph', 't6']);
});

// ---- 다른 모듈이 쓰는 것 ----

test('onEvent는 모든 주제의 이벤트를 상태에 반영한 뒤 주고, 듣는 쪽 하나의 오류가 다른 쪽을 막지 않는다', async (t) => {
  const env = await setup().ready();
  const seen = [];
  const offs = [
    env.session.onEvent(() => { throw new Error('듣는 쪽의 오류'); }),
    env.session.onEvent((event) => seen.push([event.type, env.state.pending.length])),
  ];
  t.mock.timers.enable({ apis: ['setTimeout'] });
  env.emit('approval.requested', { pending: approval('p', 't9', 'p2') });
  assert.deepEqual(seen, [['approval.requested', 1]]);
  assert.throws(() => t.mock.timers.tick(1), /듣는 쪽의 오류/);
  t.mock.timers.reset();
  offs.forEach((off) => off());
  env.emit('approval.resolved', { pending_id: 'p' });
  assert.deepEqual([seen.length, env.state.pending], [1, []]);
});

test('request: 만료는 한곳에서 알리고, 로그아웃한 뒤의 응답은 버릴 것으로 표시한다', async () => {
  const env = await setup().ready();
  const wait = deferred();
  const late = env.session.request(() => wait.promise);
  await env.session.logout();
  wait.reject(fail('unauthorized'));
  const { ok, stale, error } = await late;
  assert.deepEqual([ok, stale, error.kind, env.state.phase], [false, true, 'unauthorized', 'login']);

  const live = await setup().ready();
  const { error: expired } = await live.session.request(() => { throw fail('unauthorized'); });
  assert.deepEqual([expired, live.state.expired], [{ kind: 'unauthorized', code: null }, true]);
});

test('로그아웃: 쿠키가 있을 때 할 일을 시작하고 화면은 바로 비우며, 세 번 불러도 한 번 보낸다 (AC18)', async () => {
  const env = await setup().ready();
  const wait = deferred();
  const log = [];
  env.session.onBeforeLogout(() => { log.push(['before', env.state.phase]); return wait.promise; });
  env.session.onBeforeLogout(() => { throw new Error('해제하지 못함'); });
  env.session.onForget(() => log.push(['forget', env.state.phase]));
  const first = env.session.logout();
  env.session.logout();
  assert.deepEqual([log, env.state.topicId], [[['before', 'ready'], ['forget', 'login']], null]);
  await settle();
  assert.equal(env.count('logout'), 0);
  // 아직 나가는 중인 로그아웃이 새 로그인의 쿠키를 지우지 않는다.
  const entering = env.session.login({ username: 'u', password: 'p' });
  await settle();
  assert.equal(env.count('login'), 0);
  wait.resolve();
  await Promise.all([first, env.session.logout()]);
  await entering;
  const order = env.calls.map(([name]) => name).filter((name) => ['login', 'logout'].includes(name));
  assert.deepEqual([order, env.state.phase], [['logout', 'login'], 'ready']);
});

test('로그아웃: 할 일이 끝나지 않아도 3초 뒤에는 나간다 (AC18)', async (t) => {
  const env = await setup().ready();
  env.session.onBeforeLogout(() => new Promise(() => {}));
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const leaving = env.session.logout();
  t.mock.timers.tick(2999);
  await settle();
  assert.equal(env.count('logout'), 0);
  t.mock.timers.tick(1);
  await leaving;
  assert.equal(env.count('logout'), 1);
});

test('다시 연결을 누르면 재시도를 기다리지 않고 바로 새로 잇는다', async () => {
  const env = setup();
  let opened = 0;
  const timers = [];
  const session = createSession({
    store: env.store,
    api: { ...env.api, openEvents: async () => { opened += 1; throw fail('network'); } },
    createEventStream: (handlers) => createEventStream({ ...handlers, setTimer: (fn, ms) => timers.push([fn, ms]), clearTimer: () => {} }),
  });
  await session.boot();
  await settle();
  assert.deepEqual([opened, env.state.stream], [1, 'reconnecting']);
  session.wake();
  assert.equal(opened, 2);
  await settle();
  session.wake();
  assert.equal(opened, 3);
});

test('재연결 후 최신 페이지가 확인될 때까지 종결 버튼을 잠근다', async () => {
  const card = (seq, next) => message('t2', seq, {
    card: { cards: [{ type: 'composed', sections: [{ items: [{ kind: 'text', text: `가짜 문의 ${seq}` }] }] }], next },
  });
  const oldCard = card(2, ['종결']);
  const newCard = card(4, ['종결']);
  const env = await setup({ messages: () => page([oldCard], { before: 'c2' }) }).ready();
  const canPress = (message) => buttonState(env.state, env.session.currentTopic(), message).enabled;
  assert.equal(canPress(oldCard), true);

  const earlier = deferred();
  const oldLatest = deferred();
  const newLatest = deferred();
  env.on.messages = (_id, { before }) => before ? earlier.promise : oldLatest.promise;
  const loadingOlder = env.session.loadOlder();
  env.stream.handlers.onState('reconnecting');
  await env.live(true);
  assert.equal(env.state.chat.loading, false);
  assert.equal(canPress(oldCard), false);

  env.on.messages = () => newLatest.promise;
  env.stream.handlers.onState('reconnecting');
  await env.live(true);
  earlier.resolve(page([message('t2', 1)]));
  await loadingOlder;
  assert.equal(canPress(oldCard), false);

  oldLatest.resolve(page([oldCard]));
  await settle();
  assert.equal(canPress(oldCard), false);

  newLatest.resolve(page([card(3, []), newCard]));
  await settle();
  assert.equal(canPress(oldCard), false);
  assert.equal(canPress(newCard), true);
  await env.session.logout();
});

test('첫 주제를 열기 전에 만료됐으면 다시 로그인해 이어받은 연결에서 연다', async () => {
  const env = setup({ topics: () => { throw fail('unauthorized'); } });
  await env.session.boot();
  await env.live();
  assert.deepEqual([env.state.expired, env.state.topicId], [true, null]);
  env.on.topics = () => page([topic('t2', 'p1', 2), topic('t1', 'p1', 1)]);
  await env.session.login({ username: 'u', password: 'p' });
  await env.live(true);
  assert.deepEqual([env.state.projectId, env.state.topicId, seqs(env)], ['p1', 't2', [1]]);
});

test('끊긴 사이 지워진 주제는 이어받은 뒤 목록에서 빠진다', async () => {
  const env = await setup().ready();
  env.on.topics = () => page([topic('t2', 'p1', 2)]);
  await env.live(true);
  assert.deepEqual(env.state.topics.items.map((item) => item.id), ['t2']);
});

test('응답을 잃은 다시 시도는 이미 시작한 답이 있으면 또 보내지 않는다', async () => {
  const failed = message('t2', 2, { state: 'failed', delivery_id: 'd1' });
  const open = async (after) => {
    const env = await setup({ messages: () => page([failed]), retryDelivery: () => { throw fail('network'); } }).ready();
    assert.equal((await env.session.retryDelivery('d1')).ok, false);
    env.on.messages = () => page([failed, ...after]);
    env.on.retryDelivery = () => ({ deliveries: [] });
    assert.equal((await env.session.retryDelivery('d1')).ok, true);
    return env.count('retryDelivery');
  };
  assert.equal(await open([message('t2', 3, { state: 'streaming', delivery_id: 'd2' })]), 1);
  assert.equal(await open([]), 2, '시작한 답이 없으면 다시 보낸다');
  assert.equal(await open([message('t2', 3, { author_profile: 'other', delivery_id: 'd2' })]), 2, '다른 직원의 답은 그 답이 아니다');
});

test('끼워 넣기로 아래로 옮겨진 답을 다시 시도의 답으로 착각하지 않는다', async () => {
  const failed = message('t2', 2, { state: 'failed', delivery_id: 'd1' });
  const running = (seq) => message('t2', seq, { id: 'running', state: 'streaming', delivery_id: 'd9' });
  const env = await setup({ messages: () => page([failed, running(3)]), retryDelivery: () => { throw fail('network'); } }).ready();
  await env.session.retryDelivery('d1');
  const steer = message('t2', 4, { author_kind: 'user' });
  env.emit(...steered(steer, [{ message_id: 'running', seq: 5 }]));
  env.on.messages = () => page([failed, steer, running(5)]);
  env.on.retryDelivery = () => ({ deliveries: [] });
  await env.session.retryDelivery('d1');
  assert.equal(env.count('retryDelivery'), 2);
});

test('목록에 없는 주제를 열어도 그 주제를 안다', async () => {
  const env = await setup().ready();
  env.on.topic = (id) => topic(id, 'p1', 7);
  await env.session.selectTopic('t7');
  assert.equal(env.state.topicId, 't7');
  assert.equal(env.session.currentTopic()?.id, 't7');
});

const rowIds = (list) => list.items.map((item) => item.id);
const updated = (value, reason = 'status') => ['topic.updated', { topic: value, previous_status: value.status, reason }];

test('최근 대화는 연결할 때마다 스스로 읽고, 다시 읽는 동안과 실패한 뒤에도 줄을 둔다', async () => {
  const env = setup({ recentTopics: () => rows(talked('t9', 'p2', 20), talked('t1', 'p1', 10)) });
  await env.session.boot();
  assert.deepEqual([env.count('recentTopics'), env.state.recents.loaded], [0, false]);
  await env.live();
  assert.deepEqual(env.calls.filter(([name]) => name === 'recentTopics'), [['recentTopics', { limit: 30, priority: true }]]);
  assert.deepEqual([rowIds(env.state.recents), env.state.recents.loaded, env.state.recents.loading], [['t9', 't1'], true, false]);
  const wait = deferred();
  env.on.recentTopics = () => wait.promise;
  await env.live(true);
  assert.deepEqual([env.count('recentTopics'), rowIds(env.state.recents), env.state.recents.loading], [2, ['t9', 't1'], true]);
  wait.reject(fail('network'));
  await settle();
  const { items, loaded, loading, error } = env.state.recents;
  assert.deepEqual([items.length, loaded, loading, error], [2, true, false, { kind: 'network', code: null }]);
  env.on.recentTopics = () => rows(talked('t1', 'p1', 30));
  await env.session.readRecents();
  assert.deepEqual([rowIds(env.state.recents), env.state.recents.error], [['t1'], null]);
});

test('최근 대화를 읽는 동안 온 이벤트와 보관·삭제를 늦은 응답이 되돌리지 않는다', async () => {
  const list = () => rows(...['t1', 't2', 't3', 't4'].map((id, i) => talked(id, 'p1', 40 - i)));
  const env = await setup({ recentTopics: list }).ready();
  const wait = deferred();
  env.on.recentTopics = () => wait.promise;
  const reading = env.session.readRecents();
  env.emit(...updated(talked('t1', 'p1', 40, { title: '새 제목', status: 'HOLDING' })));
  env.emit(...created(message('t4', 9, { created_at: at(50) })));
  env.emit(...updated(talked('t2', 'p1', 39)));
  await env.session.deleteTopic('t2');
  await env.session.archiveTopic('t3');
  assert.deepEqual(rowIds(env.state.recents), ['t4', 't1']);
  wait.resolve(list());
  await reading;
  assert.deepEqual([rowIds(env.state.recents), env.state.recents.items[1].title, env.state.recents.items[1].status], [['t4', 't1'], '새 제목', 'HOLDING']);
});

test('다시 연결하면 앞 연결에서 보낸 최근 대화의 응답은 버린다', async () => {
  const old = deferred();
  const env = await setup({ recentTopics: () => old.promise }).ready();
  env.on.recentTopics = () => rows(talked('t1', 'p1', 30));
  await env.live(true);
  old.resolve(rows(talked('t9', 'p2', 20)));
  await settle();
  assert.deepEqual([rowIds(env.state.recents), env.state.recents.loading], [['t1'], false]);
});

test('목록에 없던 주제의 새 글은 1초 안의 것을 모아 한 번 읽는다 (AC-3.9)', async (t) => {
  const env = await setup({ recentTopics: () => rows(talked('t1', 'p1', 10)) }).ready();
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const pass = async (ms) => { t.mock.timers.tick(ms); await settle(); };
  env.emit(...created(message('t1', 5, { created_at: at(20) })));
  await pass(1000);
  assert.equal(env.count('recentTopics'), 1, '목록에 있으면 읽지 않는다');

  env.on.recentTopics = () => rows(talked('t9', 'p2', 30), talked('t1', 'p1', 20));
  env.emit(...created(message('t9', 1)));
  await pass(500);
  env.emit(...created(message('t9', 2)));
  env.emit(...created(message('t8', 1)));
  await pass(499);
  assert.equal(env.count('recentTopics'), 1);
  await pass(1);
  assert.deepEqual([env.count('recentTopics'), rowIds(env.state.recents)], [2, ['t9', 't1']]);
  await pass(5000);
  assert.equal(env.count('recentTopics'), 2);
});

test('읽는 중에 모인 새 글은 끝난 뒤 한 번만 더 읽는다 (AC-3.9)', async (t) => {
  const env = await setup().ready();
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const wait = deferred();
  env.on.recentTopics = () => wait.promise;
  env.session.readRecents();
  for (const seq of [1, 2]) {
    env.emit(...created(message('t9', seq)));
    t.mock.timers.tick(1000);
    await settle();
  }
  assert.equal(env.count('recentTopics'), 2);
  env.on.recentTopics = () => rows(talked('t9', 'p2', 30));
  wait.resolve(rows());
  await settle();
  assert.deepEqual([env.count('recentTopics'), rowIds(env.state.recents), env.state.recents.loading], [3, ['t9'], false]);
});

test('지운 주제의 글로는 읽지 않고, 로그아웃하면 모으던 것과 두 목록을 버린다', async (t) => {
  const env = await setup({ recentTopics: () => rows(talked('t1', 'p1', 10)) }).ready();
  await env.session.deleteTopic('t2');
  t.mock.timers.enable({ apis: ['setTimeout'] });
  env.emit(...created(message('t2', 5)));
  t.mock.timers.tick(1000);
  await settle();
  assert.equal(env.count('recentTopics'), 1);
  await env.session.findTopics({ q: '주제' });
  env.emit(...created(message('t9', 1)));
  const wait = deferred();
  env.on.recentTopics = () => wait.promise;
  env.session.findTopics({ q: '늦음' });
  const before = env.count('recentTopics');
  await env.session.logout();
  wait.resolve(rows(talked('t9', 'p2', 20)));
  t.mock.timers.tick(5000);
  await settle();
  await env.session.findTopics({ q: '나간 뒤' });
  await env.session.readRecents();
  assert.deepEqual([env.count('recentTopics'), env.state.recents.items, env.state.recents.loaded, env.state.found], [before, [], false, null]);
});

test('검색은 마지막 요청만 반영하고, 비운 뒤에 온 응답은 버린다 (AC-3.3)', async () => {
  const env = await setup().ready();
  const waits = { 가: deferred(), 가나: deferred(), 다: deferred() };
  env.on.recentTopics = ({ q }) => waits[q].promise;
  env.session.findTopics({ q: '가' });
  const last = env.session.findTopics({ q: '가나' });
  assert.deepEqual(env.state.found, { projectId: null, q: '가나', items: [], truncated: false, loading: true, error: null });
  waits.가나.resolve({ ...rows(talked('t9', 'p2', 20)), truncated: true });
  await last;
  waits.가.resolve(rows(talked('t1', 'p1', 10)));
  await settle();
  assert.deepEqual([env.state.found.q, rowIds(env.state.found), env.state.found.truncated, env.state.found.loading], ['가나', ['t9'], true, false]);
  assert.deepEqual(env.calls.at(-1), ['recentTopics', { projectId: null, q: '가나', limit: 100, priority: true }]);

  env.session.findTopics({ q: '다' });
  env.session.clearFound();
  waits.다.resolve(rows(talked('t1', 'p1', 10)));
  await settle();
  assert.equal(env.state.found, null);
});

test('검색에 실패하면 이유를 남기고, 같은 것을 다시 찾거나 다시 연결하면 줄을 둔 채 읽는다 (AC-3.3)', async () => {
  const env = await setup().ready();
  env.on.recentTopics = () => { throw fail('server'); };
  await env.session.findTopics({ projectId: 'p2' });
  assert.deepEqual([env.state.found.items, env.state.found.loading, env.state.found.error], [[], false, { kind: 'server', code: null }]);
  env.on.recentTopics = () => rows(talked('t9', 'p2', 20));
  await env.session.findTopics({ projectId: 'p2' });
  assert.deepEqual([rowIds(env.state.found), env.state.found.error], [['t9'], null]);
  const wait = deferred();
  env.on.recentTopics = () => wait.promise;
  const again = env.session.findTopics({ projectId: 'p2' });
  assert.deepEqual([rowIds(env.state.found), env.state.found.loading], [['t9'], true]);
  env.emit(...updated(talked('t8', 'p2', 30), 'created'));
  wait.resolve(rows(talked('t9', 'p2', 20)));
  await again;
  assert.deepEqual(rowIds(env.state.found), ['t8', 't9'], '읽는 동안 온 이벤트는 늦은 응답에 덮이지 않는다');
  env.on.recentTopics = () => rows(talked('t9', 'p2', 20));
  await env.live(true);
  assert.deepEqual([env.state.found.projectId, rowIds(env.state.found)], ['p2', ['t9']]);
});

test('최근 대화와 찾은 목록에서 다른 프로젝트의 주제를 바로 연다 (AC-3.1)', async () => {
  for (const from of ['recents', 'found']) {
    const env = await setup({ recentTopics: ({ q }) => (Boolean(q) === (from === 'found') ? rows(talked('t9', 'p2', 20)) : rows()) }).ready();
    if (from === 'found') await env.session.findTopics({ q: '주제' });
    assert.equal(env.session.topicOf('t9')?.project_id, 'p2', from);
    const opening = env.session.selectTopic('t9');
    assert.deepEqual([env.state.topicId, env.state.projectId, env.session.currentTopic()?.id, rowIds(env.state.topics)], ['t9', 'p2', 't9', ['t9']], from);
    assert.deepEqual(await opening, { ok: true, error: null });
    assert.deepEqual([env.count('topic'), seqs(env)], [0, [1]], '아는 주제는 따로 찾지 않는다');
  }
});

test('다른 프로젝트의 주제도 이름을 바꾸고 보관하고 지우면 두 목록에 바로 보인다 (AC-3.4, AC-3.5)', async () => {
  const env = await setup({ recentTopics: () => rows(talked('t9', 'p2', 20), talked('t8', 'p2', 15), talked('t1', 'p1', 10)) }).ready();
  await env.session.findTopics({ projectId: 'p2' });
  const lists = () => [rowIds(env.state.recents), rowIds(env.state.found)];
  await env.session.renameTopic('t8', '새 제목');
  assert.deepEqual([env.state.recents.items[1].title, env.state.found.items[1].title, env.session.topicOf('t8').title], ['새 제목', '새 제목', '새 제목']);
  assert.deepEqual(env.state.recents.items[1].project_id, 'p2');
  assert.equal((await env.session.archiveTopic('t9')).ok, true);
  assert.deepEqual(lists(), [['t8', 't1'], ['t8', 't1']]);
  const reads = env.count('project');
  assert.equal((await env.session.deleteTopic('t8')).ok, true);
  assert.deepEqual([lists(), env.session.topicOf('t8')], [[['t1'], ['t1']], null]);
  assert.deepEqual([env.count('project'), env.calls.findLast(([name]) => name === 'project')[1]], [reads + 1, 'p2'], '지운 주제의 프로젝트를 다시 읽는다');
  assert.deepEqual([env.state.topicId, env.state.projectId], ['t2', 'p1'], '보던 대화는 그대로다');
});

test('지워진 프로젝트의 주제는 두 목록에서도 빠진다', async () => {
  const env = await setup({ recentTopics: () => rows(talked('t9', 'p2', 20), talked('t1', 'p1', 10)) }).ready();
  env.on.project = () => { throw fail('not_found', 'project_not_found'); };
  env.emit(...updated(talked('t9', 'p2', 20), 'created'));
  await settle();
  assert.deepEqual(rowIds(env.state.recents), ['t1']);
});

test('topicOf는 열린 주제와 메모리의 대화도 알고, 모르면 null이다', async () => {
  const env = await setup().ready();
  env.on.topic = (id) => topic(id, 'p1', 7);
  env.on.archiveTopic = () => { throw fail('conflict', 'topic_busy'); };
  await env.session.selectTopic('t7');
  env.emit(...updated({ ...topic('t7', 'p1', 7), archived: true }, 'archived'));
  assert.equal(env.session.topicOf('t7').archived, true, '보관한 주제는 목록에 없어도 열려 있으면 안다');
  await env.session.selectTopic('t1');
  assert.equal(env.session.topicOf('t7').archived, true);
  assert.deepEqual([env.session.topicOf('none'), env.session.topicOf(null)], [null, null]);
});

test('관제실만 마지막 일반 주제로 돌아가고, 시크릿·보관은 복원하지 않는다', async () => {
  const env = await withHead().ready();
  const s = env.session;
  await s.selectTopic('t5');
  s.setDraft('t5', { text: '이어서' });
  s.setDraft('new:ph', { text: '새 글' });
  await s.selectProject('p1');
  await s.selectProject('ph');
  assert.equal(env.state.topicId, 't5');
  assert.equal(env.state.drafts.t5.text, '이어서');
  assert.equal(env.state.drafts['new:ph'].text, '새 글');
  await s.selectProject('p1');
  env.on.topics = () => page([topic('t6', 'ph', 6), { ...topic('t5', 'ph', 5), secret: true }]);
  await s.selectProject('ph');
  assert.equal(env.state.topicId, 't6');
  await s.selectTopic('t5');
  await s.selectProject('p1');
  env.on.topics = () => page([topic('t6', 'ph', 6), topic('t5', 'ph', 5)]);
  await s.selectProject('ph');
  assert.equal(env.state.topicId, 't6');
  await s.selectTopic('t5');
  await s.selectProject('p1');
  env.on.topics = () => page([topic('t6', 'ph', 6)]);
  await s.selectProject('ph');
  assert.equal(env.state.topicId, 't6');
});

test('관제실 목록보다 먼저 누른 링크가 우선이다', async () => {
  const env = await withHead().ready();
  await env.session.selectTopic('t5');
  await env.session.selectProject('p1');
  let finish;
  env.on.topics = () => new Promise((resolve) => { finish = resolve; });
  const entering = env.session.selectProject('ph');
  await settle();
  env.on.topic = () => topic('t7', 'ph', 7);
  await env.session.openFromLink({ topicId: 't7' });
  finish(page([topic('t6', 'ph', 6), topic('t5', 'ph', 5)]));
  await entering;
  assert.equal(env.state.topicId, 't7');
});

test('관제실 첫 쪽 밖의 주제는 다시 확인하고, 보관됐거나 읽을 수 없으면 첫 주제를 연다', async () => {
  for (const state of ['available', 'archived', 'forbidden', 'other']) {
    const env = await withHead().ready();
    await env.session.selectTopic('t5');
    await env.session.selectProject('p1');
    env.on.topics = (_, { after }) => after ? page([]) : page([topic('t6', 'ph', 6)], { after: 'next' });
    env.on.topic = () => {
      if (state === 'forbidden') throw fail('forbidden');
      return { ...topic('t5', state === 'other' ? 'p1' : 'ph', 5), archived: state === 'archived' };
    };
    await env.session.selectProject('ph');
    assert.equal(env.state.topicId, state === 'available' ? 't5' : 't6', state);
  }
});

const digest = (user, id) => createHash('sha256').update(JSON.stringify([user, 'ph', id])).digest('hex');
const two = (_, { after } = {}) => after ? page([topic('t5', 'ph', 5)]) : page([topic('t6', 'ph', 6)], { after: 'more' });

// 저장과 로그아웃이 공유하는 단일 잠금. 회수돼도 이미 시작한 콜백은 늦게 끝날 수 있다.
function headLocks(query) {
  let held = null;
  const pending = [];
  function grant() {
    if (held || !pending.length) return;
    const task = pending.shift();
    held = task;
    Promise.resolve().then(() => task.run(task.lock)).then(task.resolve, task.reject).finally(() => {
      if (held === task) held = null;
      grant();
    });
  }
  return {
    query: query ? async () => ({ held: held ? [held.lock] : [], pending: pending.map((task) => task.lock) }) : undefined,
    request(name, options, run) {
      const task = { ...deferred(), lock: { name }, run: run ?? options };
      if (options.steal) {
        held?.reject(new DOMException('잠금 회수', 'AbortError'));
        held = null;
        pending.unshift(task);
      } else pending.push(task);
      grant();
      return task.promise;
    },
  };
}

function disk(initial, { query = false } = {}) {
  const data = new Map(initial ? [['hejo.headTopic', initial]] : []);
  return {
    data,
    locks: headLocks(query),
    getItem: (key) => data.get(key) ?? null,
    setItem: (key, value) => data.set(key, value),
    removeItem: (key) => data.delete(key),
  };
}

test('재시작 시 관제실 일반 주제의 해시 하나만 대조하고 다른 사용자와 로그아웃을 구분한다', async () => {
  const storage = disk();
  const { data } = storage;
  const first = await withHead({}, storage).ready();
  await first.session.selectTopic('t5');
  await settle();
  assert.deepEqual([...data.keys()], ['hejo.headTopic']);
  const saved = data.get('hejo.headTopic');
  assert.equal(saved, createHash('sha256').update(JSON.stringify(['user_1', 'ph', 't5'])).digest('hex'));
  const deep = await withHead({ topics: paged(LIMITS.topicPages + 5) }, storage).ready();
  assert.equal(deep.state.topicId, 't5');
  const next = await withHead({
    topics: (_, { after }) => after ? page([topic('t5', 'ph', 5)]) : page([topic('t6', 'ph', 6)], { after: 'more' }),
  }, storage).ready();
  assert.equal(next.state.topicId, 't5');
  const hidden = await withHead({
    topics: () => page([topic('t6', 'ph', 6), { ...topic('t5', 'ph', 5), secret: true }]),
  }, storage).ready();
  assert.equal(hidden.state.topicId, 't6');
  const plain = data.get('hejo.headTopic');
  await hidden.session.selectTopic('t5');
  assert.equal(data.get('hejo.headTopic'), plain);
  assert.notEqual(plain, saved);
  data.set('hejo.headTopic', saved);
  const other = await withHead({ me: () => ({ user_id: 'user_2' }) }, storage).ready();
  assert.equal(other.state.topicId, 't6');
  await other.session.logout();
  assert.equal(data.size, 0);
});

test('재시작 후 두 번째 쪽을 기다리는 동안 이벤트는 자동 선택하지 않고 직접 고른 대화를 지킨다', async () => {
  const saved = createHash('sha256').update(JSON.stringify(['user_1', 'ph', 't5'])).digest('hex');
  const more = deferred();
  const env = await withHead({
    topics: (_, { after }) => after ? more.promise : page([topic('t6', 'ph', 6)], { after: 'more' }),
  }, { getItem: () => saved, setItem() {} }).ready();
  env.emit('topic.updated', { topic: topic('t7', 'ph', 7), reason: 'created' });
  assert.equal(env.state.topicId, null);
  await env.session.selectTopic('t6');
  more.resolve(page([topic('t5', 'ph', 5)]));
  await settle();
  assert.equal(env.state.topicId, 't6');
});

test('관제실 단건 조회가 일시 실패하면 임시로 첫 주제를 열고 다음 방문에 다시 복원한다', async () => {
  const d = disk();
  const env = await withHead({}, d).ready();
  const s = env.session;
  await s.selectTopic('t5');
  await settle();
  await s.selectProject('p1');
  const original = env.on.topics;
  env.on.topics = (id, options) => id === 'ph'
    ? options.after ? page([]) : page([topic('t6', 'ph', 6)], { after: 'more' })
    : original(id, options);
  env.on.topic = () => { throw fail('network'); };
  await s.selectProject('ph');
  assert.equal(env.state.topicId, 't6');
  await s.reload();
  assert.equal(d.getItem('hejo.headTopic'), digest('user_1', 't5'));
  await s.selectProject('p1');
  env.on.topics = original;
  await s.selectProject('ph');
  assert.equal(env.state.topicId, 't5');
});

test('W1 다음 쪽이 한 번 실패해도 저장한 해시를 잃지 않는다', async () => {
  const d = disk(digest('user_1', 't5'));
  const env = await withHead({ topics: (i, o) => { if (o.after) throw fail('network'); return two(i, o); } }, d).ready();
  assert.equal(env.state.topicId, 't6');
  assert.equal(d.data.get('hejo.headTopic'), digest('user_1', 't5'));
});

test('W8 다른 탭이 로그아웃해 지운 뒤 만료된 탭이 다시 쓰지 않는다', async () => {
  const d = disk();
  const env = await withHead({}, d).ready();
  await env.session.selectTopic('t5');
  d.data.clear();
  env.stream.handlers.onUnauthorized();
  await env.session.selectTopic('t6');
  assert.equal(d.data.size, 0);
});

test('W2b 두 번째 읽기가 걸린 채 첫 읽기가 끝나도 마지막 대화를 연다', async () => {
  const d = disk(digest('user_1', 't5'));
  const more = deferred();
  const again = deferred();
  let n = 0;
  const env = await withHead({
    topics: async (id, options) => {
      if (options.after && n === 0) { n = 1; return more.promise; }
      if (!options.after && n === 1) { n = 2; await again.promise; }
      return two(id, options);
    },
  }, d).ready();
  await env.live(true);
  more.resolve(page([topic('t5', 'ph', 5)]));
  await settle();
  const early = env.state.topicId;
  again.resolve();
  await settle();
  await settle();
  assert.deepEqual([early, env.state.topicId], [null, 't5']);
});

test('로그아웃 직전 요청한 대화의 응답이 늦어도 다른 탭이 지운 해시를 복구하지 않는다', async () => {
  const d = disk();
  const env = await withHead({}, d).ready();
  const result = deferred();
  env.on.messages = () => result.promise;
  const reading = env.session.selectTopic('t5');
  d.data.clear();
  env.on.me = () => { throw fail('unauthorized'); };
  result.resolve(page([message('t5', 1)]));
  await reading;
  await settle();
  assert.equal(d.data.size, 0);
});

for (const secret of [false, true]) {
  test(secret ? 'W13 시크릿에서 처음 일반 대화를 여는 사이 다른 탭이 로그아웃한다'
    : 'W12 첫 복원 응답 전에 다른 탭이 로그아웃한다', async () => {
    const d = disk(digest('user_1', secret ? 'gone' : 't5'));
    const late = deferred();
    const env = await withHead({
      topics: () => page([{ ...topic('t6', 'ph', 6), secret }, topic('t5', 'ph', 5)]),
      messages: (id) => id === 't5' ? late.promise : page([]),
    }, d).ready();
    if (secret) {
      assert.equal(env.state.topicId, 't6');
      void env.session.selectTopic('t5');
      await settle();
    }
    assert.equal(env.state.topicId, 't5');
    d.data.clear();
    env.on.me = () => { throw fail('unauthorized'); };
    late.resolve(page([message('t5', 1)]));
    await settle();
    assert.equal(d.data.size, 0);
    await env.session.reload();
    assert.equal(d.data.size, 0);
  });
}

test('기기 저장 확인을 기다리지 않고 대화를 열며 늦은 확인은 다른 선택을 덮지 않는다', async () => {
  const d = disk();
  const env = await withHead({}, d).ready();
  const seen = [];
  d.setItem = (key, value) => seen.push(value);
  const late = deferred();
  env.on.me = () => late.promise;
  await env.session.selectTopic('t5');
  assert.equal(env.state.topicId, 't5');
  await settle();
  assert.deepEqual(seen, []);
  await env.session.selectTopic('t6');
  late.resolve({ user_id: 'user_1' });
  await settle();
  assert.deepEqual(seen, []);
  assert.equal(d.getItem('hejo.headTopic'), digest('user_1', 't6'));
  const count = env.count('me');
  await env.session.reload();
  await settle();
  assert.equal(env.count('me'), count);
});

for (const cause of ['network', 'unauthorized', 'other', 'no-lock', 'lock-error', 'timeout']) {
  test(`저장 직전 확인 실패 시 저장하지 않는다 (${cause})`, async (t) => {
    const d = disk();
    const env = await withHead({}, d).ready();
    const before = d.getItem('hejo.headTopic');
    const late = deferred();
    if (cause === 'no-lock') d.locks.request = undefined;
    else if (cause === 'lock-error') d.locks.request = () => Promise.reject(new Error('unavailable'));
    else if (cause === 'other') env.on.me = () => ({ user_id: 'user_2' });
    else if (cause === 'timeout') {
      t.mock.timers.enable({ apis: ['setTimeout', 'Date'] });
      env.on.me = () => late.promise;
    } else env.on.me = () => { throw fail(cause); };
    await env.session.selectTopic('t5');
    await settle();
    if (cause === 'timeout') {
      t.mock.timers.tick(3000);
      await settle();
      late.resolve({ user_id: 'user_1' });
      await settle();
    }
    assert.equal(d.getItem('hejo.headTopic'), before);
    assert.equal(env.state.topicId, 't5');
    await env.session.logout();
    assert.equal(env.count('logout'), 1);
    assert.equal(d.data.size, 0);
  });
}

test('두 탭에서 잠금 대기 상한이 지나도 로그아웃은 한 번만 하고 대기하던 저장은 버린다', async (t) => {
  const d = disk();
  let signedIn = true;
  const a = await withHead({ logout: () => { signedIn = false; } }, d).ready();
  const b = await withHead({ me: () => {
    if (!signedIn) throw fail('unauthorized');
    return { user_id: 'user_1' };
  } }, d).ready();
  const held = deferred();
  d.locks.request('hejo.headTopic', () => held.promise);
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'] });
  await b.session.selectTopic('t5');
  const leaving = a.session.logout();
  await settle();
  assert.equal(a.count('logout'), 0);
  t.mock.timers.tick(3000);
  await leaving;
  assert.equal(a.count('logout'), 1);
  assert.equal(d.data.size, 0);
  held.resolve();
  await settle();
  assert.equal(d.data.size, 0);
  assert.equal(a.count('logout'), 1);
});

test('먼저 확인 중인 탭이 저장한 뒤 다음 탭의 로그아웃이 그 값을 지운다', async () => {
  const d = disk();
  const a = await withHead({}, d).ready();
  const b = await withHead({}, d).ready();
  const late = deferred();
  b.on.me = () => late.promise;
  await b.session.selectTopic('t5');
  await settle();
  const leaving = a.session.logout();
  await settle();
  assert.equal(a.count('logout'), 0);
  late.resolve({ user_id: 'user_1' });
  await leaving;
  assert.equal(a.count('logout'), 1);
  assert.equal(d.data.size, 0);
});

test('잠금 대기 상한 뒤 로그아웃 도중 새 탭이 열려도 서버가 로그아웃을 끝내고 나서 확인한다', async (t) => {
  const d = disk();
  const hold = deferred();
  const logout = deferred();
  let signedIn = true;
  const a = await withHead({ logout: async () => { await logout.promise; signedIn = false; } }, d).ready();
  d.locks.request('hejo.headTopic', () => hold.promise);
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'] });
  const leaving = a.session.logout();
  t.mock.timers.tick(2000);
  await settle();
  assert.equal(a.count('logout'), 1);
  const b = await withHead({ me: () => {
    if (!signedIn) throw fail('unauthorized');
    return { user_id: 'user_1' };
  } }, d).ready();
  hold.resolve();
  await settle();
  assert.equal(b.count('me'), 1);
  assert.equal(d.data.size, 0);
  logout.resolve();
  await leaving;
  await settle();
  assert.equal(b.count('me'), 2);
  assert.equal(a.count('logout'), 1);
  assert.equal(d.data.size, 0);
});

test('만료 뒤 다른 사용자로 로그인하고 잠금을 쓸 수 없으면 이전 사용자의 해시도 남기지 않는다', async () => {
  const d = disk();
  const env = await withHead({}, d).ready();
  assert.equal(d.getItem('hejo.headTopic'), digest('user_1', 't6'));
  env.stream.handlers.onUnauthorized();
  d.locks.request = undefined;
  env.on.me = () => ({ user_id: 'user_2' });
  await env.session.login({ username: 'b', password: 'x' });
  await env.live();
  assert.equal(env.state.user.user_id, 'user_2');
  assert.equal(d.data.size, 0);
});

// 실제 시간을 기다리지 않고 각 방문의 사용자 확인을 원하는 시점에 끝낸다.
async function revisitBeforeSave(t, visits = 2) {
  const d = disk(undefined, { query: true });
  const env = await withHead({}, d).ready();
  const checks = [];
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'] });
  env.on.me = (signal) => {
    const check = { ...deferred(), signal, overlap: checks.some((prior) => !prior.signal.aborted) };
    checks.push(check);
    return check.promise;
  };
  await env.session.selectTopic('t5');
  await settle();
  for (let i = 0; i < visits; i += 1) {
    t.mock.timers.tick(100);
    await env.session.selectProject('p1');
    await env.session.selectProject('ph');
    await settle();
    assert.equal(env.state.topicId, 't5');
  }
  return { d, env, checks };
}

for (const delay of [1500, 3000, 7000, 8000]) {
  test(`저장 전 두 번 다녀와도 ${delay}ms 뒤 마지막 선택을 저장하고 다시 연다`, async (t) => {
    const { d, checks } = await revisitBeforeSave(t);
    t.mock.timers.tick(delay);
    for (const check of checks) check.resolve({ user_id: 'user_1' });
    await settle();
    assert.equal(d.getItem('hejo.headTopic'), digest('user_1', 't5'));
    assert.equal((await withHead({}, d).ready()).state.topicId, 't5');
  });
}

test('저장 전 빠르게 여러 번 다녀와도 확인은 하나만 남고 로그아웃이 잠금을 회수한다', async (t) => {
  const { d, checks } = await revisitBeforeSave(t, 6);
  const other = await withHead({}, d).ready();
  assert.equal(checks.length, 7);
  assert.ok(checks.every((check) => !check.overlap));
  assert.equal(checks.at(-1).signal.aborted, false);
  assert.equal((await d.locks.query()).pending.length, 0);
  await other.session.logout();
  assert.ok(checks.every((check) => check.signal.aborted));
  for (const check of checks) check.resolve({ user_id: 'user_1' });
  await settle();
  assert.equal(d.data.size, 0);
});

test('저장 전 두 번 다녀온 뒤 실제 10초 만료와 통신 오류만 두 번의 실패로 센다', async (t) => {
  const { env, checks } = await revisitBeforeSave(t);
  t.mock.timers.tick(9999);
  await settle();
  assert.equal(checks.at(-1).signal.aborted, false);
  t.mock.timers.tick(1);
  await settle();
  assert.equal(checks.at(-1).signal.aborted, true);
  // 자리를 옮겨도 앞서 겪은 실제 시간 초과는 잊지 않는다.
  await env.session.selectProject('p1');
  await env.session.selectProject('ph');
  await settle();
  assert.equal(checks.length, 4);
  checks.at(-1).reject(fail('network'));
  await settle();
  await env.session.reload();
  env.session.wake();
  await settle();
  assert.equal(checks.length, 4);
});
