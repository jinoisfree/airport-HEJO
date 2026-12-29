// 통화의 시작·주제·끝과 요금 관문. 맥 VoiceClientTests·VoiceCallLifecycleTests의 경우를 옮겼다.
// 서버 쪽 id와 오류 글에는 MARK를 심어 엔진으로 새면 보이게 한다. 마이크와 네트워크는 쓰지 않는다.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { ApiError, createApi } from '../../dashboard/webapp/js/api.js';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { createVoice, historyOf, voiceTopicTitle } from '../../dashboard/webapp/js/voice/call.js';
import { checkVoice, openVoiceSession, supportsVoice } from '../../dashboard/webapp/js/voice/gate.js';

const HEAD = 'MARK-head';
const PROJECT = 'MARK-project';
const MINUTE = 60 * 1000;
const DAY = 24 * 60 * MINUTE;

const settle = () => new Promise((resolve) => { setImmediate(resolve); });
const failure = (kind, code = null, status = 0) => new ApiError({ kind, code, status });

function hold() {
  let open;
  const promise = new Promise((resolve) => { open = resolve; });
  return { promise, open };
}

// ---- 요금 관문 ----

const SDP = 'v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\n';
const ANSWER = 'v=0\r\nanswer\r\n';
const headVoice = (values = {}) => ({
  profile: 'hana', ready: true, auth: 'subscription', model: null, voice: '', voices: [], instructions: '', restorable: false, ...values,
});
const sessionAnswer = (values = { protocol: 'frameless_bidi' }) => ({ ok: true, session: { id: 's' }, transport: { type: 'webrtc', sdp: ANSWER }, ...values });
const engineStatus = (engine) => ({ ok: true, auth: 'subscription', available: true, engines: { 'gpt-live': engine } });

/** 경로마다 답을 정한 서버와 실제 api.js. 기본값은 모든 관문을 통과한다. */
function gateway({ version = '1.0.6', voice = [200, headVoice()], status = [200, engineStatus({ auth: 'subscription', available: true })], session = [200, sessionAnswer()] } = {}) {
  const requests = [];
  const routes = {
    '/api/status': [200, { version, auth_required: true }],
    '/api/plugins/hejo_app/head/voice': voice,
    '/api/audio/voice-live/status': status,
    '/api/audio/voice-live/session': session,
  };
  const fetch = async (url, init) => {
    const { pathname, search } = new URL(url);
    requests.push({ path: pathname, search, body: init.body && JSON.parse(init.body) });
    const answer = routes[pathname];
    if (answer instanceof Error) throw answer;
    return new Response(JSON.stringify(answer[1]), { status: answer[0] });
  };
  const api = createApi({ fetch, base: 'http://127.0.0.1' });
  return {
    requests,
    audio: () => requests.filter((item) => item.path.startsWith('/api/audio/')),
    hasAskedSession: () => requests.some((item) => item.path.endsWith('/session')),
    open: (head = 'hana') => openVoiceSession({ api, head, sdp: SDP, history: [{ role: 'user', text: '안녕' }, { role: 'assistant', text: '네' }] }),
    check: (head = 'hana') => checkVoice({ api, head }),
  };
}

test('세 관문을 지나면 SDP를 그대로 돌려주고 두 Hermes 요청 모두 헤드 프로필을 싣는다', async () => {
  const server = gateway();
  assert.deepEqual(await server.open(), { ok: true, sdp: ANSWER, protocol: 'frameless_bidi' });
  assert.deepEqual(server.audio().map((item) => [item.path, item.search]), [
    ['/api/audio/voice-live/status', '?profile=hana'], ['/api/audio/voice-live/session', '?profile=hana'],
  ]);
  assert.deepEqual(server.audio()[1].body, {
    engine: 'gpt-live', sdp: SDP,
    history: [
      { type: 'message', role: 'user', content: [{ type: 'input_text', text: '안녕' }] },
      { type: 'message', role: 'assistant', content: [{ type: 'output_text', text: '네' }] },
    ],
  });
});

test('관문 1: 켜지 않았거나 헤드가 다르거나 확인할 수 없으면 Hermes 음성 경로를 부르지 않는다', async () => {
  const cases = [
    [[200, headVoice({ ready: false })], 'notEnabled'],
    [[200, headVoice({ ready: undefined })], 'costProtection'],
    [[200, headVoice({ ready: 'yes' })], 'costProtection'],
    [[200, headVoice({ profile: 'other' })], 'headChanged'],
    [[200, headVoice({ profile: undefined })], 'headChanged'],
    [[409, { error: { code: 'head_not_assigned', message: '없음' } }], 'headMissing'],
    [[404, { detail: 'Not Found' }], 'unsupported'],
    [[502, { error: { code: 'hermes_error', message: 'MARK' } }], 'failed'],
  ];
  for (const [voice, block] of cases) {
    const server = gateway({ voice });
    assert.equal((await server.open()).block, block);
    assert.deepEqual(server.audio(), []);
  }
  assert.equal((await gateway().open('')).block, 'headChanged', '빈 프로필은 보내지 않는다');
});

test('관문 2: ChatGPT 계정이 아니거나 준비되지 않았으면 세션 요청이 없다', async () => {
  const cases = [
    [{ auth: 'auto', available: true }, 'costProtection'], [{ auth: 'api_key', available: true }, 'costProtection'],
    [{ auth: 'nous', available: true }, 'costProtection'], [{ available: true }, 'costProtection'],
    [{ auth: null, available: true }, 'costProtection'], [{ auth: 3, available: true }, 'costProtection'],
    [{ auth: 'subscription', available: false }, 'signIn'], [{ auth: 'subscription' }, 'signIn'],
    [{ auth: 'subscription', available: 'yes' }, 'signIn'],
  ];
  for (const [engine, block] of cases) {
    const server = gateway({ status: [200, engineStatus(engine)] });
    assert.equal((await server.open()).block, block, JSON.stringify(engine));
    assert.equal(server.hasAskedSession(), false);
  }
  for (const body of [{ ok: true, available: true, auth: 'subscription' }, { ok: true, engines: {} }, { ok: true, engines: [] }]) {
    const server = gateway({ status: [200, body] });
    assert.equal((await server.open()).block, 'unsupported');
    assert.equal(server.hasAskedSession(), false);
  }
});

test('관문 3: 세션 답이 ChatGPT 계정 경로라고 확인되지 않으면 받은 SDP를 버린다', async () => {
  const bidi = { protocol: 'frameless_bidi' };
  for (const values of [
    {}, { protocol: 'live' }, { protocol: null }, { ...bidi, auth_fallback: { from: 'subscription', to: 'api_key' } },
    { ...bidi, auth_fallback: true }, { ...bidi, auth_fallback: false }, { ...bidi, release_id: 'r1' },
  ]) {
    const result = await gateway({ session: [200, sessionAnswer(values)] }).open();
    assert.deepEqual(result, { ok: false, block: 'costProtection' }, JSON.stringify(values));
  }
  const passed = await gateway({ session: [200, sessionAnswer({ ...bidi, auth_fallback: null, release_id: null })] }).open();
  assert.equal(passed.ok, true, '넘어간 표시가 null이면 넘어가지 않은 것이다');
});

