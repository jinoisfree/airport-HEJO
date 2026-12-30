// 주제 묶음: 고르고 세는 규칙과, 읽기·옮기기·이벤트가 state.grouping과 다른 목록에 남기는 결과. store와 session은 진짜를 쓴다.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { errorText } from '../../dashboard/webapp/js/contract.js';
import { ApiError } from '../../dashboard/webapp/js/api.js';
import { UNGROUPED, createGroups, fitTabs, nameKey, nameProblem, pickTopics, tabsOf } from '../../dashboard/webapp/js/groups.js';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { createStore } from '../../dashboard/webapp/js/store.js';

const settle = async () => { for (let i = 0; i < 6; i += 1) await new Promise((resolve) => { setImmediate(resolve); }); };
const topic = (no, more = {}) => ({
  id: `t${no}`, project_id: 'p1', title: `주제 ${no}`, flight_no: no, flight_code: `HJ${String(no).padStart(3, '0')}`, status: 'DEPARTED', archived: false, default_recipient: { profile: 'atlas', reason: 'lead' },
  pending_count: 0, created_at: '2026-01-01T00:00:00Z', last_message_at: null, origin: null, group_id: null, ...more,
});
const GROUPS = [{ id: 'g1', name: '그림 작업', color_key: 'clay', position: 0, count: 0 }, { id: 'g2', name: '앱 개발', color_key: 'violet', position: 1, count: 0 }];
const overview = (revision, more = {}) => ({ revision, groups: GROUPS, ungrouped_count: 0, eligible_count: 0, ...more });

/** 서버 대역. `rows`가 서버의 원본이고 쪽은 100개씩(또는 `size`개씩) 준다. */
async function setup({ rows = [topic(2, { group_id: 'g1' }), topic(1)], size = 100, project = 'p1', kind = 'general', ...on } = {}) {
  const calls = [];
  const lab = { calls, rows, revision: 1, on, get state() { return store.get(); }, get grouping() { return store.get().grouping; } };
  const answers = {
    status: () => ({ auth_required: true }), me: () => ({ user_id: 'u' }), head: () => ({ profile: '', project_id: null }), agents: () => ({ items: [] }),
    projects: () => ['p1', 'p2'].map((id) => ({ id, name: id, kind, lead_profile: 'atlas', status: 'DEPARTED', members: [] })), project: (id) => ({ id, name: id, kind, members: [] }),
    messages: () => ({ items: [], page: { before: null, after: null } }), pending: () => ({ items: [] }), recentTopics: () => ({ items: [], truncated: false }), unreadTopics: () => ({ items: [] }),
    topic: (id) => lab.rows.find((item) => item.id === id),
    topics: (id, { after = null, limit }) => {
      const mine = lab.rows.filter((item) => item.project_id === id && !item.archived);
      const from = after === null ? 0 : Number(after);
      const to = from + Math.min(limit, size);
      return { items: mine.slice(from, to), page: { before: null, after: to < mine.length ? String(to) : null } };
    },
    topicGroups: () => overview(lab.revision),
    changeTopicGroups: () => overview(lab.revision += 1),
  };
  const api = Object.fromEntries(Object.keys({ ...answers, ...on }).map((name) => [name, async (...args) => { calls.push([name, ...args]); return (lab.on[name] ?? answers[name])(...args); }]));
  let stream;
  const store = createStore();
  const session = createSession({ api, store, ui: { toast() {} }, window: { navigator: {} }, createEventStream: (handlers) => (stream = { handlers, start() {}, stop() {}, wake() {} }) });
  const due = new Map();
  let next = 1;
  const timers = { set: (fn) => { due.set(next, fn); return next++; }, clear: (id) => due.delete(id) };
  let ids = 0;
  const groups = createGroups({ api, store, session, timers, newId: () => `req-${ids += 1}` });
  await session.boot();
  Object.assign(lab, {
    store, session, groups, due,
    count: (name) => calls.filter(([key]) => key === name).length,
    last: (name) => calls.findLast(([key]) => key === name),
    emit: (type, data) => stream.handlers.onEvent({ id: null, type, data }),
    async live() { stream.handlers.onState('live'); stream.handlers.onReady({ resumed: false }); await settle(); },
    async tick() { for (const [id, fn] of [...due]) if (due.delete(id)) fn(); await settle(); },
    groupOf: (id) => store.get().grouping.rows.find((item) => item.id === id)?.group_id,
  });
  await lab.live();
  if (project !== 'p1') { await session.selectProject(project); await settle(); }
  store.update((state) => ({ ...state, drawer: 'right' }));
  calls.length = 0;
  return lab;
}

