import assert from 'node:assert/strict';
import { test } from 'node:test';

import { createEventStream, createSseParser } from '../../dashboard/webapp/js/events.js';

const bytes = (text) => new TextEncoder().encode(text);
const flush = async () => { for (let i = 0; i < 5; i += 1) await new Promise((done) => setImmediate(done)); };
const sse = (id, data = {}, type = 'topic.updated') => `id: ${id}\nevent: ${type}\ndata: ${JSON.stringify(data)}\n\n`;
const HELLO = 'retry: 3000\n\n';

function parse(...chunks) {
  const events = [];
  const parser = createSseParser((event) => events.push(event));
  for (const chunk of chunks) parser.push(chunk);
  return events;
}

/** 가짜 시계. tick은 제때 도는 타이머, sleep은 화면이 잠겨 시간만 흐른 경우다. */
function fakeClock() {
  let time = 1_000_000;
  let timers = [];
  const runDue = (until) => {
    for (;;) {
      const next = timers.filter((t) => t.at <= until).sort((a, b) => a.at - b.at)[0];
      if (!next) return;
      timers = timers.filter((t) => t !== next);
      time = Math.max(time, next.at);
      next.fn();
    }
  };
  return {
    now: () => time,
    setTimer: (fn, ms) => { const t = { fn, at: time + ms }; timers.push(t); return t; },
    clearTimer: (t) => { timers = timers.filter((other) => other !== t); },
    async tick(ms) { const until = time + ms; runDue(until); time = until; await flush(); },
    sleep(ms) { time += ms; },
    async runLate() { runDue(time); await flush(); },
    pending: () => timers.length,
  };
}

/** 가짜 서버 연결. 취소를 무시하고 늦은 바이트·오류도 그대로 전달해 늦은 콜백 방지를 시험한다. */
function fakeConnection({ since, signal }) {
  const queue = [];
  let reading = null;
  const deliver = (item) => {
    if (reading) { const r = reading; reading = null; item(r); } else queue.push(item);
  };
  const reader = {
    read: () => new Promise((resolve, reject) => {
      const slot = { resolve, reject };
      if (queue.length) queue.shift()(slot); else reading = slot;
    }),
    cancel: async () => {},
  };
  const conn = { since, signal, bodyCancelled: false };
  conn.response = new Promise((resolve, reject) => {
    conn.accept = async () => {
      resolve({ body: { getReader: () => reader, cancel: async () => { conn.bodyCancelled = true; } } });
      await flush();
    };
    conn.reject = async (kind) => { reject(Object.assign(new Error(kind), { kind, code: null })); await flush(); };
  });
  conn.send = async (data) => {
    const value = typeof data === 'string' ? bytes(data) : data;
    deliver((slot) => slot.resolve({ done: false, value }));
    await flush();
  };
  conn.end = async () => { deliver((slot) => slot.resolve({ done: true, value: undefined })); await flush(); };
  conn.drop = async () => { deliver((slot) => slot.reject(new TypeError('끊김'))); await flush(); };
  conn.live = async (text = HELLO) => { await conn.accept(); await conn.send(text); };
  return conn;
}

function setup(overrides = {}) {
  const clock = fakeClock();
  const conns = [];
  const log = [];
  const stream = createEventStream({
    openEvents: (options) => { const conn = fakeConnection(options); conns.push(conn); return conn.response; },
    onReady: ({ resumed }) => log.push(`ready:${resumed}`),
    onEvent: (event) => log.push(`event:${event.id}`),
    onReset: () => log.push('reset'),
    onState: (state) => log.push(state),
    onUnauthorized: () => log.push('unauthorized'),
    now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer,
    ...overrides,
  });
  return { clock, conns, log, stream, take: () => log.splice(0), latest: () => conns.at(-1) };
}

// -- 해석 ---------------------------------------------------------------------------------------------------

