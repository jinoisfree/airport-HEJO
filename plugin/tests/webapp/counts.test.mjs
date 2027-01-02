import { test } from 'node:test';
import assert from 'node:assert/strict';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { marksOf, topicSummary } from '../../dashboard/webapp/js/counts.js';

const HEAD = 'proj_example_head';
const OTHER = 'proj_example_other';

const topic = (id, status = 'DEPARTED', extra = {}) => ({ id, project_id: HEAD, title: `주제 ${id}`, status, archived: false, ...extra });
const ask = (topicId, projectId = HEAD, extra = {}) => ({ id: `ask_${topicId}_${projectId}`, kind: 'approval', topic_id: topicId, project_id: projectId, ...extra });

/** 헤드 프로젝트를 끝까지 읽었고 실시간으로 이어진 상태. */
function state(items = [], { topics = {}, ...extra } = {}) {
  const initial = initialState();
  return {
    ...initial, phase: 'ready', stream: 'live', projectId: HEAD, pendingInfo: { loaded: true, truncated: false },
    topics: { ...initial.topics, items, complete: true, ...topics }, ...extra,
  };
}
const ids = (topics) => topics.map((item) => item.id);

test('진행 중은 BOARDING만, 확인 필요는 허락·질문 다음에 카드 대기를 주제마다 한 번 센다', () => {
  const summary = topicSummary(state(
    [topic('e', 'BOARDING'), topic('d', 'HOLDING'), topic('c', 'PAGING'), topic('b', 'BOARDING'), topic('a')],
    { pending: [ask('c'), ask('b'), ask('c', HEAD, { id: 'second' })], cardTopicIds: ['c', 'd'] },
  ));
  assert.deepEqual(ids(summary.waiting), ['c', 'b', 'd']);
  assert.equal(summary.runningCount, 2);
  assert.equal(summary.waitingCount, 3);
  assert.deepEqual(summary.cardsElsewhere, []);
});

test('보관된 주제와 다른 프로젝트의 주제는 세지 않는다', () => {
  const summary = topicSummary(state([topic('a', 'BOARDING', { archived: true }), topic('b', 'BOARDING', { project_id: OTHER }), topic('c', 'BOARDING')]));
  assert.equal(summary.runningCount, 1);
});

test('정말 없을 때만 0이다', () => {
  const { runningCount, waitingCount: count } = topicSummary(state());
  assert.deepEqual([runningCount, count], [0, 0]);
});

test('모르는 주제 상태가 있으면 활동 목록을 끝까지 읽었어도 진행 개수는 미확인이다', () => {
  const summary = topicSummary(state([topic('known', 'BOARDING'), topic('unknown', 'FUTURE_STATE')]));
  assert.equal(summary.runningCount, null);
  assert.equal(summary.waitingCount, 0);
});

test('끝까지 읽기 전, 다시 읽는 중, 읽기 실패, 실시간이 끊긴 동안은 둘 다 확정하지 않고 읽은 줄은 남긴다', () => {
  const items = [topic('b', 'BOARDING'), topic('a')];
  const unsure = [
    { topics: { complete: false } },
    { topics: { loading: true } },
    { topics: { error: { kind: 'network', code: null } } },
    { stream: 'connecting' }, { stream: 'reconnecting' }, { stream: 'stopped' },
    { projectId: null },
  ];
  for (const extra of unsure) {
    const summary = topicSummary(state(items, { pending: [ask('b')], ...extra }));
    assert.equal(summary.runningCount, null, JSON.stringify(extra));
    assert.equal(summary.waitingCount, null, JSON.stringify(extra));
    if (extra.projectId !== null) assert.deepEqual(ids(summary.waiting), ['b']);
  }
});

test('대기 목록을 읽기 전이거나 잘렸으면 확인 필요만 확정하지 않는다', () => {
  for (const pendingInfo of [{ loaded: false, truncated: false }, { loaded: true, truncated: true }]) {
    const summary = topicSummary(state([topic('a', 'PAGING')], { pending: [ask('a')], pendingInfo }));
    assert.equal(summary.runningCount, 0);
    assert.equal(summary.waitingCount, null);
    assert.deepEqual(ids(summary.waiting), ['a']);
  }
});

