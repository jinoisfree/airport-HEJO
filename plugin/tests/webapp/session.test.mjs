import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ApiError } from '../../dashboard/webapp/js/api.js';
import { createOutbox } from '../../dashboard/webapp/js/outbox.js';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { createStore } from '../../dashboard/webapp/js/store.js';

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
const pendings = (...items) => ({ items, count: items.length, truncated: false, card_topics: [] });

/** 대역. `on.이름`을 바꾸면 그 호출의 답이 바뀐다. */
function setup(overrides = {}) {
  const calls = [];
  const on = {
    status: () => ({ auth_required: true }),
    providers: () => ({ providers: [{ name: 'sso', supports_password: false }, { name: 'pw', supports_password: true }] }),
    login: () => ({ ok: true }),
    me: () => ({ user_id: 'user_1', display_name: 'Example User', email: 'user@example.com' }),
    logout: () => undefined,
    projects: () => [project('p1'), project('p2')],
    project: (id) => project(id),
    head: () => ({ project_id: null }),
    topics: (id) => page(id === 'p1' ? [topic('t2', 'p1', 2), topic('t1', 'p1', 1)] : [topic('t9', 'p2', 9)]),
    topic: (id) => topic(id, id === 't9' ? 'p2' : 'p1', Number(id.slice(1))),
    messages: (id) => page([message(id, 1)]),
    pending: () => pendings(),
    respond: () => ({ state: 'resolved' }),
    ...overrides,
  };
  const api = Object.fromEntries(Object.keys(on).map((name) => [name, async (...args) => {
    calls.push([name, ...args]);
    return on[name](...args);
  }]));
  const streams = [];
  const store = createStore();
  const session = createSession({
    api, store,
    createEventStream(handlers) {
      const stream = { handlers, log: [], start() { this.log.push('start'); }, stop() { this.log.push('stop'); }, wake() { this.log.push('wake'); }, lastId: () => null };
      streams.push(stream);
      return stream;
    },
  });
  const env = {
    api, on, calls, store, session, streams,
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

test('첫 바이트 뒤에 읽고 첫 프로젝트의 주제 목록을 연다', async () => {
  const env = setup();
  await env.session.boot();
  assert.equal(env.count('pending') + env.count('topics'), 0);
  await env.live();
  assert.deepEqual([env.state.projectId, env.state.listOpen, env.state.topicId], ['p1', true, null]);
  assert.deepEqual(env.state.topics.items.map((item) => item.id), ['t2', 't1']);
});

test('헤드는 맨 앞에 두고, 미지정이거나 실패해도 일반 프로젝트는 동작한다 (AC10)', async () => {
  const head = project('ph', { kind: 'head' });
  const good = await setup({ head: () => ({ project_id: 'ph' }), project: () => head }).ready();
  assert.deepEqual([good.state.projects.map((item) => item.id), good.state.headProjectId], [['ph', 'p1', 'p2'], 'ph']);
  for (const answer of [() => ({ project_id: null }), () => { throw fail('server'); }]) {
    const env = await setup({ head: answer }).ready();
    assert.deepEqual([env.state.projects.map((item) => item.id), env.state.headProjectId, env.state.projectId], [['p1', 'p2'], null, 'p1']);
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
  assert.deepEqual([env.state.listOpen, env.state.chat.loading], [false, false]);
});

test('다른 프로젝트의 대기 주제를 열면 프로젝트를 맞춘다', async () => {
  const env = await setup({ pending: () => pendings(approval('pnd', 't9', 'p2')) }).ready();
  await env.session.selectTopic('t9');
  assert.deepEqual([env.state.projectId, env.state.topicId, env.state.topics.items.map((item) => item.id)], ['p2', 't9', ['t9']]);
});

test('다른 프로젝트를 보다가 목록을 닫으면 열린 주제의 프로젝트로 돌아온다', async () => {
  const env = await setup().ready();
  await env.session.selectTopic('t1');
  env.session.openList();
  await env.session.selectProject('p2');
  assert.deepEqual([env.state.projectId, env.state.listOpen, env.state.topicId], ['p2', true, 't1']);
  env.session.closeList();
  await settle();
  assert.deepEqual([env.state.projectId, env.state.topics.items.map((item) => item.id)], ['p1', ['t2', 't1']]);
});

test('지워진 주제는 대화 오류로 알린다', async () => {
  const gone = () => { throw fail('not_found', 'topic_not_found'); };
  const env = await setup({ messages: gone, topic: gone }).ready();
  await env.session.selectTopic('t1');
  assert.deepEqual([env.state.chat.error, env.state.chat.loading], [{ kind: 'not_found', code: 'topic_not_found' }, false]);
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
  assert.equal(env.count('topics'), topics);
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
    const outbox = createOutbox({ api: env.api, store: env.store, now: () => 0, newId: () => `c${(count += 1)}`, onUnauthorized() {} });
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
