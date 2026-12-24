import { test } from 'node:test';
import assert from 'node:assert/strict';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import {
  applyEvent, clearPrivate, createStore, isSilent, mergeMessagePage, mergePending, mergeProjects, removeTopic, waitingCount,
} from '../../dashboard/webapp/js/store.js';

const T = 'topic_example_1';

function message(seq, extra = {}) {
  return {
    id: `msg_${seq}`, topic_id: T, seq, author_kind: 'agent', author_profile: 'atlas', text: `글 ${seq}`, state: 'completed',
    recipients: null, cleared: false, error: null, created_at: '2026-01-01T00:10:00Z', completed_at: null, activities: [], card: null, ...extra,
  };
}
const streaming = (seq, text = '', extra = {}) => message(seq, { text, state: 'streaming', ...extra });
const page = (items, before = null) => ({ items, page: { limit: 30, before, after: null } });
const created = (item) => ({ type: 'message.created', data: { topic_id: item.topic_id, message: item, deliveries: [] } });
const completed = (item) => ({ type: 'message.completed', data: { topic_id: item.topic_id, message: item } });
const delta = (seq, index, text) => ({ type: 'message.delta', data: { topic_id: T, message_id: `msg_${seq}`, index, text } });
const activity = (seq, id, state) => ({
  type: 'message.activity',
  data: { topic_id: T, message_id: `msg_${seq}`, activity: { id, kind: 'tool', name: 'web', label: 'web', context: null, state, started_at: '2026-01-01T00:11:00Z' } },
});

function open(items = [], before = null) {
  const state = initialState();
  return mergeMessagePage({ ...state, topicId: T, chat: { ...state.chat, topicId: T } }, T, page(items, before), 'latest');
}
const apply = (state, ...events) => events.reduce(applyEvent, state);
const seqs = (state) => state.chat.items.map((item) => item.seq);
const textOf = (state, seq) => state.chat.items.find((item) => item.seq === seq).text;

test('같은 조각이 반복돼도 번호대로 한 번씩만 붙는다', () => {
  const state = apply(open(), created(streaming(1)), delta(1, 0, '하'), delta(1, 1, '하'), delta(1, 1, '하'), delta(1, 2, '하'), delta(1, 0, '하'));
  assert.equal(textOf(state, 1), '하하하');
});

test('조각을 처음부터 받았으면 반복 문자열에서도 페이지와 겹치지 않는다', () => {
  let state = apply(open(), created(streaming(1)), delta(1, 0, '하'), delta(1, 1, '하'), delta(1, 2, '하'));
  state = mergeMessagePage(state, T, page([streaming(1, '하하')]), 'latest');
  assert.equal(textOf(state, 1), '하하하');
  state = mergeMessagePage(state, T, page([streaming(1, '하하하하하')]), 'latest');
  assert.equal(textOf(state, 1), '하하하하하');
  state = apply(state, delta(1, 3, '하'), delta(1, 4, '하'));
  assert.equal(textOf(state, 1), '하하하하하');
  state = apply(state, delta(1, 5, '!'));
  assert.equal(textOf(state, 1), '하하하하하!');
});

test('중간부터 받은 조각은 페이지 본문의 끝과 겹치는 만큼 빼고 잇는다', () => {
  const initial = initialState();
  let state = { ...initial, topicId: T, chat: { ...initial.chat, topicId: T, loading: true } };
  state = apply(state, delta(1, 7, '나 '), delta(1, 8, '다 '), delta(1, 9, '라'));
  state = mergeMessagePage(state, T, page([streaming(1, '가 나 다 ')]), 'latest');
  assert.equal(textOf(state, 1), '가 나 다 라');
  assert.equal(textOf(apply(state, delta(1, 10, ' 마')), 1), '가 나 다 라 마');
});

test('완료 이벤트가 본문 전체를 바꾸고 끝난 답은 진행 중으로 돌아가지 않는다', () => {
  let state = apply(open(), created(streaming(1)), delta(1, 0, '임시 글'), completed(message(1, { text: '최종본' })));
  assert.equal(textOf(state, 1), '최종본');
  state = apply(state, delta(1, 1, '늦은 조각'), created(streaming(1)));
  for (const mode of ['latest', 'replace']) {
    state = mergeMessagePage(state, T, page([streaming(1, '임시')]), mode);
    assert.equal(textOf(state, 1), '최종본');
    assert.equal(state.chat.items[0].state, 'completed');
  }
});

