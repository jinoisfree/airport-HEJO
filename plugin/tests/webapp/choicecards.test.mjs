// 고르기 카드. 설정·문자 카드와 같은 대화의 대기 표시를 쓰고, 카드마다 따로 한 번만 답한다.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { shortTime } from '../../dashboard/webapp/js/dom.js';
import { waitingCount } from '../../dashboard/webapp/js/store.js';
import { ASK, ANSWER, TOPIC, DONE_TOPIC, deferred, setup, settle } from './fixtures/cardenv.mjs';

const CARD = {
  id: 'chc_example_1', question: '이번 메일을 어떻게 정리할까요?', summary: '메일 17 · 10시 · 기획',
  options: [{ id: 'new_memo', label: '메모에 새로 만들기' }, { id: 'close', label: '이번 메일 종결' }],
  state: 'waiting', selected_id: null, created_at: '2026-12-29T01:00:00Z', expires_at: '2026-12-30T01:00:00Z', resolved_at: null,
};
const CLOSED = { ...CARD, state: 'answered', selected_id: 'new_memo', resolved_at: '2026-12-29T01:10:00Z' };
const SECOND = { ...CARD, id: 'chc_example_2', summary: '메일 18' };
const answerWith = (...cards) => ({ ...ANSWER, sms_cards: undefined, choice_cards: cards });
const choices = (...cards) => setup({ answer: answerWith(...cards) });
const labels = (env) => env.all('choice-option').map((node) => node.textContent);

test('완료 답에만 카드가 붙고, 질문·요약과 선택지를 평문으로 보인다', async () => {
  const env = await choices(CARD);
  assert.deepEqual(labels(env), CARD.options.map((option) => option.label));
  assert.ok(env.one('choice-card').textContent.includes(CARD.summary));
  assert.ok(env.one('choice-card').textContent.includes(shortTime(CARD.created_at)));
  const question = '<b>**질문**</b>';
  env.show({ ...answerWith({ ...CARD, question, options: [CARD.options[1]] }), text: '[SILENT]' });
  assert.ok(env.one('choice-card').textContent.includes(question));
  assert.deepEqual(labels(env), ['이번 메일 종결']);
  assert.ok(!env.row.node.textContent.includes('[SILENT]'));
  for (const message of [ANSWER, { ...answerWith(CARD), state: 'streaming' }]) {
    env.show(message);
    assert.equal(env.one('choice-card'), null);
  }
});

test('닫힘·미지 상태·잘못된 선택지·실패한 선택 전달은 다시 누를 수 없다', async () => {
  const env = await choices(CLOSED);
  assert.match(env.one('choice-state').textContent, /메모에 새로 만들기/);
  assert.ok(env.one('choice-state').textContent.includes(shortTime(CLOSED.resolved_at)));
  for (const change of [{ state: 'expired' }, { state: 'stale' }, { state: 'constructor' }, { options: null },
    { options: [CARD.options[0]] }, { options: [CARD.options[0], CARD.options[0]] }, { options: [{}, {}] }]) {
    env.show(answerWith({ ...CARD, ...change }));
    assert.deepEqual(labels(env), []);
  }
  env.show({ ...ANSWER, choice_reply: true, state: 'failed' }, { retryable: true });
  assert.equal(env.one('message-retry'), null);
});

test('동일·다른 단추 연타는 한 번만 보내고, 다른 카드는 그대로 기다린다', async () => {
  const env = await choices(CARD, SECOND);
  const held = deferred();
  env.server.post = () => held.promise;
  const [first, other] = env.all('choice-option');
  first.click();
  other.click();
  first.click();
  env.draw();
  assert.deepEqual(env.all('choice-option').map((node) => node.disabled), [true, true, false, false]);
  held.resolve([200, { card: CLOSED, topic: TOPIC }]);
  await env.wait();
  other.click();
  await env.wait();
  assert.deepEqual(env.posts, [[`/topics/${TOPIC.id}/choice-cards/${CARD.id}/respond`, { option_id: 'new_memo' }]]);
  assert.deepEqual(labels(env), SECOND.options.map((option) => option.label));
  assert.deepEqual(waitingCount(env.state), { count: 1, isHere: true });
});

test('연결이 끊겨 재조회까지 실패하면 계속 잠그고 대기를 다시 확인한 뒤에만 푼다', async () => {
  const env = await choices(CARD);
  const reads = env.reads;
  env.server.post = env.server.messages = () => { throw new Error(); };
  await env.press('choice-option');
  assert.equal(env.reads, reads + 1);
  assert.equal(env.one('choice-option').disabled, true);
  assert.ok(env.toasts.length);
  env.server.messages = null;
  await env.event(TOPIC);
  assert.equal(env.one('choice-option').disabled, false);
  assert.equal(env.posts.length, 1);
});

test('다른 기기에서 이미 선택한 경우 409의 현재 결과를 반영하고 늦은 페이지·이벤트로 되돌리지 않는다', async () => {
  const env = await choices(CARD);
  const held = deferred();
  env.server.messages = async (_query, page) => { await held.promise; return page([ASK, answerWith(CARD)]); };
  env.server.post = () => [409, { error: { code: 'conflict', details: { card: CLOSED } } }];
  env.all('choice-option')[1].click();
  await env.wait();
  assert.match(env.one('choice-state').textContent, /메모에 새로 만들기/);
  held.resolve();
  await env.wait();
  env.emit({ type: 'message.completed', data: { topic_id: TOPIC.id, message: answerWith(CARD) } });
  await env.wait();
  assert.deepEqual(labels(env), []);
});