test('이벤트의 id·종류·해석된 data를 준다', () => {
  assert.deepEqual(parse('id: ab-1\nevent: message.delta\ndata: {"text":"안녕"}\n\n'),
    [{ id: 'ab-1', type: 'message.delta', data: { text: '안녕' } }]);
});

test('줄바꿈 종류와 자르는 위치가 달라도 결과가 같다', () => {
  const expected = [
    { id: 'ab-1', type: 'x', data: { a: 1 } },
    { id: 'ab-2', type: 'y', data: { b: '둘' } },
  ];
  const source = '\uFEFFretry: 3000\n\n: keepalive\n\nid: ab-1\nevent: x\ndata: {"a":\ndata: 1}\n\nid:ab-2\nevent:y\ndata:{"b":"둘"}\n\n';
  for (const eol of ['\n', '\r\n', '\r']) {
    const text = source.replaceAll('\n', eol);
    assert.deepEqual(parse(...text), expected, `한 글자씩 ${JSON.stringify(eol)}`);
    for (let cut = 0; cut <= text.length; cut += 1) {
      assert.deepEqual(parse(text.slice(0, cut), text.slice(cut)), expected, `${JSON.stringify(eol)} ${cut}`);
    }
  }
});

test('주석·retry만 있거나 끝나지 않은 블록은 이벤트가 아니다', () => {
  assert.deepEqual(parse('retry: 3000\n\n: keepalive\n\nid: ab-1\n\nid: ab-2\ndata: {}\n'), []);
});

test('JSON 객체가 아닌 data는 그 블록만 버린다', () => {
  assert.deepEqual(parse('id: ab-1\ndata: {깨짐\n\nid: ab-2\ndata: null\n\ndata: {"ok":true}\n\n'),
    [{ id: null, type: 'message', data: { ok: true } }]);
});

// -- 연결과 순번 --------------------------------------------------------------------------------------------

test('HTTP 응답이 아니라 첫 바이트에 한 번 준비를 알린다', async () => {
  const { stream, conns, take } = setup();
  stream.start();
  stream.start();
  assert.equal(conns.length, 1);
  assert.equal(conns[0].since, undefined);
  await conns[0].accept();
  assert.deepEqual(take(), ['connecting']);
  await conns[0].send(': k');
  assert.deepEqual(take(), ['live', 'ready:false']);
  await conns[0].send('eepalive\n\n');
  await conns[0].send(sse('ab-1'));
  assert.deepEqual(take(), ['event:ab-1']);
});

test('한글이 바이트 중간에서 잘려도 깨지지 않는다', async () => {
  const texts = [];
  const { stream, conns } = setup({ onEvent: (event) => texts.push(event.data.text) });
  stream.start();
  await conns[0].accept();
  for (const byte of bytes(sse('ab-1', { text: '한글 조각' }))) await conns[0].send(Uint8Array.of(byte));
  assert.deepEqual(texts, ['한글 조각']);
});

test('실제 Response 본문도 읽고, 멈추면 요청을 취소한다', async () => {
  let signal;
  let cancelled = false;
  const { stream, take } = setup({
    openEvents: async (options) => {
      signal = options.signal;
      return new Response(new ReadableStream({
        start(controller) { controller.enqueue(bytes(HELLO + sse('ab-1'))); },
        cancel() { cancelled = true; },
      }));
    },
  });
  stream.start();
  await flush();
  assert.deepEqual(take(), ['connecting', 'live', 'ready:false', 'event:ab-1']);
  stream.stop();
  await flush();
  assert.equal(signal.aborted, true);
  assert.equal(cancelled, true);
});

test('같은 epoch의 지난 순번은 버리고 다른 epoch는 새 기준으로 받는다', async () => {
  const { stream, conns, take } = setup();
  stream.start();
  await conns[0].live();
  take();
  await conns[0].send(sse('ab-9') + sse('ab-9') + sse('ab-8') + sse('ab-10') + sse('cd-2') + sse('cd-1') + sse('cd-3'));
  assert.deepEqual(take(), ['event:ab-9', 'event:ab-10', 'event:cd-2', 'event:cd-3']);
  assert.equal(stream.lastId(), 'cd-3');
});