test('건너뛴 번호와 모르는 메시지는 붙이지 않고 다시 읽기를 요구하며, 페이지가 오면 이어진다', () => {
  let state = apply(open(), created(streaming(1)), delta(1, 0, '가'));
  const calm = state.chat.refresh;
  state = apply(state, delta(1, 3, '라'));
  assert.equal(textOf(state, 1), '가');
  assert.notEqual(state.chat.refresh, calm);
  const asked = state.chat.refresh;
  state = apply(state, delta(1, 4, '마'));
  assert.equal(state.chat.refresh, asked);
  state = mergeMessagePage(state, T, page([streaming(1, '가나다라')]), 'latest');
  assert.equal(textOf(state, 1), '가나다라마');

  state = apply(state, delta(2, 5, '둘'));
  assert.notEqual(state.chat.refresh, asked);
  assert.deepEqual(seqs(state), [1]);
});

test('순서가 뒤바뀌어 와도 seq로 정렬하고 id로 한 번만 둔다', () => {
  const state = apply(open([message(1)]), created(message(3)), created(message(2)), created(message(3)), completed(message(2)));
  assert.deepEqual(seqs(state), [1, 2, 3]);
});

test('최신 페이지와 사이가 비면 섞지 않고 교체한다', () => {
  let state = open([message(1), message(2)], null);
  state = mergeMessagePage(state, T, page([message(8), message(9)], 'cursor_8'), 'latest');
  assert.deepEqual(seqs(state), [8, 9]);
  assert.equal(state.chat.before, 'cursor_8');
});

test('끊긴 뒤 새 메시지가 먼저 와도 빈틈을 알아챈다', () => {
  let state = apply(open([message(1), message(2)]), created(message(9)));
  assert.equal(state.chat.refresh, 1);
  state = mergeMessagePage(state, T, page([message(8), message(9)], 'cursor_8'), 'latest');
  assert.deepEqual(seqs(state), [8, 9]);
});

test('이어지는 최신 페이지는 이전 쪽과 그 커서를 지키고, 이전 페이지는 앞에 붙는다', () => {
  let state = open([message(4), message(5)], 'cursor_4');
  state = mergeMessagePage(state, T, page([message(5, { text: '새 값' }), message(6)], 'cursor_5'), 'latest');
  assert.deepEqual(seqs(state), [4, 5, 6]);
  assert.equal(textOf(state, 5), '새 값');
  assert.equal(state.chat.before, 'cursor_4');
  state = mergeMessagePage(state, T, page([message(2), message(3)], 'cursor_2'), 'older');
  assert.deepEqual(seqs(state), [2, 3, 4, 5, 6]);
  assert.equal(state.chat.before, 'cursor_2');
});

test('아직 읽지 않은 이전 메시지의 이벤트는 끼워 넣지 않는다', () => {
  assert.deepEqual(seqs(apply(open([message(5)], 'cursor_5'), completed(message(2)))), [5]);
});

test('활동은 id로 합치고 끝난 활동을 되돌리지 않는다', () => {
  let state = apply(open(), created(streaming(1)), activity(1, 'act_1', 'running'), activity(1, 'act_1', 'done'), activity(1, 'act_1', 'running'));
  const states = () => state.chat.items[0].activities.map((item) => [item.id, item.state]);
  assert.deepEqual(states(), [['act_1', 'done']]);
  const old = activity(1, 'act_1', 'running').data.activity;
  state = mergeMessagePage(state, T, page([streaming(1, '', { activities: [old] })]), 'latest');
  assert.deepEqual(states(), [['act_1', 'done']]);
});

test('열린 주제가 아닌 메시지는 대화에 넣지 않는다', () => {
  const state = open([message(1)]);
  assert.equal(apply(state, created(message(2, { topic_id: 'topic_other' }))), state);
  assert.equal(mergeMessagePage(state, 'topic_other', page([message(9)]), 'latest'), state);
});

const send = (id, text, extra = {}) => ({
  id, topicId: T, text, to: [], state: 'sending', maybeDelivered: false, error: null, createdAt: Date.parse('2026-01-01T00:10:00Z'), ...extra,
});
const flags = (state) => state.sends.map((item) => item.maybeDelivered);
const mine = (seq, text, extra = {}) => message(seq, { author_kind: 'user', author_profile: null, text, ...extra });

