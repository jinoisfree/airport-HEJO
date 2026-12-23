import test from 'node:test';
import assert from 'node:assert/strict';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { createOutbox } from '../../dashboard/webapp/js/outbox.js';

const HOUR = 60 * 60 * 1000;
const settle = () => new Promise((resolve) => setImmediate(resolve));

function setup() {
  let state = initialState();
  const calls = [];
  const env = {
    calls,
    clock: 1000,
    unauthorized: 0,
    store: { get: () => state, update(fn) { state = fn(state); } },
    api: {
      send: (topicId, body) => new Promise((resolve, reject) => {
        calls.push({
          topicId, ...body,
          ok: async (deliveries = []) => { resolve({ message: { id: 'msg_1', topic_id: topicId }, deliveries }); await settle(); },
          fail: async (kind, code = null) => { reject(Object.assign(new Error(kind), { kind, code })); await settle(); },
        });
      }),
    },
    sends: () => state.sends,
    brief: () => state.sends.map((item) => [item.id, item.state, item.error?.kind ?? null]),
    ids: () => calls.map((call) => call.clientMessageId),
    // 로그아웃·다른 사용자: 세대를 올리고 비운다.
    clear: () => { state = { ...initialState(), epoch: state.epoch + 1 }; },
  };
  let count = 0;
  env.noted = [];
  env.outbox = createOutbox({
    api: env.api, store: env.store, session: { noteDeliveries: (deliveries) => env.noted.push(deliveries) }, now: () => env.clock,
    newId: () => `c${(count += 1)}`, onUnauthorized: () => { env.unauthorized += 1; },
  });
  return env;
}

test('보내면 바로 대기 글이 생기고 성공하면 사라진다', async () => {
  const env = setup();
  assert.equal(env.outbox.send('t1', { text: '안녕', to: ['mira'] }), undefined);
  assert.deepEqual(env.sends(), [{
    id: 'c1', topicId: 't1', text: '안녕', to: ['mira'], attachments: [], mode: 'queue',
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
