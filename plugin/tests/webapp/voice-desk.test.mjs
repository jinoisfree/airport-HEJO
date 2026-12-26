// 통화가 헤드에게 넘긴 말과 그 답. 맥 VoiceCallTurnTests의 경우를 옮겼다. 서버 쪽 id와 오류 글에는 MARK를 심어 새면 보이게 한다.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createDesk } from '../../dashboard/webapp/js/voice/desk.js';
import { createReplyText } from '../../dashboard/webapp/js/voice/replytext.js';

const HEAD = 'MARK-head';
const TOPIC = 'MARK-topic';

const settle = () => new Promise((resolve) => { setImmediate(resolve); });
const failure = (kind, code = null) => Object.assign(new Error('MARK-host MARK-token'), { kind, code });

function hold() {
  let open;
  const promise = new Promise((resolve) => { open = resolve; });
  return { promise, open };
}

/** 시험이 직접 움직이는 시계. 그 사이 울릴 타이머를 차례로 부른다. */
function createClock() {
  let time = 0;
  let lastId = 0;
  const waiting = new Map();
  return {
    timers: {
      set(run, ms) { waiting.set(lastId += 1, { at: time + ms, run }); return lastId; },
      clear(id) { waiting.delete(id); },
    },
    async advance(ms) {
      const until = time + ms;
      for (;;) {
        await settle();
        const [due] = [...waiting].filter(([, timer]) => timer.at <= until).sort((a, b) => a[1].at - b[1].at || a[0] - b[0]);
        if (!due) break;
        waiting.delete(due[0]);
        time = due[1].at;
        due[1].run();
      }
      time = until;
      await settle();
    },
  };
}

const delivery = (id, { state = 'queued', reply = null } = {}) =>
  ({ id, message_id: `MARK-user-${id}`, recipient_profile: HEAD, state, reply_message_id: reply, error: null });
const answer = (id, deliveryId, { text = '', state = 'streaming', topic = TOPIC, author = HEAD } = {}) => ({
  id, topic_id: topic, seq: 2, author_kind: 'agent', author_profile: author, delivery_id: deliveryId, text, state,
  error: state === 'failed' ? { code: 'hermes_error', message: 'MARK-host' } : null,
});

const began = (id, deliveryId, options) => {
  const message = answer(id, deliveryId, options);
  return { type: 'message.created', data: { topic_id: message.topic_id, message, deliveries: [] } };
};
const delta = (index, text, id, deliveryId, { topic = TOPIC, author = HEAD } = {}) =>
  ({ type: 'message.delta', data: { topic_id: topic, message_id: id, delivery_id: deliveryId, author_profile: author, index, text } });
const activity = (state, kind, id, deliveryId) => ({
  type: 'message.activity',
  data: { topic_id: TOPIC, message_id: id, delivery_id: deliveryId, author_profile: HEAD, activity: { id: 'MARK-act', kind, name: 'MARK-tool', context: 'MARK', state } },
});
const completed = (id, deliveryId, text, { state = 'completed', primary = deliveryId, topic = TOPIC, author = HEAD } = {}) => ({
  type: 'message.completed',
  data: {
    topic_id: topic, message: answer(id, primary, { text, state, topic, author }),
    delivery: { ...delivery(deliveryId, { state: state === 'completed' ? 'done' : 'failed', reply: id }), recipient_profile: author },
  },
});

