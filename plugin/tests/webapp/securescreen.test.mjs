import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { createScreen, placeOf, pointIn } from '../../dashboard/webapp/js/securescreen.js';

const example = (name) => JSON.parse(readFileSync(new URL(`../../../docs/api-examples/plugin/${name}.json`, import.meta.url), 'utf8')).response;
const settle = async () => { for (let i = 0; i < 4; i += 1) await new Promise((resolve) => setImmediate(resolve)); };
const error = (kind, code = null) => ({ kind, code });
const STALE = error('conflict', 'secure_input_stale');
const GONE = error('not_found', 'secure_input_not_found');
const LOST = error('network', 'timeout');
const ID = 'sin_1';

/** 머리글의 크기만 맞는 PNG. `mark`가 다르면 다른 그림이다. */
function png(width, height, mark = 0) {
  const bytes = Buffer.alloc(25);
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(bytes);
  bytes.writeUInt32BE(width, 16);
  bytes.writeUInt32BE(height, 20);
  bytes[24] = mark;
  return bytes.toString('base64');
}

const frame = (id, { mark = 0, width = 1280, height = 720, origin = 'https://example.com' } = {}) => ({
  frame_id: id, png: png(width, height, mark), width, height, origin,
});
const documentFrame = (document, id, options) => frame(document.repeat(16) + id.repeat(32), options);

function setup({ topicId = 't1' } = {}) {
  let state = { ...initialState(), phase: 'ready', secure: { topicId, items: [{ id: ID, mode: 'screen' }], busy: {}, notices: {} } };
  const listeners = new Set();
  const timers = new Map();
  const forgetters = [];
  let seed = 0;
  let timerId = 0;
  let inFlight = 0;
  const env = {
    clock: 100000, calls: [], drawn: [], closed: 0, mostInFlight: 0, states: [],
    store: {
      get: () => state,
      update(fn) {
        const next = fn(state);
        if (next === state) return;
        state = next;
        env.states.push(JSON.stringify(state));
        for (const fn2 of [...listeners]) fn2(state);
      },
      subscribe(fn) { listeners.add(fn); return () => listeners.delete(fn); },
    },
    view: () => state.secureScreen,
    list: (secure) => env.store.update((old) => ({ ...old, secure: { ...old.secure, ...secure } })),
    forget: () => { state = { ...initialState(), epoch: state.epoch + 1 }; for (const fn of forgetters) fn(); },
    /** 지금 응답을 기다리는 요청 하나. */
    last: () => env.calls.at(-1),
    /** 기다리던 다음 읽기의 시간이 됐다. */
    async tick() {
      assert.equal(timers.size, 1, '기다리는 타이머가 하나여야 한다');
      const [[id, { fn, ms }]] = timers;
      timers.delete(id);
      env.clock += ms;
      fn();
      await settle();
      return ms;
    },
    timers,
  };
  const request = (kind, id, control, body) => new Promise((resolve, reject) => {
    inFlight += 1;
    env.mostInFlight = Math.max(env.mostInFlight, inFlight);
    const answer = (fn) => async (value) => { inFlight -= 1; fn(value); await settle(); };
    env.calls.push({ kind, id, control, body, ok: answer(resolve), fail: answer(reject) });
  });
  env.random = [];
  env.screen = createScreen({
    store: env.store,
    api: {
      secureScreen: (id, control) => request('GET', id, control),
      secureScreenInput: (id, control, body) => request('POST', id, control, body),
      submitSecure: (id, body, control) => request('DONE', id, control, body),
    },
    session: {
      async request(call) {
        const { epoch } = state;
        try {
          const value = await call();
          return { ok: true, stale: state.epoch !== epoch, value, error: null, events: [] };
        } catch (failure) {
          return { ok: false, stale: state.epoch !== epoch, value: null, error: failure, events: [] };
        }
      },
      onForget: (fn) => { forgetters.push(fn); return () => {}; },
    },
    random: (count) => { env.random.push(count); seed += 1; return new Uint8Array(count).fill(seed); },
    now: () => env.clock,
    timers: { set: (fn, ms) => { timerId += 1; timers.set(timerId, { fn, ms }); return timerId; }, clear: (id) => timers.delete(id) },
    window: {
      createImageBitmap: async (blob) => {
        const bytes = Buffer.from(await blob.arrayBuffer());
        return { width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20), mark: bytes[24], close: () => { env.closed += 1; } };
      },
    },
  });
  env.screen.onFrame((image) => env.drawn.push(image && image.bitmap.mark));
  /** 화면을 열고 첫 그림까지 받는다. */
  env.live = async (value = frame('f1')) => {
    env.screen.open(ID);
    await settle();
    await env.last().ok(value);
    assert.equal(env.view().state, 'live');
  };
  return env;
}