test('Hermes가 낮거나 버전을 읽지 못하면 지원 안 함이다', async () => {
  for (const version of ['1.0.3', '0.9.9', 'v1.0.2', '', 'dev', null]) {
    const server = gateway({ version });
    assert.equal((await server.open()).block, 'unsupported', String(version));
    assert.deepEqual(server.audio(), []);
  }
  for (const version of ['1.0.4', 'v1.0.6', '1.1.0', '2.0.0', '1.0.10', '1.0.5+build']) assert.ok(supportsVoice(version), version);
});

test('세션을 열지 못한 이유를 가르고 서버의 글은 싣지 않는다', async () => {
  const cases = [
    [[502, { detail: 'GPT-Live: used up (429: limit). MARK Add an OpenAI API key' }], 'quota'],
    [[502, { detail: 'GPT-Live: OpenAI refused your ChatGPT sign-in for voice (401: expired).' }], 'signIn'],
    [[502, { detail: 'GPT-Live: could not reach ChatGPT' }], 'failed'],
    [[502, { detail: { kind: 'api_key_rejected', message: 'x' } }], 'failed'],
    [[503, { detail: 'GPT-Live needs a credential' }], 'signIn'],
    [[404, { detail: 'Not Found' }], 'unsupported'],
    [[404, { detail: 'Plugin not found' }], 'failed'],
    [[200, { ok: true, protocol: 'frameless_bidi' }], 'failed'],
    [new TypeError('MARK'), 'failed'],
  ];
  for (const [session, block] of cases) assert.deepEqual(await gateway({ session }).open(), { ok: false, block });
});

test('로그인 만료는 관문이 삼키지 않는다', async () => {
  for (const values of [{ voice: [401, {}] }, { status: [401, {}] }, { session: [401, {}] }]) {
    await assert.rejects(gateway(values).open(), (error) => error.kind === 'unauthorized');
  }
});

// ---- 통화 ----

/** 시험이 직접 움직이는 시계. 그 사이 울릴 타이머를 차례로 부른다. */
function createClock() {
  let time = Date.parse('2026-12-22T03:00:00Z');
  let lastId = 0;
  const waiting = new Map();
  const clock = {
    now: () => time,
    timers: {
      set(run, ms) { waiting.set(lastId += 1, { at: time + ms, run }); return lastId; },
      clear(id) { waiting.delete(id); },
    },
    count: () => waiting.size,
    async advance(ms) {
      const until = time + ms;
      for (;;) {
        await settle();
        const [due] = [...waiting].filter(([, timer]) => timer.at <= until).sort((a, b) => a[1].at - b[1].at || a[0] - b[0]);
        if (!due) break;
        waiting.delete(due[0]);
        time = Math.max(time, due[1].at);
        due[1].run();
      }
      time = until;
      await settle();
    },
    /** 화면이 얼어 있던 만큼 타이머가 늦게 울린다. */
    freeze(ms) {
      time += ms;
      return clock.advance(0);
    },
  };
  return clock;
}

function createStore() {
  let state = initialState();
  const listeners = new Set();
  let isWaiting = false;
  return {
    get: () => state,
    subscribe(fn) { listeners.add(fn); return () => listeners.delete(fn); },
    update(fn) {
      const next = fn(state);
      if (next === state) return;
      state = next;
      if (isWaiting) return;
      isWaiting = true;
      queueMicrotask(() => { isWaiting = false; for (const fn of listeners) fn(state); });
    },
  };
}

const topic = (id, values = {}) => ({
  id, project_id: PROJECT, title: '음성대화 12월 22일', flight_no: 1, status: 'DEPARTED', archived: false, pending_count: 0,
  created_at: '2026-12-22T02:00:00Z', ...values,
});

