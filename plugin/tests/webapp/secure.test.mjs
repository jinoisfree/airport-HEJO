import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { NOTICE, createSecure, isExpired, isValidValue, remainingText } from '../../dashboard/webapp/js/secure.js';
import { clearPrivate } from '../../dashboard/webapp/js/store.js';

const EXAMPLES = new URL('../../../docs/api-examples/plugin/', import.meta.url);
const MAC = new URL('../../../apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/SecureInputCenter.swift', import.meta.url);
const example = (name) => JSON.parse(readFileSync(new URL(`${name}.json`, EXAMPLES), 'utf8')).response;
const settle = () => new Promise((resolve) => setImmediate(resolve));
const NOW = 1_800_000_000_000;
const SECRET = 'Zq7!비밀-483920';

const card = (id, mode = 'text', extra = {}) => ({ id, mode, label: '인증번호', origin: 'example.com', expires: NOW / 1000 + 300, ...extra });
const topic = (id, project_id = 'head', status = 'BOARDING') => ({ id, project_id, status, archived: false });
const apiError = (kind, code = null) => Object.assign(new Error(kind), { kind, code });

/** 대본 서버. `calls`는 [이름, …인자]이고 답은 시험이 `answer`로 준다. */
function setup({ state: extra = {}, items = [] } = {}) {
  let state = {
    ...initialState(), phase: 'ready', head: { state: 'ready', profile: 'head', projectId: 'head' }, projectId: 'head', topicId: 't1', ...extra,
  };
  state.topics = { ...state.topics, items: [topic('t1')], ...extra.topics };
  const subscribers = [];
  const listeners = { event: [], live: [], forget: [], visible: [] };
  const waiting = [];
  const env = {
    calls: [], items, clock: NOW, timers: new Map(), cleared: [], reading: 0, mostReading: 0, decoded: 0,
    held: new Set(),
    get state() { return state; },
    get secure() { return state.secure; },
    count: (name) => env.calls.filter(([one]) => one === name).length,
    texts: () => Object.values(state.secure.notices),
    async set(values) { state = { ...state, ...values }; await env.flush(); },
    async flush() { for (const fn of subscribers) fn(state); await settle(); },
    /** 붙잡아 둔 요청 하나에 답한다. */
    async answer(name, value) {
      const at = waiting.findIndex((one) => one.name === name);
      assert.notEqual(at, -1, `${name} 요청이 없다`);
      const [{ resolve, reject }] = waiting.splice(at, 1);
      if (value instanceof Error) reject(value);
      else resolve(value);
      await settle();
      await env.flush();
    },
    async tick() {
      const due = [...env.timers.values()];
      env.timers.clear();
      for (const { fn } of due) fn();
      await settle();
    },
    async event(type, data) { for (const fn of listeners.event) fn({ type, data }); await settle(); },
    async live() { for (const fn of listeners.live) fn(); await settle(); },
    async visible(value) { window.document.visibilityState = value ? 'visible' : 'hidden'; for (const fn of listeners.visible) fn(); await settle(); },
    /** 로그아웃·다른 사용자. */
    async forget() { for (const fn of listeners.forget) fn(); state = clearPrivate(state); await env.flush(); },
  };
  const store = { get: () => state, subscribe: (fn) => { subscribers.push(fn); return () => {}; }, update(fn) { state = fn(state); } };
  const window = {
    atob, document: { visibilityState: 'visible', addEventListener: (_, fn) => listeners.visible.push(fn) },
    createImageBitmap: async (blob) => { env.decoded += 1; return { width: 1, height: 1, blob, close() {} }; },
  };
  const hold = (name, quick) => (...args) => {
    env.calls.push([name, ...args]);
    if (quick && !env.held.has(name)) return quick(...args);
    return new Promise((resolve, reject) => waiting.push({ name, resolve, reject }));
  };
  const api = {
    secureInputs: hold('secureInputs', async () => ({ items: env.items })),
    submitSecure: hold('submitSecure'), cancelSecure: hold('cancelSecure'), securePicture: hold('securePicture'), topic: hold('topic'),
  };
  const session = {
    async request(call) {
      const { epoch } = state;
      const result = { ok: false, stale: false, value: null, error: null };
      const isList = call.toString().includes('secureInputs');
      if (isList) env.mostReading = Math.max(env.mostReading, env.reading += 1);
      try { result.value = await call(); result.ok = true; } catch (error) { result.error = { kind: error.kind, code: error.code ?? null }; }
      if (isList) env.reading -= 1;
      result.stale = state.epoch !== epoch;
      return result;
    },
    onEvent: (fn) => listeners.event.push(fn), onLive: (fn) => listeners.live.push(fn), onForget: (fn) => listeners.forget.push(fn),
    clearFocus: (topicId) => { env.cleared.push(topicId); state = { ...state, focusPending: null }; },
  };
  let nextTimer = 1;
  const timers = { set: (fn, ms) => { env.timers.set(nextTimer, { fn, ms }); return nextTimer++; }, clear: (id) => env.timers.delete(id) };
  env.center = createSecure({ api, store, session, timers, window, now: () => env.clock });
  return env;
}