function setup() {
  const clock = createClock();
  let count = 0;
  const env = {
    clock, log: [], sent: [], noted: [], updates: [], work: 0, replies: [], messages: [], sendHold: null, isSameHead: true,
    api: {
      async send(topicId, body) {
        env.log.push(body.mode === 'steer' ? 'steer' : 'send');
        env.sent.push({ topicId, ...body });
        const number = env.sent.length;
        await env.sendHold?.promise;
        const next = env.replies.shift();
        if (next instanceof Error) throw next;
        return { message: {}, deliveries: [next ?? delivery(`MARK-dlv-${number}`)], recipient_rule: 'mention' };
      },
      async interrupt(...args) {
        env.log.push('interrupt');
        assert.deepEqual(args, [TOPIC, [HEAD]]);
        await env.stopHold?.promise;
      },
      async messages(topicId, options) {
        env.log.push('messages');
        assert.deepEqual([topicId, options], [TOPIC, { limit: 30 }]);
        if (env.messages instanceof Error) throw env.messages;
        return { items: env.messages, page: {} };
      },
    },
    session: {
      async request(call) {
        try {
          return { ok: true, stale: false, value: await call(), error: null };
        } catch (error) {
          return { ok: false, stale: false, value: null, error: { kind: error.kind, code: error.code } };
        }
      },
      noteDeliveries: (items) => env.noted.push(...items),
    },
  };
  env.desk = createDesk({
    topicId: TOPIC, head: HEAD, api: env.api, session: env.session, timers: clock.timers,
    newId: () => `${count += 1}`,
    confirmHead: async () => { await env.headHold?.promise; return env.isSameHead; },
    post: (update) => env.updates.push(update),
    onWork: () => { env.work += 1; },
  });
  env.ask = (prompt = '오늘 일정 알려줘', { context = '사용자: 안녕', route = 'fast', action = 'new' } = {}) =>
    env.desk.delegate({ prompt, context, route, action });
  env.on = (...events) => events.forEach((event) => env.desk.handle(event));
  env.flush = () => clock.advance(80);
  env.last = (id) => {
    const update = env.updates.findLast((item) => item.id === id);
    return update && { state: update.state, text: update.text, activity: update.activity };
  };
  env.count = (name) => env.log.filter((item) => item === name).length;
  return env;
}

// ---- 보내기 ----

test('새 요청은 앱이 매긴 번호로 답하고 음성 표시와 전송 번호를 붙인다', async () => {
  const env = setup();
  assert.deepEqual(await env.ask(' 오늘 일정 ', { route: 'deep' }), { turnId: 't1' });
  assert.deepEqual(env.sent, [{
    topicId: TOPIC, text: '오늘 일정', to: [HEAD], clientMessageId: 'voice-1', voice: { route: 'deep', context: '사용자: 안녕' }, mode: undefined,
  }]);
  assert.deepEqual(env.noted.map((item) => item.id), ['MARK-dlv-1']);
  assert.deepEqual(await env.ask('다음'), { turnId: 't2' });
  assert.deepEqual(await env.ask('  '), { error: 'empty' });
  assert.equal(env.sent.length, 2);
});

test('맥락은 뒤쪽 6000자만 싣고 비면 싣지 않는다', async () => {
  const env = setup();
  await env.ask('하나', { context: ' \n' });
  await env.ask('둘', { context: `${'😀'.repeat(7000)}끝` });
  assert.deepEqual(env.sent[0].voice, { route: 'fast' });
  const { context } = env.sent[1].voice;
  assert.equal([...context].length, 6000);
  assert.ok(context.startsWith('😀') && context.endsWith('끝'));
});

test('조각을 번호 순서로 모아 누적 글로 묶어 보내고 완료 본문으로 확정한다', async () => {
  const env = setup();
  await env.ask();
  env.on(began('MARK-m', 'MARK-dlv-1'), activity('running', 'tool', 'MARK-m', 'MARK-dlv-1'));
  assert.deepEqual(env.updates, []);
  await env.flush();
  assert.deepEqual(env.updates, [{ type: 'turn', id: 't1', state: 'running', text: '', activity: 'tool' }]);
  env.on(
    activity('done', 'tool', 'MARK-m', 'MARK-dlv-1'),
    delta(1, '일정은 ', 'MARK-m', 'MARK-dlv-1'), delta(0, '오늘 ', 'MARK-m', 'MARK-dlv-1'),
    delta(0, '오늘 ', 'MARK-m', 'MARK-dlv-1'), delta(2, '둘', 'MARK-m', 'MARK-dlv-1'),
  );
  await env.flush();
  assert.equal(env.updates.length, 2, '조각이 한 번으로 묶인다');
  assert.deepEqual(env.last('t1'), { state: 'running', text: '오늘 일정은 둘', activity: undefined });
  env.on(completed('MARK-m', 'MARK-dlv-1', '오늘 일정은 둘이에요.'));
  await env.flush();
  assert.deepEqual(env.last('t1'), { state: 'done', text: '오늘 일정은 둘이에요.', activity: undefined });
  await env.clock.advance(10_000);
  assert.equal(env.updates.length, 3, '바뀐 것이 없으면 다시 보내지 않는다');
});

test('실패와 취소도 알리고 오류 글은 싣지 않는다', async () => {
  const env = setup();
  await env.ask();
  env.on(completed('MARK-a', 'MARK-dlv-1', '하다가', { state: 'failed' }));
  await env.ask();
  env.on(completed('MARK-b', 'MARK-dlv-2', '', { state: 'cancelled' }));
  await env.flush();
  assert.deepEqual(env.last('t1'), { state: 'failed', text: '하다가', activity: undefined });
  assert.deepEqual(env.last('t2'), { state: 'cancelled', text: '', activity: undefined });
  assert.ok(!JSON.stringify(env.updates).includes('MARK'));
});