test('화면 읽기·입력·완료가 카드의 제어 값 하나를 함께 쓴다', async () => {
  const env = setup();
  assert.equal(env.calls.length, 0, '열기 전에는 읽지 않는다');
  await env.live();
  assert.equal(env.screen.key('Enter'), true);
  await settle();
  await env.last().ok({ applied: true });
  await env.last().ok(frame('f2'));
  const done = env.screen.done(ID);
  await settle();
  await env.last().ok({ state: 'done' });
  assert.deepEqual(await done, { ok: true });

  assert.deepEqual(env.calls.map(({ kind }) => kind), ['GET', 'POST', 'GET', 'DONE']);
  assert.deepEqual([...new Set(env.calls.map(({ control }) => control))], ['01'.repeat(32)]);
  assert.deepEqual(env.random, [32]);
  assert.deepEqual(env.last().body, { action: 'done' });
  assert.equal(env.view().state, 'ended');
  assert.equal(env.view().error, null);
});

test('닫고 바로 다시 열어도 같은 제어 값이고, 앞의 읽기가 끝난 뒤에 읽는다', async () => {
  const env = setup();
  await env.live();
  await env.tick();
  assert.equal(env.calls.length, 2);
  env.screen.close();
  assert.equal(env.view(), null);
  env.screen.open(ID);
  await settle();
  assert.equal(env.calls.length, 2, '앞의 요청과 겹치면 서버가 닫힌 요청으로 답한다');
  await env.calls[1].ok(frame('f2'));
  assert.equal(env.calls.length, 3);
  assert.equal(env.view().state, 'connecting', '닫기 전 요청의 응답은 새 화면에 쓰지 않는다');
  await env.calls[2].ok(frame('f3'));
  assert.equal(env.view().state, 'live');
  assert.deepEqual([...new Set(env.calls.map(({ control }) => control))], ['01'.repeat(32)]);
  assert.equal(env.mostInFlight, 1);
});

test('카드가 끝나거나 취소되거나 사용자가 바뀌면 제어 값을 버린다', async () => {
  const env = setup();
  const controlAfter = async (change) => {
    env.screen.open(ID);
    await settle();
    const { control } = env.last();
    await env.last().ok({ state: 'waiting' });
    await change();
    env.screen.open(ID);
    await settle();
    const next = env.last().control;
    await env.last().ok({ state: 'waiting' });
    env.screen.close();
    return next === control;
  };
  const items = [{ id: ID, mode: 'screen' }];
  assert.equal(await controlAfter(async () => env.screen.close()), true, '닫기만 하면 남는다');
  assert.equal(await controlAfter(async () => {
    env.screen.close();
    env.list({ topicId: 't2', items: [] });
    env.list({ topicId: 't1', items: [] });
    env.list({ items });
  }), true, '다른 주제를 다녀온 것은 끝난 것이 아니다');
  assert.equal(await controlAfter(async () => { env.screen.close(); env.list({ items: [] }); env.list({ items }); }), false, '취소되어 목록에서 사라졌다');
  assert.equal(await controlAfter(async () => { env.list({ items: [] }); env.screen.close(); env.list({ items }); }), false, '열린 채 사라졌다');
  assert.equal(await controlAfter(async () => { await env.tick(); await env.last().fail(GONE); }), false, '서버가 닫았다');
  assert.equal(await controlAfter(async () => { env.forget(); env.list({ topicId: 't1', items }); }), false, '로그아웃했다');
});