function setup({ head = { state: 'ready', profile: HEAD, projectId: PROJECT } } = {}) {
  const clock = createClock();
  const store = createStore();
  const title = voiceTopicTitle(new Date(clock.now()));
  const listeners = { event: [], live: [], forget: [], beforeLogout: [] };
  const target = () => {
    const events = new EventTarget();
    return { addEventListener: events.addEventListener.bind(events), dispatch: (type) => events.dispatchEvent(new Event(type)) };
  };
  /** 화면 켜 두기. held는 지금 잡고 있는 수다. */
  const screen = { asked: [], held: 0, allow: async () => {} };
  const wakeLock = {
    async request(type) {
      screen.asked.push(type);
      await screen.allow();
      screen.held += 1;
      return { async release() { screen.held -= 1; } };
    },
  };
  const page = { ...target(), isSecureContext: true, document: { ...target(), visibilityState: 'visible' }, navigator: { wakeLock } };
  let ids = 0;

  const env = {
    clock, store, page, title, screen,
    log: [], sent: [], created: [], toasts: [], selected: [], engines: [], asked: [],
    head, topics: [], messages: [],
    fail: {},      // 부르는 이름 → 던질 오류들
    holds: {},     // 부르는 이름 → 붙잡는 문
    voice: { profile: HEAD, ready: true, auth: 'subscription' },
    engineStatus: { auth: 'subscription', available: true },
    answer: sessionAnswer(),
    count: (name) => env.log.filter((item) => item === name).length,
    state: () => store.get().voice,
    set: (values) => store.update((state) => ({ ...state, ...values })),
  };

  /** 부른 순서를 적고, 붙잡거나 실패시킨다. */
  const route = (name, run) => async (...args) => {
    env.log.push(name);
    await env.holds[name]?.promise;
    const error = env.fail[name]?.shift();
    if (error) throw error;
    return run(...args);
  };
  const api = {
    headVoice: route('headVoice', () => env.voice),
    enableHeadVoice: route('enable', () => (env.voice = { ...env.voice, ready: true, auth: 'subscription' })),
    status: route('status', () => ({ version: '1.0.6' })),
    voiceStatus: route('voiceStatus', (profile) => { env.asked.push(profile); return { engines: { 'gpt-live': env.engineStatus } }; }),
    voiceSession: route('voiceSession', (profile, body) => { env.asked.push(profile); env.sessionBody = body; return env.answer; }),
    topics: route('topics', (projectId, { after }) => {
      assert.equal(projectId, PROJECT);
      const at = Number(after ?? 0);
      const pages = Array.isArray(env.topics[0]) ? env.topics : [env.topics];
      return { items: pages[at], page: { limit: 30, before: null, after: at + 1 < pages.length ? String(at + 1) : null } };
    }),
    createTopic: route('createTopic', (projectId, body) => {
      env.created.push([projectId, body]);
      const made = topic(`MARK-topic-${env.created.length}`, { title: body.title });
      if (!Array.isArray(env.topics[0])) env.topics = [made, ...env.topics];
      return made;
    }),
    messages: route('messages', () => ({ items: env.messages, page: {} })),
    send: route('send', (topicId, body) => {
      env.sent.push({ topicId, ...body });
      return { message: {}, deliveries: [{ id: `MARK-dlv-${env.sent.length}`, recipient_profile: HEAD, state: 'queued', reply_message_id: null }] };
    }),
    interrupt: route('interrupt', () => ({})),
  };
  const on = (name) => (fn) => { listeners[name].push(fn); return () => {}; };
  const session = {
    async request(call) {
      const { epoch } = store.get();
      const result = { ok: false, stale: false, value: null, error: null };
      try {
        result.value = await call();
        result.ok = true;
      } catch (error) {
        assert.ok(error instanceof ApiError, String(error?.stack));
        result.error = { kind: error.kind, code: error.code };
        if (error.kind === 'unauthorized') env.set({ expired: true });
      }
      result.stale = store.get().epoch !== epoch;
      return result;
    },
    refreshHead: route('refreshHead', () => { env.set({ head: env.head }); return env.head; }),
    noteDeliveries() {},
    selectTopic: (id) => env.selected.push(id),
    onEvent: on('event'), onLive: on('live'), onForget: on('forget'), onBeforeLogout: on('beforeLogout'),
  };

  const createVoiceEngine = ({ post, window }) => {
    assert.equal(window, page);
    const engine = {
      commands: [], replies: [], started: null, isMicOpen: false, stops: 0,
      prime() { engine.isMicOpen = true; },
      start(options) { engine.started = options; },
      send(command) { engine.commands.push(command); },
      async stop() { engine.stops += 1; engine.isMicOpen = false; },
      async post(message) {
        const reply = await post(message);
        engine.replies.push(reply);
        return reply;
      },
      sent: (type) => engine.commands.filter((item) => item.type === type),
    };
    env.engines.push(engine);
    return engine;
  };
  env.loadEngine = async () => ({ createVoiceEngine });

  env.set({ phase: 'ready', stream: 'live', head });
  env.call = createVoice({
    api, store, session, window: page, now: clock.now, timers: clock.timers,
    ui: { toast: (text, options) => env.toasts.push([text, options]) },
    loadEngine: () => env.loadEngine(),
    newId: () => String(ids += 1),
  });
  Object.defineProperty(env, 'engine', { get: () => env.engines.at(-1) });
  env.emit = (type, data) => listeners.event.forEach((fn) => fn({ type, data }));
  env.live = () => listeners.live.forEach((fn) => fn());
  env.beforeLogout = () => listeners.beforeLogout.forEach((fn) => fn());
  env.forget = () => {
    store.update((state) => ({ ...initialState(), phase: 'login', epoch: state.epoch + 1 }));
    listeners.forget.forEach((fn) => fn());
  };
  env.prepare = async () => { env.call.prepare(); await settle(); };
  env.begin = async () => { env.call.start(); await settle(); };
  env.say = (name, deep = false) => env.engine.post({ type: 'phase', name, deep });
  env.askSession = () => env.engine.post({ type: 'session', sdp: 'v=0 offer', history: env.engine.started.history });
  env.connect = async () => {
    await env.begin();
    assert.ok(env.engine?.started, '엔진이 시작돼야 한다');
    await env.askSession();
    await env.say('listening');
    assert.ok(['listening', 'asking'].includes(env.state().phase), env.state().phase);
  };
  env.delegate = (prompt = '오늘 일정 알려줘', { route: way = 'fast', action = 'new' } = {}) =>
    env.engine.post({ type: 'delegate', prompt, context: '사용자: 안녕', route: way, action });
  env.finishReply = (deliveryId, text = '끝') => env.emit('message.completed', {
    topic_id: 'MARK-topic-1',
    message: { id: `MARK-${deliveryId}`, author_kind: 'agent', author_profile: HEAD, delivery_id: deliveryId, text, state: 'completed' },
    delivery: { id: deliveryId, recipient_profile: HEAD, state: 'done' },
  });
  return env;
}

/** 끝난 통화의 모습. 마이크가 닫혀 있고 이유가 남는다. */
function assertEnded(env, reason, { phase = 'idle', failure: why = null } = {}) {
  const state = env.state();
  assert.deepEqual([state.phase, state.failure], [phase, why]);
  assert.equal(state.ended?.reason, reason);
  assert.equal(state.ended.topicId, 'MARK-topic-1');
  assert.deepEqual([state.startedAt, state.caption, state.muted, state.deepNext, state.deep], [null, null, false, false, false]);
  assert.ok(env.engine.stops > 0 && !env.engine.isMicOpen);
}

const pending = (id, values = {}) => ({ id, kind: 'approval', project_id: PROJECT, topic_id: 'MARK-topic-1', profile: HEAD, ...values });

// ---- 시작 ----

test('미리 준비했으면 누른 처리 안에서 바로 마이크를 연다', async () => {
  const env = setup();
  await env.prepare();
  assert.deepEqual(env.log, ['headVoice', 'status', 'voiceStatus'], '준비는 읽기만 한다');
  assert.equal(env.state().phase, 'idle');
  env.call.start();
  assert.equal(env.engines.length, 1);
  assert.ok(env.engine.isMicOpen);
  assert.equal(env.state().phase, 'connecting');
  assert.equal(env.engine.started, null, '관문을 지나기 전에는 연결을 시작하지 않는다');
  env.call.start();
  assert.equal(env.engines.length, 1, '두 번 눌러도 통화는 하나다');
});

test('헤드가 바뀌었다는 소식보다 먼저 준비해도 확인한 것이 지워지지 않는다', async () => {
  const env = setup();
  await env.prepare();
  const next = { state: 'ready', profile: 'MARK-next', projectId: PROJECT };
  env.voice = { ...env.voice, profile: 'MARK-next' };
  env.set({ head: next });
  env.call.prepare(); // 저장소의 알림은 아직 가지 않았다.
  await settle();
  assert.equal(env.state().settings.profile, 'MARK-next');
  env.call.start();
  assert.ok(env.engine?.isMicOpen);
});

test('준비하지 못했거나 켜지 않았으면 확인한 뒤에야 마이크를 연다', async () => {
  const cold = setup();
  cold.holds.status = hold();
  await cold.begin();
  assert.equal(cold.engines.length, 0);
  cold.holds.status.open();
  await settle();
  assert.ok(cold.engine.isMicOpen && cold.engine.started);

  const off = setup();
  off.voice = { profile: HEAD, ready: false, auth: 'api_key' };
  await off.prepare();
  assert.equal(off.state().settings.auth, 'api_key');
  await off.begin();
  assert.deepEqual([off.state().phase, off.state().need], ['needsSetup', 'enable']);
  assert.equal(off.engines.length, 0);
});

test('엔진을 받지 못하면 실패로 알리고, 다시 누르면 다시 받는다', async () => {
  const env = setup();
  const { loadEngine } = env;
  env.loadEngine = async () => { throw new TypeError('MARK'); };
  await env.prepare();
  await env.begin();
  assert.deepEqual([env.state().phase, env.state().failure], ['failed', 'startFailed']);
  env.loadEngine = loadEngine;
  await env.connect();
});

