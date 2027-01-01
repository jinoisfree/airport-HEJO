import { test } from 'node:test';
import assert from 'node:assert/strict';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import {
  answerTopic, applyEvent, clearPrivate, createStore, dropRows, hasGap, isAnswerableIn, isReply, isSilent, mergeFound, mergeMessagePage, mergePending,
  holdStreams, mergeProjects, mergeRecents, mergeTopicPage, removeTopic, replayMessages, waitingCount, waitingTopicIds,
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

test('앞 글과 교체 사이, 재조회와 재전송에도 앞 글은 하나이고 새 조각은 남는다', () => {
  const old = streaming(1, '앞', { delivery_id: 'd', preludes: [{ text: '앞', in_text: true }],
    activities: [{ id: 'done' }, { id: 'live' }] });
  const part = { ...old, id: 'part', state: 'completed', reply_part: true, activities: [old.activities[0]] };
  const next = streaming(3, '', { id: old.id, delivery_id: 'd', activities: [old.activities[1]] });
  const before = open([old, message(2)]);
  const middle = apply(before, created(part));
  const texts = state => state.chat.items.map(m => m.text).filter(Boolean);
  assert.deepEqual(texts(middle), ['앞', '글 2']);
  const live = middle.chat.items.find(m => m.id === old.id);
  assert.deepEqual(live.activities, next.activities);
  assert.ok(!live.preludes?.length);
  const stale = mergeMessagePage(middle, T, page(before.chat.items), 'latest');
  assert.deepEqual(texts(replayMessages(stale, [created(part)])), ['앞', '글 2']);
  const fresh = page([part, message(2), { ...next, text: '새' }]);
  const early = mergeMessagePage(before, T, fresh, 'latest');
  assert.ok(!early.chat.items.find(m => m.id === old.id).preludes?.length);
  assert.deepEqual(texts(apply(early, created(part), completed(next))), ['앞', '글 2', '새']);
  for (const state of [middle, apply(before, completed(next)), apply(middle, completed(next))]) {
    const recovered = mergeMessagePage({ ...state, chat: holdStreams(state.chat) }, T, fresh, 'latest');
    assert.deepEqual(texts(recovered), ['앞', '글 2', '새']);
  }
  const writing = apply(middle, created(part), completed(next), delta(1, 0, '새'));
  const replayed = apply(writing, created(part), completed(next), delta(1, 1, ' 답'));
  assert.deepEqual(texts(replayed), ['앞', '글 2', '새 답']);
  const second = created({ ...next, id: 'part2', text: '새 답', reply_part: true, state: 'completed' });
  const twice = apply(replayed, second, completed({ ...next, seq: 5 }), delta(1, 0, '끝'), created(part), second);
  assert.deepEqual(texts(twice), ['앞', '글 2', '새 답', '끝']);
});

for (const timing of ['분리 전', '사이', '분리 후', '앞 글 없는 쪽']) {
  test(`답 분리 중 ${timing} 목록을 읽어도 순번별 본문과 활동이 섞이지 않는다`, () => {
    const old = streaming(1, '', { delivery_id: 'd' });
    const user = message(2, { author_kind: 'user' });
    const front = { ...old, text: '앞부분' };
    const start = activity(1, 'tool', 'running'), end = activity(1, 'tool', 'done');
    const prelude = { index: 0, text: front.text, in_text: true };
    Object.assign(start.data, { delivery_id: 'd', prelude });
    end.data.delivery_id = 'd';
    const part = { ...front, id: 'part', state: 'completed', reply_part: true, activities: [end.data.activity], preludes: [prelude] };
    const reset = { ...old, seq: 3 };
    const next = { ...reset, text: '뒤' };
    const items = { '분리 전': [front, user], '사이': [part, user, reset],
      '분리 후': [part, user, next], '앞 글 없는 쪽': [user, next] }[timing];
    const events = [created(part), completed(reset), delta(1, 0, '뒤')];
    for (let at = 0; at <= events.length; at++) {
      let state = apply(open([old, user]), delta(1, 0, '앞부분'), start, end);
      for (let i = 0; i <= events.length; i++) {
        if (i === at) {
          const result = page(items, items[0] === user ? 'cursor' : null);
          state = replayMessages(mergeMessagePage(state, T, result, 'latest'), [start, end, ...events.slice(0, i)]);
          assert.equal(state.chat.items.filter(m => m.text === '앞부분').length, 1);
          assert.equal(state.chat.items.flatMap(m => m.preludes ?? []).length, 1);
          assert.equal(state.chat.items.flatMap(m => m.activities).length, 1);
        }
        if (events[i]) state = apply(state, events[i]);
        assert.equal(state.chat.items.filter(m => m.text === '앞부분').length, 1);
      }
      assert.deepEqual(state.chat.items, [part, user, next]);
    }
  });
}

for (const running of [true, false]) test(`분리 전 조회가 늦게 끝나도 앞말과 활동을 새 순번에 재생하지 않는다 (진행 중 ${running})`, () => {
  const old = streaming(1, '', { delivery_id: 'd' });
  const start = activity(1, 'tool', 'running'), end = activity(1, 'tool', 'done');
  const prelude = { index: 0, text: '앞말', in_text: false };
  Object.assign(start.data, { delivery_id: 'd', prelude });
  end.data.delivery_id = 'd';
  const part = { ...old, id: 'part', reply_part: true, state: 'completed', activities: running ? [] : [end.data.activity], preludes: [prelude] };
  const reset = { ...old, seq: 2, activities: running ? [start.data.activity] : [] };
  const events = [start, ...(running ? [] : [end]), created(part), completed(reset), delta(1, 0, '뒤')];
  const live = apply(open([old]), ...events);
  const replay = replayMessages(mergeMessagePage(live, T, page([old]), 'latest'), events);
  assert.deepEqual(replay.chat.items, live.chat.items);
});

test('앞 글 생성이 빠진 뒤 재연결해도 이전 순번의 앞말과 활동은 앞 글에만 남는다', () => {
  const old = streaming(1, '', { delivery_id: 'd' });
  const start = activity(1, 'tool', 'running');
  const prelude = { index: 0, text: '앞말', in_text: false };
  Object.assign(start.data, { delivery_id: 'd', prelude });
  const part = { ...old, id: 'part', state: 'completed', reply_part: true, activities: [start.data.activity], preludes: [prelude] };
  const reset = { ...old, seq: 2 };
  const events = [start, completed(reset), delta(1, 0, '뒤')];
  const live = apply(open([old]), ...events);
  const late = replayMessages(mergeMessagePage(live, T, page([old]), 'latest'), events);
  const server = [part, { ...reset, text: '뒤' }];
  const recovered = mergeMessagePage({ ...late, chat: holdStreams(late.chat) }, T, page(server), 'latest');
  assert.deepEqual(recovered.chat.items, server);
});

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

const move = (seq, to) => ({ message_id: `msg_${seq}`, seq: to });
const steered = (item, moved, clientId) => ({
  type: 'message.created',
  data: { topic_id: item.topic_id, message: item, deliveries: [], ...(moved && { moved }), ...(clientId && { client_message_id: clientId }) },
});
const ids = (state) => state.chat.items.map((item) => item.id);
/** 다시 읽기를 요구한 횟수 */
const asks = (state) => state.chat.refresh ?? 0;
/** 첫 글과 진행 중인 답 msg_2 */
const answering = () => apply(open([mine(1, '첫 글')]), created(streaming(2)), delta(2, 0, '가'));

test('끼워 넣을 때마다 진행 중인 답이 새 글 아래로 가고, 조각과 활동은 계속 붙는다', () => {
  let state = apply(answering(), steered(mine(3, '둘째'), [move(2, 4)]), delta(2, 1, '나'));
  assert.deepEqual([ids(state), seqs(state), textOf(state, 4)], [['msg_1', 'msg_3', 'msg_2'], [1, 3, 4], '가나']);
  state = apply(state, steered(mine(5, '셋째'), [move(2, 6)]), delta(2, 2, '다'), activity(2, 'act_1', 'running'));
  assert.deepEqual([ids(state), seqs(state), textOf(state, 6)], [['msg_1', 'msg_3', 'msg_5', 'msg_2'], [1, 3, 5, 6], '가나다']);
  assert.equal(state.chat.items[3].activities.length, 1);

  const reread = page([mine(1, '첫 글'), mine(3, '둘째'), mine(5, '셋째'), streaming(6, '가나다', { id: 'msg_2' })]);
  assert.deepEqual(ids(mergeMessagePage(state, T, reread, 'latest')), ids(state));
  state = apply(state, completed(message(6, { id: 'msg_2', text: '끝' })), created(message(7)));
  assert.deepEqual([seqs(state), textOf(state, 6)], [[1, 3, 5, 6, 7], '끝']);
  assert.equal(asks(state), 0);
});

test('여러 답이 옮겨져도 서로의 앞뒤를 지키고, 기다리던 글은 그대로다', () => {
  const state = apply(open([mine(1, '첫 글'), streaming(2), streaming(3), mine(4, '대기')]), steered(mine(5, '끼움'), [move(2, 6), move(3, 7)]));
  assert.deepEqual([ids(state), asks(state)], [['msg_1', 'msg_4', 'msg_5', 'msg_2', 'msg_3'], 0]);
});

test('늦게 온 작은 seq는 자리를 되돌리지 않고 본문과 상태만 바꾼다', () => {
  const moved = apply(answering(), steered(mine(3, '둘째'), [move(2, 4)]), steered(mine(5, '셋째'), [move(2, 6)]));
  const order = ['msg_1', 'msg_3', 'msg_5', 'msg_2'];
  assert.equal(apply(moved, steered(mine(3, '둘째'), [move(2, 4)]), created(streaming(2))), moved);

  const stale = page([mine(1, '첫 글'), streaming(2, '가나')]);
  for (const mode of ['latest', 'older']) {
    const state = mergeMessagePage(moved, T, stale, mode);
    assert.deepEqual([ids(state), textOf(state, 6)], [order, '가나'], mode);
  }
  let state = apply(moved, completed(message(4, { id: 'msg_2', text: '끝' })));
  assert.deepEqual([ids(state), textOf(state, 6), state.chat.items[3].state], [order, '끝', 'completed']);
  // 끝난 답에 늦게 온 진행 중 페이지: 본문은 그대로, 더 큰 번호만 받는다.
  state = mergeMessagePage(state, T, page([streaming(8, '가', { id: 'msg_2' })]), 'latest');
  assert.deepEqual([ids(state), textOf(state, 8)], [order, '끝']);
});

test('글의 이벤트가 이미 읽은 페이지보다 늦게 와도 이동은 반영한다', () => {
  const state = apply(answering(), created(mine(3, '둘째')), steered(mine(3, '둘째'), [move(2, 4)]));
  assert.deepEqual([ids(state), asks(state)], [['msg_1', 'msg_3', 'msg_2'], 0]);
});

test('가지지 않은 답이 옮겨지면 한 번 다시 읽고, 두 쪽에 걸쳐 온 답도 한 번만 둔다', () => {
  let state = apply(open([message(5), message(6)], 'cursor_5'), steered(mine(7, '끼움'), [move(2, 8)]));
  assert.deepEqual([seqs(state), state.chat.refresh], [[5, 6, 7], 1]);
  state = mergeMessagePage(state, T, page([streaming(2), message(6), mine(7, '끼움'), streaming(8, '가', { id: 'msg_2' })], 'cursor_6'), 'latest');
  assert.deepEqual([ids(state), seqs(state)], [['msg_5', 'msg_6', 'msg_7', 'msg_2'], [5, 6, 7, 8]]);
});

test('옮겨진 답이 비운 번호는 빠진 글로 보지 않는다', () => {
  let state = open([message(1), message(2), streaming(3), message(4)], 'cursor_1');
  state = apply(state, steered(mine(5, '끼움'), [move(3, 6)]));
  const latest = page([message(4), mine(5, '끼움'), streaming(6, '', { id: 'msg_3' })], 'cursor_4');
  assert.equal(hasGap(state.chat.items, latest), false);
  state = mergeMessagePage(state, T, latest, 'latest');
  assert.deepEqual([seqs(state), state.chat.before, asks(state)], [[1, 2, 4, 5, 6], 'cursor_1', 0]);
});

test('빈 번호가 있어도 진짜로 놓친 글은 알아챈다', () => {
  const held = apply(answering(), steered(mine(3, '둘째'), [move(2, 4)]));
  // 5~7을 놓치고 8과 그 뒤의 이동이 왔다. 이미 가진 8이 페이지 맨 앞이어도 사이는 비어 있다.
  let state = apply(held, steered(mine(8, '넷째'), [move(2, 9)]));
  assert.equal(state.chat.refresh, 1);
  const latest = page([mine(8, '넷째'), streaming(9, '', { id: 'msg_2' })], 'cursor_8');
  assert.equal(hasGap(state.chat.items, latest), true);
  const filled = page([mine(3, '둘째'), message(5), message(6), message(7), ...latest.items], 'cursor_3');
  assert.equal(hasGap(state.chat.items, filled), false);
  state = mergeMessagePage(state, T, filled, 'latest');
  assert.deepEqual(seqs(state), [1, 3, 5, 6, 7, 8, 9]);
  // 메운 뒤에는 다시 빈틈으로 보지 않는다.
  assert.equal(hasGap(state.chat.items, latest), false);
  // 이동 알림을 놓치고 끝난 답만 받은 때도 다시 읽는다.
  assert.equal(apply(answering(), completed(message(4, { id: 'msg_2' }))).chat.refresh, 1);
});

test('옮겨지기 전에 읽은 페이지가 늦게 와도, 빠진 답이 있다는 것을 잊지 않는다', () => {
  // msg_5는 가지고 있지 않다. 둘 다 옮겨져 13(msg_5)이 비고 14에 msg_10이 붙는다.
  let state = apply(open([streaming(10), mine(11)], 'cursor_10'), steered(mine(12, '끼움'), [move(5, 13), move(10, 14)]));
  const latest = page([message(15), message(16)], 'cursor_15');
  assert.equal(hasGap(state.chat.items, latest), true);
  state = mergeMessagePage(state, T, page([streaming(10), mine(11)], 'cursor_10'), 'latest');
  assert.deepEqual(seqs(state), [11, 12, 14]);
  assert.equal(hasGap(state.chat.items, latest), true);
});

test('client_message_id가 있으면 그 대기만 확인 중이 된다', () => {
  const state = { ...open(), sends: [send('a', '네', { state: 'failed' }), send('b', '네')] };
  assert.deepEqual(flags(apply(state, steered(mine(1, '네'), null, 'b'))), [false, true]);
  // 다른 화면이 보낸 같은 글
  assert.deepEqual(flags(apply(state, steered(mine(1, '네'), null, 'other'))), [false, false]);
  assert.deepEqual(flags(apply(state, steered(mine(1, '네')))), [true, false]);
});

test('페이지와 이벤트가 어느 순서로 와도 한 글은 제 대기 하나만 바꾼다', () => {
  const state = { ...open(), sends: [send('a', '네', { state: 'failed' }), send('b', '네')] };
  const event = steered(mine(1, '네'), null, 'b');
  const read = (from) => mergeMessagePage(from, T, page([mine(1, '네')]), 'latest');
  assert.deepEqual(flags(read(state)), [true, false]);
  assert.deepEqual(flags(apply(read(state), event)), [false, true]);
  // 열지 않은 주제는 이벤트가 먼저 대기를 바꾸고, 열 때 읽은 페이지가 같은 글을 다시 본다.
  const elsewhere = { ...state, chat: { ...state.chat, topicId: 'topic_other' } };
  assert.deepEqual(flags(read({ ...apply(elsewhere, event), chat: state.chat })), [false, true]);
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

test('내 답 필요 카드 순서는 이벤트 수신과 재연결 모두 생성 시각, 같은 시각이면 주제 번호 순이다', () => {
  const card = (no, day) => ({ topic_id: `topic_${no}`, project_id: 'p1', created_at: `2026-01-0${day}T00:00:00Z` });
  const snapshot = (...cards) => ({ items: [], card_topics: cards });
  const result = snapshot(card(4, 2), card(5, 3));
  const waiting = (no) => updated(topic(no, { status: 'HOLDING', created_at: card(no, 2).created_at }));
  const changes = [waiting(6), waiting(3)];
  const live = apply(mergePending(initialState(), result, []), ...changes);
  const replay = mergePending(initialState(), result, changes);
  const resumed = mergePending(live, snapshot(card(3, 2), card(4, 2), card(6, 2), card(5, 3)), []);
  for (const state of [live, replay, resumed]) assert.deepEqual(waitingTopicIds(state), ['topic_3', 'topic_4', 'topic_6', 'topic_5']);
});

test('설정 카드가 기다리는 보관되지 않은 주제도 카드 대기로 세고, 맥 앱이 읽을 표시(app_request)는 보지 않는다', () => {
  const cards = (state) => state.cardTopicIds;
  let state = apply(initialState(), updated(topic(3, { status: 'DEPARTED', setting_waiting: true })), updated(topic(4, { status: 'DEPARTED', app_request: true })));
  assert.deepEqual(cards(state), ['topic_3']);
  assert.equal(waitingCount(state).count, 1);
  assert.deepEqual(cards(apply(state, updated(topic(3, { status: 'DEPARTED' })))), []);
  assert.deepEqual(cards(apply(state, updated(topic(3, { status: 'DEPARTED', setting_waiting: true, archived: true })))), []);
  state = apply(state, updated(topic(3, { status: 'DEPARTED', setting_waiting: true })));
  assert.deepEqual(cards(state), ['topic_3']);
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

test('답이 아래로 옮겨져도, 옮겨진 줄 모르고 완료를 받아도 평가가 남는다', () => {
  const rated = open([mine(1, '첫 글'), streaming(2, '가', { rating: 'good' })]);
  const moved = apply(rated, steered(mine(3, '둘째'), [move(2, 4)]));
  assert.deepEqual([ids(moved), moved.chat.items[2].rating], [['msg_1', 'msg_3', 'msg_2'], 'good']);
  const done = apply(rated, completed(message(4, { id: 'msg_2', text: '끝' })));
  assert.deepEqual([seqs(done), textOf(done, 4), done.chat.items[1].rating], [[1, 4], '끝', 'good']);
});

test('client_message_id가 없으면 본문과 첨부가 모두 같은 대기만 고르고, 한 글은 한 번만 짝짓는다', () => {
  const files = (id) => ({ attachments: [{ id }] });
  const state = { ...open(), sends: [send('a', '', files('f1')), send('b', '', files('f2')), send('c', '', files('f2'))] };
  const seen = apply(state, steered(mine(1, '', files('f2'))));
  assert.deepEqual(flags(seen), [false, true, false]);
  assert.deepEqual(flags(mergeMessagePage(apply(seen, steered(mine(1, '', files('f2')))), T, page([mine(1, '', files('f2'))]), 'replace')), [false, true, false]);
  assert.deepEqual(flags(apply(seen, steered(mine(1, '', files('f2')), null, 'c'))), [false, false, true]);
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

test('설정 카드나 문자 카드가 붙은 답은 글이 답하지 않음 표시뿐이어도 숨기지 않는다', () => {
  assert.equal(isSilent(message(1, { text: 'silent', setting_changes: [{ id: 'set_example_1' }] })), false);
  assert.equal(isSilent(message(1, { text: '[SILENT]', sms_cards: [{ id: 'smc_example_1' }] })), false);
});

test('읽음을 세는 글은 끝까지 쓴 직원 글이고, 전달이 없는 고객 채널 글과 예약 결과도 그렇다', () => {
  for (const extra of [{ delivery_id: 'd1' }, { delivery_id: null }, { delivery_id: null, card: {} }]) assert.equal(isReply(message(1, extra)), true);
  for (const extra of [{ reply_part: true }, { state: 'streaming' }, { state: 'failed' }, { state: 'cancelled' }, { author_kind: 'user' }]) {
    assert.equal(isReply(message(1, { delivery_id: 'd1', ...extra })), false);
  }
});

test('지운 주제의 새 글 표시만 뺀다', () => {
  const state = { ...initialState(), unread: { [T]: { projectId: 'p1' }, other: { projectId: null } } };
  assert.deepEqual(removeTopic(state, T).unread, { other: { projectId: null } });
});

const waits = (topicId, from = null) => ({
  id: `ask_${topicId}`, topic_id: topicId, project_id: 'p_staff', ...(from && { origin: { topic_id: from, project_id: 'p_head', message_id: 'm' } }),
});

test('답할 주제는 origin이 있으면 맡긴 대화이고, 카드는 직원 주제에서도 답한다 (AC-8, AC-9)', () => {
  assert.deepEqual(answerTopic(waits('b')), { topicId: 'b', projectId: 'p_staff' });
  assert.deepEqual(answerTopic(waits('b', T)), { topicId: T, projectId: 'p_head' });
  assert.deepEqual([T, 'b', 'c', null].map((id) => isAnswerableIn(waits('b', T), id)), [true, true, false, false]);
});

test('내 답 필요는 답할 주제마다 한 번 세고, 지금 화면에서 답할 수 있는지는 직원 주제도 본다', () => {
  const count = (pending, cardTopicIds = [], topicId = T) => waitingCount({ topicId, pending, cardTopicIds });
  assert.deepEqual(count([]), { count: 0, isHere: false });
  assert.deepEqual(count([waits(T), waits(T)], [T]), { count: 1, isHere: true });
  assert.deepEqual(count([waits('b'), waits('c', T), waits('d', T)], ['b', 'e']), { count: 3, isHere: true });
  assert.deepEqual(count([waits('c', T)], [], 'c'), { count: 1, isHere: true });
  assert.deepEqual(count([waits('c', T)], ['e'], 'b'), { count: 2, isHere: false });
  assert.deepEqual(count([waits('b')], [], null), { count: 1, isHere: false });
});

test('답할 주제의 id는 허락·질문 다음에 카드이고, 모든 프로젝트에서 한 번씩이며 수와 같다 (AC-4.4)', () => {
  const state = { ...initialState(), topicId: T, pending: [waits('b'), waits('c', T), waits('b')], cardTopicIds: ['e', T, 'd'] };
  assert.deepEqual(waitingTopicIds(state), ['b', T, 'e', 'd']);
  assert.equal(waitingCount(state).count, waitingTopicIds(state).length);
  assert.deepEqual(waitingTopicIds(initialState()), []);
});

const at = (minute) => `2026-01-01T00:${String(minute).padStart(2, '0')}:00Z`;
const row = (no, minute, extra = {}) => topic(no, { created_at: at(0), last_message_at: minute === null ? null : at(minute), origin: null, ...extra });
const posted = (no, minute) => created(message(1, { topic_id: `topic_${no}`, created_at: at(minute) }));
const nos = (list) => list.items.map((item) => item.id.replace('topic_', ''));
const customer = { origin: { kind: 'customer' } };

function listed(rows, projects = [{ id: 'p1', kind: 'general' }, { id: 'p2', kind: 'general' }, { id: 'fin', kind: 'finance' }]) {
  return mergeRecents({ ...initialState(), projects }, { items: rows, truncated: false }, []);
}

test('최근 대화는 주제 이벤트로 바뀌고 들어오고 빠지며 마지막 글의 최근순이다 (AC-3.5)', () => {
  let state = listed([row(1, 30), row(2, 20)]);
  assert.deepEqual([state.recents.loaded, state.recents.loading], [true, false]);
  state = apply(state, updated(row(2, 20, { status: 'HOLDING', title: '새 제목' })));
  assert.deepEqual([nos(state.recents), state.recents.items[1].status, state.recents.items[1].title], [['1', '2'], 'HOLDING', '새 제목'], '상태만 바뀌면 자리는 그대로다');
  state = apply(state, updated(row(3, 25, { project_id: 'p2' })), updated(row(4, null, { created_at: at(40) })));
  assert.deepEqual(nos(state.recents), ['4', '1', '3', '2'], '글이 없으면 만든 때로 놓는다');
  state = apply(state, updated(row(1, 30, { archived: true })));
  assert.deepEqual(nos(state.recents), ['4', '3', '2']);
  const { recents } = state;
  state = apply(state, updated(row(5, 50, { project_id: 'unknown' })), updated(row(6, 50, { project_id: 'fin' })), updated(row(7, 50, { archived: true })));
  assert.equal(state.recents, recents, '모르는 프로젝트와 금융 공간, 보관한 주제는 넣지 않는다');
});

test('때가 같으면 나중에 만든 주제가 앞이다', () => {
  const state = apply(listed([row(1, 30, { created_at: at(1) })]), updated(row(2, 30, { created_at: at(5) })), updated(row(3, 30, { created_at: at(3) })));
  assert.deepEqual(nos(state.recents), ['2', '3', '1']);
});

test('고객 주제는 답을 기다릴 때만 최근 대화에 있다', () => {
  let state = apply(listed([row(1, 30)]), updated(row(2, 40, { ...customer, status: 'DEPARTED' })));
  assert.deepEqual(nos(state.recents), ['1']);
  for (const status of ['HOLDING', 'PAGING']) {
    state = apply(state, updated(row(2, 40, { ...customer, status })));
    assert.deepEqual(nos(state.recents), ['2', '1'], status);
    state = apply(state, updated(row(2, 40, { ...customer, status: 'BOARDING' })));
    assert.deepEqual(nos(state.recents), ['1'], status);
  }
});

test('새 글은 목록에 있는 주제를 올리고, 늦게 온 옛 글과 주제 값은 내리지 않는다 (AC-3.9)', () => {
  let state = listed([row(1, 30), row(2, 20)]);
  state = apply({ ...state, found: { projectId: 'p1', q: '', items: state.recents.items } }, posted(2, 40));
  assert.deepEqual([nos(state.recents), nos(state.found), state.recents.items[0].last_message_at], [['2', '1'], ['2', '1'], at(40)]);
  const { recents } = state;
  assert.equal(apply(state, posted(2, 35), posted(9, 50)).recents, recents);
  state = apply(state, updated(row(2, 20, { title: '옛 때' })));
  assert.deepEqual([nos(state.recents), state.recents.items[0].title, state.recents.items[0].last_message_at], [['2', '1'], '옛 때', at(40)]);
});

test('상태가 그대로여도 답이 끝난 때를 반영하고 늦은 재생으로 되돌리지 않는다', () => {
  const rows = [row(1, 30), row(2, 20)];
  const state = { ...listed(rows), found: { projectId: 'p1', q: '', items: rows } };
  const answer = (minute) => completed(message(2, { topic_id: 'topic_2', completed_at: at(minute) }));
  const next = apply(state, answer(40), answer(25));
  assert.deepEqual([nos(next.recents), nos(next.found), next.found.items[0].last_message_at], [['2', '1'], ['2', '1'], at(40)]);
  const opened = mergeTopicPage({ ...state, projectId: 'p1' }, 'p1', page(rows), 'first', [answer(40), updated(rows[1])]);
  const latest = apply(opened, posted(1, 55));
  assert.deepEqual(latest.topics.items.map(({ flight_no, last_message_at }) => [flight_no, last_message_at]),
    [[2, at(40)], [1, at(55)]], '편명 페이지에는 새 시각만 반영하고 순서는 바꾸지 않는다');
});

test('최근 대화는 일반 주제를 포함해 30줄까지만 두고 넘치면 더 있다고 알린다', () => {
  const rows = Array.from({ length: 30 }, (_, i) => row(i + 1, 59 - i, { status: 'DEPARTED' }));
  let state = apply(listed(rows), updated(row(2, 58, { status: 'HOLDING' })));
  assert.deepEqual([state.recents.items.length, state.recents.truncated], [30, false]);
  state = apply(state, updated(row(99, 59, { created_at: at(1) })));
  assert.deepEqual([state.recents.items.length, state.recents.truncated, nos(state.recents)[0], nos(state.recents).includes('30')], [30, true, '99', false]);
});

test('이벤트가 오면 최근 30개보다 오래된 고정·진행 중·새 글도 남기고 일반 주제부터 자른다', () => {
  const rows = Array.from({ length: 30 }, (_, i) => row(i + 1, 59 - i, { status: 'DEPARTED' }));
  const state = apply({ ...listed(rows), unread: { topic_30: { projectId: 'p1' } } },
    updated(row(31, 1, { status: 'DEPARTED', ...customer, pin_order: 2 })), updated(row(32, 2)));
  assert.deepEqual(nos(state.recents), [...rows.slice(0, 27).map(({ flight_no }) => String(flight_no)), '30', '32', '31']);
  const unpinned = apply(state, updated(row(31, 1, { status: 'DEPARTED', ...customer })));
  assert.ok(!nos(unpinned.recents).includes('31'));
});

test('진행 중·새 글만 30개를 넘기면 오래된 것부터 잘리고, 고정한 주제는 30개를 넘어도 모두 남는다', () => {
  const rows = Array.from({ length: 30 }, (_, i) => row(i + 1, 59 - i));
  const state = apply(listed(rows), updated(row(31, 1, { status: 'DELAYED' })));
  assert.deepEqual([nos(state.recents), state.recents.truncated], [rows.map(({ flight_no }) => String(flight_no)), true]);
  const replaced = apply(state, updated(row(31, 1, { status: 'DEPARTED', pin_order: 5 })));
  assert.deepEqual(nos(replaced.recents), [...rows.slice(0, 29).map(({ flight_no }) => String(flight_no)), '31']);
  const pins = rows.map((topic, i) => ({ ...topic, pin_order: i + 1 }));
  const all = apply(listed(pins), updated(row(31, 1, { pin_order: 31 })), updated(row(32, 58)));
  assert.deepEqual([nos(all.recents), all.recents.truncated], [[...pins.map(({ flight_no }) => String(flight_no)), '31'], true]);
});

test('찾은 목록에는 검색어가 없고 같은 프로젝트일 때만 새로 넣고, 고객 주제도 남긴다', () => {
  const found = (projectId, q) => mergeFound({ ...listed([]), found: { projectId, q, items: [], truncated: false, loading: true, error: null } },
    { items: [row(1, 10, customer)], truncated: true }, [updated(row(2, 20))]);
  assert.deepEqual(['p1', 'p2', null].map((id) => nos(found(id, '').found)), [['2', '1'], ['1'], ['1']]);
  let state = found('p1', '주제');
  assert.deepEqual([nos(state.found), state.found.truncated, state.found.loading, state.found.q], [['1'], true, false, '주제']);
  state = apply(state, updated(row(1, 10, { ...customer, status: 'DEPARTED' })));
  assert.deepEqual([nos(state.found), state.found.items[0].status], [['1'], 'DEPARTED']);
  assert.deepEqual(nos(apply(state, updated(row(1, 10, { archived: true }))).found), []);
});

test('지운 주제와 지운 프로젝트의 줄은 두 목록에서 빠진다', () => {
  const rows = [row(1, 30), row(2, 20, { project_id: 'p2' }), row(3, 10)];
  const state = { ...listed(rows), found: { projectId: null, q: '주제', items: rows } };
  const left = (next) => [nos(next.recents), nos(next.found)];
  assert.deepEqual(left(removeTopic(state, 'topic_1')), [['2', '3'], ['2', '3']]);
  assert.deepEqual(left(dropRows(state, (item) => item.project_id === 'p2')), [['1', '3'], ['1', '3']]);
  assert.equal(removeTopic({ ...state, found: null }, 'topic_1').found, null);
});

test('맡긴 대화가 보관되거나 지워지면 대기는 남고 직원 주제에서 답한다', () => {
  const state = { ...initialState(), pending: [waits('b', T), waits('c', 'other')] };
  const wanted = ['b', 'other'];
  const answers = (next) => next.pending.map((item) => answerTopic(item).topicId);
  const topic = { id: T, project_id: 'p_head', status: 'DEPARTED', pending_count: 0, archived: true };
  assert.deepEqual(answers(apply(state, { type: 'topic.updated', data: { topic } })), wanted);
  assert.deepEqual(answers(apply(state, { type: 'topic.updated', data: { topic: { ...topic, archived: false } } })), [T, 'other']);
  assert.deepEqual(answers(removeTopic(state, T)), wanted);
  // 직원 주제가 지워지면 대기도 없다.
  assert.deepEqual(answers(removeTopic(state, 'b')), ['other']);
});

test('고르기 카드의 응답·만료는 목록의 순서·고정·마지막 글의 때와 새 글 표시를 바꾸지 않는다', () => {
  const card = (state) => ({ id: 'chc_example_1', question: '어디에 둘까요?', options: [], state, selected_id: null });
  const answer = message(1, { topic_id: 'topic_1', choice_cards: [card('waiting')] });
  const rows = [row(3, 30), row(1, 20, { setting_waiting: true, pin_order: 1 }), row(2, 10)];
  const state = {
    ...listed(rows), projectId: 'p1', topicId: 'topic_1', unread: { topic_2: { projectId: 'p1' } },
    topics: { ...initialState().topics, items: [rows[0], rows[2], rows[1]] }, found: { projectId: 'p1', q: '', items: rows },
    chat: { ...initialState().chat, topicId: 'topic_1', items: [answer] },
  };
  const closed = apply(state, { type: 'choice.changed', data: { topic_id: 'topic_1', card: card('expired') } });
  assert.equal(closed.chat.items[0].choice_cards[0].state, 'expired');
  for (const key of ['topics', 'recents', 'found', 'unread']) assert.equal(closed[key], state[key], key);
  // 서버의 만료 알림은 대기 표시만 바뀐 주제를 싣는다.
  const { setting_waiting: _waiting, ...quiet } = rows[1];
  const expired = apply(closed, updated(quiet));
  for (const key of ['recents', 'found']) assert.deepEqual(nos(expired[key]), nos(state[key]), key);
  assert.deepEqual([expired.recents.items[1].pin_order, expired.recents.items[1].last_message_at], [1, at(20)]);
  assert.equal(expired.unread, state.unread);
});

test('끼워 넣기 전 본문만 다시 받아도 원래 전달은 끝나지 않는다', async () => {
  const { advanceDeliveries } = await import('../../dashboard/webapp/js/store.js');
  const state = { deliveries: { ask: [{ id: 'd', state: 'running', reply_message_id: 'live' }] } };
  assert.equal(advanceDeliveries(state, [message(2, { delivery_id: 'd', reply_part: true })]), state);
});