test('lastId는 delta로도 전진하고 형식이 다른 id로는 바뀌지 않는다', async () => {
  const { stream, conns, take } = setup();
  assert.equal(stream.lastId(), null);
  stream.start();
  await conns[0].live(sse('ab-1') + sse('ab-2', { index: 0 }, 'message.delta') + sse('이상함'));
  assert.equal(stream.lastId(), 'ab-2');
  assert.deepEqual(take().slice(-1), ['event:이상함']);
});

// -- 재연결 -------------------------------------------------------------------------------------------------

test('끊기면 1초 뒤 마지막 id로 이어받고 겹친 이벤트를 버린다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live(HELLO + sse('ab-5'));
  take();
  await conns[0].drop();
  assert.deepEqual(take(), ['reconnecting']);
  await clock.tick(999);
  assert.equal(conns.length, 1);
  await clock.tick(1);
  assert.equal(conns.length, 2);
  assert.equal(conns[1].since, 'ab-5');
  await conns[1].live(HELLO + sse('ab-5') + sse('ab-6'));
  assert.deepEqual(take(), ['live', 'ready:true', 'event:ab-6']);
});

test('잘린 블록은 다음 연결의 글과 섞이지 않는다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live(HELLO + 'id: ab-1\ndata: {"a"');
  await conns[0].end();
  await clock.tick(1000);
  take();
  await conns[1].live(sse('ab-1'));
  assert.deepEqual(take(), ['live', 'ready:false', 'event:ab-1']);
});

test('이벤트를 하나도 못 받고 끊기면 다시 연결해도 이어받은 것이 아니다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live();
  await conns[0].end();
  await clock.tick(1000);
  take();
  assert.equal(conns[1].since, undefined);
  await conns[1].live();
  assert.deepEqual(take(), ['live', 'ready:false']);
});

for (const kind of ['network', 'server', 'forbidden', 'plugin_off', 'rate_limited']) {
  test(`${kind} 실패는 1,2,4,8,16,30,30초를 기다려 다시 시도한다`, async () => {
    const { stream, clock, conns, latest } = setup();
    stream.start();
    for (const wait of [1000, 2000, 4000, 8000, 16000, 30000, 30000]) {
      const before = conns.length;
      await latest().reject(kind);
      await clock.tick(wait - 1);
      assert.equal(conns.length, before, `${wait} 직전`);
      await clock.tick(1);
      assert.equal(conns.length, before + 1, `${wait}`);
    }
  });
}

test('첫 바이트만 주고 끊는 서버에는 대기를 계속 늘린다', async () => {
  const { stream, clock, conns, latest } = setup();
  stream.start();
  for (const wait of [1000, 2000, 4000]) {
    const before = conns.length;
    await latest().live();
    await latest().end();
    await clock.tick(wait - 1);
    assert.equal(conns.length, before);
    await clock.tick(1);
    assert.equal(conns.length, before + 1);
  }
});

test('이미 받은 이벤트만 되풀이하고 끊어도 대기를 계속 늘린다', async () => {
  const { stream, clock, conns, latest } = setup();
  stream.start();
  await latest().live(sse('ab-1'));
  await latest().end();
  await clock.tick(1000);
  await latest().live(sse('ab-1'));
  await latest().end();
  await clock.tick(1999);
  assert.equal(conns.length, 2);
  await clock.tick(1);
  assert.equal(conns.length, 3);
});