test('같은 주제·같은 본문의 새 사용자 글은 대기 하나를 확인 중으로만 바꾼다', () => {
  let state = { ...open([mine(1, '네')]), sends: [send('a', '네'), send('b', '네', { state: 'failed' }), send('c', '아니요')] };
  state = apply(state, created(mine(1, '네')), created(message(2, { text: '네' })), created(mine(1, '네', { id: 'x', topic_id: 'topic_other' })));
  assert.deepEqual(flags(state), [false, false, false]);
  state = apply(state, created(mine(3, '네')), created(mine(3, '네')));
  assert.deepEqual(flags(state), [true, false, false]);
  state = apply(state, created(mine(4, '네')));
  assert.deepEqual(flags(state), [true, true, false]);
  assert.equal(state.sends.length, 3);
});

test('페이지에서는 보내기 전에 쓴 같은 글을 전달로 보지 않는다', () => {
  const state = { ...open(), sends: [send('a', '네')] };
  assert.deepEqual(flags(mergeMessagePage(state, T, page([mine(1, '네', { created_at: '2026-01-01T00:00:00Z' })]), 'latest')), [false]);
  assert.deepEqual(flags(mergeMessagePage(state, T, page([mine(1, '네', { created_at: '2026-01-01T00:10:01Z' })]), 'latest')), [true]);
});

const topic = (no, extra = {}) => ({
  id: `topic_${no}`, project_id: 'p1', title: `주제 ${no}`, flight_no: no, flight_code: `HJ${no}`, status: 'BOARDING', archived: false,
  default_recipient: null, pending_count: 0, ...extra,
});
const updated = (value) => ({ type: 'topic.updated', data: { topic: value, previous_status: null, reason: 'status', takeoff: false } });

test('주제 이벤트는 편명 내림차순을 지키고 보관되면 목록에서만 뺀다', () => {
  const list = (state) => state.topics.items.map((item) => item.flight_no);
  let state = { ...open([message(1)]), projectId: 'p1' };
  state = apply(state, updated(topic(3)), updated(topic(9)), updated(topic(5)), updated(topic(7, { project_id: 'p2' })));
  assert.deepEqual(list(state), [9, 5, 3]);
  state = apply(state, updated(topic(5, { archived: true })));
  assert.deepEqual(list(state), [9, 3]);
  assert.deepEqual(seqs(state), [1]);
  state = apply(state, updated(topic(3, { status: 'HOLDING' })));
  assert.deepEqual(state.cardTopicIds, ['topic_3']);
  state = apply(state, updated(topic(3, { status: 'HOLDING', pending_count: 1 })));
  assert.deepEqual(state.cardTopicIds, []);
});

test('카드 대기는 프로젝트와 함께 넣고 함께 빼며, 개발 결정을 기다리는 헤드 주제도 센다', () => {
  const cards = (state) => [state.cardTopicIds, state.cardProjects];
  let state = apply(initialState(), updated(topic(3, { status: 'HOLDING', project_id: 'p2' })), updated(topic(4, { status: 'DEPARTED', dev_link: { attention: 'push' } })));
  assert.deepEqual(cards(state), [['topic_3', 'topic_4'], { topic_3: 'p2', topic_4: 'p1' }]);
  state = apply(state, updated(topic(4, { dev_link: { attention: null } })));
  assert.deepEqual(cards(state), [['topic_3'], { topic_3: 'p2' }]);
  const result = { items: [], card_topics: [{ topic_id: 'topic_7', project_id: 'p3' }, { topic_id: 'topic_8', project_id: 'p1' }] };
  state = mergePending(state, result, [updated(topic(8, { archived: true, status: 'HOLDING' })), updated(topic(9, { status: 'HOLDING' }))]);
  assert.deepEqual(cards(state), [['topic_7', 'topic_9'], { topic_7: 'p3', topic_9: 'p1' }]);
  assert.deepEqual(state.pendingInfo, { loaded: true, truncated: false });
  assert.deepEqual(cards(removeTopic(state, 'topic_7')), [['topic_9'], { topic_9: 'p1' }]);
});

test('프로젝트 목록에 나오지 않는 헤드와 지금 보는 내장 공간은 남긴다', () => {
  const projects = [{ id: 'ph', kind: 'head', members: [] }, { id: 'old', kind: 'general', members: [] }, { id: 'fin', kind: 'finance', members: [] }];
  const state = mergeProjects({ ...initialState(), projects, projectId: 'fin' }, [{ id: 'p1', members: [] }], []);
  assert.deepEqual(state.projects.map((item) => item.id), ['ph', 'p1', 'fin']);
});