async function opened(items, extra) {
  const env = setup({ items, state: extra });
  await env.flush();
  return env;
}

test('값은 상태·오류·안내 어디에도 없고, 요청 본문으로만 한 번 나간다', async () => {
  for (const answer of [{ state: 'entered' }, apiError('conflict', 'secure_input_rejected'), apiError('invalid', 'invalid_request'),
    apiError('network', 'timeout'), apiError('unauthorized')]) {
    const env = await opened([card('s1')]);
    const seen = [];
    const record = () => seen.push(JSON.stringify(env.state));
    const done = env.center.submit('s1', SECRET);
    record();
    await env.answer('submitSecure', answer);
    record();
    await done;
    await env.tick();
    record();
    for (const text of seen) assert.equal(text.includes(SECRET), false);
    assert.deepEqual(env.calls.filter(([name]) => name === 'submitSecure'), [['submitSecure', 's1', { value: SECRET }]]);
    assert.equal(env.texts().length, 1);
  }
});

test('틀린 값의 거절 안내에도 값이 없고 요청을 보내지 않는다', async () => {
  const env = await opened([card('s1'), card('k1', 'keypad')]);
  await env.center.submit('s1', `${SECRET}\n`);
  await env.center.submit('k1', '12a');
  await env.center.submit('k1', ['1']);
  assert.equal(env.count('submitSecure'), 0);
  assert.deepEqual(env.secure.notices, { s1: NOTICE.invalidValue, k1: NOTICE.invalidValue });
  assert.equal(JSON.stringify(env.state).includes('Zq7'), false);
});

test('두 번 눌러도 제출은 한 번이고, 보내는 동안 다른 동작도 막는다', async () => {
  const env = await opened([card('s1')]);
  const first = env.center.submit('s1', '111111');
  env.center.submit('s1', '111111');
  env.center.cancel('s1');
  assert.deepEqual(env.secure.busy, { s1: true });
  await env.answer('submitSecure', { state: 'entered' });
  await first;
  assert.equal(env.count('submitSecure'), 1);
  assert.equal(env.count('cancelSecure'), 0);
  assert.deepEqual([env.secure.items, env.secure.busy, env.texts()], [[], {}, [NOTICE.entered]]);
});

test('주제를 떠났다 돌아와도 보내는 중인 카드를 다시 보내지 않는다', async () => {
  const env = await opened([card('s1')]);
  env.center.submit('s1', '1');
  await env.set({ topicId: 't2', topics: { ...env.state.topics, items: [topic('t2')] } });
  await env.set({ topicId: 't1', topics: { ...env.state.topics, items: [topic('t1')] } });
  await env.center.submit('s1', '1');
  assert.equal(env.count('submitSecure'), 1);
});

test('오류 코드마다 정해진 안내를 보이고 카드를 닫거나 둔다', async () => {
  for (const [error, text, isOpen] of [
    [apiError('conflict', 'secure_input_stale'), NOTICE.stale, false],
    [apiError('conflict', 'secure_input_rejected'), NOTICE.rejected, false],
    [apiError('conflict', 'keypad_not_found'), NOTICE.keypadNotFound, false],
    [apiError('conflict', 'secure_input_unconfirmed'), NOTICE.unconfirmed, false],
    [apiError('not_found', 'secure_input_not_found'), NOTICE.alreadyClosed, false],
    [apiError('invalid', 'invalid_request'), NOTICE.notDelivered, true],
  ]) {
    const env = await opened([card('s1')]);
    env.held.add('secureInputs');
    const reads = env.count('secureInputs');
    env.center.submit('s1', '1');
    await env.answer('submitSecure', error);
    assert.deepEqual([env.texts(), env.secure.items.length], [[text], isOpen ? 1 : 0], error.code);
    // 결과가 정해졌으므로 확인 읽기 없이 다음 목록만 읽는다.
    assert.equal(env.count('secureInputs'), reads + 1, error.code);
  }
});