test('읽기는 하나가 끝나야 다음을 보내고, 닫으면 멈춘다', async () => {
  const env = setup();
  env.screen.open(ID);
  env.screen.open(ID);
  await settle();
  assert.equal(env.calls.length, 1);
  assert.deepEqual(env.view(), { id: ID, state: 'connecting', origin: null, sending: false, error: null });
  await env.last().ok(example('secure-screen-waiting'));
  assert.equal(env.view().state, 'waiting');
  assert.equal(await env.tick(), 1000);
  await env.last().ok({ state: 'preview', ...frame('x', { mark: 1 }), frame_id: undefined });
  assert.deepEqual([env.view().state, env.view().origin], ['preview', 'https://example.com']);
  assert.equal(env.screen.tap(0.5, 0.5), false, '입력 준비가 안 된 화면은 누르지 않는다');
  await env.tick();
  await env.last().ok(frame('f1', { mark: 1 }));
  assert.equal(await env.tick(), 180);
  env.clock += 2000;
  await env.last().ok(frame('f2', { mark: 1 }));
  assert.equal(await env.tick(), 600, '그림이 그대로면 천천히 읽는다');
  assert.equal(env.mostInFlight, 1);

  const count = env.calls.length;
  env.screen.close();
  await env.last().ok(frame('f3', { mark: 2 }));
  assert.equal(env.timers.size, 0);
  assert.equal(env.calls.length, count);
  assert.deepEqual(env.drawn, [1, null], '같은 그림은 다시 풀지 않고 닫으면 지운다');
  assert.equal(env.closed, 1, '보이던 그림을 놓고, 닫은 뒤에 온 그림은 풀지 않는다');
  assert.equal(env.view(), null);
});

test('좌표는 여백을 뺀 그림 안의 비율이고 그림 밖은 누르지 않는다', async () => {
  const size = { width: 1280, height: 720 };
  const tall = { width: 390, height: 500 };
  const { top, height } = placeOf(size, tall);
  assert.equal(height, 390 * 720 / 1280);
  assert.equal(top, (500 - height) / 2);
  assert.deepEqual(pointIn({ x: 195, y: 250 }, size, tall), { x: 0.5, y: 0.5 });
  assert.deepEqual(pointIn({ x: 0, y: top }, size, tall), { x: 0, y: 0 });
  assert.equal(pointIn({ x: 195, y: top - 1 }, size, tall), null);
  assert.equal(pointIn({ x: 195, y: top + height + 1 }, size, tall), null);
  assert.equal(pointIn({ x: 390, y: 250 }, size, tall), null, '오른쪽 끝은 1이라 서버가 받지 않는다');
  const wide = { width: 1000, height: 360 };
  assert.deepEqual(pointIn({ x: 180 + 160, y: 90 }, size, wide), { x: 0.25, y: 0.25 });
  assert.equal(pointIn({ x: 179, y: 90 }, size, wide), null);

  const env = setup();
  await env.live();
  assert.equal(env.screen.tap(1, 0.5), false);
  assert.equal(env.screen.tap(-0.01, 0.5), false);
  assert.equal(env.screen.tap(NaN, 0.5), false);
  assert.equal(env.screen.tap(0.25, 0.75), true);
  await settle();
  assert.deepEqual(env.last().body, { frame_id: 'f1', x: 0.25, y: 0.75 });
});

test('입력은 새 화면을 받을 때마다 하나씩 차례로 보낸다', async () => {
  const env = setup();
  await env.live();
  env.screen.scroll(0.5, 0.25, 120.4);
  env.screen.text('값');
  env.screen.key('Enter');
  env.screen.scroll(0.5, 0.25, -5000);
  assert.equal(env.screen.scroll(0.5, 0.25, 0.2), false);
  assert.equal(env.screen.key('F1'), false);
  assert.equal(env.view().sending, true);
  await settle();
  const sent = [];
  for (let i = 2; i < 6; i += 1) {
    assert.equal(env.last().kind, 'POST');
    sent.push(env.last().body);
    await env.last().ok({ applied: true });
    assert.equal(env.last().kind, 'GET', '한 화면에는 하나만 보낸다');
    await env.last().ok(frame(`f${i}`, { mark: i }));
  }
  assert.deepEqual(sent, [
    { frame_id: 'f1', scroll: 120, x: 0.5, y: 0.25 }, { frame_id: 'f2', text: '값' },
    { frame_id: 'f3', key: 'Enter' }, { frame_id: 'f4', scroll: -800, x: 0.5, y: 0.25 },
  ]);
  assert.equal(env.view().sending, false);
  assert.equal(env.mostInFlight, 1);
});