test('새 이벤트를 받았거나 20초 넘게 살아 있었으면 대기가 1초로 돌아간다', async () => {
  const { stream, clock, conns, latest } = setup();
  stream.start();
  await latest().reject('network');
  await clock.tick(1000);
  await latest().reject('network');
  await clock.tick(2000);
  await latest().live(sse('ab-1'));
  await latest().end();
  await clock.tick(1000);
  assert.equal(conns.length, 4);

  await latest().reject('network');
  await clock.tick(2000);
  await latest().live();
  await clock.tick(15000);
  await latest().send(': keepalive\n\n');
  await clock.tick(15000);
  await latest().send(': keepalive\n\n');
  await latest().end();
  await clock.tick(1000);
  assert.equal(conns.length, 6);
});

// -- 무응답과 화면 복귀 -------------------------------------------------------------------------------------

test('35초 동안 바이트가 없으면 끊고 다시 연결한다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live(sse('ab-1'));
  await clock.tick(30000);
  await conns[0].send(': keepalive\n\n');
  take();
  await clock.tick(34999);
  assert.deepEqual(take(), []);
  await clock.tick(1);
  assert.deepEqual(take(), ['reconnecting']);
  assert.equal(conns[0].signal.aborted, true);
  await clock.tick(1000);
  assert.equal(conns[1].since, 'ab-1');
});

test('응답 자체가 오지 않아도 35초 뒤 끊는다', async () => {
  const { stream, clock, conns } = setup();
  stream.start();
  await clock.tick(35000);
  assert.equal(conns[0].signal.aborted, true);
  await clock.tick(1000);
  assert.equal(conns.length, 2);
});

test('잠금에서 풀려 늦게 돈 타이머도 마지막 바이트 시각으로 판정한다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live();
  take();
  clock.sleep(60000);
  await conns[0].send(': keepalive\n\n');
  await clock.runLate();
  assert.deepEqual(take(), []);
  assert.equal(conns[0].signal.aborted, false);
  clock.sleep(35000);
  await clock.runLate();
  assert.deepEqual(take(), ['reconnecting']);
});

test('wake는 20초 넘게 조용할 때만 바로 다시 연결하고 연달아 불러도 연결은 하나다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live(sse('ab-3'));
  clock.sleep(20000);
  stream.wake();
  assert.equal(conns.length, 1);
  clock.sleep(1);
  take();
  stream.wake();
  stream.wake();
  stream.wake();
  await clock.runLate();
  assert.equal(conns.length, 2);
  assert.equal(conns[0].signal.aborted, true);
  assert.equal(conns[1].since, 'ab-3');
  await conns[1].live();
  assert.deepEqual(take(), ['reconnecting', 'live', 'ready:true']);
});

test('재연결 대기 중의 wake는 바로 연결하고 남은 타이머는 연결을 더 만들지 않는다', async () => {
  const { stream, clock, conns } = setup();
  stream.start();
  await conns[0].reject('network');
  await clock.tick(1000);
  await conns[1].reject('network');
  stream.wake();
  stream.wake();
  assert.equal(conns.length, 3);
  await clock.tick(5000);
  assert.equal(conns.length, 3);
  await conns[2].reject('network');
  await clock.tick(1000);
  assert.equal(conns.length, 4);
});

// -- 만료와 멈춤 --------------------------------------------------------------------------------------------

test('위치가 만료되면 since 없이 바로 연결하고 첫 바이트 뒤 준비, 초기화 순서로 알린다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live(sse('ab-7'));
  await conns[0].end();
  await clock.tick(1000);
  take();
  await conns[1].reject('expired');
  assert.equal(conns.length, 3);
  assert.equal(conns[2].since, undefined);
  assert.equal(stream.lastId(), null);
  await conns[2].accept();
  assert.deepEqual(take(), []);
  await conns[2].send(HELLO + sse('ab-2'));
  assert.deepEqual(take(), ['live', 'ready:false', 'reset', 'event:ab-2']);
  await conns[2].end();
  await clock.tick(1000);
  await conns[3].live();
  assert.deepEqual(take(), ['reconnecting', 'live', 'ready:true']);
});