test('404와 결과 불명은 미입력이라고 말하지 않는다', () => {
  for (const text of [NOTICE.alreadyClosed, NOTICE.unconfirmed, NOTICE.stillOpen]) assert.equal(text.includes('전달되지 않았습니다'), false);
});

test('결과를 모르면 다시 보내지 않고, 목록에 남아 있을 때만 카드를 둔다', async () => {
  for (const [failure, list, text, isOpen] of [
    [apiError('network', 'timeout'), { items: [card('s1')] }, NOTICE.stillOpen, true],
    [apiError('network', 'timeout'), { items: [] }, NOTICE.unconfirmed, false],
    [apiError('server'), apiError('network'), NOTICE.unconfirmed, false],
    [{ state: 'odd' }, { items: [] }, NOTICE.unconfirmed, false],
    [apiError('unauthorized'), apiError('unauthorized'), NOTICE.unconfirmed, false],
  ]) {
    const env = await opened([card('s1')]);
    env.held.add('secureInputs');
    env.center.submit('s1', '1');
    await env.answer('submitSecure', failure);
    assert.deepEqual(env.secure.busy, { s1: true });
    await env.answer('secureInputs', list);
    assert.deepEqual([env.texts(), env.secure.items.length], [[text], isOpen ? 1 : 0]);
    for (let i = 0; i < 5; i += 1) await env.tick();
    assert.equal(env.count('submitSecure'), 1);
    assert.equal(env.mostReading, 1);
  }
});

test('닫힌 카드는 늦은 목록이 되살리지 못한다', async () => {
  const env = await opened([card('s1')]);
  env.center.submit('s1', '1');
  await env.answer('submitSecure', { state: 'entered' });
  await env.tick();
  assert.deepEqual(env.secure.items, []);
  await env.center.submit('s1', '1');
  assert.deepEqual([env.count('submitSecure'), env.texts()], [1, [NOTICE.alreadyClosed]]);
});

test('취소는 성공과 404만 닫고, 모르면 카드를 두고 다시 취소할 수 있다', async () => {
  for (const [answer, mode, text, isOpen] of [
    [{ state: 'cancelled' }, 'text', NOTICE.cancelled, false],
    [{ state: 'cancelled' }, 'screen', NOTICE.screenCancelled, false],
    [apiError('not_found', 'secure_input_not_found'), 'wait', NOTICE.cancelClosed, false],
    [apiError('network'), 'text', NOTICE.cancelFailed, true],
  ]) {
    const env = await opened([card('s1', mode)]);
    env.center.cancel('s1');
    env.center.cancel('s1');
    await env.answer('cancelSecure', answer);
    assert.deepEqual([env.count('cancelSecure'), env.texts(), env.secure.items.length], [1, [text], isOpen ? 1 : 0]);
  }
});

test('완료는 대기 카드만 보내고, 화면 조작의 완료는 보내지 않는다', async () => {
  const env = await opened([card('w1', 'wait'), card('v1', 'screen', { origin: '현재 탭', expires: 0 })]);
  await env.center.done('v1');
  assert.deepEqual([env.count('submitSecure'), env.secure.notices.v1], [0, NOTICE.wrongAction]);
  env.center.done('w1');
  await env.answer('submitSecure', { state: 'done' });
  assert.deepEqual(env.calls.find(([name]) => name === 'submitSecure'), ['submitSecure', 'w1', { action: 'done' }]);
  assert.equal(env.secure.notices.w1, NOTICE.done);
});

test('1.5초마다 한 번에 하나씩 읽는다', async () => {
  const env = await opened([]);
  env.held.add('secureInputs');
  assert.deepEqual([env.count('secureInputs'), [...env.timers.values()].map((one) => one.ms)], [1, [1500]]);
  await env.tick();
  assert.equal(env.count('secureInputs'), 2);
  await env.tick();
  await env.flush();
  assert.equal(env.count('secureInputs'), 2);
  await env.answer('secureInputs', { items: [] });
  await env.tick();
  assert.deepEqual([env.count('secureInputs'), env.mostReading], [3, 1]);
});

