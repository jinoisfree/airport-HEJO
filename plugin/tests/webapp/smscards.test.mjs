// 헤드가 보낼 문자의 확인 카드(계약 6절 **헤드 문자**). 진짜 store·session·api에 말풍선 한 줄을 붙이고 서버와 DOM만 대역으로 채운다.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createApi } from '../../dashboard/webapp/js/api.js';
import { TIMING, errorText } from '../../dashboard/webapp/js/contract.js';
import { openSmsSeq, smsView } from '../../dashboard/webapp/js/smscards.js';
import { waitingCount } from '../../dashboard/webapp/js/store.js';
import { ASK, ANSWER, TOPIC, DONE_TOPIC, SENT, deferred, example, settle, setup, within } from './fixtures/cardenv.mjs';

const [CARD] = ANSWER.sms_cards;
const DENIED = example('head-sms-card-deny-ok').response;
const PATH = `/head/sms-cards/${CARD.id}`;
const answerWith = (card, more) => ({ ...ANSWER, sms_cards: [{ ...CARD, ...card }], ...more });

// ── 표시 ──

test('기다리는 카드에는 받는 사람, 번호, 보낼 글 전체, 덧붙일 말과 단추 둘이 보인다', async () => {
  const text = `첫 줄\n\n  셋째 줄 ${'긴 글 '.repeat(800)}끝`;
  const env = await setup({ answer: answerWith({ text, note: '처음 보내는 번호예요.' }) });
  assert.deepEqual(['sms-name', 'sms-handle', 'sms-text', 'sms-note'].map(env.byClass), [['김하나'], ['+821000000001'], [text], ['처음 보내는 번호예요.']]);
  assert.deepEqual(env.look, ['', ['보내기', '취소']]);
  assert.deepEqual(waitingCount(env.state), { count: 1, isHere: true });
});

test('이름이 번호와 같으면 한 번만, 단체면 대화 이름과 사람 수를 보인다', async () => {
  const env = await setup({ answer: answerWith({ name: CARD.handle }) });
  assert.deepEqual([env.byClass('sms-name'), env.byClass('sms-handle')], [[CARD.handle], []]);
  env.show(answerWith({ name: '가족', handle: '4명', is_group: true }));
  assert.deepEqual([env.byClass('sms-name'), env.byClass('sms-handle')], [['가족'], ['4명']]);
});

test('상태마다 정한 글이 보이고 단추는 기다릴 때만 있다', async () => {
  const env = await setup();
  const texts = {
    waiting: '', sending: '보내는 중', sent: '보냄', denied: '취소함', expired: '시간이 지나 취소됨', stale: '새 카드로 바뀜', failed: '보내지 못함',
    unconfirmed: '보냈는지 확인하지 못함. 메시지 앱에서 확인해 주세요', later: '', constructor: '',
  };
  for (const [state, text] of Object.entries(texts)) {
    env.show(answerWith({ state }));
    assert.deepEqual(env.look, [text, state === 'waiting' ? ['보내기', '취소'] : []], state);
    assert.deepEqual(env.byClass('sms-text'), [CARD.text], state);
  }
});

test('여러 카드는 온 순서로 보이고, 쓰는 중이거나 카드가 없는 답에는 보이지 않는다', async () => {
  const env = await setup();
  const old = { ...CARD, id: 'smc_example_2', state: 'stale' };
  env.show({ ...ANSWER, sms_cards: [old, CARD] });
  assert.deepEqual(env.all('sms-card').map(({ dataset }) => [dataset.cardId, dataset.state]), [[old.id, 'stale'], [CARD.id, 'waiting']]);
  env.show({ ...ANSWER, state: 'streaming' });
  assert.equal(env.one('sms-card'), null);
  env.show({ ...ANSWER, sms_cards: undefined });
  assert.equal(env.one('sms-card'), null);
});