test('글자 값은 상태에 남지 않고 형식이 틀리면 보내지 않는다', async () => {
  const env = setup();
  await env.live();
  assert.equal(env.screen.text('비밀-493817'), true);
  await settle();
  assert.equal(env.last().body.text, '비밀-493817');
  await env.last().fail(LOST);
  assert.ok(env.states.length > 3);
  assert.ok(env.states.every((state) => !state.includes('493817')));
  for (const bad of ['', '가\r나', '\0', '\u2028', '\u2029', 'a'.repeat(2001), '\ud800']) {
    assert.equal(env.screen.text(bad), false);
    assert.match(env.view().error, /형식.*2,000자까지/);
  }
  await env.last().ok(frame('f2'));
  assert.equal(env.screen.text('😀'.repeat(2000)), true, '글자 수는 유니코드 문자로 센다');
});

test('65자가 넘는 글과 줄바꿈·탭이 그대로 한 번에 간다', async () => {
  const env = setup();
  await env.live();
  const text = `${'가'.repeat(65)}\n\t둘째 줄\n`;
  assert.equal(env.screen.text(text), true);
  await settle();
  assert.deepEqual(env.last().body, { frame_id: 'f1', text });
  assert.equal(env.view().error, null);
});

test('누름은 사용자가 본 것과 같은 그림에만 보낸다', async () => {
  const env = setup();
  await env.live(frame('f1', { mark: 1 }));
  await env.tick();
  assert.equal(env.screen.tap(0.5, 0.5), true);
  await env.last().ok(frame('f2', { mark: 1 }));
  assert.deepEqual(env.last().body, { frame_id: 'f2', x: 0.5, y: 0.5 }, '읽는 중에 눌렀어도 그림이 같으면 보낸다');
  assert.equal(env.screen.tap(0.5, 0.5), false, '앞의 누름이 반영되기 전에는 다시 누르지 않는다');
  assert.match(env.view().error, /클릭하지 않았습니다/);
  await env.last().ok({ applied: true });
  await env.last().ok(frame('f3', { mark: 1 }));

  await env.tick();
  env.screen.tap(0.5, 0.5);
  await env.last().ok(frame('f4', { mark: 2 }));
  assert.equal(env.last().kind, 'GET');
  assert.equal(env.calls.filter(({ kind }) => kind === 'POST').length, 1, '바뀐 그림에는 보내지 않는다');
  assert.match(env.view().error, /클릭하지 않았습니다/);
  assert.equal(env.view().sending, false);
});

test('문서가 바뀌면 기다리던 글자를 버린다', async () => {
  const env = setup();
  await env.live(documentFrame('a', '1'));
  await env.tick();
  env.screen.text('하나');
  await env.last().ok(documentFrame('a', '2', { mark: 1 }));
  assert.equal(env.last().body.text, '하나', '같은 문서면 그림이 달라도 보낸다');
  await env.last().ok({ applied: true });
  env.screen.text('둘');
  await env.last().ok(documentFrame('b', '3', { mark: 1 }));
  assert.equal(env.calls.filter(({ kind }) => kind === 'POST').length, 1);
  assert.match(env.view().error, /화면이 바뀌어/);
});

