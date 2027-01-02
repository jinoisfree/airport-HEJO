import test from 'node:test';
import assert from 'node:assert/strict';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { createOutbox } from '../../dashboard/webapp/js/outbox.js';
import { clearPrivate } from '../../dashboard/webapp/js/store.js';

const HOUR = 60 * 60 * 1000;
const settle = () => new Promise((resolve) => setImmediate(resolve));

function setup() {
  let state = initialState();
  const calls = [];
  const env = {
    calls,
    clock: 1000,
    unauthorized: 0,
    seen: [], // 갱신마다의 상태. 화면이 볼 수 있는 중간 모습이다.
    store: { get: () => state, update(fn) { state = fn(state); env.seen.push(state); } },
    api: {
      send: (topicId, body) => new Promise((resolve, reject) => {
        calls.push({
          topicId, ...body,
          ok: async (deliveries = [], seq = undefined) => {
            resolve({ message: { id: 'msg_1', topic_id: topicId, seq }, deliveries });
            await settle();
          },
          fail: async (kind, code = null) => { reject(Object.assign(new Error(kind), { kind, code })); await settle(); },
        });
      }),
    },
    sends: () => state.sends,
    brief: () => state.sends.map((item) => [item.id, item.state, item.error?.kind ?? null]),
    ids: () => calls.map((call) => call.clientMessageId),
    // 로그아웃·다른 사용자: 세대를 올리고 비운다.
    clear: () => { state = clearPrivate(state); },
  };
  let count = 0;
  env.noted = [];
  env.accepted = []; // 서버가 받은 글마다 [대기 글의 id, 서버의 글 id, 보낼 때의 승인 기록]
  env.outbox = createOutbox({
    api: env.api, store: env.store, session: { noteDeliveries: (deliveries) => env.noted.push(deliveries) }, now: () => env.clock,
    newId: () => `c${(count += 1)}`, onUnauthorized: () => { env.unauthorized += 1; },
    onSent: (item, messageId) => env.accepted.push([item.id, messageId, item.offers]),
  });
  return env;
}

test('보내면 바로 대기 글이 생기고 성공하면 사라진다', async () => {
  const env = setup();
  assert.equal(env.outbox.send('t1', { text: '안녕', to: ['mira'] }), undefined);
  assert.deepEqual(env.sends(), [{
    id: 'c1', topicId: 't1', text: '안녕', to: ['mira'], attachments: [], mode: 'queue', offers: [], isOnce: false,
    state: 'sending', maybeDelivered: false, error: null, createdAt: 1000,
  }]);
  const { topicId, text, to, clientMessageId } = env.calls[0];
  assert.deepEqual({ topicId, text, to, clientMessageId }, { topicId: 't1', text: '안녕', to: ['mira'], clientMessageId: 'c1' });
  await env.calls[0].ok();
  assert.deepEqual(env.sends(), []);
});

test('첨부와 끼워 넣기는 다시 보낼 때도 처음과 같고, 응답의 전달은 session에 넘긴다', async () => {
  const env = setup();
  const file = { id: 'att_1', name: 'a.png', mime: 'image/png', size: 3, kind: 'image' };
  env.outbox.send('t1', { text: '이것도', to: ['mira'], attachments: [file], mode: 'steer' });
  assert.deepEqual([env.sends()[0].attachments, env.sends()[0].mode], [[file], 'steer']);
  await env.calls[0].fail('network');
  env.outbox.retry('c1');
  for (const { attachments, mode, clientMessageId } of env.calls) {
    assert.deepEqual([attachments, mode, clientMessageId], [['att_1'], 'steer', 'c1']);
  }
  await env.calls[1].ok([{ id: 'd1', message_id: 'msg_1' }]);
  assert.deepEqual(env.noted, [[{ id: 'd1', message_id: 'msg_1' }]]);

  env.outbox.send('t1', { text: '이전 사용자', to: [] });
  env.clear();
  await env.calls[2].ok([{ id: 'd2', message_id: 'msg_2' }]);
  assert.equal(env.noted.length, 1);
});

test('보낼 때의 승인 기록은 다시 보내도 그대로이고, 서버가 받은 뒤에 한 번 그 글의 id와 함께 알린다', async () => {
  const env = setup();
  const offers = [{ approval_id: 'apr_1', kind: 'push' }];
  env.outbox.send('t1', { text: '푸시해', to: [], offers });
  await env.calls[0].fail('network');
  assert.deepEqual(env.accepted, []);
  env.outbox.retry('c1');
  await env.calls[1].ok();
  assert.deepEqual(env.accepted, [['c1', 'msg_1', offers]]);
  assert.equal('offers' in env.calls[1], false, '서버에는 보내지 않는다');

  env.outbox.send('t1', { text: '이전 사용자', to: [], offers });
  env.clear();
  await env.calls[2].ok();
  assert.equal(env.accepted.length, 1);
});

