// 헤드가 바꾼 설정의 줄과 카드(계약 6절 **헤드가 바꾸는 설정**). 진짜 store·session·api에 화면을 붙이고 서버와 DOM만 대역으로 채운다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { createApi } from '../../dashboard/webapp/js/api.js';
import { errorText } from '../../dashboard/webapp/js/contract.js';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { groupChanges, lineOf, openSettingSeq, planOf } from '../../dashboard/webapp/js/settingchanges.js';
import { createStore, waitingCount } from '../../dashboard/webapp/js/store.js';

class FakeNode {
  constructor() { this.childNodes = []; this.parentNode = null; }
  append(...nodes) {
    for (const item of nodes) {
      const node = item instanceof FakeNode ? item : new FakeText(item);
      node.parentNode = this;
      this.childNodes.push(node);
    }
  }
  replaceChildren(...nodes) { this.childNodes = []; this.append(...nodes); }
  get textContent() { return this.childNodes.map((node) => node.textContent).join(''); }
  set textContent(value) { this.replaceChildren(...(value === '' ? [] : [new FakeText(value)])); }
}
class FakeText extends FakeNode {
  constructor(value) { super(); this.data = String(value); }
  get textContent() { return this.data; }
}
class FakeElement extends FakeNode {
  constructor(tag) { super(); this.nodeName = tag.toUpperCase(); this.attributes = {}; this.dataset = {}; this.listeners = {}; this.disabled = false; }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  get hidden() { return 'hidden' in this.attributes; }
  set hidden(value) { if (value) this.attributes.hidden = ''; else delete this.attributes.hidden; }
  addEventListener(name, fn) { this.listeners[name] = fn; }
  /** 꺼진 단추와 체크는 눌러지지 않는다. */
  click() {
    if (this.disabled) return;
    if (this.attributes.type === 'checkbox') { this.checked = !this.checked; this.listeners.change(); } else this.listeners.click();
  }
}
globalThis.Node = FakeNode;
globalThis.document = {
  createElement: (tag) => new FakeElement(tag),
  createTextNode: (value) => new FakeText(value),
  importNode: () => new FakeElement('svg'),
  getElementById: () => ({ content: { querySelector: () => ({}) } }),
};
const { createSettingChanges } = await import('../../dashboard/webapp/js/views/settingchanges.js');

// ── 도우미 ──

const example = (name) => JSON.parse(readFileSync(new URL(`../../../docs/api-examples/plugin/${name}.json`, import.meta.url), 'utf8'));
const TOPIC = example('topics-get-setting').response;
const [ASK, ANSWER] = example('messages-list-setting').response.items;
const [, , MODE, TOOL] = ANSWER.setting_changes;
const CARD = MODE.card_id;
const LOGOUT = { ...MODE, id: 'set_example_5', key: 'app.logout', label: '로그아웃', target_label: '', area: 'app', mac_only: true, note: '되돌릴 수 없어요.' };
const LOCAL = 'https://example.com/api/plugins/hejo_app';

const settle = async () => { for (let i = 0; i < 6; i += 1) await new Promise((resolve) => { setImmediate(resolve); }); };
function deferred() {
  const own = {};
  own.promise = new Promise((resolve) => { own.resolve = resolve; });
  return own;
}
function* within(node) {
  for (const child of node.childNodes) if (child instanceof FakeElement && !child.hidden) { yield child; yield* within(child); }
}