test('헤드를 모르거나 없으면 통화를 걸지 않고 헤드를 다시 읽는다', async () => {
  const missing = { state: 'missing', profile: null, projectId: null };
  const env = setup({ head: missing });
  await env.begin();
  assert.deepEqual([env.state().phase, env.state().need], ['needsSetup', 'headMissing']);
  assert.deepEqual(env.log, ['refreshHead']);
  env.call.dismiss();
  assert.equal(env.state().phase, 'idle');
  await env.begin();
  env.head = { state: 'ready', profile: HEAD, projectId: PROJECT };
  await env.begin();
  assert.deepEqual([env.state().phase, env.state().need], ['idle', null], '헤드가 정해지면 안내가 사라진다');
  await env.connect();

  const loading = setup({ head: { state: 'loading', profile: null, projectId: null } });
  loading.head = missing;
  loading.call.start();
  assert.deepEqual([loading.state().phase, loading.state().failure], ['failed', 'startFailed']);

  const old = setup({ head: { state: 'ready', profile: HEAD, projectId: null } });
  await old.begin();
  assert.deepEqual([old.state().need, old.log], ['unsupported', []]);
});

test('HTTPS가 아니면 이유를 안내하고 아무것도 요청하지 않는다', async () => {
  const env = setup();
  env.page.isSecureContext = false;
  await env.begin();
  assert.equal(env.state().phase, 'idle');
  assert.match(env.toasts[0][0], /HTTPS/);
  assert.deepEqual(env.log, []);
});

test('시작 전 관문 결과가 화면 상태가 되고, 미리 연 마이크는 닫힌다', async () => {
  const cases = [
    [(env) => { env.engineStatus = null; }, 'needsSetup', 'unsupported', null],
    [(env) => { env.engineStatus = { auth: 'subscription', available: false }; }, 'needsSetup', 'signIn', null],
    [(env) => { env.engineStatus = { auth: 'api_key', available: true }; }, 'failed', null, 'costProtection'],
    [(env) => { env.voice = { ...env.voice, ready: false }; }, 'needsSetup', 'enable', null],
    [(env) => { env.voice = { profile: HEAD }; }, 'failed', null, 'costProtection'],
    [(env) => { env.voice = { ...env.voice, profile: 'MARK-other' }; }, 'failed', null, 'startFailed'],
    [(env) => { env.fail.headVoice = [failure('conflict', 'head_not_assigned')]; }, 'needsSetup', 'headMissing', null],
    [(env) => { env.fail.headVoice = [failure('network', 'timeout')]; }, 'failed', null, 'startFailed'],
  ];
  for (const [change, phase, need, why] of cases) {
    const env = setup();
    await env.prepare();
    change(env);
    await env.begin();
    assert.deepEqual([env.state().phase, env.state().need, env.state().failure], [phase, need, why]);
    assert.ok(env.engine.stops > 0 && !env.engine.isMicOpen && env.engine.started === null);
    assert.equal(env.screen.held, 0);
    assert.deepEqual([env.created, env.count('enable'), env.count('voiceSession')], [[], 0, 0]);
    assert.equal(env.state().ended, null);
    await env.clock.advance(60 * MINUTE);
    assert.equal(env.engines.length, 1, '스스로 다시 걸지 않는다');
  }
});

test('켜기 전에는 읽기만 하고, 켜기를 누르면 한 번 켠 뒤 통화를 시작한다', async () => {
  const env = setup();
  env.voice = { profile: HEAD, ready: false, auth: 'api_key' };
  env.call.enable();
  assert.equal(env.count('enable'), 0, '안내를 보기 전에는 켜지 않는다');
  await env.begin();
  assert.deepEqual([env.state().need, env.state().settings.auth], ['enable', 'api_key']);
  assert.equal(env.count('enable'), 0);
  env.call.enable();
  env.call.enable();
  env.call.start();
  assert.equal(env.state().enabling, true);
  await settle();
  assert.equal(env.state().enabling, false);
  assert.equal(env.state().settings.ready, true);
  assert.equal(env.count('enable'), 1);
  assert.ok(env.engine.started);
});

test('켜는 사이 안내를 닫거나 헤드가 바뀌면 마이크를 열지 않는다', async () => {
  for (const change of [(env) => env.call.dismiss(), (env) => env.set({ head: { state: 'ready', profile: 'MARK-other', projectId: PROJECT } })]) {
    const env = setup();
    env.voice = { profile: HEAD, ready: false, auth: 'auto' };
    await env.begin();
    env.holds.enable = hold();
    env.call.enable();
    await settle();
    change(env);
    env.holds.enable.open();
    await settle();
    assert.deepEqual([env.state().phase, env.state().enabling, env.engines.length], ['idle', false, 0]);
  }
});

test('켜지 못하면 이유를 보인다', async () => {
  const env = setup();
  env.voice = { profile: HEAD, ready: false, auth: 'auto' };
  await env.begin();
  env.fail.enable = [failure('server', 'hermes_error', 502)];
  env.call.enable();
  await settle();
  assert.deepEqual([env.state().phase, env.state().failure, env.state().enabling], ['failed', 'startFailed', false]);
});

test('연결되면 듣는 상태가 되고 통화마다 엔진을 새로 만든다', async () => {
  const env = setup();
  await env.connect();
  assert.deepEqual(env.engine.started, { greeting: true, history: [] });
  assert.deepEqual([env.state().topicId, env.state().startedAt], ['MARK-topic-1', env.clock.now()]);
  assert.deepEqual(env.engine.replies[0], { ok: true, protocol: 'frameless_bidi', transport: { type: 'answer', sdp: ANSWER } });
  assert.deepEqual(new Set(env.asked), new Set([HEAD]), '두 음성 요청 모두 헤드 프로필을 싣는다');
  await env.say('thinking', true);
  assert.deepEqual([env.state().phase, env.state().deep], ['thinking', true]);
  await env.say('speaking');
  assert.deepEqual([env.state().phase, env.state().deep], ['speaking', false]);
  await env.say('모르는 것');
  assert.equal(env.state().phase, 'speaking');
  env.call.hangUp();
  await env.connect();
  assert.equal(env.engines.length, 2);
  assert.deepEqual(env.engines.map((item) => item.isMicOpen), [false, true]);
});

test('엔진이 알린 실패 코드를 화면 상태로 바꾼다', async () => {
  for (const [code, phase, need, why] of [
    ['microphone_denied', 'needsSetup', 'microphoneDenied', null], ['microphone_timeout', 'failed', null, 'microphoneTimeout'],
    ['connection_lost', 'failed', null, 'connectionLost'], ['start_failed', 'failed', null, 'startFailed'],
  ]) {
    const env = setup();
    await env.begin();
    await env.engine.post({ type: 'ended', reason: 'error', code });
    assert.deepEqual([env.state().phase, env.state().need, env.state().failure, env.state().ended], [phase, need, why, null]);
    assert.equal(env.engine.isMicOpen, false);
  }
});

test('여는 도중 끊으면 어느 단계에서든 마이크가 남지 않고 늦은 응답은 버려진다', async () => {
  for (const name of ['headVoice', 'voiceStatus', 'topics', 'createTopic', 'messages']) {
    const env = setup();
    await env.prepare();
    if (name === 'messages') env.topics = [topic('MARK-topic-1', { title: env.title })];
    env.holds[name] = hold();
    await env.begin();
    assert.ok(env.engine.isMicOpen, name);
    env.call.hangUp();
    assert.deepEqual([env.state().phase, env.engine.isMicOpen], ['idle', false], name);
    const { voice: before } = env.store.get();
    env.holds[name].open();
    env.holds = {};
    await settle();
    assert.equal(env.engine.started, null, name);
    assert.equal(env.store.get().voice, before, `${name}: 늦은 응답이 상태를 바꾸지 않는다`);
    assert.equal(env.clock.count(), 0, '타이머가 남지 않는다');
    if (name === 'topics') assert.equal(env.created.length, 0, '끊은 뒤에 주제를 만들지 않는다');
    await env.connect();
    assert.equal(env.engines.length, 2);
  }
});