test('다시 보내도 client_message_id가 같고, 진행 중의 이중 누름은 무시한다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '안녕', to: [] });
  env.outbox.retry('c1');
  env.outbox.discard('c1');
  assert.deepEqual(env.ids(), ['c1']);
  await env.calls[0].fail('network', 'timeout');
  assert.deepEqual(env.sends()[0].error, { kind: 'network', code: 'timeout' });

  env.outbox.retry('c1');
  env.outbox.retry('c1');
  assert.deepEqual(env.ids(), ['c1', 'c1']);
  assert.deepEqual(env.brief(), [['c1', 'sending', null]]);
  await env.calls[1].ok();
  assert.deepEqual(env.sends(), []);
});

test('network·server·unauthorized만 다시 보낼 수 있고 나머지는 지우기만 된다', async () => {
  for (const [kind, calls] of [
    ['network', 2], ['server', 2], ['unauthorized', 2],
    ['invalid', 1], ['conflict', 1], ['not_found', 1], ['forbidden', 1], ['rate_limited', 1], ['plugin_off', 1],
  ]) {
    const env = setup();
    env.outbox.send('t1', { text: '글', to: [] });
    await env.calls[0].fail(kind, 'some_code');
    assert.deepEqual(env.sends()[0].error, { kind, code: 'some_code' });
    env.outbox.retry('c1');
    assert.equal(env.calls.length, calls, kind);
    if (calls === 1) {
      env.outbox.onLive();
      assert.equal(env.calls.length, 1, `${kind} 자동 재시도`);
      env.outbox.discard('c1');
      assert.deepEqual(env.sends(), []);
    }
  }
});

test('연결이 돌아오면 항목마다 한 번만 자동으로 다시 보낸다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '글', to: [] });
  await env.calls[0].fail('network');
  env.outbox.onLive();
  env.outbox.onLive();
  assert.deepEqual(env.ids(), ['c1', 'c1']);
  await env.calls[1].fail('server');
  env.outbox.onLive();
  assert.equal(env.calls.length, 2);
  assert.deepEqual(env.brief(), [['c1', 'failed', 'server']]);
  env.outbox.retry('c1');
  assert.deepEqual(env.ids(), ['c1', 'c1', 'c1']);
});

test('응답을 기다리는 사이 연결이 돌아왔으면 실패하자마자 한 번 다시 보낸다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '글', to: [] });
  env.outbox.onLive();
  await env.calls[0].fail('network');
  assert.deepEqual(env.ids(), ['c1', 'c1']);
  env.outbox.onLive();
  await env.calls[1].fail('network');
  assert.equal(env.calls.length, 2);
  assert.deepEqual(env.brief(), [['c1', 'failed', 'network']]);
});

test('한 주제에서는 차례로, 다른 주제는 따로 보낸다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '1', to: [] });
  env.outbox.send('t1', { text: '2', to: [] });
  env.outbox.send('t2', { text: '3', to: [] });
  assert.deepEqual(env.ids(), ['c1', 'c3']);
  await env.calls[0].ok();
  assert.deepEqual(env.ids(), ['c1', 'c3', 'c2']);
});

test('앞 글이 끊겨 실패하면 뒤 글도 멈추고, 연결 뒤 보낸 순서대로 간다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '1', to: [] });
  env.outbox.send('t1', { text: '2', to: [] });
  await env.calls[0].fail('network');
  assert.deepEqual(env.brief(), [['c1', 'failed', 'network'], ['c2', 'failed', 'network']]);
  assert.deepEqual(env.ids(), ['c1']);
  env.outbox.onLive();
  assert.deepEqual(env.ids(), ['c1', 'c1']);
  await env.calls[1].ok();
  assert.deepEqual(env.ids(), ['c1', 'c1', 'c2']);
});

test('앞 글의 접수가 불명확하면 뒤 글의 재시도와 새 전송이 추월하지 않는다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '먼저', to: [] });
  env.outbox.send('t1', { text: '둘째', to: [] });
  await env.calls[0].fail('network');
  env.outbox.retry('c2');
  env.outbox.send('t1', { text: '셋째', to: [] });
  env.outbox.send('t2', { text: '다른 주제', to: [] });
  assert.deepEqual(env.ids(), ['c1', 'c4']);

  env.outbox.retry('c1');
  assert.deepEqual(env.ids(), ['c1', 'c4', 'c1']);
  await env.calls[2].ok();
  await env.calls[3].ok();
  assert.deepEqual(env.ids(), ['c1', 'c4', 'c1', 'c2', 'c3']);
});