test('다른 주제·다른 직원·이 통화가 보내지 않은 전달의 답은 쓰지 않는다', async () => {
  const env = setup();
  await env.ask();
  env.on(
    began('MARK-x', 'MARK-dlv-1', { topic: 'MARK-elsewhere' }),
    delta(0, '남의 글', 'MARK-x', 'MARK-dlv-1', { topic: 'MARK-elsewhere' }),
    delta(0, '남의 글', 'MARK-y', 'MARK-dlv-1', { author: 'MARK-other' }),
    delta(0, '남의 글', 'MARK-z', 'MARK-typed'),
    completed('MARK-z', 'MARK-typed', '남의 글'),
    completed('MARK-m', 'MARK-dlv-1', '내 답'),
  );
  await env.flush();
  assert.deepEqual(env.updates.map((item) => [item.id, item.state, item.text]), [['t1', 'done', '내 답']]);
});

test('보내는 동안 먼저 온 답 이벤트를 잃지 않고, 답 번호보다 먼저 알리지도 않는다', async () => {
  const env = setup();
  env.sendHold = hold();
  const asked = env.ask('질문');
  await settle();
  env.on(began('MARK-m', 'MARK-dlv-1'), delta(0, '빠른 답', 'MARK-m', 'MARK-dlv-1'), completed('MARK-m', 'MARK-dlv-1', '빠른 답.'));
  env.sendHold.open();
  assert.deepEqual(await asked, { turnId: 't1' });
  assert.deepEqual(env.updates, []);
  await env.flush();
  assert.deepEqual(env.last('t1'), { state: 'done', text: '빠른 답.', activity: undefined });
});

test('결과를 모르는 전송은 같은 번호로 한 번만 더 보낸다', async () => {
  const env = setup();
  env.replies = [failure('network', 'timeout')];
  const asked = env.ask('질문');
  await settle();
  assert.equal(env.sent.length, 1);
  await env.clock.advance(1000);
  assert.deepEqual(await asked, { turnId: 't1' });
  assert.deepEqual(env.sent.map((item) => item.clientMessageId), ['voice-1', 'voice-1']);

  env.replies = [failure('server'), failure('server')];
  const failed = env.ask('또');
  await env.clock.advance(5000);
  assert.deepEqual(await failed, { error: 'send_failed' });
  assert.equal(env.sent.length, 4);

  env.replies = [failure('conflict', 'topic_archived')];
  assert.deepEqual(await env.ask(), { error: 'send_failed' });
  assert.equal(env.sent.length, 5, '분명한 거절은 다시 보내지 않는다');
});

test('헤드가 바뀌었으면 말을 넘기지도 앞의 답을 멈추지도 않는다', async () => {
  const env = setup();
  await env.ask('하나');
  env.on(began('MARK-m', 'MARK-dlv-1'));
  env.isSameHead = false;
  assert.deepEqual(await env.ask('둘', { action: 'replace' }), { error: 'ended' });
  assert.deepEqual(env.log, ['send']);
});

// ---- 바꾸기·덧붙이기·취소 ----

test('바꾸기는 진행 중인 답을 멈춘 뒤 보낸다', async () => {
  const env = setup();
  await env.ask('하나');
  env.on(began('MARK-m', 'MARK-dlv-1'));
  assert.deepEqual(await env.ask('둘', { action: 'replace' }), { turnId: 't2' });
  assert.deepEqual(env.log, ['send', 'interrupt', 'send']);
  env.on(completed('MARK-m', 'MARK-dlv-1', '하다 만', { state: 'cancelled' }));
  await env.flush();
  assert.equal(env.last('t1').state, 'cancelled');
  // 진행 중인 것이 없으면 멈추지 않는다.
  env.on(completed('MARK-n', 'MARK-dlv-2', '끝'));
  await env.ask('셋', { action: 'replace' });
  assert.equal(env.count('interrupt'), 1);
});