test('바뀐 주소는 서버가 준 가장 새 번호로 한 번만 승인한다', async () => {
  const env = setup();
  const confirm = (id, origin = 'https://pay.example.com') => ({ state: 'confirm', origin, confirmation_id: id });
  await env.live(frame('f1', { mark: 1 }));
  assert.equal(env.screen.approve(), false);
  await env.tick();
  await env.last().ok(confirm('c1'));
  assert.deepEqual([env.view().state, env.view().origin], ['confirm', 'https://pay.example.com']);
  assert.deepEqual(env.drawn, [1, null], '승인 전에는 화면을 지운다');
  assert.equal(env.screen.key('Enter'), false);
  await env.tick();
  assert.equal(env.screen.approve(), true);
  assert.equal(env.screen.approve(), false);
  await env.last().ok(confirm('c2'));
  assert.deepEqual([env.last().kind, env.last().body], ['POST', { confirmation_id: 'c2' }]);
  await env.last().ok({ applied: true });
  await env.last().ok(frame('f2', { origin: 'https://pay.example.com' }));
  assert.equal(env.view().state, 'live');
  assert.equal(env.calls.filter(({ kind }) => kind === 'POST').length, 1);

  await env.tick();
  await env.last().ok(confirm('c3'));
  await env.tick();
  env.screen.approve();
  await env.last().ok(confirm('c4', 'https://other.example.com'));
  assert.equal(env.last().kind, 'GET', '누르는 사이 주소가 또 바뀌면 승인하지 않는다');
  assert.equal(env.view().origin, 'https://other.example.com');
  assert.match(env.view().error, /화면이 바뀌어/);
});

test('응답을 잃은 입력과 그 뒤의 입력은 다시 보내지 않고 새 화면을 읽는다', async () => {
  const env = setup();
  await env.live();
  env.screen.key('Tab');
  env.screen.key('Enter');
  await settle();
  await env.last().fail(LOST);
  assert.match(env.view().error, /결과 불명/);
  assert.equal(env.last().kind, 'GET');
  await env.last().fail(GONE);
  assert.equal(env.view().state, 'connecting', '잃은 요청을 아직 처리하는 중의 404는 닫힘이 아니다');
  await env.tick();
  await env.last().ok(frame('f2', { mark: 3 }));
  assert.equal(env.view().state, 'live');
  assert.match(env.view().error, /결과 불명/, '새 화면이 와도 사용자가 볼 때까지 남는다');
  assert.deepEqual(env.calls.filter(({ kind }) => kind === 'POST').map(({ body }) => body.key), ['Tab']);
  env.screen.key('Enter');
  assert.equal(env.view().error, null);

  await settle();
  await env.last().ok({ applied: 'yes' });
  assert.match(env.view().error, /결과 불명/, '알 수 없는 응답도 결과를 모르는 것이다');
  await env.last().ok(frame('f3'));
  env.screen.key('Enter');
  await settle();
  await env.last().fail(error('conflict', 'secure_input_unconfirmed'));
  assert.equal(env.view().state, 'ended');
  assert.match(env.view().error, /다시 보내지 마세요/);
  assert.equal(env.timers.size, 0);
});

test('잃은 완료는 다시 보내지 않고, 닫혔는지는 다음 읽기로 안다', async () => {
  const env = setup();
  await env.live();
  env.screen.text('값');
  const done = env.screen.done(ID);
  assert.equal(env.screen.key('Enter'), false, '넘기는 중에는 더 받지 않는다');
  assert.deepEqual(await env.screen.done(ID), { ok: false });
  await settle();
  assert.equal(env.last().body.text, '값');
  await env.last().ok({ applied: true });
  assert.equal(env.last().kind, 'DONE', '앞의 입력이 끝난 뒤에 넘긴다');
  await env.last().fail(LOST);
  assert.deepEqual(await done, { ok: false });
  env.clock += 8000;
  await env.last().fail(GONE);
  assert.equal(env.view().state, 'ended');
  assert.equal(env.calls.filter(({ kind }) => kind === 'DONE').length, 1);
});

test('화면이 바뀌어 거절된 입력은 버리고 같은 값으로 다시 읽는다', async () => {
  const env = setup();
  await env.live();
  env.screen.tap(0.1, 0.1);
  await settle();
  await env.last().fail(STALE);
  assert.match(env.view().error, /화면이 바뀌어/);
  await env.last().fail(STALE);
  assert.equal(env.view().state, 'connecting');
  assert.equal(env.drawn.at(-1), null, '확인하지 못한 화면은 지운다');
  await env.tick();
  await env.last().ok(frame('f2'));
  assert.equal(env.view().state, 'live');
  assert.equal(env.calls.filter(({ kind }) => kind === 'POST').length, 1);
});