test('세션을 여는 사이 끊으면 받은 답을 넘기지 않는다', async () => {
  const env = setup();
  env.holds.voiceSession = hold();
  await env.begin();
  const asked = env.askSession();
  await settle();
  env.call.hangUp();
  env.holds.voiceSession.open();
  assert.deepEqual(await asked, { ok: false, code: 'ended' });
  assert.equal(env.state().phase, 'idle');
});

test('세션 관문이 막으면 엔진에 SDP가 가지 않고 스스로 다시 시도하지 않는다', async () => {
  const cases = [
    [(env) => { env.fail.voiceSession = [failure('rate_limited', 'voice_quota', 502)]; }, 'failed', null, 'quota', 'quota'],
    [(env) => { env.answer = sessionAnswer({ protocol: 'live' }); }, 'failed', null, 'costProtection', 'cost_protection'],
    [(env) => { env.answer = sessionAnswer({ protocol: 'frameless_bidi', release_id: 'MARK' }); }, 'failed', null, 'costProtection', 'cost_protection'],
    [(env) => { env.engineStatus = { auth: 'nous', available: true }; }, 'failed', null, 'costProtection', 'cost_protection'],
    [(env) => { env.fail.voiceSession = [failure('server', 'voice_sign_in', 503)]; }, 'needsSetup', 'signIn', null, 'sign_in'],
    [(env) => { env.voice = { ...env.voice, ready: false }; }, 'needsSetup', 'enable', null, 'not_enabled'],
    [(env) => { env.fail.voiceSession = [failure('network', 'timeout')]; }, 'failed', null, 'startFailed', 'start_failed'],
  ];
  for (const [change, phase, need, why, code] of cases) {
    const env = setup();
    await env.begin();
    change(env);
    assert.deepEqual(await env.askSession(), { ok: false, code });
    assert.deepEqual([env.state().phase, env.state().need, env.state().failure], [phase, need, why]);
    assert.equal(env.engine.isMicOpen, false);
    assert.deepEqual(await env.askSession(), { ok: false, code: 'ended' });
    await env.engine.post({ type: 'ended', reason: 'error', code });
    const before = env.log.length;
    await env.clock.advance(60 * MINUTE);
    assert.deepEqual([env.state().phase, env.engines.length, env.log.length], [phase, 1, before]);
  }
});

// ---- 음성 주제 ----

test('제목은 날마다 하나다', () => {
  assert.equal(voiceTopicTitle(new Date(2026, 11, 22, 9)), '음성대화 12월 22일');
  assert.equal(voiceTopicTitle(new Date(2027, 0, 3)), '음성대화 1월 3일');
});

test('오늘의 주제가 있으면 이어 쓰고 최근 글을 넘긴다. 없으면 만든다', async () => {
  const env = setup();
  await env.connect();
  assert.deepEqual(env.created, [[PROJECT, { title: env.title }]]);
  assert.equal(env.count('messages'), 0);
  env.call.hangUp();

  env.topics = [topic('MARK-typed', { title: '다른 일' }), topic('MARK-topic-1', { title: env.title })];
  env.messages = [
    { seq: 3, author_kind: 'agent', author_profile: HEAD, text: '쓰다 만 글', state: 'cancelled' },
    { seq: 2, author_kind: 'agent', author_profile: HEAD, text: '반가워요', state: 'completed' },
    { seq: 1, author_kind: 'user', author_profile: null, text: ' 안녕 ', state: 'completed' },
  ];
  await env.connect();
  assert.equal(env.created.length, 1);
  assert.deepEqual(env.engine.started.history, [{ role: 'user', text: '안녕' }, { role: 'assistant', text: '반가워요' }]);
  assert.equal(env.sessionBody.history.length, 2);
});

test('오늘의 음성 주제와 동명인 시크릿 글은 읽지 않고 새 일반 주제로 통화한다', async () => {
  const env = setup();
  env.topics = [topic('MARK-secret', { title: env.title, secret: true })];
  env.messages = [
    { seq: 1, author_kind: 'user', text: '시크릿 글', state: 'completed' },
    { seq: 2, author_kind: 'agent', author_profile: HEAD, text: '시크릿 답', state: 'completed' },
  ];
  await env.connect();
  assert.deepEqual([env.count('messages'), env.sessionBody.history, env.created], [0, [], [[PROJECT, { title: env.title }]]]);
});

test('동명 시크릿만 있는 페이지를 지나 다음 페이지의 일반 음성 주제를 이어 쓴다', async () => {
  const env = setup();
  env.topics = [[topic('MARK-secret', { title: env.title, secret: true })], [topic('MARK-public', { title: env.title })]];
  await env.connect();
  assert.deepEqual([env.state().topicId, env.created.length, env.count('topics')], ['MARK-public', 0, 2]);
});

test('넘기는 최근 글은 헤드와 사용자의 것 12개, 하나에 800자까지다', () => {
  const messages = Array.from({ length: 20 }, (_, index) => ({ seq: index + 1, author_kind: 'user', author_profile: null, text: `글 ${index + 1}`, state: 'completed' }));
  messages.push({ seq: 21, author_kind: 'agent', author_profile: 'MARK-other', text: '남의 글', state: 'completed' });
  messages.push({ seq: 22, author_kind: 'agent', author_profile: HEAD, text: '가'.repeat(900), state: 'completed' });
  const history = historyOf(messages, HEAD);
  assert.equal(history.length, 12);
  assert.equal(history[0].text, '글 10');
  assert.equal(history.at(-1).text.length, 800);
});

test('뒤쪽 페이지까지 찾되 지난해의 같은 이름은 쓰지 않는다', async () => {
  const env = setup();
  const recent = Array.from({ length: 30 }, (_, index) => topic(`MARK-n${index}`, { title: '다른 일' }));
  env.topics = [recent, [topic('MARK-topic-9', { title: env.title })]];
  await env.connect();
  assert.deepEqual([env.state().topicId, env.created.length, env.count('topics')], ['MARK-topic-9', 0, 2]);

  const old = setup();
  const lastYear = new Date(old.clock.now() - 365 * DAY).toISOString();
  old.topics = [[topic('MARK-old', { title: old.title, created_at: lastYear })], [topic('MARK-older', { title: old.title, created_at: lastYear })]];
  await old.connect();
  assert.deepEqual([old.created.length, old.count('topics')], [1, 1], '오래된 것이 나오면 그만 읽는다');
});

test('주제가 있는지 확인하지 못하면 새로 만들지 않는다', async () => {
  const env = setup();
  env.fail.topics = [failure('network', 'timeout')];
  await env.begin();
  assert.deepEqual([env.state().phase, env.state().failure, env.created.length], ['failed', 'startFailed', 0]);
});