test('숨김·만료·헤드 아님·주제 변경·로그아웃이면 멈추고 늦은 목록을 버린다', async () => {
  const stops = {
    숨김: (env) => env.visible(false),
    만료: (env) => env.set({ expired: true }),
    '헤드 아님': (env) => env.set({ projectId: 'other', topicId: 't9', topics: { ...env.state.topics, items: [topic('t9', 'other')] } }),
    '헤드 없음': (env) => env.set({ head: { state: 'missing', profile: null, projectId: null } }),
    로그아웃: (env) => env.forget(),
  };
  for (const [name, stop] of Object.entries(stops)) {
    const env = await opened([]);
    env.held.add('secureInputs');
    await env.tick();
    await stop(env);
    await env.answer('secureInputs', { items: [card('late')] });
    for (let i = 0; i < 3; i += 1) await env.tick();
    assert.deepEqual([env.secure.items, env.count('secureInputs')], [[], 2], name);
  }
  const env = await opened([]);
  env.held.add('secureInputs');
  await env.tick();
  await env.set({ topicId: 't2', topics: { ...env.state.topics, items: [topic('t2')] } });
  assert.deepEqual(env.calls.at(-1), ['secureInputs', 't2']);
  await env.answer('secureInputs', { items: [card('late')] });
  assert.deepEqual([env.secure.topicId, env.secure.items], ['t2', []]);
});

test('다시 보이면 바로 읽고, 숨긴 동안 보이던 카드는 남는다', async () => {
  const env = await opened([card('s1')]);
  await env.visible(false);
  assert.equal(env.secure.items.length, 1);
  const before = env.count('secureInputs');
  await env.visible(true);
  assert.equal(env.count('secureInputs'), before + 1);
});

test('로그아웃 뒤에 온 제출 결과는 흔적을 남기지 않는다', async () => {
  const env = await opened([card('s1')]);
  const sent = env.center.submit('s1', SECRET);
  await env.forget();
  await env.answer('submitSecure', apiError('network'));
  await sent;
  assert.deepEqual(env.secure, initialState().secure);
  assert.equal(env.count('secureInputs'), 1);
});

test('다른 주제의 헤드 전달이 진행 중이면 그 주제를 읽고, 끝나면 보는 헤드 주제로 돌아온다', async () => {
  const env = await opened([], { topics: { items: [topic('t1', 'head', 'DEPARTED')] } });
  await env.event('message.created', {
    topic_id: 'x1', message: { author_kind: 'user' }, deliveries: [{ id: 'd1', recipient_profile: 'head', state: 'queued' }],
  });
  assert.equal(env.secure.topicId, 'x1');
  // 다른 직원의 답과 조각은 읽는 주제를 바꾸지 않는다.
  await env.event('message.delta', { topic_id: 'x2', delivery_id: 'd2', author_profile: 'mira' });
  assert.equal(env.secure.topicId, 'x1');
  await env.event('message.completed', { topic_id: 'x1', delivery: { id: 'd1' }, message: { delivery_id: 'd1' } });
  assert.equal(env.secure.topicId, 't1');
});

test('두 헤드 주제가 함께 답하면 보고 있는 것을 읽는다', async () => {
  const env = await opened([], { topics: { items: [topic('t1'), topic('t2')] } });
  await env.event('message.activity', { topic_id: 't2', delivery_id: 'd2', author_profile: 'head' });
  assert.equal(env.secure.topicId, 't1');
  await env.set({ topicId: 't2' });
  assert.equal(env.secure.topicId, 't2');
});

test('끊긴 동안 끝난 전달은 다시 연결한 뒤 확인하고 놓는다', async () => {
  const env = await opened([], { projectId: 'other', topicId: 'o1', topics: { items: [topic('o1', 'other', 'DEPARTED')] } });
  assert.equal(env.secure.topicId, null);
  await env.event('message.delta', { topic_id: 'x1', delivery_id: 'd1', author_profile: 'head' });
  assert.equal(env.secure.topicId, 'x1');
  await env.live();
  await env.answer('topic', topic('x1', 'other', 'DEPARTED'));
  assert.equal(env.secure.topicId, null);
});

