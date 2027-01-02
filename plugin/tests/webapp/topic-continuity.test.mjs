import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { createStore } from '../../dashboard/webapp/js/store.js';
import { createUi } from '../../dashboard/webapp/js/ui.js';

const example = JSON.parse(readFileSync(new URL('../../../docs/api-examples/plugin/event-topic-updated-continuation.json', import.meta.url)));
const { continued_from: old, ...queriedTarget } = example.data.topic;
const { id: next, project_id: projectId } = queriedTarget;
const source = { ...example.data.topic, id: old, flight_no: 7, continued_from: undefined, dev_link: null };
const other = { ...source, id: 'other', flight_no: 1 };
const page = (items) => ({ items, page: { before: null, after: null, limit: 30 } });
const settle = () => new Promise((resolve) => setImmediate(resolve));
const note = { id: 'notice', topic_id: next, seq: 1, author_kind: 'agent', author_profile: 'default', text: '인계', state: 'completed' };

async function room() {
  const store = createStore();
  const document = Object.assign(new EventTarget(), { visibilityState: 'visible' });
  const project = { id: projectId, name: '관제실', kind: 'head', members: [], status: 'DEPARTED' };
  const api = {
    status: () => ({ auth_required: true }), me: () => ({ user_id: 'example' }),
    projects: () => [project], project: () => project,
    head: () => ({ profile: 'default', project_id: projectId }), agents: () => ({ items: [] }),
    pending: () => ({ items: [], card_topics: [] }), recentTopics: () => ({ items: [] }), unreadTopics: () => ({ items: [] }),
    topics: () => page([source, other]), messages: (id) => page(id === next ? [note] : []),
  };
  let events;
  const session = createSession({ api, store, window: { document }, ui: { toast() {} },
    createEventStream(handlers) { events = handlers; return { start() {}, stop() {} }; },
  });
  await session.boot();
  events.onState('live');
  events.onReady({ resumed: false });
  await settle();
  assert.equal(store.get().topicId, old);
  const emit = (topic = {}, data = {}) => events.onEvent({ type: example.event, id: example.id,
    data: { ...example.data, topic: { ...example.data.topic, ...topic }, ...data } });
  const reconnect = () => {
    events.onState('reconnecting');
    events.onState('live');
    events.onReady({ resumed: true });
  };
  return { api, store, session, emit, reconnect, events, document };
}

test('HJ106 실제 보고 있는 관제실 원본만 한 번 이어 열고 원본을 다시 볼 수 있다', async () => {
  const { store, emit, session, api } = await room();
  const followed = [];
  session.onContinuation(source => followed.push([source, store.get().topicId, store.get().chat.items[0]?.id]));
  let reads = 0;
  api.messages = (id) => {
    if (id === next) reads++;
    return page(id === next ? [note] : []);
  };
  emit();
  emit();
  await settle();
  assert.equal(store.get().topicId, next);
  assert.equal(store.get().chat.items[0].id, note.id);
  await session.selectTopic(old);
  emit();
  await settle();
  assert.equal(store.get().topicId, old);
  assert.equal(reads, 1);
  assert.deepEqual(followed, [[old, next, note.id]]);
});

test('HJ106 재생·이전 서버·다른 주제·다른 프로젝트·보관·시크릿·상태 변경은 전환하지 않는다', async () => {
  for (const [topic, data] of [
    [{ continued_from: undefined }], [{ continued_from: other.id }], [{ project_id: 'elsewhere' }],
    [{ archived: true }], [{ secret: true }], [{}, { reason: 'status' }],
  ]) {
    const { store, emit } = await room();
    emit(topic, data);
    await settle();
    assert.equal(store.get().topicId, old);
  }
});

test('HJ106 초안·첨부·창·다른 화면·숨긴 탭을 유지하고 나중에 같은 이벤트가 와도 전환하지 않는다', async () => {
  for (const change of [{ drafts: { [old]: { text: '작성 중', to: [] } } }, { uploads: { [old]: [{}] } },
    { sheet: { name: 'settings' } }, { drawer: 'left' }, { artifact: {} }, { confirm: {} }, { voice: { phase: 'speaking' } },
    { stream: 'reconnecting' }, { secureScreen: {} }, null]) {
    const { store, emit, document } = await room();
    const before = store.get();
    if (change) store.update((state) => ({ ...state, ...change }));
    else document.visibilityState = 'hidden';
    emit();
    await settle();
    assert.equal(store.get().topicId, old);
    if (change?.drafts) assert.equal(store.get().drafts[old].text, '작성 중');
    store.update(() => before);
    document.visibilityState = 'visible';
    emit();
    await settle();
    assert.equal(store.get().topicId, old);
  }
});