test('만든 결과를 모르고 끝나면 다음 통화가 그 주제를 찾아 쓴다', async () => {
  const env = setup();
  env.fail.createTopic = [failure('network', 'timeout')];
  await env.begin();
  assert.deepEqual([env.state().phase, env.state().failure], ['failed', 'startFailed']);
  env.topics = [topic('MARK-late', { title: env.title })];
  await env.connect();
  assert.deepEqual([env.state().topicId, env.count('createTopic')], ['MARK-late', 1]);
});

test('만드는 중에 끊고 다시 걸어도 주제는 하나다', async () => {
  const env = setup();
  env.holds.createTopic = hold();
  await env.begin();
  env.call.hangUp();
  await env.begin();
  env.holds.createTopic.open();
  await settle();
  assert.deepEqual([env.count('createTopic'), env.state().topicId], [1, 'MARK-topic-1']);
  assert.ok(env.engine.started);
});

// ---- 끝나는 이유 ----

test('끊기와 말로 끊기, 통화 시간', async () => {
  const env = setup();
  await env.connect();
  await env.engine.post({ type: 'caption', role: 'user', text: '안녕', final: false });
  assert.deepEqual(env.state().caption, { role: 'user', text: '안녕', final: false });
  await env.clock.advance(12_000);
  env.call.hangUp();
  assertEnded(env, 'user');
  assert.deepEqual([env.state().ended.duration, env.state().ended.endedAt], [12_000, env.clock.now()]);
  await env.connect();
  await env.engine.post({ type: 'ended', reason: 'voice' });
  assertEnded(env, 'spoken');
});

test('화면이 숨거나 페이지가 닫히면 그 자리에서 끝낸다', async () => {
  const env = setup();
  await env.connect();
  env.page.document.dispatch('visibilitychange');
  assert.equal(env.state().phase, 'listening', '다시 보인 것은 끝낼 일이 아니다');
  env.page.document.visibilityState = 'hidden';
  env.page.document.dispatch('visibilitychange');
  assertEnded(env, 'screenLocked');
  env.page.document.visibilityState = 'visible';
  await env.connect();
  env.page.dispatch('pagehide');
  assertEnded(env, 'appQuit');
});

test('숨었다는 소식 없이 화면이 얼었다 돌아와도 끝낸다', async () => {
  const env = setup();
  await env.connect();
  await env.clock.freeze(10 * MINUTE);
  assertEnded(env, 'screenLocked');
});

test('헤드가 바뀌거나 해제되면 30초 안에 끝낸다', async () => {
  for (const head of [{ state: 'ready', profile: 'MARK-other', projectId: PROJECT }, { state: 'missing', profile: null, projectId: null }]) {
    const env = setup();
    await env.connect();
    await env.clock.advance(29_000);
    env.head = head;
    assert.equal(env.state().phase, 'listening');
    await env.clock.advance(1000);
    assertEnded(env, 'headChanged');
    assert.equal(env.state().settings, null);
  }
});

test('헤드를 읽지 못한 것은 바뀐 것이 아니다', async () => {
  const env = setup();
  await env.connect();
  env.head = { state: 'error', profile: null, projectId: null };
  await env.clock.advance(2 * MINUTE);
  assert.equal(env.state().phase, 'listening');
  assert.ok(env.count('refreshHead') >= 4);
});

test('말을 넘기기 직전에 헤드를 확인해, 바뀌었으면 보내지 않고 끝낸다', async () => {
  const env = setup();
  await env.connect();
  env.head = { state: 'ready', profile: 'MARK-other', projectId: PROJECT };
  assert.deepEqual(await env.delegate(), { error: 'ended' });
  assert.deepEqual(env.sent, []);
  assertEnded(env, 'headChanged');
});

test('여는 도중 헤드가 바뀌어도 끝낸다', async () => {
  const env = setup();
  await env.prepare();
  env.holds.topics = hold();
  await env.begin();
  env.set({ head: { state: 'ready', profile: 'MARK-other', projectId: PROJECT } });
  await settle();
  env.holds.topics.open();
  await settle();
  assert.deepEqual([env.state().phase, env.engine.isMicOpen, env.engine.started, env.created.length], ['idle', false, null, 0]);
});

test('맥에서 음성대화를 끄면 끝낸다. 확인하지 못한 것은 끈 것이 아니다', async () => {
  const env = setup();
  await env.connect();
  env.fail.headVoice = [failure('server', 'hermes_error', 502)];
  await env.clock.advance(30_000);
  assert.equal(env.state().phase, 'listening');
  env.voice = { ...env.voice, ready: false };
  await env.clock.advance(30_000);
  assertEnded(env, 'turnedOff');
  await env.begin();
  assert.equal(env.engines.length, 1, '다시 걸어도 켜기 전에는 마이크를 열지 않는다');
  assert.equal(env.state().need, 'enable');
});

test('연결된 뒤 끊기면 이유가 남고 스스로 다시 걸지 않는다', async () => {
  const env = setup();
  await env.connect();
  await env.engine.post({ type: 'ended', reason: 'error', code: 'start_failed' });
  assertEnded(env, 'connectionLost', { phase: 'failed', failure: 'connectionLost' });
  await env.clock.advance(10 * MINUTE);
  assert.equal(env.engines.length, 1);
  await env.connect();
  assert.deepEqual([env.engines.length, env.state().failure], [2, null]);
});

test('이벤트 연결이 30초 안에 돌아오면 이어 가고, 아니면 끊는다', async () => {
  const env = setup();
  await env.connect();
  env.set({ stream: 'reconnecting' });
  await env.clock.advance(20_000);
  env.set({ stream: 'live' });
  await env.clock.advance(20_000);
  assert.equal(env.state().phase, 'listening');
  env.set({ stream: 'reconnecting' });
  await env.clock.advance(15_000);
  env.set({ stream: 'connecting' });
  await env.clock.advance(15_000);
  assertEnded(env, 'connectionLost', { phase: 'failed', failure: 'connectionLost' });
});

test('로그인이 만료되면 바로 끝낸다', async () => {
  const env = setup();
  await env.connect();
  env.fail.send = [failure('unauthorized', null, 401)];
  await env.delegate();
  await settle();
  assertEnded(env, 'connectionLost', { phase: 'failed', failure: 'connectionLost' });
});

test('로그아웃하면 마이크를 닫고 기록과 늦은 응답을 남기지 않는다', async () => {
  const env = setup();
  await env.connect();
  env.beforeLogout();
  assert.equal(env.engine.isMicOpen, false, '쿠키를 지우기 전에 이미 닫힌다');
  await env.connect();
  env.holds.send = hold();
  const asked = env.delegate();
  await settle();
  env.forget();
  assert.deepEqual(env.state(), initialState().voice);
  assert.equal(env.engine.isMicOpen, false);
  env.holds.send.open();
  await asked;
  await env.clock.advance(10 * MINUTE);
  assert.deepEqual(env.state(), initialState().voice);
  assert.equal(env.clock.count(), 0);

  const opening = setup();
  await opening.prepare();
  opening.holds.createTopic = hold();
  await opening.begin();
  opening.forget();
  opening.holds.createTopic.open();
  await settle();
  assert.deepEqual(opening.state(), initialState().voice);
  assert.deepEqual([opening.engine.isMicOpen, opening.engine.started], [false, null]);
});