test('덧붙이기는 진행 중인 답에 끼워 넣고 같은 번호로 잇는다', async () => {
  const env = setup();
  await env.ask('하나');
  env.on(began('MARK-m', 'MARK-dlv-1'));
  env.replies = [delivery('MARK-steer', { state: 'running', reply: 'MARK-m' })];
  assert.deepEqual(await env.ask('그것도', { action: 'append' }), { turnId: 't1' });
  assert.equal(env.sent.at(-1).mode, 'steer');
  env.on(completed('MARK-m', 'MARK-dlv-1', '둘 다 했어요'));
  await env.flush();
  assert.deepEqual(env.last('t1'), { state: 'running', text: '둘 다 했어요', activity: undefined }, '끼워 넣은 전달이 아직 남았다');
  env.on(completed('MARK-m', 'MARK-steer', '둘 다 했어요', { primary: 'MARK-dlv-1' }));
  await env.flush();
  assert.equal(env.last('t1').state, 'done');
});

test('끼워 넣은 말이 따로 답을 받으면 같은 번호의 글 뒤에 잇고, 소식이 없으면 잠시 뒤 닫는다', async () => {
  for (const isAnswered of [true, false]) {
    const env = setup();
    env.replies = [delivery('MARK-first'), delivery('MARK-steer', { state: 'running', reply: 'MARK-m' })];
    await env.ask('하나');
    env.on(began('MARK-m', 'MARK-first'));
    await env.ask('그것도', { action: 'append' });
    env.on(completed('MARK-m', 'MARK-first', '첫 답'));
    if (isAnswered) env.on(began('MARK-n', 'MARK-steer'), completed('MARK-n', 'MARK-steer', '둘째 답'));
    await env.clock.advance(2900);
    assert.equal(env.last('t1').state, isAnswered ? 'done' : 'running');
    await env.clock.advance(300);
    assert.deepEqual(env.last('t1'), { state: 'done', text: isAnswered ? '첫 답\n\n둘째 답' : '첫 답', activity: undefined });
  }
});

test('끼워 넣기가 거절되거나 이미 끝났으면 새로 보낸다', async () => {
  const env = setup();
  await env.ask('하나');
  env.on(began('MARK-m', 'MARK-dlv-1'));
  env.replies = [failure('invalid', 'invalid_request')];
  assert.deepEqual(await env.ask('그것도', { action: 'append' }), { turnId: 't2' });
  assert.deepEqual(env.sent.map((item) => item.mode), [undefined, 'steer', undefined]);
  assert.equal(new Set(env.sent.map((item) => item.clientMessageId)).size, 3);

  const late = setup();
  assert.deepEqual(await late.ask('혼자', { action: 'append' }), { turnId: 't1' });
  assert.equal(late.sent.at(-1).mode, undefined, '진행 중인 답이 없다');
  late.sendHold = hold();
  const asked = late.ask('또', { action: 'append' });
  await settle();
  // 보내는 사이 앞 답이 끝났고 서버는 새 전달로 받았다.
  late.on(completed('MARK-m', 'MARK-dlv-1', '끝'));
  late.sendHold.open();
  assert.deepEqual(await asked, { turnId: 't2' });
  await late.flush();
  assert.equal(late.last('t1').state, 'done');
  assert.equal(late.last('t2').state, 'queued');
});

test('취소는 시작한 답을 멈추고, 대기 중인 것은 시작할 때 멈춘다', async () => {
  const env = setup();
  await env.ask('하나');
  env.on(began('MARK-m', 'MARK-dlv-1'));
  await env.ask('둘');
  await env.desk.cancel('t2');
  assert.equal(env.count('interrupt'), 0, '지금 도는 것은 첫 요청이다');
  await env.flush();
  assert.equal(env.last('t2').state, 'cancelled');
  await env.desk.cancel('t1');
  assert.equal(env.count('interrupt'), 1);
  env.on(began('MARK-n', 'MARK-dlv-2'));
  await settle();
  assert.equal(env.count('interrupt'), 2);
  await env.desk.cancel('t9');
  assert.equal(env.count('interrupt'), 2);
});

test('취소한 전달이 이미 끝난 채로 다시 받은 이벤트면 멈추지 않는다', async () => {
  const env = setup();
  await env.ask();
  await env.desk.cancel('t1');
  env.on(began('MARK-m', 'MARK-dlv-1'), completed('MARK-m', 'MARK-dlv-1', '끝'));
  await settle();
  assert.equal(env.count('interrupt'), 0);
});

test('보내기와 취소는 온 순서대로 하나씩 한다', async () => {
  const env = setup();
  env.sendHold = hold();
  const asked = env.ask('하나');
  const cancelled = env.desk.cancel('t1');
  await settle();
  env.on(began('MARK-m', 'MARK-dlv-1'));
  assert.deepEqual(env.log, ['send']);
  env.sendHold.open();
  await Promise.all([asked, cancelled]);
  assert.deepEqual(env.log, ['send', 'interrupt']);
});