// ── 고르고 세기 ──

const VIEW = { group: null, q: '', filter: 'all' };
const pick = (rows, view) => { const { shown, counts } = pickTopics(rows, { ...VIEW, ...view }, GROUPS); return [shown.map((item) => item.flight_no), counts.all, counts.active, counts.done]; };

test('찾기: 제목·편명·묶음 이름의 부분 일치이고 자모·대소문자·공백을 가리지 않으며 %와 _는 글자다', () => {
  const rows = [topic(1, { title: 'App 알림 지연', group_id: 'g2' }), topic(2, { title: '할인 50%_표', group_id: 'g1' }), topic(3, { title: '', group_id: null }), topic(4, { title: '고객 문의', group_id: undefined })];
  assert.deepEqual(pick(rows, { q: 'APP알림' })[0], [1]);
  assert.deepEqual(pick(rows, { q: '알 림'.normalize('NFD') })[0], [1]);
  assert.deepEqual(pick(rows, { q: 'hj002' })[0], [2]);
  assert.deepEqual(pick(rows, { q: '앱개발' })[0], [1], '묶음 이름');
  assert.deepEqual(pick(rows, { q: '미분류' })[0], [3], '묶지 않는 주제는 미분류가 아니다');
  assert.deepEqual([pick(rows, { q: '%' })[0], pick(rows, { q: '_' })[0], pick(rows, { q: '없는 말' })[0]], [[2], [2], []]);
  assert.deepEqual(pick(rows, { q: '   ' })[0], [1, 2, 3, 4], '공백뿐이면 찾기가 아니다');
});

test('개수는 고른 묶음과 찾는 말의 교집합이고 필터는 개수를 바꾸지 않으며 새 글은 ACTIVE가 아니다', () => {
  const rows = [
    topic(1, { group_id: 'g1', status: 'BOARDING' }), topic(2, { group_id: 'g1' }), topic(3, { group_id: 'g2', waiting_on: [{}] }), topic(4, { group_id: 'g1', dev_link: { status: 'boarding' } }),
    topic(5, { group_id: null, dev_link: { status: 'departed' } }),
  ];
  assert.deepEqual(pick(rows), [[1, 2, 3, 4, 5], 5, 3, 2]);
  assert.deepEqual(pick(rows, { group: 'g1' }), [[1, 2, 4], 3, 2, 1]);
  assert.deepEqual(pick(rows, { group: 'g1', filter: 'active' }), [[1, 4], 3, 2, 1]);
  assert.deepEqual(pick(rows, { group: 'g1', filter: 'done', q: '2' }), [[2], 1, 0, 1]);
  assert.deepEqual(pick(rows, { group: UNGROUPED }), [[5], 1, 0, 1]);
});

test('200개에서 하나도 빠지거나 겹치지 않는다', () => {
  const rows = Array.from({ length: 200 }, (_, i) => topic(i + 1, { group_id: ['g1', 'g2', null][i % 3] }));
  for (const no of [1, 100, 101, 200]) assert.deepEqual(pick(rows, { q: `HJ${String(no).padStart(3, '0')}` })[0], [no]);
  const parts = ['g1', 'g2', UNGROUPED].flatMap((group) => pick(rows, { group })[0]);
  assert.deepEqual(parts.toSorted((a, b) => a - b), rows.map((item) => item.flight_no));
});