test('답이 끝나 읽기를 멈춰도 보고 있는 주제의 결과 안내는 남고, 떠나면 지운다', async () => {
  const env = await opened([card('s1')], { projectId: 'other', topicId: 'o1', topics: { items: [topic('o1', 'other')] } });
  await env.event('message.delta', { topic_id: 'o1', delivery_id: 'd1', author_profile: 'head' });
  assert.equal(env.secure.items.length, 1);
  env.center.submit('s1', '1');
  await env.event('message.completed', { topic_id: 'o1', delivery: { id: 'd1' }, message: { delivery_id: 'd1' } });
  await env.answer('submitSecure', { state: 'entered' });
  assert.deepEqual([env.secure.items, env.texts()], [[], [NOTICE.entered]]);
  await env.set({ topicId: 'o2' });
  assert.deepEqual(env.secure, initialState().secure);
});

test('만료된 카드는 빼고 안내한다. 새 요청이 오면 지난 안내를 지운다', async () => {
  const env = await opened([card('s1')]);
  env.clock += 300_000;
  await env.tick();
  assert.deepEqual([env.secure.items, env.texts()], [[], [NOTICE.expired]]);
  env.items = [card('s2', 'text', { expires: env.clock / 1000 + 60 })];
  await env.tick();
  assert.deepEqual([env.secure.items.map((item) => item.id), env.texts()], [['s2'], []]);
  env.clock += 61_000;
  await env.center.submit('s2', '1');
  assert.deepEqual([env.count('submitSecure'), env.texts()], [0, [NOTICE.expired]]);
});

test('목록을 읽지 못하면 보이던 카드를 두고, 같은 목록이면 상태를 바꾸지 않는다', async () => {
  const env = await opened([card('s1')]);
  const before = env.secure;
  await env.tick();
  assert.equal(env.secure, before);
  env.held.add('secureInputs');
  await env.tick();
  await env.answer('secureInputs', apiError('network'));
  assert.equal(env.secure, before);
});

test('모르는 방식과 모양이 틀린 항목은 버린다', async () => {
  const env = await opened([
    card('ok'), card('v', 'vault'), card('..'), card('n', 'text', { label: ' ' }), card('l', 'text', { label: '가'.repeat(81) }),
    card('c', 'text', { origin: 'a\u2028b' }), card('z', 'text', { expires: 0 }), null, card('i', 'text', { image: true }),
  ]);
  assert.deepEqual(env.secure.items.map((item) => [item.id, item.image]), [['ok', false], ['i', false]]);
  const listed = await opened([...example('secure-inputs-list').items, ...example('secure-inputs-list-auth').items]);
  assert.deepEqual(listed.secure.items.map((item) => item.mode), ['screen', 'picture', 'wait', 'wait']);
});

test('그림 숫자판은 온전한 열 개만 받고, 그림과 키 번호를 상태에 두지 않는다', async () => {
  const env = await opened([card('p1', 'picture')]);
  const body = example('secure-input-picture');
  const read = async (value) => { const found = env.center.picture('p1'); await env.answer('securePicture', value); return found; };
  const { keys } = await read(body);
  assert.deepEqual(keys.map((key) => key.slot).sort((a, b) => a - b), [0, 1, 2, 3, 4, 5, 6, 7, 8, 10]);
  assert.equal(JSON.stringify(env.state).includes(keys[0].id), false);
  assert.equal(JSON.stringify(env.state).includes(body.keys[0].png.slice(0, 40)), false);

  const [first, ...rest] = body.keys;
  env.decoded = 0;
  for (const bad of [rest, [first, first, ...rest.slice(1)], [{ ...first, row: 3, column: 0 }, ...rest], [{ ...first, id: 'x' }, ...rest],
    [{ ...first, png: 'AAAA' }, ...rest]]) assert.equal(await read({ keys: bad }), null);
  assert.equal(await read({ image: first.png }), null);
  assert.equal(await read(apiError('not_found', 'secure_input_not_found')), null);
  assert.equal(env.decoded < 10, true);

  const picks = [keys[9], keys[0], keys[0], keys[6], keys[5], keys[3]].map((key) => key.id);
  await env.center.submit('p1', picks.slice(1));
  assert.deepEqual([env.count('submitSecure'), env.texts()], [0, [NOTICE.incompleteKeys]]);
  env.center.submit('p1', picks);
  assert.equal(JSON.stringify(env.state).includes(picks[0]), false);
  await env.answer('submitSecure', { state: 'entered' });
  assert.deepEqual(env.calls.filter(([name]) => name === 'submitSecure'), [['submitSecure', 'p1', { keys: picks }]]);
  assert.deepEqual(env.texts(), [NOTICE.pressed]);
});