// ---- 일하는 중인가 ----

test('글로 보낸 일도 헤드가 일하는 것으로 센다', async () => {
  const env = setup();
  assert.equal(env.desk.isWorking(), false);
  const typed = { type: 'message.created', data: { topic_id: TOPIC, message: { id: 'MARK-u', author_kind: 'user', author_profile: null, state: 'completed' }, deliveries: [delivery('MARK-typed')] } };
  env.on(typed);
  assert.equal(env.desk.isWorking(), true);
  assert.equal(env.work, 1);
  env.on(completed('MARK-z', 'MARK-typed', '끝'));
  assert.equal(env.desk.isWorking(), false);
  assert.equal(env.work, 2);
  env.on(typed, { type: 'agent.status', data: { topic_id: TOPIC, profile: HEAD, status: 'STANDBY' } });
  assert.equal(env.desk.isWorking(), false);
});

// ---- 놓친 이벤트 ----

test('이벤트가 다시 이어지면 놓친 글과 끝난 답을 메운다', async () => {
  const env = setup();
  await env.ask('하나');
  env.on(began('MARK-m', 'MARK-dlv-1'), delta(0, '가', 'MARK-m', 'MARK-dlv-1'));
  env.messages = [answer('MARK-m', 'MARK-dlv-1', { text: '가나다' })];
  await env.desk.recover();
  await env.flush();
  assert.equal(env.last('t1').text, '가나다');
  env.on(delta(3, '라', 'MARK-m', 'MARK-dlv-1'));
  await env.flush();
  assert.equal(env.last('t1').text, '가나다라');
  env.messages = [answer('MARK-m', 'MARK-dlv-1', { text: '가나다라마', state: 'completed' })];
  await env.desk.recover();
  await env.flush();
  assert.deepEqual(env.last('t1'), { state: 'done', text: '가나다라마', activity: undefined });
  assert.equal(env.desk.isWorking(), false);
});

test('놓친 글을 읽지 못하면 세 번까지만 다시 읽는다', async () => {
  const env = setup();
  await env.ask();
  env.messages = failure('network');
  env.desk.recover();
  await env.clock.advance(60_000);
  assert.equal(env.count('messages'), 3);
});

test('보내는 사이 이벤트가 끊겼다 이어지면 보낸 뒤 한 번 더 맞춘다', async () => {
  const env = setup();
  env.sendHold = hold();
  const asked = env.ask();
  await settle();
  await env.desk.recover();
  env.messages = [answer('MARK-m', 'MARK-dlv-1', { text: '놓친 답', state: 'completed' })];
  env.sendHold.open();
  await asked;
  await env.flush();
  assert.equal(env.count('messages'), 2);
  assert.deepEqual(env.last('t1'), { state: 'done', text: '놓친 답', activity: undefined });
});

test('놓친 조각과 조회한 글이 겹쳐도 두 번 들어가지 않는다', () => {
  const reply = createReplyText();
  reply.add(0, '하나 ');
  reply.add(4, '다섯 ');
  assert.equal(reply.text(), '하나 ', '빠진 조각 앞까지만');
  reply.willFetch();
  reply.add(5, '여섯 ');
  reply.add(6, '일곱 ');
  reply.fetched('하나 둘 셋 넷 다섯 여섯 ');
  assert.equal(reply.text(), '하나 둘 셋 넷 다섯 여섯 일곱 ');
  reply.add(9, '열 ');
  assert.equal(reply.text(), '하나 둘 셋 넷 다섯 여섯 일곱 ');
  reply.willFetch();
  reply.fetched('하나 둘 셋 넷 다섯 여섯 일곱 여덟 아홉 열 ');
  reply.add(10, '끝');
  assert.equal(reply.text(), '하나 둘 셋 넷 다섯 여섯 일곱 여덟 아홉 열 끝');
  reply.complete('확정');
  reply.add(11, '늦음');
  assert.equal(reply.text(), '확정');
});

// ---- 끊은 뒤 ----