test('탭의 개수: 다 읽었으면 줄에서 세고, 아니면 서버가 센 값이다. 묶지 않는 주제는 빠진다', () => {
  const rows = [topic(1, { group_id: 'g2' }), topic(2, { group_id: null }), topic(3, { group_id: undefined })];
  const grouping = { groups: GROUPS.map((item) => ({ ...item, count: 9 })), ungrouped: 8, rows, complete: true };
  assert.deepEqual(tabsOf(grouping).map(({ name, count }) => [name, count]), [['그림 작업', 0], ['앱 개발', 1], ['미분류', 1]]);
  assert.deepEqual(tabsOf({ ...grouping, complete: false }).map(({ count }) => count), [9, 9, 8]);
});

test('탭 자리: 전체와 고른 탭을 먼저 두고, 넘치면 그 뒤를 통째로 메뉴로 보낸다', () => {
  const fit = (...args) => [...fitTabs(...args)].sort((a, b) => a - b);
  assert.deepEqual(fit([30, 80, 80, 40], 16, 300, 0), [0, 1, 2, 3].filter((i) => i < 4), '딱 들어간다'); // 30+96+96+56=278
  assert.deepEqual(fit([30, 80, 80, 40], 16, 230, 0), [0, 1, 2]);
  assert.deepEqual(fit([30, 80, 80, 40], 16, 200, 3), [0, 1, 3], '고른 탭의 자리를 먼저 뺀다');
  assert.deepEqual(fit([30, 80, 200, 40], 16, 200, 0), [0, 1], '하나가 넘치면 뒤의 짧은 탭도 메뉴에 둔다');
  assert.deepEqual(fit([30, 300], 16, 200, 1), [0], '고른 탭이 혼자서도 넘치면 메뉴에 둔다');
});

test('묶음 이름: 1~14자이고 예약된 말과 같은 이름(공백·대소문자 무시)은 안 된다', () => {
  assert.equal(nameKey('Ａ B\t한'.normalize('NFD')), nameKey('ａb한'));
  assert.equal(nameProblem('  다음 호 준비 ', GROUPS), '');
  assert.equal(nameProblem('가'.repeat(14), GROUPS), '');
  for (const name of ['', '   ', '가'.repeat(15), '전체', '미 분류', '고정', '지금볼것', '그림작업']) assert.notEqual(nameProblem(name, GROUPS), '', name);
  assert.equal(nameProblem('그림작업', GROUPS, 'g1'), '', '자기 이름의 띄어쓰기는 고칠 수 있다');
});

// ── 읽기 ──

test('끝까지 읽어 둔 지금 프로젝트의 목록은 다시 읽지 않고, 다른 프로젝트는 100개씩 끝까지 읽는다', async () => {
  const lab = await setup({ rows: [...Array.from({ length: 5 }, (_, i) => topic(i + 1)), ...Array.from({ length: 201 }, (_, i) => topic(1000 + i, { project_id: 'p2' }))] });
  await lab.groups.open('p1');
  assert.deepEqual([lab.count('topics'), lab.count('topicGroups'), lab.grouping.rows.length, lab.grouping.complete, lab.grouping.supported], [0, 1, 5, true, true]);
  await lab.groups.open('p2');
  assert.deepEqual([lab.count('topics'), lab.grouping.projectId, lab.grouping.rows.length, lab.grouping.complete], [3, 'p2', 201, true]);
  assert.equal(new Set(lab.grouping.rows.map((item) => item.id)).size, 201);
});