test('접수가 불명확한 앞 글을 지우면 뒤에 보내기로 한 글부터 보낸다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '먼저', to: [] });
  await env.calls[0].fail('network');
  env.outbox.send('t1', { text: '그 다음', to: [] });
  assert.deepEqual(env.ids(), ['c1']);
  env.outbox.discard('c1');
  assert.deepEqual(env.ids(), ['c1', 'c2']);
  await env.calls[1].ok();
  assert.deepEqual(env.sends(), []);
});

test('앞 글이 거절되면 뒤 글은 그대로 보낸다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '1', to: ['ghost'] });
  env.outbox.send('t1', { text: '2', to: [] });
  await env.calls[0].fail('invalid', 'not_a_member');
  assert.deepEqual(env.ids(), ['c1', 'c2']);
  assert.deepEqual(env.brief(), [['c1', 'failed', 'invalid'], ['c2', 'sending', null]]);
});

test('만든 지 23시간이 지나면 다시 보내지 않고 확인을 안내한다', async () => {
  for (const again of ['retry', 'onLive']) {
    const env = setup();
    env.outbox.send('t1', { text: '글', to: [] });
    await env.calls[0].fail('network');
    env.clock = 1000 + 23 * HOUR;
    env.outbox[again]('c1');
    await settle();
    assert.equal(env.calls.length, 1, again);
    assert.equal(env.sends()[0].state, 'failed');
    assert.deepEqual(env.sends()[0].error, { kind: 'expired', code: 'expired_send' });
    env.outbox.retry('c1');
    assert.equal(env.calls.length, 1);
  }
  const env = setup();
  env.outbox.send('t1', { text: '글', to: [] });
  await env.calls[0].fail('network');
  env.clock = 1000 + 23 * HOUR - 1;
  env.outbox.retry('c1');
  assert.equal(env.calls.length, 2);
});

test('만료되면 실패로 남기고 알린 뒤, 다시 로그인하면 같은 id로 보낸다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '글', to: [] });
  await env.calls[0].fail('unauthorized');
  assert.equal(env.unauthorized, 1);
  assert.deepEqual(env.brief(), [['c1', 'failed', 'unauthorized']]);
  env.outbox.onLive();
  assert.deepEqual(env.ids(), ['c1', 'c1']);
});

test('성공하면 대기 글이 사라지는 그 갱신에서 보낸 글의 seq도 적힌다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '승인', to: [], id: 'card-m1-0' });
  env.seen.length = 0;
  await env.calls[0].ok([], 7);
  assert.deepEqual(env.seen.map((state) => [state.sends.length, state.sentSeq]), [[0, { t1: 7 }]]);
});

test('보낸 글의 seq는 주제마다 큰 값을 남기고, 숫자가 아니면 그대로 둔다', async () => {
  const env = setup();
  for (const [topicId, seq, expected] of [
    ['t1', 7, { t1: 7 }], ['t1', 5, { t1: 7 }], ['t2', 3, { t1: 7, t2: 3 }], ['t1', 9, { t1: 9, t2: 3 }],
    ['t1', undefined, { t1: 9, t2: 3 }], ['t1', null, { t1: 9, t2: 3 }], ['t1', '12', { t1: 9, t2: 3 }],
  ]) {
    env.outbox.send(topicId, { text: '글', to: [] });
    await env.calls.at(-1).ok([], seq);
    assert.deepEqual([env.sends(), env.store.get().sentSeq], [[], expected]);
  }
});

test('응답을 잃은 글을 지우고 같은 id로 다시 보내면 같은 번호로, 다른 id는 새 글로 간다', async () => {
  const env = setup();
  const press = (id, text) => env.outbox.send('t1', { text, to: [], id });
  press('card-m1-0', '승인');
  await env.calls[0].fail('network');
  assert.deepEqual(env.store.get().sentSeq, {});
  env.outbox.discard('card-m1-0');
  press('card-m1-0', '승인');
  await env.calls[1].fail('network');
  env.outbox.discard('card-m1-0');
  press('card-m1-1', '거절');
  assert.deepEqual(env.calls.map((call) => [call.clientMessageId, call.text]),
    [['card-m1-0', '승인'], ['card-m1-0', '승인'], ['card-m1-1', '거절']]);
  await env.calls[2].ok([], 8);
  env.outbox.send('t1', { text: '글', to: [] });
  assert.equal(env.ids().at(-1), 'c1');
});