test('기다리는 주제가 읽은 목록에 없으면 확인 필요를 확정하지 않는다', () => {
  const summary = topicSummary(state([topic('a', 'PAGING')], { pending: [ask('a'), ask('unread')] }));
  assert.deepEqual(ids(summary.waiting), ['a']);
  assert.equal(summary.waitingCount, null);
});

test('다른 프로젝트의 대기는 개수에 넣지 않고 카드 대기만 있는 주제를 따로 준다', () => {
  const summary = topicSummary(state([topic('a', 'PAGING')], {
    pending: [ask('a'), ask('x', OTHER), ask('x', OTHER, { id: 'second' }), ask('y', OTHER)], cardTopicIds: ['y', 'z'],
  }));
  assert.equal(summary.waitingCount, 1);
  assert.deepEqual(summary.cardsElsewhere, [{ topicId: 'z', projectId: null }]);
});

test('프로젝트를 모르는 카드 대기는 목록을 끝까지 읽은 뒤에만 다른 곳으로 본다', () => {
  const extra = { cardTopicIds: ['z'] };
  const seen = (items, more) => topicSummary(state(items, { ...extra, ...more })).cardsElsewhere;
  assert.deepEqual(seen([topic('a')], { topics: { complete: false } }), []);
  assert.deepEqual(seen([topic('a')]), [{ topicId: 'z', projectId: null }]);
  assert.deepEqual(seen([topic('z', 'HOLDING')]), []);
});

test('프로젝트를 아는 다른 곳의 카드 대기는 지금 목록을 다 읽기 전에도 주제와 프로젝트를 준다', () => {
  const summary = topicSummary(state([topic('a', 'HOLDING')], {
    topics: { complete: false }, cardTopicIds: ['z', 'a', 'y', 'x', 'unknown'], cardProjects: { z: OTHER, a: HEAD, y: OTHER, x: OTHER },
    pending: [ask('x', OTHER)],
  }));
  assert.deepEqual(ids(summary.waiting), ['a']);
  // x는 허락 요청으로 이미 보이므로 카드 목록에서 뺀다.
  assert.deepEqual(summary.cardsElsewhere, [{ topicId: 'z', projectId: OTHER }, { topicId: 'y', projectId: OTHER }]);
});

test('지금 프로젝트의 카드 대기인데 목록에 없으면 다른 곳으로 보지 않고 개수를 확정하지 않는다', () => {
  const summary = topicSummary(state([topic('a')], { cardTopicIds: ['z'], cardProjects: { z: HEAD } }));
  assert.equal(summary.waitingCount, null);
  assert.deepEqual(summary.cardsElsewhere, []);
});

/** 헤드가 `from` 대화에서 다른 프로젝트의 `topicId` 주제에 맡긴 일의 허락 요청. */
const delegated = (topicId, from, extra = {}) => ask(topicId, OTHER, { origin: { topic_id: from, project_id: HEAD, message_id: 'msg_example' }, ...extra });

test('맡긴 일의 요청은 어느 대화를 열어 두었든 맡긴 대화와 그 프로젝트의 것이다 (AC-8)', () => {
  const pending = [delegated('x', 'a'), delegated('y', 'a')];
  const items = [topic('b'), topic('a')];
  for (const topicId of ['a', 'b', null]) {
    const summary = topicSummary(state(items, { topicId, pending }));
    assert.deepEqual([ids(summary.waiting), summary.waitingCount], [['a'], 1], topicId);
  }
  // 직원의 프로젝트에서 보면 다른 프로젝트의 대기다.
  const away = topicSummary(state([topic('x', 'HOLDING', { project_id: OTHER })], { projectId: OTHER, topicId: 'x', pending }));
  assert.deepEqual([ids(away.waiting), away.waitingCount], [[], 0]);
});