test('짧은 쪽이어도 이어 읽고, 실패하면 읽은 줄을 둔 채 그 쪽부터 잇는다', async () => {
  const rows = Array.from({ length: 7 }, (_, i) => topic(i + 1, { project_id: 'p2' }));
  const lab = await setup({ rows, size: 3 });
  const normal = lab.on.topics;
  let isDown = true;
  lab.on.topics = (id, { after }) => {
    if (after === '3' && isDown) throw new ApiError({ kind: 'network' });
    const from = Number(after ?? 0);
    return { items: rows.slice(from, from + 3), page: { after: from + 3 < rows.length ? String(from + 3) : null } };
  };
  await lab.groups.open('p2');
  assert.deepEqual([lab.grouping.rows.length, lab.grouping.complete, lab.grouping.loading, lab.grouping.error.kind], [3, false, false, 'network']);
  isDown = false;
  lab.calls.length = 0;
  await lab.groups.open('p2');
  assert.deepEqual(lab.calls.filter(([name]) => name === 'topics').map(([, , query]) => query.after), ['3', '6']);
  assert.deepEqual([lab.grouping.rows.length, lab.grouping.complete, lab.grouping.error], [7, true, null]);
  lab.on.topics = normal;
});

test('300개를 넘으면 찾는 데 쓰는 값만 남기고, 그 주제를 열 때 전체를 읽는다', async () => {
  const lab = await setup({ rows: Array.from({ length: 301 }, (_, i) => topic(i + 1, { project_id: 'p2', group_id: 'g1', dev_link: i === 0 ? { status: 'paging', attention: 'start' } : null, pin_order: i === 0 ? 3 : undefined })) });
  await lab.groups.open('p2');
  const [first] = lab.grouping.rows;
  assert.deepEqual([lab.grouping.rows.length, first.isPartial, first.default_recipient, first.pin_order, first.group_id], [301, true, undefined, 3, 'g1']);
  assert.equal(first.dev_link.attention, 'start');
  await lab.session.selectTopic('t301');
  assert.equal(lab.last('topic')[1], 't301');
  assert.deepEqual(lab.session.currentTopic().default_recipient, { profile: 'atlas', reason: 'lead' });
});

test('옛 서버와 금융 공간에서는 묶음 없이 찾기만 되고, 통신·인증 오류는 옛 서버로 보지 않는다', async () => {
  const old = await setup({ topicGroups: () => { throw new ApiError({ kind: 'not_found', status: 404 }); } });
  await old.groups.open('p1');
  assert.deepEqual([old.grouping.supported, old.grouping.complete, old.grouping.rows.length], [false, true, 2]);
  await old.groups.open('p1');
  assert.equal(old.count('topicGroups'), 1, '없는 경로를 다시 부르지 않는다');
  old.on.topicGroups = () => overview(1);
  await old.live();
  assert.equal(old.grouping.supported, true, '다시 이어지면 새로 알아본다');

  for (const kind of ['network', 'server']) {
    const lab = await setup({ topicGroups: () => { throw new ApiError({ kind }); } });
    await lab.groups.open('p1');
    assert.deepEqual([lab.grouping.supported, lab.grouping.error.kind], [null, kind]);
  }
  const gone = await setup({ topicGroups: () => { throw new ApiError({ kind: 'not_found', status: 404, code: 'project_not_found', contract: true }); } });
  await gone.groups.open('p1');
  assert.equal(gone.grouping.supported, null);

  const finance = await setup({ kind: 'finance' });
  await finance.groups.open('p1');
  assert.deepEqual([finance.grouping.supported, finance.count('topicGroups'), finance.grouping.rows.length], [false, 0, 2]);
});

test('프로젝트를 바꾸면 앞 프로젝트의 늦은 응답을 버린다', async () => {
  let release;
  const lab = await setup({ rows: [topic(1), topic(9, { project_id: 'p2' })] });
  lab.on.topicGroups = (id) => (id === 'p1' ? new Promise((done) => { release = () => done(overview(7)); }) : overview(2));
  const first = lab.groups.open('p1');
  await settle();
  await lab.groups.open('p2');
  release();
  await first;
  assert.deepEqual([lab.grouping.projectId, lab.grouping.revision, lab.grouping.rows.map((item) => item.id)], ['p2', 2, ['t9']]);
});