test('다른 기기의 응답은 대기 중인 카드가 남아도 다시 읽고, 마지막 닫힘 뒤에는 읽지 않는다', async () => {
  const env = await choices(CARD, SECOND);
  const reads = env.reads;
  env.server.items = [ASK, answerWith(CLOSED, SECOND)];
  await env.event(TOPIC);
  assert.equal(labels(env).length, 2);
  env.server.items = [ASK, answerWith(CLOSED, { ...SECOND, state: 'stale' })];
  await env.event(DONE_TOPIC);
  await env.event(DONE_TOPIC);
  assert.deepEqual(labels(env), []);
  assert.equal(env.reads, reads + 2);
});

test('로그아웃 뒤에 도착한 응답은 새 로그인에 남기지 않는다', async () => {
  const env = await choices(CARD);
  const held = deferred();
  env.server.post = () => held.promise;
  env.one('choice-option').click();
  env.server.post = () => [200, {}];
  await env.session.logout();
  const { reads } = env;
  held.resolve([200, { card: CLOSED, topic: DONE_TOPIC }]);
  await settle();
  assert.deepEqual([env.state.phase, env.state.choiceAnswers, env.toasts, env.reads], ['login', {}, [], reads]);
});

test('응답을 잃고 다시 읽은 글에 결과가 있으면 단추를 닫고 다시 보내지 않는다', async () => {
  const env = await choices(CARD);
  env.server.post = () => { throw new Error(); };
  env.server.items = [ASK, answerWith(CLOSED)];
  env.server.topic = DONE_TOPIC;
  await env.press('choice-option');
  assert.deepEqual(labels(env), []);
  assert.match(env.one('choice-state').textContent, /메모에 새로 만들기/);
  assert.deepEqual(env.state.choiceAnswers, {});
  assert.equal(waitingCount(env.state).count, 0);
  assert.equal(env.posts.length, 1);
});

test('앞 카드의 접수 응답이 늦어도 다른 기기에서 마지막 카드까지 닫은 주제를 대기로 되돌리지 않는다', async () => {
  const env = await choices(CARD, SECOND);
  const held = deferred();
  env.server.post = () => held.promise;
  env.one('choice-option').click();
  env.server.topic = DONE_TOPIC;
  env.server.items = [ASK, answerWith(CLOSED, { ...SECOND, state: 'stale' })];
  await env.event(DONE_TOPIC);
  held.resolve([200, { card: CLOSED, topic: TOPIC }]);
  await env.wait();
  assert.deepEqual(labels(env), []);
  assert.equal(waitingCount(env.state).count, 0);
});

test('일반 빈틈 읽기 한도보다 더 앞의 대기 카드도 상태가 바뀌면 갱신한다', async () => {
  const env = await choices(CARD);
  const reads = env.reads;
  env.server.messages = (query, page) => {
    const seq = Number(query.get('before') || '6');
    if (seq === ANSWER.seq) return page([ASK, answerWith(CLOSED)]);
    return page([{ ...ANSWER, id: 'msg_example_' + seq, seq, sms_cards: undefined }], String(seq - 1));
  };
  await env.event(DONE_TOPIC);
  assert.deepEqual(labels(env), []);
  assert.equal(env.reads - reads, 7 - ANSWER.seq);
});

test('답을 잃기 전에 시작한 읽기는 잠금을 풀지 못하고, 그 뒤에 새로 읽은 쪽만 푼다', async () => {
  const env = await choices(CARD);
  const [before, after] = [deferred(), deferred()];
  const queue = [before, after];
  const start = env.reads;
  env.server.messages = async (_query, page) => { await queue.shift().promise; return page([ASK, answerWith(CARD)]); };
  await env.event(TOPIC);
  assert.equal(env.reads, start + 1);
  env.server.post = () => { throw new Error(); };
  await env.press('choice-option');
  assert.equal(env.reads, start + 2);
  before.resolve();
  await env.wait();
  assert.equal(env.one('choice-option').disabled, true);
  after.resolve();
  await env.wait();
  assert.equal(env.one('choice-option').disabled, false);
  assert.equal(env.posts.length, 1);
});

test('답이 끊기고 이전 쪽만 읽지 못했을 때는 잠금과 조회 오류를 남겨 대화를 다시 읽을 수 있다', async () => {
  const env = await choices(CARD);
  env.server.post = () => { throw new Error(); };
  env.server.messages = (query, page) => {
    if (query.has('before')) throw new Error();
    return page([{ ...ANSWER, id: 'msg_example_other', seq: ANSWER.seq + 1, sms_cards: undefined }], 'older');
  };
  await env.press('choice-option');
  assert.equal(env.one('choice-option').disabled, true);
  assert.equal(env.state.chat.error?.kind, 'network');
  env.server.messages = null;
  await env.session.selectTopic(TOPIC.id);
  await env.wait();
  assert.equal(env.one('choice-option').disabled, false);
  assert.equal(env.posts.length, 1);
});

test('답의 응답은 대기 표시만 바꾸고, 그 사이 다른 기기가 바꾼 고정을 지우지 않는다', async () => {
  const pinned = await setup({ answer: answerWith(CARD), on: { topic: { ...TOPIC, pin_order: 3 }, post: () => [200, { card: CLOSED, topic: DONE_TOPIC }] } });
  await pinned.press('choice-option');
  const kept = pinned.session.topicOf(TOPIC.id);
  assert.deepEqual([kept.pin_order, kept.setting_waiting], [3, undefined]);

  const env = await choices(CARD);
  const held = deferred();
  env.server.post = () => held.promise;
  env.one('choice-option').click();
  await env.event({ ...TOPIC, pin_order: 3 });
  held.resolve([200, { card: CLOSED, topic: DONE_TOPIC }]);
  await env.wait();
  assert.equal(env.session.topicOf(TOPIC.id).pin_order, 3);
});