test('평가가 없는 완료 이벤트는 알고 있던 평가를 지우지 않는다', () => {
  let state = apply(open([message(1, { rating: 'good' })]), completed(message(1, { text: '끼워 넣은 글까지' })));
  assert.deepEqual([textOf(state, 1), state.chat.items[0].rating], ['끼워 넣은 글까지', 'good']);
  state = mergeMessagePage(state, T, page([message(1, { rating: null })]), 'latest');
  assert.equal(state.chat.items[0].rating, null);
});

test('첨부가 다르면 같은 글이라도 전달로 보지 않는다', () => {
  const state = { ...open(), sends: [send('a', '', { attachments: [{ id: 'f1' }, { id: 'f2' }] })] };
  assert.deepEqual(flags(apply(state, created(mine(1, '')))), [false]);
  assert.deepEqual(flags(apply(state, created(mine(1, '', { attachments: [{ id: 'f2' }, { id: 'f1' }] })))), [true]);
});

test('대기와 직원 상태 이벤트', () => {
  const pending = { id: 'pnd_1', kind: 'approval', project_id: 'p1', topic_id: T };
  let state = { ...initialState(), projects: [{ id: 'p1', members: [{ profile: 'atlas', status: 'STANDBY' }] }] };
  state = apply(state, { type: 'approval.requested', data: { pending } }, { type: 'approval.requested', data: { pending } });
  assert.deepEqual(state.pending, [pending]);
  state = apply(state, { type: 'approval.resolved', data: { pending_id: 'pnd_1' } });
  assert.deepEqual(state.pending, []);
  state = apply(state, { type: 'agent.status', data: { project_id: 'p1', profile: 'atlas', status: 'HOLDING' } });
  assert.equal(state.projects[0].members[0].status, 'HOLDING');
});

test('clearPrivate는 처음 상태로 돌리고 세대만 올린다', () => {
  const state = { ...open([message(1)]), phase: 'ready', epoch: 4, user: { user_id: 'u' }, drafts: { [T]: { text: '글', to: [] } }, sends: [send('a', '네')] };
  assert.deepEqual(clearPrivate(state), { ...initialState(), phase: 'login', epoch: 5 });
});

test('알림은 모아서 한 번 오고, 프레임이 오지 않아도 멈추지 않는다', async (t) => {
  globalThis.requestAnimationFrame = () => 1;
  globalThis.cancelAnimationFrame = () => {};
  t.after(() => { delete globalThis.requestAnimationFrame; delete globalThis.cancelAnimationFrame; });
  const store = createStore();
  const seen = [];
  const off = store.subscribe((state) => seen.push(state.topicId));
  store.update((state) => ({ ...state, topicId: 'a' }));
  store.update((state) => ({ ...state, topicId: 'b' }));
  assert.equal(store.get().topicId, 'b');
  assert.deepEqual(seen, []);
  await new Promise((resolve) => { setTimeout(resolve, 200); });
  assert.deepEqual(seen, ['b']);
  store.update((state) => state);
  off();
  store.update((state) => ({ ...state, topicId: 'c' }));
  await new Promise((resolve) => { setTimeout(resolve, 200); });
  assert.deepEqual(seen, ['b']);
});

test('말없는 답은 표시와 정확히 같은 직원 글뿐이고 실패한 답과 카드는 아니다', () => {
  for (const text of ['[SILENT]', ' silent\n', 'NO_REPLY', 'no reply']) assert.equal(isSilent(message(1, { text })), true, text);
  for (const extra of [{ text: 'silent 모드로 바꿨어요' }, { text: '' }, { author_kind: 'user' }, { state: 'failed' }, { card: {} }]) {
    assert.equal(isSilent(message(1, { text: 'silent', ...extra })), false);
  }
});

test('내 답 필요는 주제마다 한 번 세고, 맡긴 주제에서 답할 수 있는 것은 지금 화면의 것으로 본다', () => {
  const waits = (topicId, origin) => ({ id: `${topicId}-${Math.random()}`, topic_id: topicId, origin: origin && { topic_id: origin } });
  const count = (pending, cardTopicIds = []) => waitingCount({ topicId: T, pending, cardTopicIds });
  assert.deepEqual(count([]), { here: 0, elsewhere: 0 });
  assert.deepEqual(count([waits(T), waits(T)], [T]), { here: 1, elsewhere: 0 });
  assert.deepEqual(count([waits('b'), waits('c', T)], ['b', 'd']), { here: 1, elsewhere: 2 });
  assert.deepEqual(waitingCount({ topicId: null, pending: [waits('b')], cardTopicIds: [] }), { here: 0, elsewhere: 1 });
});