test('읽는 사이 온 새 주제·보관·상태를 늦은 쪽이 덮지 않는다', async () => {
  let release;
  const lab = await setup({ rows: [topic(1, { project_id: 'p2' }), topic(2, { project_id: 'p2' })] });
  lab.on.topics = () => new Promise((done) => { release = () => done({ items: [topic(1, { project_id: 'p2' }), topic(2, { project_id: 'p2' })], page: { after: null } }); });
  const reading = lab.groups.open('p2');
  await settle();
  const send = (item, reason) => lab.emit('topic.updated', { topic: item, previous_status: 'DEPARTED', reason });
  send(topic(1, { project_id: 'p2', status: 'BOARDING' }), 'status');
  send(topic(2, { project_id: 'p2', archived: true }), 'archived');
  send(topic(3, { project_id: 'p2', status: 'OPEN' }), 'created');
  release();
  await reading;
  assert.deepEqual(lab.grouping.rows.map((item) => [item.id, item.status]).sort(), [['t1', 'BOARDING'], ['t3', 'OPEN']]);
});

// ── 바꾸기 ──

test('옮기면 응답 하나로 묶음 화면과 편명 목록의 소속이 함께 바뀌고 고정·시각은 그대로다', async () => {
  const lab = await setup({ rows: [topic(2, { pin_order: 4, last_message_at: '2026-01-02T00:00:00Z' }), topic(1)] });
  await lab.groups.open('p1');
  lab.calls.length = 0;
  assert.deepEqual(await lab.groups.move('p1', ['t2'], 'g2'), { ok: true, error: null });
  assert.deepEqual(lab.last('changeTopicGroups').slice(1), ['p1', { revision: 1, op: 'move', topic_ids: ['t2'], group_id: 'g2' }]);
  const inTopics = lab.state.topics.items.find((item) => item.id === 't2');
  assert.deepEqual([lab.groupOf('t2'), inTopics.group_id, inTopics.pin_order, inTopics.last_message_at, lab.grouping.revision], ['g2', 'g2', 4, '2026-01-02T00:00:00Z', 2]);
  assert.deepEqual([lab.count('topics'), lab.count('topicGroups')], [0, 0]);
  lab.emit('topic_groups.updated', { project_id: 'p1', revision: 2 });
  await lab.tick();
  assert.deepEqual([lab.count('topics'), lab.count('topicGroups')], [0, 0], '내가 바꾼 판의 이벤트로는 다시 읽지 않는다');
});

test('옮기기 전에 떠난 이벤트가 늦게 와도 소속을 되돌리지 않고, 그 판이 지나간 뒤의 이벤트는 따른다', async () => {
  const lab = await setup();
  await lab.groups.open('p1');
  await lab.groups.move('p1', ['t1'], 'g2');
  lab.emit('topic.updated', { topic: topic(1, { status: 'BOARDING', group_id: null }), previous_status: 'DEPARTED', reason: 'status' });
  assert.deepEqual([lab.groupOf('t1'), lab.grouping.rows.find((item) => item.id === 't1').status], ['g2', 'BOARDING']);
  lab.emit('topic_groups.updated', { project_id: 'p1', revision: 2 });
  lab.emit('topic.updated', { topic: topic(1, { group_id: 'g1' }), previous_status: 'BOARDING', reason: 'status' });
  assert.equal(lab.groupOf('t1'), 'g1');
});

test('다른 기기가 바꾸면 모아서 한 번 다시 읽고 편명 목록의 소속도 맞춘다. 아는 판보다 크지 않으면 읽지 않는다', async () => {
  const lab = await setup();
  await lab.groups.open('p1');
  lab.calls.length = 0;
  lab.rows = [topic(2, { group_id: 'g2' }), topic(1, { group_id: 'g2' })];
  lab.revision = 4;
  for (const revision of [1, 2, 3, 4]) lab.emit('topic_groups.updated', { project_id: 'p1', revision });
  assert.equal(lab.due.size, 1);
  await lab.tick();
  assert.deepEqual([lab.count('topicGroups'), lab.count('topics'), lab.grouping.revision], [1, 1, 4]);
  assert.deepEqual([lab.groupOf('t1'), lab.state.topics.items.map((item) => item.group_id)], ['g2', ['g2', 'g2']]);
});