test('새 문서로 넘어갈 때의 409 한 번은 조용히 다시 읽는다', async () => {
  const env = setup();
  await env.live();
  await env.tick();
  await env.last().fail(STALE);
  assert.deepEqual([env.view().state, env.view().error], ['connecting', null]);
  assert.equal(await env.tick(), 180);
  await env.last().ok(frame('f2'));
  assert.deepEqual([env.view().state, env.view().error], ['live', null]);
});

test('제어권을 얻지 못하거나 잃으면 이유를 보이고 멈춘다', async () => {
  const other = setup();
  other.screen.open(ID);
  await settle();
  await other.last().fail(STALE);
  await other.tick();
  await other.last().fail(STALE);
  assert.equal(other.view().state, 'ended');
  assert.match(other.view().error, /다른 기기/);
  assert.equal(other.timers.size, 0);
  other.screen.open(ID);
  await settle();
  assert.equal(other.calls.length, 3, '멈춘 뒤 다시 열 수 있다');
  assert.equal(new Set(other.calls.map(({ control }) => control)).size, 1);

  const env = setup();
  await env.live();
  const start = env.clock;
  await env.tick();
  while (env.view().state !== 'ended') {
    assert.ok(env.clock - start < 20000, '15초를 넘겨 계속 읽지 않는다');
    await env.last().fail(STALE);
    if (env.view().state !== 'ended') await env.tick();
  }
  assert.ok(env.clock - start >= 15000);
  assert.match(env.view().error, /현재 탭을 확인할 수 없습니다/);
  assert.equal(env.screen.tap(0.5, 0.5), false);
  assert.equal(env.timers.size, 0);
});

test('연결이 끊기면 입력을 막고 다시 읽는다. 로그인이 만료되면 멈춘다', async () => {
  const env = setup();
  await env.live(frame('f1', { mark: 1 }));
  await env.tick();
  env.screen.text('가');
  await env.last().fail(LOST);
  assert.equal(env.view().state, 'connecting');
  assert.deepEqual(env.drawn, [1], '한 번의 끊김에는 그림을 두되 입력은 받지 않는다');
  assert.equal(env.screen.tap(0.5, 0.5), false);
  await env.tick();
  await env.last().fail(LOST);
  assert.deepEqual(env.drawn, [1, null]);
  await env.tick();
  await env.last().ok(frame('f2'));
  assert.equal(env.calls.filter(({ kind }) => kind === 'POST').length, 0, '끊긴 동안의 글자는 보내지 않는다');
  await env.tick();
  await env.last().fail(error('unauthorized'));
  assert.equal(env.view().state, 'ended');
  assert.match(env.view().error, /로그인/);
});

test('서버가 닫은 카드는 닫혔다고 알린다', async () => {
  const env = setup();
  await env.live();
  await env.tick();
  await env.last().fail(GONE);
  assert.deepEqual([env.view().state, env.view().error], ['ended', '요청이 이미 닫혔습니다. 다시 보내지 마세요.']);
  assert.equal(env.timers.size, 0);
});

test('모양이 다른 화면 응답은 그리지 않는다', async () => {
  const good = frame('f1');
  const bad = [
    { ...good, origin: 'http://example.com' }, { ...good, origin: 'https://example.com/path' }, { ...good, width: 1281 },
    { ...good, png: 'AAAA' }, { ...good, png: '%' }, { ...good, frame_id: 'a b' }, { ...good, state: 'other' },
    { ...good, width: 100000, height: 100000 }, { state: 'confirm', origin: 'https://example.com' },
  ];
  for (const value of bad) {
    const env = setup();
    env.screen.open(ID);
    await settle();
    await env.last().ok(value);
    assert.equal(env.view().state, 'connecting', JSON.stringify(value));
    assert.deepEqual(env.drawn, []);
  }
  const env = setup();
  env.screen.open(ID);
  await settle();
  await env.last().ok(example('secure-screen'));
  assert.deepEqual([env.view().state, env.drawn.length], ['live', 1]);
});