test('끊으면 진행 중인 답은 멈추지 않고, 더 알리거나 다시 보내지 않는다', async () => {
  const env = setup();
  await env.ask();
  env.on(began('MARK-m', 'MARK-dlv-1'));
  await env.flush();
  env.replies = [failure('network')];
  const asked = env.ask('둘');
  await settle();
  env.desk.close();
  env.on(completed('MARK-m', 'MARK-dlv-1', '늦은 답'));
  await env.clock.advance(10_000);
  assert.deepEqual(await asked, { error: 'send_failed' });
  assert.deepEqual(env.updates, [{ type: 'turn', id: 't1', state: 'running', text: '', activity: undefined }]);
  assert.deepEqual(env.log, ['send', 'send']);
  assert.deepEqual(await env.ask('셋'), { error: 'ended' });
  await env.desk.cancel('t1');
  assert.deepEqual(env.log, ['send', 'send']);
});

test('헤드를 확인하는 사이 끊으면 보내지 않는다', async () => {
  const env = setup();
  env.headHold = hold();
  const asked = env.ask();
  await settle();
  env.desk.close();
  env.headHold.open();
  await asked;
  await settle();
  assert.deepEqual([env.sent, env.log], [[], []]);
});

/** 답이 시작된 통화에서 `action`으로 말을 넘기고, 서버의 응답을 기다리는 사이에 끊는다. */
async function hangUpWhileWaiting(action) {
  const env = setup();
  await env.ask('하나');
  env.on(began('MARK-m', 'MARK-dlv-1'));
  await env.flush();
  const waiting = hold();
  if (action === 'replace') env.stopHold = waiting;
  else env.sendHold = waiting;
  const asked = env.ask('옛말', { action });
  await settle();
  // 기다리는 사이 앞 답이 끝나도, 끊은 뒤에 턴을 닫으며 알리지 않아야 한다.
  env.on(completed('MARK-m', 'MARK-dlv-1', '첫 답'));
  env.desk.close();
  const seen = () => ({ sent: env.sent.map((item) => item.text), updates: env.updates.length, work: env.work });
  const before = seen();
  return {
    env, asked,
    async release() {
      waiting.open();
      await env.clock.advance(10_000);
      await asked;
      assert.deepEqual(seen(), before, '끊은 뒤에는 보내지도 알리지도 않는다');
    },
  };
}

test('앞의 답을 멈추는 사이 끊으면 보내지 않는다', async () => {
  const { env, asked, release } = await hangUpWhileWaiting('replace');
  await release();
  assert.deepEqual(await asked, { error: 'ended' });
  assert.deepEqual(env.log, ['send', 'interrupt']);
});

test('끼워 넣는 사이 끊으면 결과가 무엇이든 다시 보내지 않는다', async () => {
  const outcomes = [
    failure('invalid', 'invalid_request'), failure('network', 'timeout'),
    delivery('MARK-steer', { state: 'running', reply: 'MARK-m' }), delivery('MARK-late'),
  ];
  for (const outcome of outcomes) {
    const { env, release } = await hangUpWhileWaiting('append');
    env.replies = [outcome];
    await release();
    assert.deepEqual(env.log, ['send', 'steer']);
  }
});

test('끊고 바로 건 새 통화로 옛 통화의 말이 나가지 않는다', async () => {
  for (const action of ['replace', 'append']) {
    const { env, release } = await hangUpWhileWaiting(action);
    const updates = [];
    const next = createDesk({
      topicId: TOPIC, head: HEAD, api: env.api, session: env.session, timers: env.clock.timers,
      newId: () => 'next', confirmHead: async () => true, post: (update) => updates.push(update), onWork: () => {},
    });
    const count = env.sent.length;
    env.replies = action === 'append' ? [failure('invalid', 'invalid_request')] : [];
    await release();
    assert.deepEqual(await next.delegate({ prompt: '새말', context: '', route: 'fast', action: 'new' }), { turnId: 't1' });
    await env.clock.advance(10_000);
    assert.deepEqual(env.sent.slice(count).map((item) => item.text), ['새말']);
    assert.deepEqual(updates.map((item) => [item.id, item.state]), [['t1', 'queued']]);  }
});

test('끊은 뒤에는 기다리던 턴을 닫거나 놓친 글을 다시 읽지 않는다', async () => {
  const env = setup();
  env.replies = [delivery('MARK-first'), delivery('MARK-steer', { state: 'running', reply: 'MARK-m' })];
  await env.ask('하나');
  env.on(began('MARK-m', 'MARK-first'));
  await env.ask('그것도', { action: 'append' });
  env.on(completed('MARK-m', 'MARK-first', '첫 답'));
  env.messages = failure('network');
  env.desk.recover();
  await settle();
  env.desk.close();
  const { work } = env;
  await env.clock.advance(10_000);
  assert.equal(env.work, work);
  assert.equal(env.count('messages'), 1);
});