// ---- 화면 켜 두기와 뒤처리 ----

test('통화하는 동안만 화면을 켜 두고, 어떤 이유로 끝나도 놓는다', async () => {
  const other = { state: 'ready', profile: 'MARK-other', projectId: PROJECT };
  const cases = {
    user: (env) => env.call.hangUp(),
    spoken: (env) => env.engine.post({ type: 'ended', reason: 'voice' }),
    idle: (env) => env.clock.advance(3 * MINUTE),
    screenLocked(env) {
      env.page.document.visibilityState = 'hidden';
      env.page.document.dispatch('visibilitychange');
    },
    appQuit: (env) => env.page.dispatch('pagehide'),
    headChanged: (env) => env.set({ head: other }),
    turnedOff(env) {
      env.voice = { ...env.voice, ready: false };
      return env.clock.advance(30_000);
    },
    connectionLost: (env) => env.engine.post({ type: 'ended', reason: 'error', code: 'connection_lost' }),
  };
  for (const [reason, finish] of Object.entries(cases)) {
    const env = setup();
    await env.prepare();
    assert.deepEqual(env.screen.asked, [], '걸기 전에는 잡지 않는다');
    await env.connect();
    await env.say('speaking');
    await env.say('listening');
    assert.deepEqual([env.screen.asked, env.screen.held], [['screen'], 1], reason);
    await finish(env);
    await settle();
    assert.equal(env.state().ended.reason, reason);
    assert.deepEqual([env.screen.asked.length, env.screen.held], [1, 0], reason);
  }

  const env = setup();
  await env.connect();
  env.forget();
  await settle();
  assert.equal(env.screen.held, 0, '로그아웃');
  await env.clock.advance(MINUTE);
  assert.equal(env.screen.asked.length, 1);
});

test('끊은 뒤에 늦게 온 화면 켜 두기 허락은 바로 놓고, 다음 통화의 것은 건드리지 않는다', async () => {
  const env = setup();
  const gate = hold();
  env.screen.allow = () => gate.promise;
  await env.connect();
  assert.equal(env.state().phase, 'listening', '허락을 기다리느라 통화가 늦어지지 않는다');
  env.call.hangUp();
  env.screen.allow = async () => {};
  await env.connect();
  assert.equal(env.screen.held, 1);
  gate.open();
  await settle();
  assert.deepEqual([env.screen.asked.length, env.screen.held], [2, 1]);
  env.call.hangUp();
  await settle();
  assert.equal(env.screen.held, 0);
});

test('화면 켜 두기를 지원하지 않거나 거절되거나 놓지 못해도 통화는 그대로다', async () => {
  const reject = async () => { throw new DOMException('MARK', 'NotAllowedError'); };
  for (const wakeLock of [undefined, { request: reject }, { request() { throw new TypeError('MARK'); } }, { request: async () => ({ release: reject }) }]) {
    const env = setup();
    env.page.navigator = { wakeLock };
    await env.connect();
    env.call.hangUp();
    await settle();
    assertEnded(env, 'user');
    assert.deepEqual(env.toasts, []);
  }
});

test('여는 도중 예상 밖의 오류가 나도 마이크와 화면을 놓고, 오류는 숨기지 않는다', async () => {
  const listeners = process.listeners('unhandledRejection');
  const errors = [];
  process.removeAllListeners('unhandledRejection');
  process.on('unhandledRejection', (error) => errors.push(error.message));
  try {
    for (const name of ['prime', 'start']) {
      const env = setup();
      const { loadEngine } = env;
      env.loadEngine = async () => {
        const { createVoiceEngine } = await loadEngine();
        return {
          createVoiceEngine(options) {
            const engine = createVoiceEngine(options);
            const run = engine[name];
            engine[name] = (values) => { run(values); throw new Error(name); };
            return engine;
          },
        };
      };
      await env.prepare();
      await env.begin();
      assert.deepEqual([env.state().phase, env.state().failure], ['failed', 'startFailed']);
      assert.deepEqual([env.engine.stops, env.engine.isMicOpen, env.screen.held, env.clock.count()], [1, false, 0, 0]);
    }
  } finally {
    process.removeAllListeners('unhandledRejection');
    for (const listener of listeners) process.on('unhandledRejection', listener);
  }
  assert.deepEqual(errors, ['prime', 'start']);
});

// ---- 자동 끊기 ----

test('3분 동안 조용하면 끊고, 말하면 다시 센다', async () => {
  const env = setup();
  await env.connect();
  await env.clock.advance(2 * MINUTE);
  await env.engine.post({ type: 'caption', role: 'user', text: '음', final: true });
  await env.clock.advance(3 * MINUTE - 1000);
  assert.equal(env.state().phase, 'listening');
  await env.clock.advance(1000);
  assertEnded(env, 'idle');
});

test('헤드가 일하거나 허락을 기다리는 동안은 끊지 않는다', async () => {
  const env = setup();
  await env.connect();
  await env.delegate();
  await env.clock.advance(10 * MINUTE);
  assert.equal(env.state().phase, 'listening');
  env.set({ pending: [pending('MARK-a')] });
  env.finishReply('MARK-dlv-1');
  await env.clock.advance(10 * MINUTE);
  assert.equal(env.state().phase, 'asking');
  env.set({ pending: [] });
  await env.clock.advance(3 * MINUTE - 1000);
  assert.equal(env.state().phase, 'listening');
  await env.clock.advance(1000);
  assertEnded(env, 'idle');
});

test('끝내 연결되지 않으면 실패로 닫는다', async () => {
  const env = setup();
  await env.begin();
  await env.clock.advance(74_000);
  assert.equal(env.state().phase, 'connecting');
  await env.clock.advance(2000);
  assert.deepEqual([env.state().phase, env.state().failure, env.state().ended], ['failed', 'startFailed', null]);
  assert.equal(env.engine.isMicOpen, false);
});

// ---- 통화 중 ----

test('다른 주제를 보고 있어도 말을 넘기고 답을 돌려준다', async () => {
  const env = setup();
  env.set({ topicId: 'MARK-elsewhere' });
  await env.connect();
  assert.deepEqual(await env.delegate(' 오늘 일정 ', { route: 'deep' }), { turnId: 't1' });
  assert.deepEqual(env.sent, [{
    topicId: 'MARK-topic-1', text: '오늘 일정', to: [HEAD], clientMessageId: 'voice-1', voice: { route: 'deep', context: '사용자: 안녕' }, mode: undefined,
  }]);
  env.finishReply('MARK-dlv-1', '회의가 두 건 있어요');
  await env.clock.advance(100);
  assert.deepEqual(env.engine.sent('turn').at(-1), { type: 'turn', id: 't1', state: 'done', text: '회의가 두 건 있어요', activity: undefined });
  assert.equal(env.store.get().topicId, 'MARK-elsewhere');
  env.call.openTopic();
  assert.deepEqual(env.selected, ['MARK-topic-1']);
});