test('이름, 번호, 글, 덧붙일 말의 꺾쇠는 글자로 남는다', async () => {
  const tag = '<img src=x onerror=a()>';
  const env = await setup({ answer: answerWith({ name: tag, handle: `${tag}2`, text: `${tag}**굵게**`, note: tag }) });
  assert.deepEqual(['sms-name', 'sms-handle', 'sms-text', 'sms-note'].map(env.byClass), [[tag], [`${tag}2`], [`${tag}**굵게**`], [tag]]);
  assert.ok(![...within(env.row.node)].some((node) => node.nodeName === 'IMG'));
});

test('글이 [SILENT]뿐이어도 카드는 보이고 그 글자와 복사 단추는 보이지 않는다', async () => {
  const env = await setup({ answer: answerWith({}, { text: '[SILENT]' }) });
  assert.deepEqual([env.row.pieces, env.one('message-text'), env.one('message-copy')], [[], null, null]);
  assert.ok(!env.row.node.textContent.includes('SILENT'));
  assert.deepEqual(env.look, ['', ['보내기', '취소']]);
  env.show(ANSWER);
  assert.equal(env.one('message-text').textContent, ANSWER.text);
  assert.ok(env.one('message-copy'));
});

test('상태가 바뀔 카드는 기다리는 것과 보내는 중인 것이다', () => {
  for (const state of ['waiting', 'sending']) assert.equal(openSmsSeq([ASK, answerWith({ state })]), ANSWER.seq, state);
  for (const state of ['sent', 'denied', 'expired', 'stale', 'failed', 'unconfirmed', 'later']) assert.equal(openSmsSeq([ASK, answerWith({ state })]), Infinity, state);
  assert.deepEqual([smsView(CARD, 'send').status, smsView(CARD, 'deny').status], ['보내는 중', '']);
});

// ── 답하기 ──

test('보내기: 응답의 카드로 바꾸고 내 답 필요에서 뺀다', async () => {
  const env = await setup();
  env.server.post = () => { env.server.topic = DONE_TOPIC; return [200, SENT]; };
  const { reads } = env;
  await env.press('sms-send');
  assert.deepEqual(env.posts, [[PATH, { action: 'send' }]]);
  assert.deepEqual(env.look, ['보냄', []]);
  assert.deepEqual(waitingCount(env.state), { count: 0, isHere: false });
  assert.deepEqual([env.state.smsAnswers, env.toasts, env.reads], [{}, [], reads]);
});

test('취소: 보내는 중이라고 하지 않고 취소함으로 바뀐다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.post = () => held.promise;
  await env.press('sms-deny');
  assert.deepEqual([env.one('sms-state').textContent, env.one('sms-send').disabled, env.one('sms-deny').disabled], ['', true, true]);
  held.resolve([200, DENIED]);
  await env.wait();
  assert.deepEqual([env.posts, env.look], [[[PATH, { action: 'deny' }]], ['취소함', []]]);
});

test('보내는 동안 두 단추를 잠그고, 거듭 눌러도 한 번만 보낸다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.post = () => held.promise;
  const [send, deny] = [env.one('sms-send'), env.one('sms-deny')];
  send.click();
  send.click();                        // 다시 그리기 전이라 아직 켜져 있다
  deny.click();
  await env.wait();
  assert.deepEqual([env.posts.length, send.disabled, deny.disabled, env.one('sms-state').textContent], [1, true, true, '보내는 중']);
  held.resolve([200, SENT]);
  await env.wait();
  assert.deepEqual([env.posts.length, env.look], [1, ['보냄', []]]);
});

test('연결이 끊기면 다시 보내지 않고, 대화를 다시 읽을 때까지 잠갔다가 실제 상태를 보인다', async () => {
  const env = await setup();
  const { reads } = env;
  const held = deferred();
  env.server.post = () => { throw new TypeError('fetch failed'); };
  env.server.messages = async (_query, page) => { await held.promise; return page([ASK, answerWith({ state: 'sent' })]); };
  await env.press('sms-send');
  assert.deepEqual([env.toasts, env.reads], [[[errorText({ kind: 'network' }), 'error']], reads + 1]);
  assert.deepEqual([env.one('sms-send').disabled, env.one('sms-deny').disabled], [true, true]);
  held.resolve();
  await env.wait();
  assert.deepEqual([env.posts.length, env.look, env.state.smsAnswers], [1, ['보냄', []], {}]);
});

