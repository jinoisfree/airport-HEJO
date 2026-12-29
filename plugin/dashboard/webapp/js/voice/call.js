// 헤드와의 통화 하나(맥 VoiceCallModel). 엔진의 소식과 서버 이벤트를 잇고 state.voice를 쓴다. 소리와 연결 정보는 남기지 않는다.
import { LIMITS, initialState } from '../contract.js';
import { RECENT_MESSAGES, createDesk } from './desk.js';
import { checkVoice, enableVoice, openVoiceSession } from './gate.js';

/** 이만큼 조용하면 저절로 끊는다(맥 기본값). */
const IDLE_MS = 3 * 60 * 1000;
/** 이 시간 안에 연결되지 않으면 실패로 끝낸다. 세션 요청의 최대 45초와 마이크 허락의 60초보다 길다. */
const CONNECT_MS = 75 * 1000;
/** 이벤트 연결이 이만큼 돌아오지 않으면 끊는다. */
const OFFLINE_MS = 30 * 1000;
/** 헤드 변경과 음성대화 끄기는 이벤트로 오지 않아 이 간격으로 묻는다. */
const HEAD_MS = 30 * 1000;
/** 타이머가 이보다 늦게 울렸으면 그동안 화면이 잠겨 있었던 것이다. */
const FROZEN_MS = 15 * 1000;
const TOPIC_AGE_MS = 2 * 24 * 60 * 60 * 1000;
const HISTORY_COUNT = 12;
const HISTORY_CHARS = 800;

const INSECURE_TEXT = 'HTTPS 주소로 열어야 통화할 수 있어요. 주소를 확인해 주세요.';

/** 관문이 막은 이유 → 화면의 상태와 엔진에 줄 짧은 코드. */
const REFUSAL = {
  headMissing: { need: 'headMissing', code: 'head_missing' },
  headChanged: { failure: 'startFailed', code: 'head_changed' },
  notEnabled: { need: 'enable', code: 'not_enabled' },
  unsupported: { need: 'unsupported', code: 'unsupported' },
  signIn: { need: 'signIn', code: 'sign_in' },
  costProtection: { failure: 'costProtection', code: 'cost_protection' },
  quota: { failure: 'quota', code: 'quota' },
  failed: { failure: 'startFailed', code: 'start_failed' },
};
const MICROPHONE_FAILURE = {
  microphone_denied: { need: 'microphoneDenied' },
  microphone_timeout: { failure: 'microphoneTimeout' },
};
const CONNECTED_PHASES = ['listening', 'thinking', 'speaking', 'asking'];

/** 날마다 하나씩 쓰는 음성 주제의 제목. */
export const voiceTopicTitle = (date) => `음성대화 ${date.getMonth() + 1}월 ${date.getDate()}일`;

/** 엔진에 줄 지난 대화. 이 주제에서 나눈 끝난 글만, 뒤에서부터 정해진 만큼. */
export function historyOf(messages, head) {
  return [...messages].sort((a, b) => a.seq - b.seq)
    .filter((item) => item.state === 'completed' && item.text.trim() && (item.author_kind === 'user' || item.author_profile === head))
    .slice(-HISTORY_COUNT)
    .map((item) => ({
      role: item.author_kind === 'user' ? 'user' : 'assistant',
      text: [...item.text.trim()].slice(0, HISTORY_CHARS).join(''),
    }));
}

/**
 * 손대지 않고 말하는 동안 아이폰의 자동 잠금이 통화를 끝내지 않게 한다. 지원하지 않거나 거절되면 그냥 통화한다.
 * 돌려준 함수가 놓는다. 끊은 뒤에 늦게 온 허락도 바로 놓는다.
 */
function keepScreenOn({ navigator }) {
  const asked = new Promise((resolve) => { resolve(navigator.wakeLock?.request('screen')); }).catch(() => null);
  return () => { asked.then((lock) => lock?.release()).catch(() => {}); };
}

const isOtherHead = ({ state, profile }, head) => state === 'missing' || (profile !== null && profile !== head);

/**
 * 끝나는 이유(`state.voice.ended.reason`)의 이름은 맥 VoiceEndReason 11가지와 같다. 웹앱에서 생기는 것은 여덟이다:
 * user(끊기), spoken(말로 끊음), idle, screenLocked(화면 잠금·앱 전환), appQuit(페이지가 닫힘), headChanged, turnedOff, connectionLost.
 * sleep은 화면 잠금과 구별되지 않고, terminalClosed와 serverChanged는 창과 서버가 하나뿐이라 없다. 로그아웃은 기록까지 지운다.
 */