test('만료 뒤 첫 연결이 실패해도 초기화 알림을 잃지 않는다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live(sse('ab-7'));
  await conns[0].end();
  await clock.tick(1000);
  await conns[1].reject('expired');
  await conns[2].reject('network');
  await clock.tick(30000);
  take();
  await conns[3].live();
  assert.deepEqual(take(), ['live', 'ready:false', 'reset']);
});

test('since 없이도 만료라고 하면 바로 되풀이하지 않고 기다린다', async () => {
  const { stream, clock, conns } = setup();
  stream.start();
  await conns[0].reject('expired');
  assert.equal(conns.length, 1);
  await clock.tick(1000);
  assert.equal(conns.length, 2);
});

test('로그인이 만료되면 알리고 멈추며, 다시 시작하면 남은 위치로 이어받는다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.start();
  await conns[0].live(sse('ab-4'));
  await conns[0].end();
  await clock.tick(1000);
  take();
  await conns[1].reject('unauthorized');
  assert.deepEqual(take(), ['stopped', 'unauthorized']);
  assert.equal(clock.pending(), 0);
  stream.wake();
  assert.equal(conns.length, 2);
  assert.equal(stream.lastId(), 'ab-4');
  stream.start();
  assert.equal(conns[2].since, 'ab-4');
  await conns[2].live();
  assert.deepEqual(take(), ['connecting', 'live', 'ready:true']);
});

test('stop은 여러 번 불러도 되고, 멈춘 뒤의 wake는 아무것도 하지 않는다', async () => {
  const { stream, clock, conns, take } = setup();
  stream.stop();
  stream.wake();
  assert.deepEqual(take(), []);
  stream.start();
  await conns[0].drop();
  await conns[0].accept();
  stream.stop();
  stream.stop();
  stream.wake();
  await clock.tick(100000);
  assert.equal(conns.length, 1);
  assert.equal(clock.pending(), 0);
  assert.deepEqual(take(), ['connecting', 'reconnecting', 'stopped']);
});

for (const late of ['send', 'end', 'drop']) {
  test(`멈추거나 다시 연결한 뒤 옛 연결에서 온 것은 버린다 (${late})`, async () => {
    const { stream, clock, conns, take } = setup();
    stream.start();
    await conns[0].live(sse('ab-1'));
    clock.sleep(20001);
    stream.wake();
    await conns[1].live();
    take();
    await conns[0][late](sse('ab-2'));
    assert.deepEqual(take(), []);
    stream.stop();
    take();
    await conns[1][late](sse('ab-3'));
    await clock.tick(100000);
    assert.deepEqual(take(), []);
    assert.equal(conns.length, 2);
    assert.equal(stream.lastId(), 'ab-1');
  });
}

test('멈춘 뒤 늦게 온 응답은 본문을 닫고, 늦은 오류는 알리지 않는다', async () => {
  const { stream, conns, take } = setup();
  stream.start();
  stream.stop();
  stream.start();
  stream.stop();
  take();
  await conns[0].accept();
  await conns[1].reject('unauthorized');
  assert.equal(conns[0].bodyCancelled, true);
  assert.deepEqual(take(), []);
});

test('콜백 안에서 멈추면 같은 조각의 나머지를 알리지 않는다', async () => {
  const seen = [];
  const a = setup({ onEvent: (event) => { seen.push(event.id); a.stream.stop(); } });
  a.stream.start();
  await a.conns[0].live(sse('ab-1') + sse('ab-2'));
  assert.deepEqual(seen, ['ab-1']);
  assert.equal(a.stream.lastId(), 'ab-1');

  const b = setup({ onReady: () => b.stream.stop() });
  b.stream.start();
  await b.conns[0].live(sse('ab-1'));
  assert.deepEqual(b.take(), ['connecting', 'live', 'stopped']);
});