test('대기 카드의 그림은 있을 때만 읽고, 큰 그림과 보내는 중의 그림은 버린다', async () => {
  const env = await opened([card('w1', 'wait', { image: true }), card('w2', 'wait'), card('s1')]);
  for (const id of ['w2', 's1', 'none']) assert.equal(await env.center.picture(id), null);
  assert.equal(env.count('securePicture'), 0);
  let found = env.center.picture('w1');
  await env.answer('securePicture', example('secure-input-picture-image'));
  assert.equal((await found).image.width, 1);

  const wide = Buffer.from(example('secure-input-picture-image').image, 'base64');
  wide.writeUInt32BE(1025, 16);
  found = env.center.picture('w1');
  await env.answer('securePicture', { image: wide.toString('base64') });
  assert.equal(await found, null);

  found = env.center.picture('w1');
  env.center.cancel('w1');
  await env.answer('securePicture', example('secure-input-picture-image'));
  assert.equal(await found, null);
});

test('카드가 하나도 없는 주제의 초점 표시는 다 읽은 뒤에만 지운다', async () => {
  const focus = { focusPending: 't1', pendingInfo: { loaded: false, truncated: false } };
  const env = setup({ state: focus });
  env.held.add('secureInputs');
  await env.flush();
  await env.set({ pendingInfo: { loaded: true, truncated: false } });
  assert.deepEqual(env.cleared, [], '보안 입력 목록을 읽기 전');
  await env.answer('secureInputs', { items: [] });
  assert.deepEqual(env.cleared, ['t1']);

  const loaded = { ...focus, pendingInfo: { loaded: true, truncated: false } };
  const waits = await opened([], { ...loaded, pending: [{ id: 'p', topic_id: 'x', origin: { topic_id: 't1' } }] });
  assert.deepEqual(waits.cleared, [], '맡긴 주제의 허락이 있다');
  assert.deepEqual((await opened([card('s1')], loaded)).cleared, [], '보안 카드가 있다');
  // 고객 카드 대기만 있는 다른 프로젝트의 주제: 보안 입력 목록을 읽지 않는다.
  const customer = await opened([], { ...loaded, projectId: 'shop', topics: { items: [topic('t1', 'shop', 'HOLDING')] } });
  assert.deepEqual([customer.cleared, customer.count('secureInputs')], [['t1'], 0]);
});

test('값의 형식과 남은 시간', () => {
  for (const [value, mode, isValid] of [
    ['', 'text', false], ['가'.repeat(64), 'text', true], ['😀'.repeat(64), 'text', true], ['a'.repeat(65), 'text', false], ['a\tb', 'text', false],
    ['a\u2028', 'text', false], ['\ud800', 'text', false], ['012345678901', 'keypad', true], ['0123456789012', 'keypad', false], ['１', 'keypad', false],
    ['1\n', 'keypad', false], ['1', 'wait', false], ['1', 'picture', false],
  ]) assert.equal(isValidValue(value, mode), isValid, JSON.stringify([value, mode]));
  assert.equal(remainingText(NOW / 1000 + 299, NOW), '남은 시간 4:59');
  assert.equal(remainingText(NOW / 1000 + 4, NOW + 100), '남은 시간 0:04');
  assert.equal(remainingText(NOW / 1000, NOW), '만료됨');
  assert.equal(isExpired({ mode: 'screen', expires: 0 }, NOW), false);
  assert.equal(isExpired({ mode: 'text', expires: NOW / 1000 }, NOW), true);
});

test('옛 서버의 정상 카드도 맥과 웹에서 취소를 권하지 않고 입력값 보호를 안내한다', () => {
  const view = readFileSync(new URL('../../dashboard/webapp/js/views/secure.js', import.meta.url), 'utf8');
  const privacy = view.match(/privacy: '([^']+)'/)[1];
  assert.equal(readFileSync(MAC, 'utf8').includes(`privacyNote = "${privacy}"`), true);
  assert.doesNotMatch(privacy, /취소/);
  assert.match(privacy, /입력값을 AI에 전달하거나 대화에 저장하지 않습니다/);
  assert.match(privacy, /사이트 화면에는 값이 보일 수 있습니다/);
});

test('안내 문구는 맥 원본과 같다', () => {
  const source = readFileSync(MAC, 'utf8');
  const texts = Object.values(NOTICE);
  assert.equal(texts.length, 19);
  for (const text of texts) assert.equal(source.includes(`"${text}"`), true, text);
});