test('실패한 뒤 읽은 카드가 아직 기다리면 다시 누를 수 있다', async () => {
  const env = await setup();
  const { status, response } = example('head-sms-card-not-found');
  for (const [post, error] of [[() => [503, { error: { code: 'hermes_unavailable', message: '서버의 글' } }], 'hermes_unavailable'], [() => [status, response], response.error.code]]) {
    const { reads } = env;
    env.server.post = post;
    await env.press('sms-send');
    assert.deepEqual([env.toasts.pop(), env.reads, env.one('sms-send').disabled], [[errorText({ code: error }), 'error'], reads + 1, false]);
  }
  assert.equal(env.posts.length, 2);
});

test('문자 카드는 서버가 도우미를 기다리는 30초보다 오래 기다린다', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const fetch = (_url, { signal }) => new Promise((_resolve, reject) => { signal.addEventListener('abort', () => reject(new DOMException('', 'AbortError'))); });
  let error = null;
  const asking = createApi({ fetch, base: 'https://example.com' }).answerSmsCard(CARD.id, 'send').catch((reason) => { error = reason; });
  t.mock.timers.tick(TIMING.smsMs - 1);
  await Promise.resolve();
  assert.ok(TIMING.smsMs > 30000);
  assert.equal(error, null);
  t.mock.timers.tick(1);
  await asking;
  assert.deepEqual([error.kind, error.code], ['network', 'timeout']);
});

test('주제가 지워졌으면 topic이 null이고 화면에서도 빠진다', async () => {
  const env = await setup();
  env.server.post = () => [200, { ...DENIED, topic: null }];
  env.one('sms-deny').click();
  await settle();
  assert.deepEqual([env.state.topicId, env.state.topics.items, env.state.cardTopicIds], [null, [], []]);
});

test('로그아웃한 뒤에 온 응답은 버린다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.post = () => held.promise;
  env.one('sms-send').click();
  env.server.post = () => [200, {}];
  await env.session.logout();
  const { reads } = env;
  held.resolve([200, SENT]);
  await settle();
  assert.deepEqual([env.state.phase, env.state.smsAnswers, env.toasts, env.reads], ['login', {}, [], reads]);
});

// ── 다시 읽기 ──

test('topic.updated: 기다리거나 보내는 중인 카드가 있을 때만 다시 읽는다', async () => {
  const env = await setup();
  const { reads } = env;
  env.server.items = [ASK, answerWith({ state: 'sending' })];
  await env.event(TOPIC);
  assert.deepEqual([env.reads, env.look], [reads + 1, ['보내는 중', []]]);
  await env.event({ ...TOPIC, id: 'topic_example_41' });
  assert.equal(env.reads, reads + 1, '다른 주제의 소식이다');
  env.server.items = [ASK, answerWith({ state: 'unconfirmed' })];
  await env.event(DONE_TOPIC);
  assert.deepEqual([env.reads, env.look[0]], [reads + 2, '보냈는지 확인하지 못함. 메시지 앱에서 확인해 주세요']);
  await env.event(DONE_TOPIC);
  assert.equal(env.reads, reads + 2, '모두 끝났으면 읽지 않는다');
});

test('먼저 떠난 옛 페이지가 응답보다 늦게 와도 단추가 되살아나지 않는다', async () => {
  const env = await setup();
  const held = deferred();
  env.server.messages = async (_query, page) => { await held.promise; return page([ASK, ANSWER]); };
  await env.event(TOPIC);
  env.server.post = () => [200, SENT];
  await env.press('sms-send');
  held.resolve();
  await env.wait();
  assert.deepEqual(env.look, ['보냄', []]);
});