export function createVoice({ api, store, session, ui, loadEngine, window, now, timers, newId }) {
  let engineModule = null;
  let loading = null;
  let call = null;          // 지금의 통화. 비동기 작업은 돌아올 때마다 이 통화가 아직 지금의 통화인지 본다.
  let openableHead = null;  // 관문을 통과한다고 미리 확인한 헤드
  let knownHead;            // 마지막으로 확인된 헤드. 지정되지 않았으면 null
  let creating = null;      // 만드는 중인 음성 주제 {title, projectId, result}

  // ---- 상태 ----

  function patch(values) {
    store.update((state) => (Object.entries(values).every(([key, value]) => state.voice[key] === value)
      ? state : { ...state, voice: { ...state.voice, ...values } }));
  }

  const show = ({ need = null, failure = null } = {}) =>
    patch({ phase: need ? 'needsSetup' : failure ? 'failed' : 'idle', need, failure, deep: false });

  function showCall(own) {
    if (own.connectedAt !== null) patch(own.isAsking ? { phase: 'asking', deep: false } : own.said);
  }

  // ---- 타이머 ----

  function stopTimer(own, name) {
    timers.clear(own.timers.get(name));
    own.timers.delete(name);
  }

  function after(own, name, ms, run) {
    stopTimer(own, name);
    const due = now() + ms;
    own.timers.set(name, timers.set(() => {
      own.timers.delete(name);
      if (now() - due > FROZEN_MS) end('screenLocked');
      else run();
    }, ms));
  }

  const noteActivity = (own) => { own.lastActivity = now(); };

  /** 말하거나 일하거나 사용자의 답을 기다리는 동안은 조용해도 끊지 않는다. */
  const isBusy = (own) => own.isAsking || own.said.phase !== 'listening' || Boolean(own.desk?.isWorking());

  function watchIdle(own) {
    const isConnected = own.connectedAt !== null;
    if (isConnected && isBusy(own)) noteActivity(own);
    const rest = own.lastActivity + (isConnected ? IDLE_MS : CONNECT_MS) - now();
    if (rest > 0) after(own, 'idle', rest, () => watchIdle(own));
    else finish(own, isConnected ? { reason: 'idle' } : { failure: 'startFailed' });
  }

  function watchHead(own) {
    after(own, 'head', HEAD_MS, async () => {
      if (!(await confirmHead(own)) || call !== own) return;
      const { ok, value } = await session.request(() => api.headVoice());
      if (call !== own) return;
      if (!ok || value.ready !== false) return watchHead(own);
      openableHead = null;
      patch({ settings: value });
      end('turnedOff');
    });
  }

  /** 헤드를 다시 읽어 통화의 헤드와 같은지 본다. 읽지 못했으면 바뀌었다고 보지 않는다(서버가 다른 직원에게 가는 말을 거절한다). */
  async function confirmHead(own) {
    const { epoch } = store.get();
    await session.refreshHead();
    follow();
    const state = store.get();
    return state.epoch === epoch && !isOtherHead(state.head, own.head);
  }

  // ---- 통화가 기대는 것 ----

  function follow() {
    const { head, expired, stream } = store.get();
    const own = call;
    if (own) {
      if (isOtherHead(head, own.head)) end('headChanged');
      else if (expired) lose(own); // 로그인 창이 덮어 끊기 버튼을 누를 수 없다.
      else {
        if (stream === 'live') stopTimer(own, 'offline');
        else if (!own.timers.has('offline')) after(own, 'offline', OFFLINE_MS, () => lose(own));
        syncAsking(own);
      }
    }
    followHead(head);
  }

  /** 헤드가 바뀌면 앞 헤드의 설정과 남은 안내를 지운다. */
  function followHead({ state, profile }) {
    if (state !== 'ready' && state !== 'missing') return;
    const next = state === 'missing' ? null : profile;
    if (next === knownHead) return;
    knownHead = next;
    openableHead = null;
    patch({ settings: null });
    if (!call) show();
  }

  /** 음성 주제에서 헤드가 사용자를 기다리는 일. 말로는 답하지 못하고 화면의 카드로만 답한다. */
  function syncAsking(own) {
    if (!own.isStarted) return;
    const { pending, secure } = store.get();
    const { topicId } = own.desk;
    const isAsking = pending.some((item) => item.topic_id === topicId && item.profile === own.head)
      || (secure.topicId === topicId && secure.items.length > 0);
    if (isAsking === own.isAsking) return;
    own.isAsking = isAsking;
    noteActivity(own);
    own.engine.send({ type: 'attention', open: isAsking });
    showCall(own);
  }

  // ---- 열기 ----

  function load() {
    loading ??= loadEngine().then((loaded) => { engineModule = loaded; }, (error) => {
      loading = null; // 다음에 다시 받는다.
      throw error;
    });
    return loading;
  }

  /** 버튼이 보이면 부른다. 엔진과 상태를 미리 읽어 두어야 누른 순간에 마이크와 소리를 열 수 있다. 읽기만 한다. */
  async function prepare() {
    load().catch(() => {}); // 실패는 통화를 걸 때 알린다.
    const { head } = store.get();
    followHead(head); // 헤드가 바뀐 소식보다 먼저 불려도 여기서 확인한 것이 지워지지 않게 한다.
    const { profile } = head;
    if (call || !profile) return;
    const { ok, stale, value } = await session.request(() => checkVoice({ api, head: profile }));
    if (!ok || stale || call || store.get().head.profile !== profile) return;
    openableHead = value.ok ? profile : null;
    if (value.voice) patch({ settings: value.voice });
  }

  /** 숨었다는 소식은 한 번뿐이라, 숨은 뒤에 연 마이크는 끝낼 것이 없다. */
  const isHidden = () => window.document.visibilityState === 'hidden';

  function start() {
    const { head, voice } = store.get();
    if (call || voice.enabling || isHidden()) return;
    if (!window.isSecureContext) return ui.toast(INSECURE_TEXT, { tone: 'error' });
    followHead(head);
    if (head.state === 'missing' || !head.profile) {
      show(head.state === 'missing' ? { need: 'headMissing' } : { failure: 'startFailed' });
      session.refreshHead(); // 맥에서 방금 정했을 수 있다. 바뀌었으면 followHead가 안내를 지운다.
      return;
    }
    if (!head.projectId) return show({ need: 'unsupported' }); // 관제실 번호가 없는 응답은 옛 플러그인이다.
    const own = {
      head: head.profile, projectId: head.projectId, engine: null, letSleep: null, isStarted: false, desk: null,
      said: { phase: 'listening', deep: false }, // 엔진이 마지막으로 알린 상태
      isAsking: false,
      muteWanted: null,                          // 눌렀지만 엔진이 아직 확인하지 않은 음소거
      connectedAt: null, lastActivity: now(), timers: new Map(),
    };
    call = own;
    patch({ phase: 'connecting', need: null, failure: null, deep: false });
    watchIdle(own);
    watchHead(own);
    open(own).catch((error) => {
      lose(own); // 예상 밖의 오류라도 열어 둔 마이크를 남기지 않는다. 오류는 숨기지 않는다.
      throw error;
    });
  }

  function attach(own) {
    own.engine = engineModule.createVoiceEngine({ post: (message) => receive(own, message), window });
    own.engine.prime();
    own.letSleep = keepScreenOn(window);
    if (own.muteWanted !== null) own.engine.send({ type: 'mute', on: own.muteWanted });
    if (store.get().voice.deepNext) own.engine.send({ type: 'deepNext', on: true });
  }

  async function open(own) {
    // 열 수 있다고 미리 확인했으면 누른 이 순간에 연다. 아니면 켜지도 않은 채 마이크를 묻지 않도록 확인한 뒤에 연다.
    if (engineModule && openableHead === own.head) attach(own);
    const checked = await session.request(() => checkVoice({ api, head: own.head }));
    if (call !== own) return;
    const gate = checked.ok ? checked.value : { ok: false, block: 'failed' };
    if (!gate.ok) return refuse(own, gate);
    openableHead = own.head;
    patch({ settings: gate.voice });
    if (!own.engine) {
      const isLoaded = await load().then(() => true, () => false);
      if (call !== own) return;
      if (!isLoaded) return lose(own);
      attach(own);
    }

    const prepared = await prepareTopic(own);
    if (call !== own) return;
    if (!prepared || prepared.topic.secret) return lose(own);
    const { topic, isNew } = prepared;
    // 최근 글은 통화의 참고일 뿐이라 읽지 못해도 통화를 연다.
    const recent = isNew ? null : await session.request(() => api.messages(topic.id, { limit: RECENT_MESSAGES }));
    if (call !== own) return;
    own.desk = createDesk({
      topicId: topic.id, head: own.head, api, session, timers, newId,
      confirmHead: () => confirmHead(own),
      post: (update) => own.engine.send(update),
      onWork: () => noteActivity(own),
    });
    patch({ topicId: topic.id });
    noteActivity(own);
    own.engine.start({ greeting: true, history: recent?.ok ? historyOf(recent.value.items, own.head) : [] });
    own.isStarted = true;
    follow();
  }

  /** 오늘의 음성 주제. 앞 통화가 만들던 것이 아직 끝나지 않았으면 그 결과를 함께 기다린다. 못 열면 null이다. */
  async function prepareTopic(own) {
    const { projectId } = own;
    const title = voiceTopicTitle(new Date(now()));
    if (creating?.title !== title || creating.projectId !== projectId) {
      const found = await findTopic(projectId, title);
      // 읽지 못했으면 이미 있는지 모르므로 새로 만들지 않는다.
      if (found === undefined || call !== own) return null;
      if (found) return { topic: found, isNew: false };
      const job = { title, projectId, result: session.request(() => api.createTopic(projectId, { title })) };
      creating = job;
      job.result.then(() => { if (creating === job) creating = null; });
    }
    const { ok, stale, value } = await creating.result;
    return ok && !stale ? { topic: value, isNew: true } : null;
  }

  /** 제목으로 찾는다. 없으면 null, 읽지 못했으면 undefined. 목록은 새 주제부터라 오래된 것이 나오면 그만 읽는다. */
  async function findTopic(projectId, title) {
    let after = null;
    for (let count = 0; count < LIMITS.topicPages; count += 1) {
      const { ok, stale, value } = await session.request(() => api.topics(projectId, { after }));
      if (!ok || stale) return undefined;
      // 제목에 해가 없어 지난해의 주제도 이름이 같다.
      const recent = value.items.filter((item) => now() - Date.parse(item.created_at) < TOPIC_AGE_MS);
      const found = recent.find((item) => !item.secret && item.title === title);
      if (found) return found;
      after = value.page.after;
      if (after === null || recent.length < value.items.length) return null;
    }
    return null;
  }

  // ---- 끝내기 ----

  function end(reason) {
    if (call) finish(call, { reason });
  }

  /** 마이크와 연결의 실패. 연결된 뒤의 것은 까닭과 관계없이 '끊김'이다. */
  function lose(own, code = null) {
    const isLost = code === 'connection_lost' || own.connectedAt !== null;
    finish(own, MICROPHONE_FAILURE[code] ?? { failure: isLost ? 'connectionLost' : 'startFailed' });
  }

  /** 관문이 막았다. 스스로 다시 걸지 않는다. */
  function refuse(own, { block, voice }) {
    if (call !== own) return;
    openableHead = null;
    if (voice) patch({ settings: voice }); // 켜기 안내에 지금 계정 방식을 보인다.
    finish(own, REFUSAL[block]);
    if (block === 'headChanged') session.refreshHead();
  }

  /** 통화를 놓는다. 이 함수가 돌아온 뒤 온 소식·이벤트·늦은 응답은 이 통화에 아무 영향이 없다. */
  function finish(own, { reason = 'connectionLost', need = null, failure = null }) {
    if (call !== own) return;
    call = null;
    for (const id of own.timers.values()) timers.clear(id);
    own.timers.clear();
    own.desk?.close();
    own.engine?.stop();
    own.letSleep?.();
    if (own.connectedAt !== null) {
      const endedAt = now();
      patch({ ended: { topicId: own.desk.topicId, endedAt, duration: Math.max(0, endedAt - own.connectedAt), reason } });
    }
    patch({ startedAt: null, muted: false, deepNext: false, caption: null });
    show({ need, failure });
  }

  // ---- 엔진의 소식 ----

  /** 모양은 engine.js 머리말의 표와 같다. */
  async function receive(own, message) {
    if (call !== own) return message.type === 'session' ? { ok: false, code: 'ended' } : { error: 'ended' };
    switch (message.type) {
      case 'session':
        return openSession(own, message);
      case 'delegate':
        if (message.route === 'deep') patch({ deepNext: false });
        return own.desk.delegate(message);
      case 'cancel':
        await own.desk.cancel(message.turnId);
        break;
      case 'phase':
        phaseChanged(own, message);
        break;
      case 'muted':
        patch({ muted: message.on });
        if (own.muteWanted === message.on) own.muteWanted = null;
        break;
      case 'caption':
        patch({ caption: message.text ? { role: message.role, text: message.text, final: message.final } : null });
        noteActivity(own);
        break;
      case 'ended':
        if (message.reason === 'error') lose(own, message.code);
        else end(message.reason === 'voice' ? 'spoken' : 'user');
        break;
    }
    return undefined;
  }

  async function openSession(own, { sdp, history }) {
    noteActivity(own);
    const opened = await session.request(() => openVoiceSession({ api, head: own.head, sdp, history }));
    if (call !== own) return { ok: false, code: 'ended' };
    const answer = opened.ok ? opened.value : { ok: false, block: 'failed' };
    if (answer.ok) return { ok: true, protocol: answer.protocol, transport: { type: 'answer', sdp: answer.sdp } };
    refuse(own, answer);
    return { ok: false, code: REFUSAL[answer.block].code };
  }

  function phaseChanged(own, { name, deep }) {
    if (!CONNECTED_PHASES.includes(name)) return;
    if (name !== 'asking') own.said = { phase: name, deep }; // 열린 카드는 여기서 직접 센다.
    noteActivity(own);
    if (own.connectedAt === null) {
      own.connectedAt = now();
      patch({ startedAt: own.connectedAt });
      watchIdle(own);
    }
    showCall(own);
  }

  /** 영향 안내를 보고 누른 '음성대화 켜기'. 성공하면 이어서 통화를 시작한다. */
  async function enable() {
    const { voice, head } = store.get();
    if (call || voice.enabling || voice.need !== 'enable') return;
    patch({ enabling: true });
    const { ok, stale, value } = await session.request(() => enableVoice({ api }));
    if (stale) return;
    patch({ enabling: false });
    // 기다리는 사이 안내를 닫았거나 헤드가 바뀌었으면 통화를 시작하지 않는다.
    const state = store.get();
    if (state.voice.need !== 'enable' || state.head.profile !== head.profile) return;
    if (!ok || !value.ok) return show(REFUSAL[ok ? value.block : 'failed']);
    patch({ settings: value.voice });
    if (isHidden()) return show(); // 켜는 사이 화면을 잠갔다. 안내만 닫고, 통화는 돌아와서 다시 누른다.
    start();
  }

  store.subscribe(follow);
  session.onEvent((event) => call?.desk?.handle(event));
  session.onLive(() => call?.desk?.recover()); // 끊겼던 동안 놓친 답을 메운다.
  session.onBeforeLogout(() => end('user'));
  session.onForget(() => {
    end('user');
    openableHead = null;
    knownHead = undefined;
    creating = null;
    store.update((state) => ({ ...state, voice: initialState().voice }));
  });
  // 아이폰은 숨은 페이지의 마이크와 소리를 멈춘다. 켜진 채로 남지 않게 먼저 끝낸다.
  window.document.addEventListener('visibilitychange', () => {
    if (isHidden()) end('screenLocked');
  });
  window.addEventListener('pagehide', () => end('appQuit'));

  return {
    prepare,
    start,
    hangUp: () => end('user'),
    toggleMute() {
      if (!call) return;
      const on = !(call.muteWanted ?? store.get().voice.muted);
      call.muteWanted = on;
      call.engine?.send({ type: 'mute', on });
    },
    stopSpeaking() { call?.engine?.send({ type: 'stopSpeaking' }); },
    /** 어느 답을 멈출지는 엔진이 알고 cancel로 되돌아온다. */
    cancelTurn() { call?.engine?.send({ type: 'cancelTurn' }); },
    toggleDeepNext() {
      if (!call) return;
      const on = !store.get().voice.deepNext;
      patch({ deepNext: on });
      call.engine?.send({ type: 'deepNext', on });
    },
    openTopic() {
      const { topicId } = store.get().voice;
      if (topicId !== null) session.selectTopic(topicId);
    },
    enable,
    /** 안내와 실패 표시를 닫는다. */
    dismiss() { if (!call) show(); },
  };
}
