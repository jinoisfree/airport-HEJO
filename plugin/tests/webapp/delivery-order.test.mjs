import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createApi } from '../../dashboard/webapp/js/api.js';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { createStore } from '../../dashboard/webapp/js/store.js';

const page = (items, before = null) => ({ items, page: { limit: 30, before, after: null } });
const topic = (id) => ({ id, project_id: 'p1', title: id, flight_no: Number(id.slice(1)), status: 'BOARDING', archived: false, pending_count: 0 });
const message = (topicId, seq) => ({
  topic_id: topicId, id: `${topicId}-m${seq}`, seq, author_kind: 'user', state: 'completed',
  text: '요청', created_at: '2026-01-01T00:00:00Z',
});
const delivery = (topicId, n) => ({
  id: `${topicId}-d${n}`, message_id: `${topicId}-m${n}`, topic_session_id: `${topicId}-session`,
  recipient_profile: 'atlas', state: n === 1 ? 'running' : 'queued', reply_message_id: null, error: null,
});
const result = (id, queue, before = null) => ({ ...page([message(id, 1), message(id, 2)], before), delivery_queue: queue });
const original = [delivery('t1', 1), delivery('t1', 2)];
const ready = () => new Promise((resolve) => setImmediate(resolve));
const deferred = () => Promise.withResolvers();

/** 브라우저는 진짜 API와 session을 쓰며 서버의 페이지와 구독 상태만 시험이 정한다. */
async function setup() {
  const topics = [topic('t1'), topic('t2')];
  const project = { id: 'p1', name: '프로젝트', kind: 'general', status: 'BOARDING', members: [] };
  const reads = [];
  let onMessages = (id) => result(id, id === 't1' ? original : []);
  const fetch = async (url) => {
    const { pathname, searchParams } = new URL(url);
    const path = pathname.replace('/api/plugins/hejo_app', '');
    let value;
    const chat = /^\/topics\/(t[12])\/messages$/.exec(path);
    if (chat) {
      const [, id] = chat;
      reads.push({ id, query: Object.fromEntries(searchParams) });
      value = await onMessages(id, searchParams);
    } else {
      const fixtures = {
        '/api/status': { auth_required: true }, '/api/auth/me': { user_id: 'user_example', display_name: '사용자' },
        '/projects': page([project]), '/projects/p1/topics': page(topics), '/projects/p1': project,
        '/topics/t1': topics[0], '/topics/t2': topics[1], '/head': { profile: '', project_id: null },
        '/pending': { items: [], count: 0, card_topics: [] },
        '/recent-topics': { items: [] }, '/unread-topics': { items: [] }, '/agents': { items: [] },
      };
      value = fixtures[path];
      if (value === undefined) throw new Error(`Unexpected route: ${path}`);
    }
    return new Response(JSON.stringify(value), { status: 200 });
  };
  const api = createApi({ fetch, base: 'https://example.com' });
  const store = createStore();
  let feed;
  const session = createSession({
    api, store, ui: {},
    createEventStream(handlers) { feed = handlers; return { start() {}, stop() {}, wake() {} }; },
  });
  function resume(resumed = true) {
    feed.onState('live');
    feed.onReady({ resumed });
  }
  await session.boot();
  resume(false);
  await ready();
  await session.selectTopic('t1');
  assert.equal(store.get().topicId, 't1');
  assert.deepEqual(store.get().chat.deliveryQueue, original);
  return {
    api, session, store, reads, resume,
    get queue() { return store.get().chat.deliveryQueue; },
    respond(handler) { onMessages = handler; },
    disconnect() { feed.onState('reconnecting'); },
    complete() {
      feed.onEvent({ type: 'message.completed', id: null, data: {
        topic_id: 't1', message: { ...message('t1', 3), author_kind: 'agent', state: 'cancelled', delivery_id: original[0].id },
        delivery: { ...original[0], state: 'failed' },
      } });
    },
  };
}

test('열린 주제의 전달이 끝나면 그 주제의 대기열을 다시 읽는다', async () => {
  const env = await setup();
  const before = env.reads.length;
  env.respond(() => result('t1', [original[1]]));
  env.complete();
  assert.equal(env.queue, null);
  await ready();
  assert.equal(env.reads.length, before + 1);
  assert.deepEqual(env.queue, [original[1]]);
});

test('최신 페이지 조회 중 취소되면 늦은 큐를 버리고 한 번 더 조회한다', async (t) => {
  const env = await setup();
  assert.ok(env.reads.every(({ query }) => query.include_queue === '1'));
  const before = env.reads.length;
  const old = deferred(), fresh = deferred();
  t.after(() => { old.resolve(result('t1', original)); fresh.resolve(result('t1', [original[1]])); });
  env.respond(() => env.reads.length === before + 1 ? old.promise : fresh.promise);
  const reload = env.session.reload();
  await ready();
  env.complete();
  assert.equal(env.queue, null);
  old.resolve(result('t1', original));
  await ready();
  assert.equal(env.queue, null);
  assert.equal(env.reads.length, before + 2);
  fresh.resolve(result('t1', [original[1]]));
  await reload;
  assert.deepEqual(env.queue, [original[1]]);
});

test('연결이 다시 열려도 이전 세대 응답은 대기열을 복원하지 못한다', async (t) => {
  const env = await setup();
  const before = env.reads.length;
  const old = deferred(), fresh = deferred();
  t.after(() => { old.resolve(result('t1', original)); fresh.resolve(result('t1', [])); });
  env.respond(() => env.reads.length === before + 1 ? old.promise : fresh.promise);
  const reload = env.session.reload();
  await ready();
  env.disconnect();
  assert.equal(env.queue, null);
  env.resume();
  await ready();
  assert.equal(env.reads.length, before + 2);
  old.resolve(result('t1', original));
  await reload;
  assert.equal(env.queue, null);
  fresh.resolve(result('t1', []));
  await ready();
  assert.deepEqual(env.queue, []);
});

test('다른 주제에서 돌아오면 이전 순위를 지우고 최신 조회로만 채운다', async (t) => {
  const env = await setup();
  const late = deferred(), fresh = deferred();
  t.after(() => { late.resolve(result('t1', [])); fresh.resolve(result('t1', [original[1]])); });
  const before = env.reads.length;
  env.respond((id) => id === 't2' ? result(id, [delivery(id, 2)]) : env.reads.length === before + 1 ? late.promise : fresh.promise);
  const reload = env.session.reload();
  await ready();
  await env.session.selectTopic('t2');
  late.resolve(result('t1', []));
  await reload;
  assert.equal(env.store.get().topicId, 't2');
  assert.deepEqual(env.queue, [delivery('t2', 2)]);
  const back = env.session.selectTopic('t1');
  assert.equal(env.queue, null);
  fresh.resolve(result('t1', [original[1]]));
  await back;
  assert.deepEqual(env.queue, [original[1]]);
  await env.api.messages('t1', { before: 'older', includeQueue: true });
  assert.deepEqual(env.reads.at(-1).query, { limit: '30', before: 'older' });
});