test('이벤트가 다시 이어지면 놓친 답을 메운다', async () => {
  const env = setup();
  await env.connect();
  await env.delegate();
  env.messages = [{ id: 'MARK-m', seq: 2, author_kind: 'agent', author_profile: HEAD, delivery_id: 'MARK-dlv-1', text: '놓친 답', state: 'completed' }];
  env.live();
  await env.clock.advance(100);
  assert.deepEqual(env.engine.sent('turn').at(-1), { type: 'turn', id: 't1', state: 'done', text: '놓친 답', activity: undefined });
});

test('허락·질문·보안 입력이 모두 풀려야 원래 상태로 돌아온다', async () => {
  const env = setup();
  const attention = () => env.engine.sent('attention').map((item) => item.open);
  env.set({ secure: { topicId: 'MARK-topic-1', items: [{ id: 'MARK-s' }], busy: {}, notices: {} } });
  await env.connect();
  assert.deepEqual([env.state().phase, attention()], ['asking', [true]], '걸기 전에 열려 있던 카드도 처음부터 안다');
  env.set({ secure: { topicId: 'MARK-topic-1', items: [], busy: {}, notices: {} } });
  await settle();
  assert.deepEqual([env.state().phase, attention()], ['listening', [true, false]]);
  await env.say('thinking', true);
  env.set({
    pending: [pending('MARK-1', { profile: 'MARK-other' }), pending('MARK-2', { topic_id: 'MARK-elsewhere' })],
    secure: { topicId: 'MARK-elsewhere', items: [{ id: 'MARK-s' }], busy: {}, notices: {} },
  });
  await settle();
  assert.deepEqual([env.state().phase, env.state().deep, attention().length], ['thinking', true, 2]);
  env.set({ pending: [pending('MARK-a'), pending('MARK-q', { kind: 'question' })] });
  await settle();
  await env.say('asking');
  assert.deepEqual([env.state().phase, env.state().deep], ['asking', false]);
  env.set({ pending: [pending('MARK-q')] });
  await settle();
  assert.equal(env.state().phase, 'asking');
  env.set({ pending: [] });
  await settle();
  assert.deepEqual([env.state().phase, env.state().deep, attention()], ['thinking', true, [true, false, true, false]]);
});

test('음소거는 엔진이 확인한 뒤에 표시하고, 엔진이 없을 때 누른 것은 열린 뒤 보낸다', async () => {
  const env = setup();
  env.holds.status = hold();
  await env.begin();
  env.call.toggleMute();
  env.call.toggleDeepNext();
  assert.deepEqual([env.state().muted, env.state().deepNext, env.engines.length], [false, true, 0]);
  env.holds.status.open();
  await settle();
  assert.deepEqual(env.engine.commands, [{ type: 'mute', on: true }, { type: 'deepNext', on: true }]);
  await env.engine.post({ type: 'muted', on: true });
  assert.equal(env.state().muted, true);
  env.call.toggleMute();
  env.call.toggleMute();
  env.call.toggleMute();
  env.call.stopSpeaking();
  env.call.cancelTurn();
  assert.deepEqual(env.engine.commands.slice(2), [
    { type: 'mute', on: false }, { type: 'mute', on: true }, { type: 'mute', on: false }, { type: 'stopSpeaking' }, { type: 'cancelTurn' },
  ]);
  await env.askSession();
  await env.say('listening');
  await env.delegate('하나');
  assert.equal(env.state().deepNext, true);
  await env.delegate('둘', { route: 'deep' });
  assert.equal(env.state().deepNext, false);
});

test('취소는 엔진이 알려 준 답만 헤드에게 멈춰 달라고 한다', async () => {
  const env = setup();
  await env.connect();
  await env.delegate();
  env.emit('message.created', {
    topic_id: 'MARK-topic-1', deliveries: [],
    message: { id: 'MARK-m', author_kind: 'agent', author_profile: HEAD, delivery_id: 'MARK-dlv-1', text: '', state: 'streaming' },
  });
  await env.engine.post({ type: 'cancel', turnId: 't1' });
  assert.equal(env.count('interrupt'), 1);
});

test('끊어도 헤드가 하던 일은 멈추지 않고, 끊은 통화에는 더 알리지 않는다', async () => {
  const env = setup();
  await env.connect();
  await env.delegate();
  env.call.hangUp();
  const count = env.engine.commands.length;
  env.finishReply('MARK-dlv-1', '늦은 답');
  await env.clock.advance(MINUTE);
  assert.deepEqual([env.count('interrupt'), env.engine.commands.length], [0, count]);
  assert.deepEqual(await env.delegate(), { error: 'ended' });
  await env.say('speaking');
  await env.engine.post({ type: 'caption', role: 'assistant', text: '늦은 말', final: true });
  await env.engine.post({ type: 'muted', on: true });
  assertEnded(env, 'user');
  assert.equal(env.state().topicId, 'MARK-topic-1');
});

test('통화가 없을 때의 버튼은 아무것도 바꾸지 않고, 통화 중에는 닫히지 않는다', async () => {
  const env = setup();
  const before = env.state();
  for (const name of ['hangUp', 'toggleMute', 'stopSpeaking', 'cancelTurn', 'toggleDeepNext', 'openTopic', 'dismiss']) env.call[name]();
  assert.equal(env.state(), before);
  assert.deepEqual([env.log, env.selected], [[], []]);
  await env.connect();
  env.call.dismiss();
  assert.equal(env.state().phase, 'listening');
});

test('엔진으로 가는 것 어디에도 프로필·서버 id·오류 글이 없다', async () => {
  const env = setup();
  env.topics = [topic('MARK-topic-1', { title: env.title })];
  env.messages = [{ id: 'MARK-old', seq: 1, author_kind: 'agent', author_profile: HEAD, delivery_id: 'MARK-d', text: '지난 답', state: 'completed' }];
  env.set({ pending: [pending('MARK-a')] });
  await env.connect();
  env.call.toggleMute();
  await env.delegate('하나');
  env.finishReply('MARK-dlv-1', '답');
  await env.clock.advance(100);
  env.fail.send = [failure('invalid', 'MARK-code', 400)];
  await env.delegate('둘');
  env.call.hangUp();
  await env.delegate('셋');
  await env.askSession();
  const { commands, replies, started } = env.engine;
  assert.deepEqual(replies.slice(-3), [{ error: 'send_failed' }, { error: 'ended' }, { ok: false, code: 'ended' }]);
  assert.ok(commands.some((item) => item.type === 'turn') && commands.some((item) => item.type === 'attention'));
  assert.ok(!JSON.stringify([commands, replies, started]).includes('MARK'));
});

test('켜는 사이 화면이 숨으면 마이크를 열지 않는다', async () => {
  const env = setup();
  env.voice = { profile: HEAD, ready: false, auth: 'auto' };
  await env.begin();
  env.holds.enable = hold();
  env.call.enable();
  await settle();
  env.page.document.visibilityState = 'hidden';
  env.page.document.dispatch('visibilitychange');
  env.holds.enable.open();
  await settle();
  assert.deepEqual([env.state().phase, env.state().enabling, env.engines.length], ['idle', false, 0]);
  env.page.document.visibilityState = 'visible';
  env.page.document.dispatch('visibilitychange');
  await settle();
  assert.equal(env.engines.length, 0, '돌아와도 스스로 걸지 않는다');
});