/** 설정 카드가 기다리는 주제를 연 화면. `on.post`가 카드·되돌리기 요청의 답 [상태, 본문]이다. */
async function setup({ changes = ANSWER.setting_changes, items = null, on = {} } = {}) {
  const calls = [];
  const server = {
    items: items ?? [ASK, { ...ANSWER, setting_changes: changes }], topic: TOPIC, post: () => [500, {}], messages: null, ...on,
  };
  const page = (list, before = null) => ({ items: list, page: { limit: 30, before, after: null } });
  const routes = [
    [/\/api\/status$/, () => ({ auth_required: true })],
    [/\/api\/auth\/me$/, () => ({ user_id: 'user_example_1', display_name: 'Example User' })],
    [/\/projects$/, () => page([{ id: 'proj_example_1', name: '웹앱', kind: 'general', members: [] }, ...(server.made ?? [])])],
    [/\/projects\/[^/]+$/, () => ({ id: TOPIC.project_id, name: '관제실', kind: 'head', members: [] })],
    [/\/topics$/, () => page([server.topic])],
    [/\/messages$/, (query) => (server.messages ? server.messages(query, page) : page(server.items))],
    [/\/topics\/[^/]+$/, () => server.topic],
    [/\/pending$/, () => ({ items: [], truncated: false, card_topics: server.topic.setting_waiting ? [{ topic_id: TOPIC.id, project_id: TOPIC.project_id }] : [] })],
    [/\/unread-topics$/, () => ({ items: [] })],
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
  const view = createSettingChanges({ store, session, ui: { toast: (text, options) => toasts.push([text, options.tone]) } });
  const env = {
    server, session, store, toasts, view,
    get state() { return store.get(); },
    get answer() { return env.state.chat.items.find(({ id }) => id === ANSWER.id); },
    draw() { if (env.answer) view.update(env.answer, env.state.settingAnswers); },
    async wait() { await settle(); env.draw(); },
    all: (id) => [...within({ childNodes: [view.node] })].filter((node) => node.dataset.testid === id),
    one: (id) => env.all(id)[0] ?? null,
    get lines() { return env.all('change-line').map((node) => node.childNodes.map((child) => child.textContent)); },
    get posts() { return calls.filter(({ method }) => method === 'POST').map(({ path, body }) => [path, body]); },
    get reads() { return calls.filter(({ path }) => path.includes('/messages')).length; },
    get lists() { return calls.filter(({ path }) => /^\/projects(\?|$)/.test(path)).length; },
    async complete(message) {
      stream.onEvent({ id: null, type: 'message.completed', data: { topic_id: TOPIC.id, message, delivery: null } });
      await env.wait();
    },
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
const settled = (change, state, more) => ({ ...change, state, resolved_at: '2026-01-02T11:05:00Z', ...more });
const { setting_waiting: _, ...DONE_TOPIC } = TOPIC;

// ── 판정 ──

test('끝난 줄의 상태 글: 모르는 값은 글도 되돌리기도 없다', () => {
  const texts = {
    applied: '바꿈', sent: '맥 앱에 보냈어요', denied: '취소함', expired: '시간이 지나 취소됨', stale: '그 사이 값이 바뀌어 적용하지 않음',
    failed: '바꾸지 못함', unconfirmed: '결과를 확인하지 못함', undone: '되돌림', later: '', constructor: '',
  };
  for (const [state, text] of Object.entries(texts)) assert.equal(lineOf({ ...MODE, state }).text, text, state);
  assert.equal(lineOf({ ...MODE, state: 'applied', can_undo: true }).canUndo, true);
  assert.equal(lineOf({ ...MODE, state: 'applied', can_undo: false }).canUndo, false);
  assert.equal(lineOf({ ...MODE, state: 'later', can_undo: true }).canUndo, false);
  assert.equal(lineOf({ ...MODE, state: 'failed', note: '도구를 찾지 못했어요.' }).note, '도구를 찾지 못했어요.');
  assert.equal(lineOf({ ...MODE, state: 'denied', note: '지우면 되돌릴 수 없어요.' }).note, null);
});

test('기다리는 줄은 card_id마다 카드 하나로 묶고 나머지는 온 순서의 줄이다', () => {
  const other = { ...TOOL, id: 'x', card_id: 'scd_example_2' };
  const done = settled(TOOL, 'applied', { id: 'y' });
  const { lines, cards } = groupChanges([...ANSWER.setting_changes, other, done]);
  assert.deepEqual(lines.map(({ id }) => id), ['set_example_1', 'set_example_2', 'y']);
  assert.deepEqual(cards.map(({ id, rows }) => [id, rows.map((row) => row.id)]), [[CARD, [MODE.id, TOOL.id]], ['scd_example_2', ['x']]]);
});

test('단추 글과 only: 맥 앱 전용 줄은 세지 않되 빼지 않는다', () => {
  assert.deepEqual(planOf([MODE, TOOL], []), { label: '모두 바꾸기', canApply: true, only: [MODE.id, TOOL.id] });
  assert.deepEqual(planOf([MODE, TOOL], [TOOL.id]), { label: '고른 것만 바꾸기', canApply: true, only: [MODE.id] });
  assert.deepEqual(planOf([MODE, TOOL], [MODE.id, TOOL.id]), { label: '고른 것만 바꾸기', canApply: false, only: [] });
  assert.deepEqual(planOf([MODE], []), { label: '바꾸기', canApply: true, only: [MODE.id] });
  assert.deepEqual(planOf([MODE], [MODE.id]), { label: '바꾸기', canApply: false, only: [] });
  assert.deepEqual(planOf([MODE, LOGOUT, TOOL], [MODE.id]), { label: '고른 것만 바꾸기', canApply: true, only: [LOGOUT.id, TOOL.id] });
  assert.deepEqual(planOf([LOGOUT], []), { label: null, canApply: false, only: [LOGOUT.id] });
});

test('상태가 바뀔 줄은 기다리는 줄, 맥에 보낸 줄, 맥에 보낸 되돌리기다', () => {
  const seqOf = (change, answers = {}) => openSettingSeq([ASK, { ...ANSWER, setting_changes: [change] }], answers);
  assert.equal(seqOf(MODE), 2);
  assert.equal(seqOf({ ...MODE, state: 'sent' }), 2);
  for (const state of ['applied', 'denied', 'undone', 'unconfirmed', 'later']) assert.equal(seqOf({ ...MODE, state }), Infinity, state);
  const sent = { [MODE.id]: { undoSent: true } };
  assert.equal(seqOf({ ...MODE, area: 'app', state: 'applied' }, sent), 2);
  assert.equal(seqOf({ ...MODE, area: 'app', state: 'undone' }, sent), Infinity);
  assert.equal(seqOf({ ...MODE, area: 'app', state: 'applied', can_undo: true }, sent), Infinity, '맥이 되돌리지 못해 다시 누를 수 있다');
  assert.equal(seqOf({ ...MODE, state: 'applied' }, sent), Infinity, '서버 설정의 되돌리기는 그 자리에서 끝난다');
});

// ── 줄과 카드 ──

test('답 아래에 바뀐 줄과 카드 하나가 보인다', async () => {
  const env = await setup();
  assert.deepEqual(env.lines, [['추론 (atlas)', '보통 → 높음', '바꿈', '되돌리기'], ['테마', '알 수 없음 → 다크', '맥 앱에 보냈어요']]);
  assert.equal(env.all('change-card').length, 1);
  assert.deepEqual(env.all('change-check').map((box) => [box.dataset.changeId, box.checked, box.disabled]), [[MODE.id, true, false], [TOOL.id, true, false]]);
  assert.ok(env.one('change-card').textContent.includes('승인 방식 (atlas)항상 묻기 → 스마트'));
  assert.equal(env.one('change-apply').textContent, '모두 바꾸기');
  assert.equal(env.one('change-deny').textContent, '취소');
});

test('설정이 없거나 아직 쓰는 중인 답에는 아무것도 보이지 않는다', async () => {
  const env = await setup();
  env.view.update({ ...ANSWER, setting_changes: undefined }, {});
  assert.equal(env.view.node.hidden, true);
  env.view.update({ ...ANSWER, state: 'streaming' }, {});
  assert.equal(env.view.node.hidden, true);
  env.view.update(ANSWER, {});
  assert.equal(env.view.node.hidden, false);
});

test('이름, 값, 덧붙일 말의 꺾쇠는 글자로 남는다', async () => {
  const tag = '<img src=x onerror=a()>';
  const bad = { label: tag, target_label: tag, before_label: tag, after_label: tag, note: tag };
  const env = await setup({ changes: [{ ...MODE, ...bad }, settled(TOOL, 'failed', bad)] });
  assert.deepEqual(env.lines, [[`${tag} (${tag})`, `${tag} → ${tag}`, '바꾸지 못함', tag]]);
  assert.ok(env.one('change-card').textContent.includes(`${tag} (${tag})${tag} → ${tag}${tag}`));
  assert.ok(![...within(env.view.node)].some((node) => node.nodeName === 'IMG'));
});

// ── 답하기 ──

test('모두 바꾸기: 보인 줄을 적어 보내고 응답으로 줄과 내 답 필요를 바꾼다', async () => {
  const env = await setup();
  assert.deepEqual(waitingCount(env.state), { count: 1, isHere: true });
  const changes = [settled(MODE, 'applied', { can_undo: true }), settled(TOOL, 'failed', { note: '도구를 찾지 못했어요.' })];
  env.server.post = () => {
    env.server.topic = DONE_TOPIC;
    env.server.items = [ASK, { ...ANSWER, setting_changes: [...ANSWER.setting_changes.slice(0, 2), ...changes] }];
    return [200, { changes, topic: DONE_TOPIC }];
  };
  await env.press('change-apply');
  assert.deepEqual(env.posts, [[`/head/setting-cards/${CARD}`, { action: 'apply', only: [MODE.id, TOOL.id] }]]);
  assert.equal(env.one('change-card'), null);
  assert.deepEqual(env.lines.slice(2), [
    ['승인 방식 (atlas)', '항상 묻기 → 스마트', '바꿈', '되돌리기'], ['도구 켜기·끄기: web (atlas)', '끔 → 켬', '바꾸지 못함', '도구를 찾지 못했어요.'],
  ]);
  assert.deepEqual(waitingCount(env.state), { count: 0, isHere: false });
  assert.deepEqual([env.state.settingAnswers, env.toasts], [{}, []]);
});

test('맥 앱 전용 줄은 체크할 수 없고, 일부만 골라도 only에 들어가 기다린 채로 남는다', async () => {
  const env = await setup({ changes: [MODE, TOOL, LOGOUT] });
  const box = env.all('change-check')[2];
  assert.deepEqual([box.checked, box.disabled], [false, true]);
  assert.ok(env.one('change-card').textContent.includes('맥 앱에서 눌러 주세요'));
  env.all('change-check')[1].click();
  env.draw();
  assert.equal(env.one('change-apply').textContent, '고른 것만 바꾸기');
  const changes = [settled(MODE, 'unconfirmed'), settled(TOOL, 'denied'), LOGOUT];
  env.server.post = () => [200, { changes, topic: TOPIC }];
  await env.press('change-apply');
  const [[, body]] = env.posts;
  assert.deepEqual(body, { action: 'apply', only: [MODE.id, LOGOUT.id] });
  assert.ok(!('device_id' in body), '기기를 적으면 서버가 맥 앱 전용 줄도 실행한다');
  assert.deepEqual(env.all('change-check').map((item) => item.dataset.changeId), [LOGOUT.id]);
  assert.equal(env.one('change-apply'), null, '맥 앱 전용 줄만 남으면 취소만 있다');
  assert.equal(env.one('change-deny').textContent, '취소');
  assert.equal(waitingCount(env.state).count, 1);
});

test('취소는 고른 것과 상관없이 카드 전체를 취소한다', async () => {
  const env = await setup();
  env.all('change-check')[0].click();
  env.server.post = () => [200, example('head-setting-card-deny-ok').response];
  await env.press('change-deny');
  assert.deepEqual(env.posts, [[`/head/setting-cards/${CARD}`, { action: 'deny' }]]);
  assert.deepEqual(env.lines.slice(2).map((line) => line[2]), ['취소함', '취소함']);
  assert.equal(waitingCount(env.state).count, 0);
});

test('보내는 동안 단추와 체크를 끄고, 거듭 눌러도 한 번만 보낸다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.post = () => held.promise;
  const apply = env.one('change-apply');
  apply.click();
  apply.click();                       // 다시 그리기 전이라 아직 켜져 있다
  env.one('change-deny').click();
  await env.wait();
  assert.equal(env.posts.length, 1);
  assert.deepEqual([apply.disabled, env.one('change-deny').disabled, env.all('change-check').every((box) => box.disabled)], [true, true, true]);
  assert.ok(env.one('change-card').textContent.includes('보내는 중…'));
  held.resolve([200, example('head-setting-card-deny-ok').response]);
  await env.wait();
  assert.equal(env.one('change-card'), null);
});

test('실패하면 까닭을 알리고, 고른 것이 남은 채 다시 누를 수 있다', async () => {
  const env = await setup();
  env.all('change-check')[1].click();
  env.server.post = () => [503, { error: { code: 'hermes_unavailable', message: '서버의 글', details: {} } }];
  await env.press('change-apply');
  assert.deepEqual(env.toasts, [[errorText({ code: 'hermes_unavailable' }), 'error']]);
  assert.deepEqual([env.one('change-apply').disabled, env.one('change-apply').textContent], [false, '고른 것만 바꾸기']);
  const done = example('head-setting-card-apply-ok').response;
  env.server.items = [ASK, { ...ANSWER, setting_changes: done.changes }];
  env.server.post = () => [200, done];
  await env.press('change-apply');
  assert.deepEqual(env.posts.map(([, { only }]) => only), [[MODE.id], [MODE.id]]);
  assert.equal(env.one('change-card'), null);
});

test('체크는 줄을 새로 만들어도, 주제를 옮겼다 와도 남고 누르던 칸은 그대로다', async () => {
  const env = await setup();
  const [box] = env.all('change-check');
  box.click();
  env.draw();
  assert.equal(env.all('change-check')[0], box);
  await env.event({ ...TOPIC, title: '새 이름' });
  assert.equal(env.all('change-check')[0], box, '같은 내용을 다시 읽어도 그대로다');
  assert.equal(box.checked, false);
  const again = createSettingChanges({ store: env.store, session: env.session, ui: {} });
  again.update(env.answer, env.state.settingAnswers);
  assert.equal([...within(again.node)].find((node) => node.dataset.testid === 'change-check').checked, false);
});

test('로그아웃한 뒤에 온 응답은 버린다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.post = () => held.promise;
  env.one('change-apply').click();
  env.server.post = () => [200, {}];
  await env.session.logout();
  const { reads } = env;
  held.resolve([200, example('head-setting-card-apply-ok').response]);
  await settle();
  assert.deepEqual([env.state.phase, env.state.settingAnswers, env.state.cardTopicIds, env.toasts, env.reads], ['login', {}, [], [], reads]);
});

test('카드로 이 주제를 지우면 topic이 null이고 화면에서도 빠진다', async () => {
  const env = await setup();
  env.server.post = () => [200, { changes: [settled(MODE, 'denied'), settled(TOOL, 'applied')], topic: null }];
  env.one('change-apply').click();
  await settle();
  assert.deepEqual([env.state.topicId, env.state.topics.items, env.state.cardTopicIds], [null, [], []]);
});

// ── 되돌리기 ──

test('되돌리기는 한 번만 보내고 응답의 줄로 바꾼다', async () => {
  const env = await setup();
  env.server.post = () => [200, { ...example('head-setting-change-undo-ok').response, topic: TOPIC }];
  env.one('change-undo').click();
  await env.press('change-undo');
  assert.deepEqual(env.posts, [['/head/setting-changes/set_example_1', { action: 'undo' }]]);
  assert.equal(waitingCount(env.state).count, 1, '기다리는 카드는 그대로다');
});

test('맥 앱 설정을 되돌리면 맥이 알릴 때까지 보냈다고 적고, 알리면 다시 읽는다', async () => {
  const theme = settled(ANSWER.setting_changes[1], 'applied', { can_undo: true });
  const env = await setup({ changes: [theme] });
  env.server.post = () => [200, { changes: [{ ...theme, can_undo: false }], topic: DONE_TOPIC }];
  await env.press('change-undo');
  assert.deepEqual(env.lines, [['테마', '알 수 없음 → 다크', '되돌리기를 맥 앱에 보냈어요']]);
  env.server.items = [ASK, { ...ANSWER, setting_changes: [{ ...theme, state: 'undone', can_undo: false }] }];
  await env.event(DONE_TOPIC);
  assert.deepEqual(env.lines, [['테마', '알 수 없음 → 다크', '되돌림']]);
});

test('409와 404면 까닭을 알리고 메시지를 다시 읽는다', async () => {
  for (const name of ['head-setting-change-conflict', 'head-setting-change-not-found']) {
    const env = await setup({ changes: ANSWER.setting_changes.slice(0, 1) });
    const { status, response } = example(name);
    env.server.items = [ASK, { ...ANSWER, setting_changes: [settled(ANSWER.setting_changes[0], 'undone', { can_undo: false })] }];
    env.server.post = () => [status, response];
    const { reads } = env;
    await env.press('change-undo');
    assert.deepEqual(env.toasts, [[errorText({ code: response.error.code }), 'error']]);
    assert.equal(env.reads, reads + 1);
    assert.equal(env.lines[0][2], '되돌림');
  }
});

// ── 다시 읽기 ──

test('topic.updated: 바뀔 줄이 있을 때만, 한 번에 한 번만 다시 읽는다', async () => {
  const env = await setup();
  const { reads } = env;
  await env.event(TOPIC);
  assert.equal(env.reads, reads + 1);
  await settle();
  assert.equal(env.reads, reads + 1, '읽은 뒤에도 기다리는 줄이 있지만 되풀이하지 않는다');
  await env.event({ ...TOPIC, id: 'topic_example_41' });
  assert.equal(env.reads, reads + 1, '다른 주제의 소식이다');
  env.server.items = [ASK, { ...ANSWER, setting_changes: ANSWER.setting_changes.map((change) => settled(change, 'expired')) }];
  await env.event(DONE_TOPIC);
  assert.equal(env.one('change-card'), null);
  await env.event(DONE_TOPIC);
  assert.equal(env.reads, reads + 2, '모두 끝났으면 읽지 않는다');
});

test('헤드가 바로 바꾼 서버 설정은 답이 끝날 때 목록을 한 번 다시 읽는다', async () => {
  const MADE = { ...settled(MODE, 'applied'), key: 'project.create', card_id: null };
  const done = (...changes) => ({ ...ANSWER, setting_changes: changes });
  const env = await setup({ changes: [MADE, MODE] });
  const { lists, reads } = env;
  await env.event(TOPIC);
  assert.deepEqual([env.reads, env.lists], [reads + 1, lists], '지난 대화를 불러온 것이다');
  await env.complete({ ...ANSWER, setting_changes: undefined });
  for (const change of [settled(MODE, 'failed'), settled(LOGOUT, 'applied'), settled(LOGOUT, 'sent'), MODE]) await env.complete(done(change));
  assert.equal(env.lists, lists, '서버에서 바뀐 것이 없다');

  // 읽는 중에 온 이벤트는 응답 위에 다시 적용된다. 그때는 또 읽지 않는다.
  env.server.made = [{ id: 'proj_example_9', name: '새 프로젝트', kind: 'general', members: [] }];
  const held = deferred();
  env.server.messages = async (_query, page) => { await held.promise; return page([ASK, done(MODE)]); };
  await env.event(TOPIC);
  assert.equal(env.reads, reads + 2);
  await env.complete(done(MADE));
  held.resolve();
  await env.wait();
  assert.equal(env.lists, lists + 1);
  assert.ok(env.state.projects.some(({ id }) => id === 'proj_example_9'));
});

test('먼저 떠난 옛 페이지가 응답보다 늦게 와도 카드가 되살아나지 않는다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.messages = async (_query, page) => { await held.promise; return page([ASK, ANSWER]); };
  await env.event(TOPIC);
  env.server.post = () => [200, example('head-setting-card-deny-ok').response];
  await env.press('change-deny');
  held.resolve();
  await env.wait();
  assert.equal(env.one('change-card'), null);
});

test('기다리는 줄이 최신 페이지보다 앞에 있으면 그 글까지 이어 읽는다', async () => {
  const later = Array.from({ length: 40 }, (_, index) => ({ ...ASK, id: `later_${index}`, seq: index + 3 }));
  let answer = ANSWER;
  const messages = (query, page) => {
    if (query.get('before') === 'c1') return page([ASK, answer, ...later.slice(0, 10)]);
    return page(later.slice(10), 'c1');
  };
  const env = await setup({ on: { messages } });
  await env.session.loadOlder();
  env.draw();
  assert.equal(env.all('change-card').length, 1);
  answer = { ...ANSWER, setting_changes: [settled(MODE, 'expired')] };
  await env.event(DONE_TOPIC);
  assert.deepEqual(env.lines.map((line) => line[2]), ['시간이 지나 취소됨']);
  assert.equal(env.state.chat.items.length, 42);
});