test('HJ106 첫 페이지 실패 또는 도중에 바뀐 선택이 있으면 이전 화면이나 사용자 선택을 유지한다', async () => {
  for (const action of ['failure', 'other', 'return', 'draft']) {
    const { store, emit, api, session } = await room();
    let resolve, reject;
    const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
    api.messages = (id) => id === next ? promise : page([]);
    emit();
    assert.equal(store.get().topicId, old);
    if (action === 'other' || action === 'return') await session.selectTopic(other.id);
    if (action === 'return') await session.selectTopic(old);
    if (action === 'draft') session.setDraft(old, { text: '늦은 글', to: [] });
    if (action === 'failure') reject(new Error('offline'));
    else resolve(page([note]));
    await settle();
    assert.equal(store.get().topicId, action === 'other' ? other.id : old);
    if (action === 'draft') assert.equal(store.get().drafts[old].text, '늦은 글');
  }
});

test('HJ106 뒤로 가서 서랍에서 같은 원본을 다시 고르면 대기 중인 자동 이동을 취소한다', async () => {
  const { store, emit, api, session } = await room();
  const ui = createUi({ store });
  let finish;
  api.messages = () => new Promise((resolve) => { finish = resolve; });
  emit();
  ui.openDrawer('right');
  assert.equal(store.get().drawer, 'right');
  const opening = session.selectTopic(old);
  ui.closeDrawer();
  await opening;
  finish(page([note]));
  await settle();
  assert.equal(store.get().topicId, old);
  assert.equal(store.get().chat.topicId, old);
});

test('HJ106 자동 이동을 기다리다가 직접 후속 주제를 고르면 늦은 응답이 새 글과 초안을 덮지 않는다', async () => {
  const { store, emit, api, session } = await room();
  let finish;
  api.messages = () => new Promise((resolve) => { finish = resolve; });
  emit();
  const latest = { ...note, id: 'newer', seq: 2, text: '도착한 글' };
  api.messages = () => page([note, latest]);
  await session.selectTopic(next);
  session.setDraft(next, { text: '후속 초안', to: [] });
  finish(page([note]));
  await settle();
  assert.equal(store.get().topicId, next);
  assert.deepEqual(store.get().chat.items.map((item) => item.id), [note.id, latest.id]);
  assert.equal(store.get().drafts[next].text, '후속 초안');
});

test('자동 전환 첫 페이지가 재접속을 가로지르면 현재 세대의 대상과 페이지로만 연다', async (t) => {
  const { api, store, session, emit, reconnect, events } = await room();
  const late = Promise.withResolvers();
  const currentPage = Promise.withResolvers();
  const newest = { ...note, id: 'fresh' };
  const stale = { ...note, id: 'late-old-page' };
  const staleEvent = { ...note, id: 'late-old-event', seq: 2, delivery_id: 'old-delivery', state: 'streaming' };
  const waiting = { ...note, id: 'fresh-user', seq: 2, author_kind: 'user', author_profile: null };
  const queue = [{
    id: 'fresh-delivery', message_id: 'fresh-user', recipient_profile: 'default', topic_session_id: 'session', state: 'queued',
  }];
  const freshPage = { ...page([newest, waiting]), delivery_queue: queue };
  t.after(() => { late.resolve(page([stale])); currentPage.resolve(freshPage); });
  const followed = [];
  let reads = 0;
  let targets = 0;
  api.topic = (id) => { assert.equal(id, next); targets++; return queriedTarget; };
  api.messages = (id, options) => {
    if (id !== next) return page([]);
    assert.equal(options.includeQueue, true);
    reads++;
    return reads === 1 ? late.promise : currentPage.promise;
  };
  session.onContinuation(() => followed.push(store.get().chat.items.map(({ id }) => id)));
  emit();
  events.onEvent({ type: 'message.created', data: { topic_id: next, message: staleEvent, deliveries: [] } });
  reconnect();
  await settle();
  assert.equal(store.get().topicId, old);
  assert.equal(store.get().chat.latestUnconfirmed, false);
  late.resolve({ ...page([stale]), delivery_queue: [] });
  await settle();
  assert.deepEqual([reads, targets, store.get().topicId], [2, 1, old]);
  const renamed = { ...queriedTarget, title: '새 제목' };
  events.onEvent({ type: example.event, data: { ...example.data, topic: renamed, previous_status: renamed.status, reason: 'renamed' } });
  currentPage.resolve(freshPage);
  await settle();
  assert.deepEqual([reads, targets, store.get().topicId], [2, 1, next]);
  assert.equal(session.currentTopic().title, renamed.title);
  assert.deepEqual(followed, [['fresh', 'fresh-user']]);
  assert.deepEqual(store.get().chat.deliveryQueue, queue);
});

test('재접속 뒤 후속 주제가 보관됐으면 이전 페이지가 도착해도 열지 않는다', async () => {
  const { api, store, emit, reconnect } = await room();
  const late = Promise.withResolvers();
  let reads = 0;
  api.topic = () => ({ ...queriedTarget, archived: true });
  api.messages = (id) => {
    if (id !== next) return page([]);
    reads++;
    return late.promise;
  };
  emit();
  reconnect();
  await settle();
  late.resolve(page([note]));
  await settle();
  assert.equal(store.get().topicId, old);
  assert.equal(reads, 1);
});