test('같은 id가 대기줄에 남아 있으면 보내는 중이든 실패했든 다시 넣지 않는다', async () => {
  const env = setup();
  const press = () => env.outbox.send('t1', { text: '승인', to: [], id: 'card-m1-0' });
  press();
  press();
  assert.deepEqual(env.brief(), [['card-m1-0', 'sending', null]]);
  await env.calls[0].fail('network');
  press();
  assert.deepEqual(env.brief(), [['card-m1-0', 'failed', 'network']]);
  assert.equal(env.calls.length, 1);
});

test('카드 버튼으로 보낸 글은 연결이 돌아와도, 다시 보내기를 불러도 다시 가지 않는다', async () => {
  // 끊긴 사이 새 카드가 오면, 늦게 간 '승인'이 보지 않은 답장을 승인한다.
  for (const kind of ['network', 'server', 'unauthorized']) {
    const env = setup();
    env.outbox.send('t1', { text: '승인', to: [], id: 'card-m1-0' });
    env.outbox.onLive(); // 응답을 기다리는 사이에 돌아온 연결도 마찬가지다
    await env.calls[0].fail(kind);
    env.outbox.onLive();
    env.outbox.retry('card-m1-0');
    env.outbox.send('t1', { text: '뒤에 쓴 글', to: [] });
    assert.deepEqual(env.calls.map((call) => call.text), ['승인', '뒤에 쓴 글'], kind);
    assert.deepEqual(env.brief()[0], ['card-m1-0', 'failed', kind]);
  }
});

test('대기한 고객 버튼은 클릭 당시의 카드 메시지와 전송 번호를 함께 보낸다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '일반 글', to: [] });
  const button = { text: '승인', to: [], id: 'card-m1-0', customerCardId: 'm1', mode: 'queue' };
  env.outbox.send('t1', button);
  env.outbox.send('t1', button);
  assert.deepEqual(env.ids(), ['c1']);
  assert.equal('customerCardId' in env.calls[0], false);
  await env.calls[0].ok();
  const { topicId, clientMessageId, text, mode, customerCardId } = env.calls[1];
  assert.deepEqual([topicId, clientMessageId, text, mode, customerCardId], ['t1', 'card-m1-0', '승인', 'queue', 'm1']);
  await env.calls[1].fail('network');
  env.outbox.onLive();
  env.outbox.retry('card-m1-0');
  assert.deepEqual(env.ids(), ['c1', 'card-m1-0']);
});

test('응답을 잃은 카드 버튼의 글이 대화에 와 있으면 실패로 남기지 않는다', async () => {
  const arrive = (env) => env.store.update((state) => ({ ...state, sends: state.sends.map((item) => ({ ...item, maybeDelivered: true })) }));
  const press = (env) => env.outbox.send('t1', { text: '승인', to: [], id: 'card-m1-0' });
  const before = setup();
  press(before);
  arrive(before);
  await before.calls[0].fail('network');
  assert.deepEqual(before.sends(), []);
  const after = setup();
  press(after);
  await after.calls[0].fail('network');
  arrive(after);
  after.outbox.onLive();
  assert.deepEqual([after.sends(), after.calls.length], [[], 1]);
});

test('로그아웃하면 보낸 글의 seq를 비우고, 늦은 응답이 다시 채우지 않는다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '1', to: [] });
  await env.calls[0].ok([], 7);
  env.outbox.send('t1', { text: '2', to: [] });
  env.clear();
  assert.deepEqual(env.store.get().sentSeq, {});
  await env.calls[1].ok([], 8);
  assert.deepEqual(env.store.get().sentSeq, {});
});

test('세션이 바뀐 뒤 늦은 응답은 버리고 새 세션의 글은 기다리지 않는다', async () => {
  const env = setup();
  env.outbox.send('t1', { text: '이전 사용자 1', to: [] });
  env.outbox.send('t1', { text: '이전 사용자 2', to: [] });
  env.clear();
  env.outbox.send('t1', { text: '새 사용자', to: [] });
  assert.deepEqual(env.ids(), ['c1', 'c3']);
  await env.calls[0].fail('unauthorized');
  assert.equal(env.unauthorized, 0);
  assert.deepEqual(env.brief(), [['c3', 'sending', null]]);
  assert.deepEqual(env.ids(), ['c1', 'c3']);
  env.outbox.send('t1', { text: '새 사용자 2', to: [] });
  assert.deepEqual(env.ids(), ['c1', 'c3']);
  await env.calls[1].ok();
  assert.deepEqual(env.ids(), ['c1', 'c3', 'c4']);
});