test('맡긴 대화와 직원 주제가 다른 까닭으로도 기다리면 저마다 한 번씩 센다 (AC-8)', () => {
  const summary = topicSummary(state([topic('a', 'PAGING')], {
    pending: [ask('a'), delegated('x', 'a'), delegated('y', 'a')], cardTopicIds: ['a', 'x'], cardProjects: { a: HEAD, x: OTHER },
  }));
  assert.deepEqual([ids(summary.waiting), summary.waitingCount], [['a'], 1]);
  // x에는 직원 주제의 고객 카드도 기다린다.
  assert.deepEqual(summary.cardsElsewhere, [{ topicId: 'x', projectId: OTHER }]);
});

test('맡긴 대화를 아직 읽지 못했으면 확인 필요를 확정하지 않는다 (AC-8)', () => {
  const summary = topicSummary(state([topic('b')], { pending: [delegated('x', 'a')] }));
  assert.deepEqual([ids(summary.waiting), summary.waitingCount], [[], null]);
});

test('프로젝트 줄의 확인 필요도 답할 주제의 프로젝트에 붙는다 (AC-8)', () => {
  const marks = (extra) => {
    const now = state([], { projectId: 'proj_example_third', pending: [delegated('x', 'a'), delegated('y', 'a')], ...extra });
    // 서버의 요약 상태는 직원 주제가 있는 프로젝트에 남는다.
    return [[HEAD, 'DEPARTED'], [OTHER, 'HOLDING']].map(([id, status]) => marksOf({ id, status }, now, topicSummary(now)).waiting);
  };
  assert.deepEqual(marks(), ['확인 필요 1', '']);
  assert.deepEqual(marks({ cardTopicIds: ['x'], cardProjects: { x: OTHER } }), ['확인 필요 1', '확인 필요 1']);
  // 대기를 다 알지 못하면 요약 상태로 안다.
  assert.deepEqual(marks({ pendingInfo: { loaded: true, truncated: true } }), ['확인 필요', '확인 필요']);
  assert.deepEqual(marks({ pending: [], pendingInfo: { loaded: false, truncated: false } }), ['', '확인 필요']);
  assert.deepEqual(marks({ pendingInfo: { loaded: false, truncated: false } }), ['확인 필요', '확인 필요']);
});

test('프로젝트 줄의 새 글은 그 프로젝트의 것만이고 연결이 끊겨도 남는다 (AC-3.1)', () => {
  const marks = (extra) => {
    const now = state([topic('a', 'BOARDING')], { pending: [ask('a')], ...extra });
    return [HEAD, OTHER].map((id) => marksOf({ id, status: 'STANDBY' }, now, topicSummary(now)));
  };
  const isNew = (unread) => marks({ unread }).map((item) => item.isNew);
  assert.deepEqual(isNew({}), [false, false]);
  assert.deepEqual(isNew({ x: { projectId: OTHER }, y: { projectId: OTHER } }), [false, true], '목록에 없는 주제');
  assert.deepEqual(isNew({ x: { projectId: OTHER }, a: { projectId: HEAD } }), [true, true]);
  assert.deepEqual(isNew({ x: { projectId: null } }), [false, false], '아직 프로젝트를 모른다');
  const unread = { a: { projectId: HEAD } };
  assert.deepEqual(marks({ unread })[0], { waiting: '확인 필요 1', running: '진행 중 1', isNew: true });
  for (const stream of ['connecting', 'reconnecting', 'stopped']) {
    assert.deepEqual(marks({ unread, stream }), [{ waiting: '', running: '', isNew: true }, { waiting: '', running: '', isNew: false }], stream);
  }
});

test('프로젝트를 고르기 전에는 다른 프로젝트도 없다',() => {
  const summary = topicSummary(state([], { projectId: null, pending: [ask('x', OTHER)], cardTopicIds: ['z'], cardProjects: { z: OTHER } }));
  assert.deepEqual(summary.cardsElsewhere, []);
  assert.deepEqual(summary.waiting, []);
});