test('서랍이 닫혀 있을 때 온 변경은 다음에 열 때 읽는다. 가진 편명 목록의 옛 소속을 쓰지 않는다', async () => {
  const lab = await setup();
  lab.store.update((state) => ({ ...state, drawer: false }));
  lab.rows = [topic(2, { group_id: null }), topic(1, { group_id: 'g1' })];
  lab.revision = 2;
  lab.emit('topic_groups.updated', { project_id: 'p1', revision: 2 });
  await lab.tick();
  assert.equal(lab.count('topics') + lab.count('topicGroups'), 0);
  await lab.groups.open('p1');
  assert.deepEqual([lab.groupOf('t1'), lab.groupOf('t2'), lab.count('topics')], ['g1', null, 1]);
});

test('그 사이 바뀌었으면 옮기지 않고 새 내용을 읽어 두며, 다시 누르면 새 판으로 보낸다', async () => {
  const lab = await setup();
  await lab.groups.open('p1');
  lab.revision = 5;
  lab.on.changeTopicGroups = () => { throw new ApiError({ kind: 'conflict', status: 409, code: 'revision_conflict', contract: true }); };
  const result = await lab.groups.move('p1', ['t1'], 'g1');
  assert.deepEqual([result.ok, result.error.code, lab.grouping.revision, lab.groupOf('t1')], [false, 'revision_conflict', 5, null]);
  lab.on.changeTopicGroups = undefined;
  assert.equal((await lab.groups.move('p1', ['t1'], 'g1')).ok, true);
  assert.equal(lab.last('changeTopicGroups')[2].revision, 5);
});

test('분류: 결과를 모르면 같은 요청 번호로 다시 보내고, 답을 받으면 다음에는 새 번호다', async () => {
  const lab = await setup({ classifyTopics: () => { throw new ApiError({ kind: 'network' }); } });
  await lab.groups.open('p1');
  assert.equal(lab.count('classifyTopics'), 0, '열기만 해서는 보내지 않는다');
  assert.equal((await lab.groups.classify('p1')).ok, false);
  const job = { request_id: 'req-1', state: 'running', total: 3, processed: 0, assigned: 0, failed: 0 };
  lab.on.classifyTopics = () => ({ job });
  lab.on.topicGroups = () => overview(2, { job });
  assert.equal((await lab.groups.classify('p1')).ok, true);
  assert.deepEqual(lab.grouping.job, job);
  await lab.groups.classify('p1');
  assert.deepEqual(lab.calls.filter(([name]) => name === 'classifyTopics').map(([, , body]) => body.request_id), ['req-1', 'req-1', 'req-2']);
});

test('지운 주제와 로그아웃: 줄에서 빠지고, 로그아웃하면 묶음도 남지 않는다', async () => {
  const lab = await setup({ deleteTopic: (id) => ({ id, deleted: true }), logout: () => undefined });
  await lab.groups.open('p1');
  await lab.session.deleteTopic('t2');
  assert.deepEqual(lab.grouping.rows.map((item) => item.id), ['t1']);
  await lab.session.logout();
  assert.equal(lab.grouping, null);
});

test('묶음을 읽기 전 옮기면 읽는 중이라고 알린다', async () => {
  const lab = await setup();
  const result = await lab.groups.move('p1', ['t1'], 'g1');
  assert.equal(errorText(result.error), '묶음을 읽고 있어요. 잠시 뒤 다시 해 주세요.');
  assert.equal(lab.count('changeTopicGroups'), 0);
});
