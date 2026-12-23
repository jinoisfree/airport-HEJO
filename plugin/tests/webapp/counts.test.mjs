import { test } from 'node:test';
import assert from 'node:assert/strict';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { topicSummary } from '../../dashboard/webapp/js/counts.js';
import { waitingCount } from '../../dashboard/webapp/js/store.js';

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
  assert.deepEqual(ids(summary.topics), ['e', 'd', 'c', 'b', 'a']);
  assert.deepEqual(ids(summary.running), ['e', 'b']);
  assert.deepEqual(ids(summary.waiting), ['c', 'b', 'd']);
  assert.equal(summary.runningCount, 2);
  assert.equal(summary.waitingCount, 3);
  assert.equal(summary.elsewhere, 0);
});

test('보관된 주제와 다른 프로젝트의 주제는 세지 않는다', () => {
  const summary = topicSummary(state([topic('a', 'BOARDING', { archived: true }), topic('b', 'BOARDING', { project_id: OTHER }), topic('c', 'BOARDING')]));
  assert.deepEqual(ids(summary.topics), ['c']);
  assert.equal(summary.runningCount, 1);
});

test('정말 없을 때만 0이다', () => {
  const { runningCount, waitingCount: count } = topicSummary(state());
  assert.deepEqual([runningCount, count], [0, 0]);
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
    const summary = topicSummary(state(items, extra));
    assert.equal(summary.runningCount, null, JSON.stringify(extra));
    assert.equal(summary.waitingCount, null, JSON.stringify(extra));
    if (extra.projectId !== null) assert.deepEqual(ids(summary.running), ['b']);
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
  assert.equal(summary.elsewhere, 0);
});

test('다른 프로젝트의 대기는 개수에 넣지 않고 elsewhere로 주제마다 한 번 센다', () => {
  const summary = topicSummary(state([topic('a', 'PAGING')], {
    pending: [ask('a'), ask('x', OTHER), ask('x', OTHER, { id: 'second' }), ask('y', OTHER)], cardTopicIds: ['y', 'z'],
  }));
  assert.equal(summary.waitingCount, 1);
  assert.equal(summary.elsewhere, 3);
});

test('프로젝트를 모르는 카드 대기는 목록을 끝까지 읽은 뒤에만 다른 곳으로 본다', () => {
  const extra = { cardTopicIds: ['z'] };
  const seen = (items, more) => {
    const { elsewhere, cardsElsewhere } = topicSummary(state(items, { ...extra, ...more }));
    return [elsewhere, cardsElsewhere];
  };
  assert.deepEqual(seen([topic('a')], { topics: { complete: false } }), [0, []]);
  assert.deepEqual(seen([topic('a')]), [1, [{ topicId: 'z', projectId: null }]]);
  assert.deepEqual(seen([topic('z', 'HOLDING')]), [0, []]);
});

test('프로젝트를 아는 다른 곳의 카드 대기는 지금 목록을 다 읽기 전에도 세고 주제와 프로젝트를 준다', () => {
  const summary = topicSummary(state([topic('a', 'HOLDING')], {
    topics: { complete: false }, cardTopicIds: ['z', 'a', 'y', 'x', 'unknown'], cardProjects: { z: OTHER, a: HEAD, y: OTHER, x: OTHER },
    pending: [ask('x', OTHER)],
  }));
  assert.deepEqual(ids(summary.waiting), ['a']);
  // x는 허락 요청으로 이미 보이므로 카드 목록에서 빼고, 개수에는 한 번만 넣는다.
  assert.deepEqual(summary.cardsElsewhere, [{ topicId: 'z', projectId: OTHER }, { topicId: 'y', projectId: OTHER }]);
  assert.equal(summary.elsewhere, 3);
});

test('지금 프로젝트의 카드 대기인데 목록에 없으면 다른 곳으로 세지 않고 개수를 확정하지 않는다', () => {
  const summary = topicSummary(state([topic('a')], { cardTopicIds: ['z'], cardProjects: { z: HEAD } }));
  assert.equal(summary.waitingCount, null);
  assert.equal(summary.elsewhere, 0);
  assert.deepEqual(summary.cardsElsewhere, []);
});

test('맡긴 주제의 요청은 맡긴 대화를 연 동안만 다른 곳의 일이 아니다', () => {
  const pending = [ask('x', OTHER, { origin: { topic_id: 'a', project_id: HEAD, message_id: 'msg_example' } })];
  const items = [topic('b'), topic('a')];
  const near = state(items, { topicId: 'a', pending });
  const far = state(items, { topicId: 'b', pending });
  assert.equal(topicSummary(near).elsewhere, 0);
  assert.equal(topicSummary(far).elsewhere, 1);
  // 맥과 같이 맡긴 쪽 프로젝트의 개수에는 넣지 않는다.
  assert.equal(topicSummary(near).waitingCount, 0);
  for (const each of [near, far]) assert.equal(topicSummary(each).elsewhere, waitingCount(each).elsewhere);
});

test('프로젝트를 고르기 전에는 다른 프로젝트도 없다', () => {
  const summary = topicSummary(state([], { projectId: null, pending: [ask('x', OTHER)], cardTopicIds: ['z'], cardProjects: { z: OTHER } }));
  assert.equal(summary.elsewhere, 0);
  assert.deepEqual(summary.cardsElsewhere, []);
  assert.deepEqual(summary.topics, []);
});
