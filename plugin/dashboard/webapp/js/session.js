// 로그인, 스트림과 다시 읽기의 순서, 사용자의 선택과 동작. 상태를 바꾸는 규칙은 store.js에 있다.
import { ApiError } from './api.js';
import { isNewTopic } from './attach.js';
import { choiceCards, openChoiceSeq, optionsFor } from './choicecards.js';
import { LIMITS, TIMING, errorText } from './contract.js';
import { openSettingSeq } from './settingchanges.js';
import { sha256Hex } from './sha256.js';
import { openSmsSeq } from './smscards.js';
import {
  advanceDeliveries, answerTopic, applyChatEvent, applyDeliveryEvent, applyEvent, clearPrivate, dropOrigins, dropRows, emptyChat, forgetMessages, hasGap,
  holdStreams, isReply, isSilent, mergeFound, mergeMessagePage, mergePending, mergeProjects, mergeRecents, mergeTopicPage, putProject, recordDeliveries,
  needsReplyPage, removeTopic, replayMessages,
} from './store.js';

/** 최신 페이지에 이어 더 읽는 이전 페이지 수. 이만큼 읽어도 끊긴 동안의 빈틈이 남으면 최신 페이지로 바꾼다. */
const GAP_PAGES = 3;
const PENDING_RETRY_MS = 5000;
/** 로그아웃 전에 할 일(알림 등록 해제)을 기다리는 시간. 늦어도 로그아웃은 한다. */
const FAREWELL_MS = 3000;
const HEAD_LOCK = 'hejo.headTopic';
const HEAD_SAVE_MS = 10000;
// 잠금 상태를 확인할 수 없으면 로그아웃 대기 상한 전에 저장을 포기한다.
const HEAD_SHORT_MS = 1000;
const LOGOUT_WAIT_MS = 1500;
const IN_CALL = Object.freeze(['connecting', 'listening', 'thinking', 'speaking', 'asking']);
const GONE = Object.freeze({ kind: 'not_found', code: 'topic_not_found' });

const RESPOND_TEXT = Object.freeze({
  resolved: '이미 처리됐어요.',
  gone: '전달됐는지 확인했어요. 이미 처리됐어요.',
  remains: '응답이 전달되지 않았어요. 확인하고 다시 눌러 주세요.',
  unknown: '전달됐는지 확인하지 못했어요. 연결되면 다시 확인할게요.',
});

const toInfo = (error) => ({ kind: error?.kind || 'server', code: typeof error?.code === 'string' ? error.code : null });
const isGone = (error) => error?.code === GONE.code;
/** 새 글로 세는 이벤트인가. 가져온 글과 예약 결과는 끝난 채로 만들어지고 completed 이벤트가 따로 없다. */
const isArrival = ({ type, data }) => ['message.created', 'message.completed'].includes(type) && isReply(data.message) && !isSilent(data.message);
/** 동작 함수가 돌려주는 값. 로그아웃한 뒤의 응답은 실패이지만 알릴 오류가 없다. */
const outcome = ({ ok, stale, error }) => ({ ok: ok && !stale, error: stale ? null : error });
const without = (object, key) => {
  const { [key]: _, ...rest } = object;
  return rest;
};
/** 앞으로 상태가 바뀔 카드가 있는 가장 앞 글의 순번. 없으면 Infinity. */
const openSeq = ({ chat, settingAnswers }) => Math.min(openSettingSeq(chat.items, settingAnswers), openSmsSeq(chat.items), openChoiceSeq(chat.items));
const listen = (listeners) => (fn) => {
  listeners.add(fn);
  return () => { listeners.delete(fn); };
};
/** 듣는 쪽 하나의 오류가 다른 쪽과 스트림을 막지 않게 하되 숨기지 않는다. */
function notify(listeners, value) {
  for (const fn of [...listeners]) {
    try {
      fn(value);
    } catch (error) {
      setTimeout(() => { throw error; });
    }
  }
}

/** 다시 이어질 때마다 서버의 판을 보고, 바뀌었으면 판마다 한 번 묻는다. `readVersion`은 지금 판이고, 읽지 못했으면 null이다. */
export function watchVersion({ store, session, ui, readVersion, reopen }) {
  let known = null;
  async function check() {
    const version = await readVersion();
    if (version === null || version === known) return;
    const isNew = known !== null;
    if (isNew && store.get().confirm) return; // 떠 있는 확인 창을 닫지 않는다. 다음에 이어질 때 묻는다
    known = version;
    if (isNew && await ui.confirm({ title: '새 판이 있어요', body: '다시 열면 보내지 않은 글은 사라져요.', action: '다시 열기' })) reopen();
  }
  session.onLive(check);
  check();
}

export function createSession({ api, store, ui, window, createEventStream }) {
  const liveListeners = new Set();
  const eventListeners = new Set();
  const forgetListeners = new Set();
  const farewellListeners = new Set();
  const goneListeners = new Set();
  const continuationListeners = new Set();
  const acting = new Map();  // 두 번 보내면 안 되는 동작 중 지금 보내고 있는 것
  let booting = null;
  let leaving = null;        // 진행 중인 로그아웃
  let logins = 0;            // 로그인 세대. 다시 로그인하기 전에 보낸 요청의 401을 새 만료로 보지 않는다.
  let artifactRuns = 0;      // 결과물을 연 횟수. 지금 열린 것이 아닌 응답은 버린다.

  // 아래는 한 사용자의 것이라 forget()이 모두 버린다.
  let stream = null;
  let journals = new Set();  // 진행 중인 요청마다, 그 사이 온 이벤트. 뒤늦은 응답 위에 다시 적용한다.
  let loaded = false;        // 전체를 한 번 읽었다. 그 전에는 이어받기여도 전부 읽는다.
  let linked = null;         // 알림에서 눌렀지만 아직 열지 못한 주제
  let lastHeadTopic = null;
  let confirmedTopic = null; // 지금 로그인으로 메시지를 읽은 주제만 저장한다.
  let temporaryTopic = null; // 복원 요청 실패로 잠깐 보이는 첫 주제
  let openTopic = null;      // 열린 주제. 목록의 첫 쪽에 없어도 제목과 받는 직원을 보인다.
  let recent = new Map();    // 최근에 본 주제: id → {topic, chat}. 뒤가 최근이다. 이벤트를 계속 반영해 다시 열면 바로 보인다.
  let deleted = new Set();   // 지워진 주제. 늦게 온 목록이 되살리지 못하게 한다.
  const continuations = new Set(); // 같은 생성 이벤트로 사용자의 이후 선택을 바꾸지 않는다.
  let topicSelection = 0;
  let replies = new Map();   // 주제 id → {latest, read}. 이벤트나 목록으로 안 마지막 새 글과 이 화면이 아는 읽은 자리의 순번
  let rated = new Map();     // 평가 저장이 끝난 글 → 그때의 rateTime. 그 뒤에 요청한 페이지만 저장한 값을 대신한다.
  let rateTime = 0;
  let retried = new Set();   // 다시 시도한 전달. 두 번 누르면 답이 둘 생긴다.
  let unsureRetries = new Map(); // 응답을 잃은 다시 시도 → 그때 마지막 글의 순번과 가진 글의 id
  let messageRun = null;
  let reading = null; // 맨 아래를 따라가지 않을 때 화면 위에서 읽던 줄
  let seenRefresh = 0;
  let pendingRun = 0;
  let unreadRetry = null;
  let unreadDelay = PENDING_RETRY_MS;
  const isHidden = () => window?.document?.visibilityState === 'hidden';
  let topicsRun = 0;
  let listed = null;         // 주제 목록을 한 번 읽은 프로젝트. 읽기 전의 목록으로는 첫 주제를 정하지 않는다.
  let projectsRun = 0;
  let projectRuns = new Map();
  let headRun = 0;
  let headSeen = 0;          // 반영한 헤드 응답 중 가장 늦게 요청한 것
  let headReads = 0;
  let syncRun = 0;
  let listRuns = new Map();  // 진행 중인 최근 대화 읽기와 새 글 목록 읽기
  let dueLists = new Set();  // 새 글을 모으는 중이다. 때가 되면 읽을 목록
  let listTimer = null;
  let foundRun = 0;
  let unsure = new Map();    // 응답을 잃은 승인: 대기 id → {topicId, error}
  let offered = '';          // 지워진 주제에서 복구를 기다리는 글

  const patch = (values) => store.update((state) => ({ ...state, ...values }));
  const patchChat = (values) => store.update((state) => ({ ...state, chat: { ...state.chat, ...values } }));
  const patchTopics = (values) => store.update((state) => ({ ...state, topics: { ...state.topics, ...values } }));
  const patchRecents = (values) => store.update((state) => ({ ...state, recents: { ...state.recents, ...values } }));

  // 같은 화면에서 온 복귀 신호만 합친다. 다시 숨기면 다음 복귀가 이어 읽기를 예약할 수 있다.
  window?.document?.addEventListener?.('visibilitychange', () => {
    const run = listRuns.get(loadUnread);
    if (run && isHidden()) run.waking = false;
  });

  // 계약 1.13절 4항. 저장소가 잠긴 브라우저에서도 같은 탭의 선택은 유지한다.
  function headDigest(topic) {
    const { head, user } = store.get();
    if (!user?.user_id || !topic || topic.isPartial || topic.archived || topic.secret
        || !head.projectId || topic.project_id !== head.projectId || deleted.has(topic.id)) return null;
    return sha256Hex(JSON.stringify([user.user_id, head.projectId, topic.id]));
  }

  function rememberHead() {
    const { topicId, expired } = store.get();
    if (expired || !topicId || confirmedTopic !== topicId || temporaryTopic === topicId || openTopic?.id !== topicId) return;
    if (lastHeadTopic?.id !== topicId) {
      const digest = headDigest(openTopic);
      if (!digest) return;
      // 확인 전에는 이전 값을 지우지 않는다. 같은 해시를 다른 탭이 저장했을 수도 있다.
      lastHeadTopic = { id: topicId, digest, saved: savedHead() === digest, failures: 0, controller: null };
    }
    // 같은 선택은 한 번에 하나만 확인한다. 실패 뒤 다음 응답이나 화면 복귀 때 한 번 더 시도한다.
    if (!lastHeadTopic.saved && !lastHeadTopic.controller && lastHeadTopic.failures < 2) void saveHead(lastHeadTopic);
  }

  async function saveHead(selection) {
    const { id: topicId, digest } = selection;
    const { user, epoch } = store.get();
    const login = logins;
    const controller = new AbortController();
    const { signal } = controller;
    selection.controller = controller;
    let timer;
    try {
      const locks = window.navigator.locks;
      const limit = typeof locks.query === 'function' ? HEAD_SAVE_MS : HEAD_SHORT_MS;
      const started = Date.now();
      const deadline = started + limit;
      const cancelled = new Promise((resolve) => signal.addEventListener('abort', () => resolve(null), { once: true }));
      // 다른 화면으로 떠나며 취소한 확인은 실패가 아니다. 실제 시간 초과만 여기서 센다.
      timer = setTimeout(() => {
        if (signal.aborted) return;
        selection.failures += 1;
        controller.abort();
      }, limit);
      function current() {
        const state = store.get();
        return !signal.aborted && Date.now() < deadline && state.epoch === epoch && login === logins && !state.expired
          && state.topicId === topicId && lastHeadTopic === selection && confirmedTopic === topicId
          && temporaryTopic !== topicId && openTopic?.id === topicId && headDigest(openTopic) === digest;
      }
      await locks.request(HEAD_LOCK, async () => {
        if (!current()) return;
        if (savedHead() !== digest) {
          const me = await Promise.race([api.me(signal), cancelled]);
          if (!current()) return;
          if (me?.user_id !== user.user_id) {
            selection.failures += 1;
            return;
          }
          // 늦은 응답은 잠금 회수가 반영됐는지 확인하고, 뒤에 대기 중인 작업에도 양보한다.
          if (Date.now() - started >= HEAD_SHORT_MS) {
            const locksNow = await Promise.race([locks.query(), cancelled]);
            if (!current() || !locksNow?.held.some((lock) => lock.name === HEAD_LOCK)
                || locksNow.pending.some((lock) => lock.name === HEAD_LOCK)) return;
          }
          window.localStorage.setItem('hejo.headTopic', digest);
        }
        selection.saved = true;
      });
    } catch (error) {
      // 잠금 회수나 이미 처리한 취소·시간 초과를 통신 오류로 다시 세지 않는다.
      if (!signal.aborted && error?.name !== 'AbortError') selection.failures += 1;
    } finally {
      // 다른 탭이 로그아웃하며 잠금을 회수하면 콜백의 사용자 조회도 중단한다.
      clearTimeout(timer);
      controller.abort();
      selection.controller = null;
    }
  }

  function savedHead() {
    try {
      const digest = window.localStorage.getItem('hejo.headTopic');
      return /^[a-f0-9]{64}$/.test(digest) ? digest : null;
    } catch { return null; }
  }

  function removeHead() {
    try { window.localStorage.removeItem('hejo.headTopic'); } catch { /* 기기 저장 불가 */ }
  }

  function clearHead() {
    // 다른 탭이 이미 다른 대화를 저장했다면 그 값을 지우지 않는다.
    if (lastHeadTopic && savedHead() === lastHeadTopic.digest) removeHead();
    lastHeadTopic?.controller?.abort();
    lastHeadTopic = null;
  }

  function forget() {
    stream?.stop();
    stream = null;
    journals = new Set();
    loaded = false;
    linked = null;
    lastHeadTopic?.controller?.abort();
    lastHeadTopic = null;
    confirmedTopic = temporaryTopic = null;
    openTopic = null;
    recent = new Map();
    deleted = new Set();
    continuations.clear();
    replies = new Map();
    rated = new Map();
    retried = new Set();
    unsureRetries = new Map();
    messageRun = null;
    reading = null;
    seenRefresh = 0;
    pendingRun += 1;
    topicsRun += 1;
    listed = null;
    projectsRun += 1;
    projectRuns = new Map();
    syncRun += 1;
    listRuns = new Map();
    clearTimeout(unreadRetry);
    unreadRetry = null;
    unreadDelay = PENDING_RETRY_MS;
    stopListTimer();
    foundRun += 1;
    unsure = new Map();
    offered = '';
    store.update(clearPrivate);
    notify(forgetListeners);
  }

  /** 요청 하나. 사용자가 바뀐 뒤의 응답은 stale이고, 만료는 여기서 한 번에 처리한다. */
  async function request(call) {
    const { epoch } = store.get();
    const login = logins;
    const own = journals;
    const events = [];
    own.add(events);
    const result = { ok: false, stale: false, value: null, error: null, events };
    try {
      result.value = await call();
      result.ok = true;
    } catch (error) {
      result.error = toInfo(error);
    } finally {
      own.delete(events);
    }
    result.stale = store.get().epoch !== epoch;
    if (!result.stale && result.error?.kind === 'unauthorized' && login === logins) onUnauthorized();
    return result;
  }

  /** 만료는 로그인 창이 알리므로 목록·대화의 오류로 남기지 않는다. */
  const shownError = (error) => (error.kind === 'unauthorized' ? null : error);

  /** 같은 동작을 보내는 중에 다시 누르면 앞의 결과를 함께 기다린다. */
  function once(key, run) {
    if (!acting.has(key)) acting.set(key, run().finally(() => acting.delete(key)));
    return acting.get(key);
  }

  // ---- 로그인 ----

  function boot() {
    if (booting) return booting;
    if (['ready', 'login'].includes(store.get().phase)) return Promise.resolve();
    patch({ phase: 'boot', blockedReason: null });
    booting = checkIn().catch(block).finally(() => { booting = null; });
    return booting;
  }

  async function checkIn() {
    const status = await api.status();
    if (status.auth_required === false) return patch({ phase: 'blocked', blockedReason: 'gate_off' });
    await enter(await api.me());
  }

  function block(error) {
    const { kind } = toInfo(error);
    if (kind === 'unauthorized') patch({ phase: 'login', blockedReason: null });
    else patch({ phase: 'blocked', blockedReason: ['network', 'plugin_off'].includes(kind) ? kind : 'server' });
  }

  /** 스트림은 플러그인이 꺼져 있어도 재연결만 되풀이하므로, 먼저 목록을 읽어 막힌 이유를 가려낸다. */
  async function enter(user) {
    const { epoch } = store.get();
    const projects = await api.projects();
    if (store.get().epoch !== epoch) return;
    patch({
      phase: 'ready', blockedReason: null, expired: false, logoutUnconfirmed: false,
      user: { user_id: user.user_id, display_name: user.display_name }, projects,
    });
    openStream();
  }

  async function login({ username, password }) {
    // 아직 끝나지 않은 로그아웃이 새 로그인의 쿠키를 지우지 않게 한다.
    if (leaving) await leaving;
    const { epoch } = store.get();
    const { providers = [] } = await api.providers();
    const provider = providers.find((item) => item.supports_password);
    if (!provider) throw new ApiError({ kind: 'server', code: 'no_password_provider' });
    await api.login({ provider: provider.name, username, password });
    const user = await api.me();
    if (store.get().epoch !== epoch) return;
    logins += 1;
    const state = store.get();
    if (state.phase === 'ready') {
      if (state.user.user_id === user.user_id) {
        lastHeadTopic = null;
        patch({ expired: false, logoutUnconfirmed: false });
        stream.start();
        const { artifact } = store.get();
        if (artifact?.error) openArtifact(artifact);
        return;
      }
      clearHead();
      forget();
    }
    try {
      await enter(user);
    } catch (error) {
      if (toInfo(error).kind === 'unauthorized') throw error;
      block(error);
    }
  }

  function logout() {
    leaving ??= leave().finally(() => { leaving = null; });
    return leaving;
  }

  async function leave() {
    // 화면은 바로 비우고, 쿠키가 있어야 하는 일은 그 전에 시작시켜 잠시만 기다린다.
    const farewells = [...farewellListeners].map((fn) => new Promise((resolve) => { resolve(fn()); }));
    forget();
    if (farewells.length) await settled(farewells, FAREWELL_MS);
    const { epoch } = store.get();
    try {
      await logoutWithHeadLock();
    } catch (error) {
      // 401이면 서버에 남은 로그인이 없다.
      if (toInfo(error).kind === 'unauthorized') return;
      const state = store.get();
      if (state.epoch === epoch && state.phase === 'login') patch({ logoutUnconfirmed: true });
    }
  }

  async function logoutWithHeadLock() {
    async function signOut() {
      removeHead();
      try { await api.logout(); } finally { removeHead(); }
    }
    // 대기 상한을 넘기면 바로 로그아웃한다. 잠금 순서는 유지해 뒤에 온 저장도
    // 같은 로그아웃이 끝난 뒤에만 사용자를 확인하게 한다. 서버 요청은 한 번만 보낸다.
    let job;
    const run = () => (job ??= signOut());
    let timer;
    try {
      const locks = window.navigator.locks;
      // 느린 저장이 잠금을 쥐고 있으면 로그아웃이 그 잠금을 회수한다.
      const locked = typeof locks.query === 'function'
        ? locks.request(HEAD_LOCK, { steal: true }, run)
        : locks.request(HEAD_LOCK, run);
      const fallback = new Promise((resolve) => { timer = setTimeout(() => resolve(run()), LOGOUT_WAIT_MS); });
      await Promise.race([locked, fallback]);
    } catch {
      await run();
    } finally {
      clearTimeout(timer);
    }
  }

  function settled(promises, ms) {
    let timer;
    const limit = new Promise((resolve) => { timer = setTimeout(resolve, ms); });
    return Promise.race([Promise.allSettled(promises), limit]).finally(() => clearTimeout(timer));
  }

  function onUnauthorized() {
    const { phase, expired } = store.get();
    if (phase === 'login' || expired) return;
    if (phase !== 'ready') return patch({ phase: 'login', blockedReason: null });
    lastHeadTopic?.controller?.abort();
    patch({ expired: true });
    stream?.stop();
  }

  // ---- 스트림 ----

  function openStream() {
    const own = createEventStream({
      openEvents: (options) => api.openEvents(options),
      onReady: ({ resumed }) => { if (own === stream) onReady(!resumed, false); },
      onReset: () => { if (own === stream) onReady(true, true); },
      onEvent: (event) => { if (own === stream) receive(event); },
      onState: (value) => {
        if (own !== stream) return;
        const { chat } = store.get();
        if (value !== 'live' && chat.deliveryQueue !== undefined) {
          patch({ stream: value, chat: { ...chat, deliveryQueue: null } });
        } else {
          patch({ stream: value });
        }
      },
      onUnauthorized: () => { if (own === stream) onUnauthorized(); },
    });
    stream = own;
    own.start();
  }

  function onReady(full, reset) {
    const run = ++syncRun;
    store.update((state) => ({ ...state, chat: holdStreams(state.chat) }));
    // 위치를 잃었으면 메모리의 대화가 무엇을 놓쳤는지 알 수 없다.
    while (reset && recent.size) forgetOldest();
    for (const kept of recent.values()) kept.chat = holdStreams(kept.chat);
    // onReset은 onReady에 바로 이어서 온다. 한 번 미뤄 둘을 한 번의 읽기로 합친다.
    queueMicrotask(async () => {
      if (run !== syncRun) return;
      await readAll(full || !loaded, reset);
      if (run !== syncRun || store.get().expired) return;
      notify(liveListeners);
    });
  }

  function receive(event) {
    const { type, data } = event;
    const topicId = data.topic_id ?? data.topic?.id ?? data.pending?.topic_id ?? null;
    if (type !== 'agent.status' && deleted.has(topicId)) return;
    for (const events of journals) events.push(event);
    store.update((state) => dropOrigins(applyEvent(state, event), deleted));
    const kept = recent.get(topicId);
    if (kept) kept.chat = applyChatEvent(kept.chat, event);
    if (kept || topicId === store.get().topicId) store.update((state) => applyDeliveryEvent(state, event));
    countReply(event);
    // 주제의 상태가 그대로면 topic.updated가 따라오지 않으므로 새 글만으로 목록에 올린다(계약 11절).
    if (type === 'message.created' && !store.get().recents.items.some((item) => item.id === topicId)) queueList(loadRecents);
    if (type === 'topic.updated') {
      const { topic, previous_status: previous, reason } = data;
      keepTopic(topic);
      if (reason === 'created' && previous === null && data.takeoff === false && topic.continued_from) {
        void followContinuation(topic);
      }
      // 보관하면서 뺀 새 글이 아직 새 글인지는 서버가 안다.
      if (reason === 'unarchived') queueList(loadUnread);
      // 프로젝트의 요약 상태와 주제 수에는 이벤트가 없다(계약 8절).
      const changed = previous !== topic.status || ['created', 'archived', 'unarchived'].includes(reason);
      if (changed || !store.get().projects.some((item) => item.id === topic.project_id)) refreshProject(topic.project_id);
      openFirst();
      // 카드의 상태가 바뀌어도 이 이벤트만 온다. 바뀔 것이 남아 있을 때만 읽는다.
      const state = store.get();
      if (state.chat.topicId === topic.id && openSeq(state) !== Infinity) readMessages();
    }
    const { chat, stream: connection } = store.get();
    const queueChanged = chat.deliveryQueue !== undefined && changesDeliveryQueue(event, chat.topicId);
    if (queueChanged && chat.deliveryQueue !== null) patchChat({ deliveryQueue: null });
    if (!messageRun && (chat.refresh !== seenRefresh || (queueChanged && connection === 'live'))) readMessages();
    // 카드 없이 바로 바꾼 설정은 답이 끝날 때 이 이벤트로만 안다.
    if (type === 'message.completed') reloadChanged(data.message.setting_changes ?? []);
    notify(eventListeners, event);
  }

  function changesDeliveryQueue({ type, data }, topicId) {
    if (topicId === null) return false;
    if (type === 'topic.updated') {
      return data.topic.id === topicId && ['status', 'archived', 'unarchived'].includes(data.reason);
    }
    if (data.topic_id !== topicId || data.message?.follow_up || data.message?.reply_part) return false;
    if (type === 'message.created') {
      return Boolean(data.message?.delivery_id) || Boolean(data.deliveries?.length);
    }
    return type === 'message.completed' && ['done', 'failed'].includes(data.delivery?.state);
  }

  /** 목록 밖에 따로 가진 주제도 새 값으로 바꾼다. 보관한 주제에는 새 글 표시를 두지 않는다. */
  function keepTopic(topic) {
    if (openTopic?.id === topic.id) openTopic = topic;
    const kept = recent.get(topic.id);
    if (kept) kept.topic = topic;
    if (topic.archived && lastHeadTopic?.id === topic.id) clearHead();
    if (topic.archived) dropReply(topic.id);
  }

  // ---- 읽기 ----

  async function readAll(full, reset) {
    const link = linked;
    linked = null;
    const jobs = [readPending(), start(full)];
    const { topicId, found } = store.get();
    // 서랍의 목록과 새 글 표시는 대화를 여는 데 필요하지 않아 기다리지 않는다.
    readRecents({ restart: true });
    if (found) findTopics(found);
    if (link !== null) jobs.push(selectTopic(link));
    if (link === null || link === topicId) {
      jobs.push(readMessages({ replace: reset, restart: true }));
      // 앞에서 읽지 못한 주제의 프로젝트를 다시 찾는다.
      if (topicId !== null && !openTopic) jobs.push(findTopic(topicId));
    }
    // 이어받았어도 읽는다. 끊기기 전에 끝내 읽지 못했을 수 있고, 삭제는 이벤트로 오지 않는다(계약 11절).
    if (store.get().projectId !== null) jobs.push(readTopics());
    if (full) {
      jobs.push(readProjects());
      readPhotos();
    }
    await Promise.all(jobs);
  }

  async function start(full) {
    await readHead(full);
    await openStart();
  }

  /** 시작 프로젝트를 연다. 헤드의 프로젝트이고, 헤드를 모르거나 지정하지 않았으면 첫 일반 프로젝트다. */
  function openStart() {
    const { projectId, topicId, head, projects } = store.get();
    if (projectId !== null || topicId !== null || head.state === 'loading') return undefined;
    const first = head.state === 'ready' ? head.projectId : (projects.find((item) => item.kind !== 'head') || projects[0])?.id;
    return first ? showProject(first) : undefined;
  }

  async function readProjects() {
    const run = ++projectsRun;
    const { ok, stale, value, error, events } = await request(() => api.projects());
    if (stale || run !== projectsRun) return;
    loaded = ok;
    if (!ok) {
      if (!store.get().projects.length) patchTopics({ error: shownError(error) });
      return;
    }
    store.update((state) => mergeProjects(state, value, events));
    const { projectId, head } = store.get();
    // 목록에 없는 프로젝트는 내장 공간이거나 지워졌다. 읽어 보면 안다.
    if (projectId !== null && projectId !== head.projectId && !value.some((item) => item.id === projectId)) await refreshProject(projectId);
    await openStart();
  }

  /** `full`이면 헤드 프로젝트도 다시 읽는다. 아니면 처음 보거나 헤드가 바뀌었을 때만 읽는다. */
  async function readHead(full) {
    const run = ++headRun;
    headReads += 1;
    const { ok, stale, value, error } = await request(() => api.head());
    headReads -= 1;
    // 겹쳐 읽을 수 있다. 먼저 보낸 요청의 늦은 답이 새 답을 되돌리지 않는다.
    if (stale || run < headSeen) return;
    headSeen = run;
    const before = store.get().head;
    if (ok) {
      const { profile, project_id: projectId } = value;
      const state = !profile ? 'missing' : projectId ? 'ready' : 'error';
      const next = { state, profile: profile || null, projectId: projectId || null };
      if (Object.keys(next).some((key) => next[key] !== before[key])) patch({ head: next });
    } else if (before.state === 'loading' && error.kind !== 'unauthorized') {
      // 알고 있던 헤드는 한 번 읽지 못했다고 지우지 않는다.
      patch({ head: { ...before, state: 'error' } });
    }
    const { head, projects } = store.get();
    if (head.projectId === null) return;
    rememberHead();
    if (full || head.profile !== before.profile || !projects.some((item) => item.id === head.projectId)) refreshProject(head.projectId);
  }

  async function refreshHead() {
    await readHead(false);
    return store.get().head;
  }

  /** 직원 사진의 판. Hermes를 거치는 느린 요청이라 다른 읽기가 기다리지 않는다. */
  async function readPhotos() {
    const { ok, stale, value } = await request(() => api.agents());
    if (!ok || stale) return;
    const next = Object.fromEntries(value.items.map((item) => [item.profile, item.avatar_version]));
    store.update((state) => {
      const isSame = Object.keys(next).length === Object.keys(state.photos).length
        && Object.keys(next).every((profile) => next[profile] === state.photos[profile]);
      return isSame ? state : { ...state, photos: next };
    });
  }

  /** 프로젝트 하나를 다시 읽는다. 읽는 중에 또 부르면 끝난 뒤 한 번 더 읽는다. */
  function refreshProject(id) {
    const running = projectRuns.get(id);
    if (running) {
      running.again = true;
      return running.done;
    }
    const run = { again: false, done: null };
    projectRuns.set(id, run);
    run.done = pumpProject(id, run, projectRuns);
    return run.done;
  }

  async function pumpProject(id, run, runs) {
    let result;
    do {
      run.again = false;
      result = await request(() => api.project(id));
      if (result.stale) return;
      if (result.ok) store.update((state) => putProject(state, result.value, result.events));
    } while (run.again);
    runs.delete(id);
    if (result.error?.kind === 'not_found' && id !== store.get().head.projectId) dropProject(id);
  }

  /** 다른 곳에서 지운 프로젝트. 보고 있었다면 시작 프로젝트로 간다. */
  function dropProject(id) {
    store.update((state) => ({
      ...dropRows(state, (topic) => topic.project_id === id), projects: state.projects.filter((item) => item.id !== id),
    }));
    if (store.get().projectId !== id) return;
    leaveTopic();
    listed = null;
    topicsRun += 1;
    patch({ projectId: null, topics: { items: [], after: null, loading: false, error: null, complete: false } });
    openStart();
  }

  /**
   * 주제 목록을 다시 읽는다. 처음이면 첫 쪽부터 바로 보이고, 이미 보이는 목록은 끝까지 읽은 뒤 한 번에 바꾼다.
   * 끝까지 읽어 둔 목록은 읽는 중임을 드러내지 않는다. 드러내면 개수가 "미확인"으로 깜박인다.
   */
  async function readTopics() {
    const { projectId, topics } = store.get();
    const run = ++topicsRun;
    const isListed = listed === projectId;
    if (!isListed || !topics.complete || topics.error) patchTopics({ loading: true, error: null, complete: false });
    const result = await request(() => topicPages(run, projectId, null, isListed ? LIMITS.topicPages : 1));
    if (!takeTopics(run, projectId, 'first', result)) return;
    // 재시작 뒤에는 해시로만 찾는다. 직접 선택하거나 화면을 떠나면 더 찾지 않는다.
    const state = store.get();
    const digest = !lastHeadTopic && !state.topicId && projectId === state.head.projectId ? savedHead() : null;
    const checked = new Set();
    const matches = (topic) => {
      if (checked.has(topic.id)) return false;
      checked.add(topic.id);
      return headDigest(topic) === digest;
    };
    let match = digest && state.topics.items.find(matches);
    if (!isListed && state.topics.after !== null) {
      const more = readMoreTopics(LIMITS.topicPages - 1);
      if (digest && !match && !(await more)) return;
    }
    if (digest && !match) {
      const seen = new Set();
      for (;;) {
        const now = store.get();
        if (now.epoch !== state.epoch || now.projectId !== projectId || now.expired) return;
        if (now.topicId !== null) break;
        match = now.topics.items.find(matches);
        if (match) break;
        const { after, error, loading } = now.topics;
        if (!after || error || loading || seen.has(after)) break;
        seen.add(after);
        if (!(await readMoreTopics(LIMITS.topicPages))) return;
      }
    }
    listed = projectId;
    if (match && store.get().topicId === null) return selectTopic(match.id);
    await openFirst(Boolean(digest && !store.get().topics.complete));
  }

  async function readMoreTopics(count) {
    const { projectId, topics: { after } } = store.get();
    const run = ++topicsRun;
    patchTopics({ loading: true, error: null });
    const result = await request(() => topicPages(run, projectId, after, count));
    if (!result.stale && run === topicsRun && result.error?.kind === 'expired') return readTopics();
    if (result.stale || run !== topicsRun) return false;
    takeTopics(run, projectId, 'more', result);
    return true;
  }

  /** 이어진 쪽을 `count`쪽까지 읽어 하나로 잇는다. */
  async function topicPages(run, projectId, after, count) {
    let page = await api.topics(projectId, { after, limit: LIMITS.topics });
    for (let read = 1; read < count && page.page.after !== null && run === topicsRun; read += 1) {
      const next = await api.topics(projectId, { after: page.page.after, limit: LIMITS.topics });
      page = { items: [...page.items, ...next.items], page: next.page };
    }
    return page;
  }

  function takeTopics(run, projectId, mode, { ok, stale, value, error, events }) {
    if (stale || run !== topicsRun) return false;
    if (!ok) {
      patchTopics({ loading: false, error: shownError(error) });
      return false;
    }
    const page = { ...value, items: value.items.filter((item) => !deleted.has(item.id)) };
    const { drafts, sends } = store.get();
    const written = [...new Set([...Object.keys(drafts), ...sends.map((item) => item.topicId)])]
      .filter((id) => !isNewTopic(id) && [projectId, undefined].includes(topicOf(id)?.project_id));
    store.update((state) => mergeTopicPage(state, projectId, page, mode, events, openTopic));
    const { topics, topicId } = store.get();
    openTopic = topics.items.find((item) => item.id === topicId) || openTopic;
    rememberHead();
    // 다른 기기에서 지운 주제는 목록에서만 빠진다. 거기에 쓰던 글이 있으면 지워졌는지 읽어 본다.
    if (topics.complete) for (const id of written) if (!topics.items.some((item) => item.id === id)) act(id, () => api.topic(id));
    return true;
  }

  function showProject(projectId) {
    const mine = openTopic && openTopic.project_id === projectId && !openTopic.archived ? [openTopic] : [];
    listed = null;
    patch({ projectId, topics: { items: mine, after: null, loading: true, error: null, complete: false } });
    if (!projectRuns.has(projectId) && !store.get().projects.some((item) => item.id === projectId)) refreshProject(projectId);
    return readTopics();
  }

  /** 관제실은 마지막 일반 대화, 그 밖에는 편명이 가장 큰 주제를 연다. 읽음으로 치지는 않는다. */
  async function openFirst(temporary = false) {
    const { projectId, topicId, topics } = store.get();
    if (topicId !== null || projectId === null || listed !== projectId || !topics.items.length) return undefined;
    if (projectId === store.get().head.projectId && lastHeadTopic && !deleted.has(lastHeadTopic.id)) {
      const id = lastHeadTopic.id;
      let row = topics.items.find((item) => item.id === id);
      if (!row && topics.after !== null) {
        const run = topicsRun;
        const result = await request(() => api.topic(id));
        const current = store.get();
        if (result.stale || current.projectId !== projectId || current.topicId !== null) return;
        if (run !== topicsRun || current.expired) return;
        if (!result.ok && !isGone(result.error) && result.error.kind !== 'forbidden') temporary = true;
        const updated = result.events.findLast((event) => event.type === 'topic.updated' && event.data.topic.id === id);
        row = updated?.data.topic ?? current.topics.items.find((item) => item.id === id) ?? result.value;
      }
      if (row?.id === id && row.project_id === projectId && !row.secret && !row.archived && !deleted.has(id)) {
        return selectTopic(id, { known: row });
      }
      if (!temporary) clearHead();
    }
    const first = store.get().topics.items[0];
    if (first) return selectTopic(first.id, { temporary });
  }

  /** 열린 주제의 최신 페이지를 읽는다. 한 번에 하나만 돌고, 도는 중에 다시 부르면 끝난 뒤 한 번 더 읽는다. `reach`는 꼭 다시 읽을 글의 순번이다. */
  function readMessages({ replace = false, restart = false, reach = Infinity } = {}) {
    const { topicId } = store.get().chat;
    if (topicId === null) return Promise.resolve();
    const current = messageRun?.topicId === topicId ? messageRun : null;
    if (current && !restart) {
      current.again = true;
      current.reach = Math.min(current.reach, reach);
      return current.done;
    }
    const run = {
      topicId, replace: replace || Boolean(current?.replace), reach: Math.min(reach, current?.reach ?? Infinity), again: false, done: null,
    };
    messageRun = run;
    if (!store.get().chat.items.length) patchChat({ loading: true });
    run.done = pumpMessages(run);
    return run.done;
  }

  async function pumpMessages(run) {
    try {
      do {
        run.again = false;
        seenRefresh = store.get().chat.refresh;
        const sync = syncRun;
        const since = rateTime;
        const result = await request(() => latestPage(run));
        if (result.stale || messageRun !== run || store.get().chat.topicId !== run.topicId) return;
        if (isGone(result.error)) return dropTopic(run.topicId);
        if (!result.ok) {
          const { deliveryQueue } = store.get().chat;
          return patchChat({ loading: false, error: shownError(result.error), deliveryQueue: deliveryQueue === undefined ? undefined : null });
        }
        const mode = run.replace ? 'replace' : 'latest';
        run.replace = false;
        if (takeMessages(run.topicId, mode, result, since, sync)) run.again = true;
        confirmedTopic = run.topicId;
        rememberHead();
      } while (run.again || store.get().chat.refresh !== seenRefresh);
    } finally {
      // 여기서 바로 비워야 끝난 직후에 온 빈틈 이벤트가 새 읽기를 시작한다.
      if (messageRun === run) messageRun = null;
    }
  }

  /** `since`는 이 페이지를 요청할 때의 rateTime. */
  function takeMessages(topicId, mode, { value, events }, since, sync = syncRun) {
    const queueRead = mode !== 'older' && value.delivery_queue !== undefined;
    const sameStream = syncRun === sync && store.get().stream === 'live';
    const queueChanged = queueRead && sameStream && events.some((event) => changesDeliveryQueue(event, topicId));
    // 조회 중에 큐가 바뀌면 이벤트로 순위를 짐작하지 않고 최신 배열을 한 번 더 받는다.
    const page = queueRead && (!sameStream || queueChanged) ? { ...value, delivery_queue: null } : value;
    store.update((state) => advanceDeliveries(replayMessages(mergeMessagePage(state, topicId, page, mode), events), value.items));
    // 요청을 잃은 뒤에는 해당 카드를 다시 읽었을 때만 잠금을 푼다. 빈 페이지·조회 실패는 근거가 아니다.
    const { choiceAnswers } = store.get();
    if (Object.values(choiceAnswers).includes('checking')) {
      const ids = value.items.flatMap(choiceCards).map(({ id }) => id).filter((id) => choiceAnswers[id] === 'checking');
      if (ids.length) store.update((state) => ({ ...state, choiceAnswers: ids.reduce(without, state.choiceAnswers) }));
    }
    const fresh = value.items.filter((item) => rated.get(item.id) <= since).map((item) => item.id);
    if (fresh.length) {
      for (const id of fresh) rated.delete(id);
      store.update((state) => ({ ...state, ratings: fresh.reduce(without, state.ratings) }));
    }
    return queueChanged;
  }

  /**
   * 최신 페이지. 가진 대화와 사이가 비거나 분리된 앞 답이나 상태가 바뀔 카드가 더 앞에 있으면 이전 페이지를 이어 읽는다.
   * 빈틈을 끝내 못 메우면 mergeMessagePage가 교체한다.
   */
  async function latestPage(run) {
    const { topicId, replace, reach } = run;
    let page = await api.messages(topicId, { limit: LIMITS.messages, includeQueue: true });
    for (let count = 0; page.page.before && page.items.length; count += 1) {
      const state = store.get();
      if (messageRun !== run || state.chat.topicId !== topicId) break;
      const first = page.items[0].seq;
      // 화면에 보이는 앞 답과 대기 중인 고르기 카드는 일반 빈틈의 한도와 관계없이 함께 읽는다.
      // 교체할 때 읽던 줄이 첫 줄이 되면 그 위로 걸쳐 보이던 내용도 빠진다.
      const atEdge = replace && reading?.topicId === topicId && first >= reading.seq && first > state.chat.items[0]?.seq;
      const required = atEdge || first > openChoiceSeq(state.chat.items) || needsReplyPage(state.chat.items, page, replace);
      const short = hasGap(state.chat.items, page) || first > Math.min(reach, openSeq(state));
      if (!required && (!short || replace || count >= GAP_PAGES)) break;
      let older;
      try {
        older = await api.messages(topicId, { before: page.page.before, limit: LIMITS.messages });
      } catch (error) {
        if (required || toInfo(error).kind === 'unauthorized') throw error;
        break;
      }
      if (!older.items.length || older.items[0].seq >= page.items[0]?.seq) break;
      page = { ...page, items: [...older.items, ...page.items], page: { ...page.page, before: older.page.before } };
    }
    return page;
  }

  async function loadOlder() {
    const { topicId, before, loading, loadingOlder } = store.get().chat;
    if (before === null || loading || loadingOlder) return;
    patchChat({ loadingOlder: true, error: null });
    const since = rateTime;
    const result = await request(() => api.messages(topicId, { before, limit: LIMITS.messages }));
    const { chat } = store.get();
    if (result.stale || chat.topicId !== topicId) return;
    if (isGone(result.error)) return dropTopic(topicId);
    patchChat({ loadingOlder: false });
    // 그 사이 최신 페이지로 바뀌었으면 이 페이지는 이어지지 않는다.
    if (chat.before !== before) return;
    if (result.ok) {
      takeMessages(topicId, 'older', result, since);
    } else if (result.error.kind === 'expired') {
      await readMessages({ replace: true, restart: true });
    } else {
      patchChat({ error: shownError(result.error) });
    }
  }

  async function loadMoreTopics() {
    const { after, loading } = store.get().topics;
    if (after === null || loading) return;
    await readMoreTopics(1);
  }

  async function readPending() {
    const run = ++pendingRun;
    store.update((state) => ({ ...state, pendingInfo: { ...state.pendingInfo, loading: true } }));
    const { ok, stale, value, events } = await request(() => api.pending());
    if (stale || run !== pendingRun) return;
    if (ok) {
      const left = (items) => (items || []).filter((item) => !deleted.has(item.topic_id));
      const list = { ...value, items: left(value.items), card_topics: left(value.card_topics) };
      store.update((state) => dropOrigins(mergePending(state, list, events), deleted));
    } else {
      store.update((state) => ({ ...state, pendingInfo: { ...state.pendingInfo, loading: false, loaded: false } }));
    }
    settleUnsure(ok);
    if (ok) return;
    // 승인 카드가 빠진 것은 화면에서 알 수 없다. 스트림이 이어진 동안은 읽힐 때까지 다시 읽는다.
    setTimeout(() => {
      if (run === pendingRun && store.get().stream === 'live') readPending();
    }, PENDING_RETRY_MS);
  }

  // ---- 서랍의 목록 ----

  const isAlive = ({ data }) => !deleted.has(data.topic?.id ?? data.topic_id);
  const livingRows = ({ value, events }) => [{ ...value, items: value.items.filter((item) => !deleted.has(item.id)) }, events.filter(isAlive)];

  function stopListTimer() {
    clearTimeout(listTimer);
    listTimer = null;
    dueLists = new Set();
  }

  function queueList(load) {
    dueLists.add(load);
    listTimer ??= setTimeout(() => readLists([...dueLists]), TIMING.listsMs);
  }

  /** 최근 대화와 새 글 목록을 다시 읽는다. 둘은 서로의 응답을 기다리지 않는다. `restart`면 앞의 응답을 버리고 새로 읽는다. */
  const readRecents = ({ restart = false } = {}) => readLists([loadRecents, loadUnread], restart);

  async function readLists(loads, restart = false) {
    // 모으던 글은 지금 시작하거나 이어서 할 읽기에 들어 있다.
    stopListTimer();
    const { phase, expired } = store.get();
    if (phase !== 'ready' || expired) return;
    await Promise.all(loads.map((load) => readList(load, restart)));
  }

  /** 목록 하나를 읽는다. 도는 중에 다시 부르면 끝난 뒤 한 번 더 읽는다. */
  function readList(load, restart) {
    const current = listRuns.get(load);
    if (current && (!restart || load === loadUnread)) {
      // 재연결 전 새 글 응답은 버리되 기존 요청이 끝난 뒤 다음 요청을 보낸다.
      if (restart) current.discard = true;
      current.again = true;
      return current.done;
    }
    const run = { again: false, done: null };
    listRuns.set(load, run);
    run.done = pumpList(load, run);
    return run.done;
  }

  async function pumpList(load, run) {
    const isCurrent = () => listRuns.get(load) === run;
    do {
      run.again = false;
      await load(run, isCurrent);
      if (!isCurrent()) return;
    } while (run.again && !store.get().expired);
    listRuns.delete(load);
  }

  async function loadRecents(_run, isCurrent) {
    patchRecents({ loading: true, error: null });
    const result = await request(() => api.recentTopics({ limit: LIMITS.recents, priority: true }));
    if (result.stale || !isCurrent()) return;
    if (result.ok) store.update((state) => mergeRecents(state, ...livingRows(result)));
    else patchRecents({ loading: false, error: shownError(result.error) });
  }

  /** 읽지 못하면 있던 표시를 그대로 둔다. 표시일 뿐이라 오류는 알리지 않는다. */
  async function loadUnread(run, isCurrent) {
    clearTimeout(unreadRetry);
    unreadRetry = null;
    if (isHidden()) return;
    run.discard = false;
    patch({ unreadLoaded: false });
    const { ok, stale, value, events } = await request(() => api.unreadTopics());
    if (stale || !isCurrent() || run.discard) return;
    if (!ok) {
      if (run.again || isHidden()) return;
      unreadRetry = setTimeout(() => {
        unreadRetry = null;
        const { stream, expired } = store.get();
        if (!isHidden() && stream === 'live' && !expired) readList(loadUnread, false);
      }, unreadDelay);
      unreadDelay = Math.min(unreadDelay * 2, 60000);
      return;
    }
    unreadDelay = PENDING_RETRY_MS;
    const listed = new Set(value.items.map((item) => item.topic_id));
    const arrived = new Set(events.filter(isArrival).map(({ data }) => data.topic_id));
    // 읽는 사이 보관했으면 응답에 남아 있어도 되살리지 않는다. 그 사이 풀렸으면 다시 읽을 차례가 잡혀 있다.
    const archived = new Set(events.filter(({ type, data }) => type === 'topic.updated' && data.topic.archived).map(({ data }) => data.topic.id));
    for (const { topic_id: id, project_id: projectId, seq } of value.items) {
      if (deleted.has(id) || archived.has(id)) continue;
      noteReply(id, { latest: seq, projectId });
      const { read } = replies.get(id);
      // 앞서 보낸 읽음이 실패했거나 아직 닿지 않았다.
      if (seq <= read) sendRead(id, read);
    }
    for (const [id, { latest, read }] of replies) {
      if (latest <= read || listed.has(id)) continue;
      // 응답이 그 글보다 먼저 만들어졌는지, 다른 기기가 벌써 읽었는지 알 수 없다. 한 번 더 읽으면 안다.
      if (arrived.has(id)) run.again = true;
      else dropReply(id);
    }
    if (!run.again) patch({ unreadLoaded: true });
  }

  /** 프로젝트 안 목록이나 검색. 마지막 요청만 반영한다. 같은 것을 다시 찾으면 줄을 둔 채 다시 읽는다. */
  async function findTopics({ projectId = null, q = '' } = {}) {
    const { phase, found } = store.get();
    if (phase !== 'ready') return;
    const run = ++foundRun;
    const kept = found?.projectId === projectId && found.q === q ? found : { projectId, q, items: [], truncated: false };
    patch({ found: { ...kept, loading: true, error: null } });
    const result = await request(() => api.recentTopics({ projectId, q, limit: LIMITS.found, priority: true }));
    if (result.stale || run !== foundRun) return;
    if (result.ok) store.update((state) => mergeFound(state, ...livingRows(result)));
    else patch({ found: { ...store.get().found, loading: false, error: shownError(result.error) } });
  }

  function clearFound() {
    foundRun += 1;
    patch({ found: null });
  }

  /** 아는 주제의 최신 값. 다른 프로젝트의 것도 찾고, 모르면 null이다. */
  function topicOf(id) {
    const { topics, recents, found, grouping } = store.get();
    const row = (list) => list?.items.find((item) => item.id === id);
    return row(topics) ?? row(recents) ?? row(found) ?? (openTopic?.id === id ? openTopic : recent.get(id)?.topic)
      ?? grouping?.rows.find((item) => item.id === id) ?? null;
  }

  // ---- 선택 ----

  /** 새 주제를 읽는 동안에도 원래 화면을 남긴다. 중간에 다른 주제를 다녀왔다면 그 선택이 우선이다. */
  async function followContinuation(topic) {
    const { id, project_id: project, continued_from: source } = topic;
    if (continuations.has(id) || !id || !source || id === source || topic.archived || topic.secret) return;
    continuations.add(id);
    const current = topicSelection;
    function watching() {
      const state = store.get();
      return topicSelection === current && state.phase === 'ready' && !state.expired && !isHidden() && state.stream === 'live'
        && !state.sheet && !state.drawer && !state.confirm && !state.artifact && !state.secureScreen
        && !IN_CALL.includes(state.voice.phase) && state.head.state === 'ready' && state.head.projectId === project
        && state.projectId === project && state.topicId === source && state.chat.topicId === source
        && temporaryTopic !== source && confirmedTopic === source && openTopic?.id === source && openTopic.project_id === project
        && !openTopic.archived && !openTopic.secret && !state.chat.error && !state.chat.loading
        && !state.chat.latestUnconfirmed
        && !state.drafts[source]?.text && !state.uploads[source]?.length;
    }
    // 원본 연결은 위 최초 생성 이벤트로만 확인한다. 현재 조회와 상태 이벤트에는 그 키가 없다.
    const available = (target) => target?.id === id && target.project_id === project && !target.archived && !target.secret;
    const topicFromEvents = (events) => events.findLast(({ type, data }) => type === 'topic.updated' && data.topic.id === id)?.data.topic;
    let verifyTarget = false;
    while (watching() && !deleted.has(id)) {
      const sync = syncRun;
      let target = topicOf(id) ?? topic;
      if (verifyTarget) {
        const current = await request(() => api.topic(id));
        if (!watching() || deleted.has(id)) return;
        if (sync !== syncRun) continue;
        if (!current.ok || current.stale) return;
        target = topicFromEvents(current.events) ?? current.value;
      }
      if (!available(target)) return;
      const since = rateTime;
      const result = await request(() => api.messages(id, { limit: LIMITS.messages, includeQueue: true }));
      if (!watching() || deleted.has(id)) return;
      if (sync !== syncRun) {
        verifyTarget = true;
        continue;
      }
      if (!result.ok || result.stale) return;
      const updated = topicFromEvents(result.events) ?? (verifyTarget ? target : topicOf(id) ?? target);
      if (!available(updated)) return;
      temporaryTopic = null;
      await openChat(id, null, updated, { result, since, source, sync });
      return;
    }
  }

  /** 열린 대화를 메모리에 두고 비운다. 아직 읽지 못한 대화는 두지 않는다. */
  function keepChat() {
    const { topicId, chat } = store.get();
    if (topicId === null || chat.loading || deleted.has(topicId)) return;
    // 다시 열면 메시지는 바로 보여도 그동안 바뀌었을 수 있는 순위는 새 조회로 확인한다.
    const deliveryQueue = chat.deliveryQueue === undefined ? undefined : null;
    recent.set(topicId, { topic: openTopic, chat: { ...chat, loadingOlder: false, error: null, deliveryQueue } });
    if (recent.size > LIMITS.recentTopics) forgetOldest();
  }

  function forgetOldest() {
    const [id, { chat }] = recent.entries().next().value;
    recent.delete(id);
    for (const item of chat.items) rated.delete(item.id);
    store.update((state) => forgetMessages(state, chat.items));
  }

  function leaveTopic() {
    lastHeadTopic?.controller?.abort();
    keepChat();
    openTopic = null;
    messageRun = null;
    patch({ topicId: null, chat: emptyChat(null), focusPending: null, notices: {}, artifact: null });
  }

  /** 프로젝트를 바꾸고 첫 주제를 연다. 지금 프로젝트면 목록만 다시 읽는다. */
  function selectProject(id) {
    if (id === store.get().projectId) return readTopics();
    leaveTopic();
    return showProject(id);
  }

  /** 주제를 연다. 상태는 부른 즉시 바뀌고, 돌려주는 값은 대화를 읽은 결과다. */
  async function selectTopic(id, { focusPending = false, known, temporary = false } = {}) {
    if (deleted.has(id)) return { ok: false, error: GONE };
    topicSelection += 1; // 서랍에서 지금 보는 주제를 다시 고른 경우도 대기 중인 자동 이동보다 우선한다.
    temporaryTopic = temporary ? id : null;
    const focus = focusPending ? id : null;
    if (id === store.get().topicId) {
      patch({ artifact: null, focusPending: focus });
      rememberHead();
      if (store.get().chat.error) await readMessages({ restart: true });
    } else {
      await openChat(id, focus, known);
    }
    const { topicId, chat } = store.get();
    if (deleted.has(id)) return { ok: false, error: GONE };
    const error = topicId === id ? chat.error : null;
    return { ok: error === null, error };
  }

  async function openChat(id, focusPending, known = topicOf(id), firstPage = null) {
    const { pending, projectId } = store.get();
    const kept = recent.get(id);
    recent.delete(id);
    lastHeadTopic?.controller?.abort();
    keepChat();
    confirmedTopic = null;
    openTopic = known?.isPartial ? null : known;
    patch({ topicId: id, chat: kept?.chat || emptyChat(id), focusPending, notices: {}, artifact: null });
    if (firstPage) {
      messageRun = null;
      seenRefresh = 0;
      const queueChanged = takeMessages(id, 'replace', firstPage.result, firstPage.since, firstPage.sync);
      confirmedTopic = id;
      rememberHead();
      // 다음 프레임 전에 도착하는 입력과 붙여넣기도 같은 주제에서 받는다.
      notify(continuationListeners, firstPage.source);
      if (queueChanged || store.get().chat.refresh !== 0) await readMessages();
      return;
    }
    const jobs = [readMessages({ restart: true })];
    // 대기가 생긴 직원 주제를 바로 열 수도 있으므로 답할 주제와 함께 찾는다.
    const waiting = pending.find((item) => item.topic_id === id);
    const target = known?.project_id || waiting?.project_id || pending.map(answerTopic).find((item) => item.topicId === id)?.projectId;
    if (target && target !== projectId) jobs.push(showProject(target));
    if (!known || known.isPartial) jobs.push(findTopic(id));
    await Promise.all(jobs);
  }

  /** 목록에 없는 주제를 읽어 프로젝트를 맞춘다. */
  async function findTopic(id) {
    const result = await request(() => api.topic(id));
    if (result.stale || store.get().topicId !== id) return;
    if (isGone(result.error)) return dropTopic(id);
    if (!result.ok) {
      if (result.error.kind === 'not_found') patchChat({ loading: false, error: result.error });
      return;
    }
    const updated = result.events.filter((event) => event.type === 'topic.updated' && event.data.topic.id === id).at(-1);
    openTopic = updated ? updated.data.topic : result.value;
    rememberHead();
    if (store.get().projectId === openTopic.project_id) {
      store.update((state) => applyEvent(state, { type: 'topic.updated', data: { topic: openTopic } }));
    } else {
      await showProject(openTopic.project_id);
    }
  }

  /** 알림에서 누른 주제. 아직 들어가기 전이면 기억했다가 목록을 읽을 때 연다. */
  function openFromLink({ topicId }) {
    const { phase, expired } = store.get();
    if (phase === 'ready' && !expired) return selectTopic(topicId);
    linked = topicId;
    return Promise.resolve({ ok: true, error: null });
  }

  function clearFocus(topicId) {
    store.update((state) => (state.focusPending === topicId ? { ...state, focusPending: null } : state));
  }

  async function reload() {
    const { phase, expired } = store.get();
    if (phase !== 'ready' || expired) return;
    stream.wake();
    await readAll(true, false);
  }

  function setDraft(topicId, draft) {
    store.update((state) => ({ ...state, drafts: draft ? { ...state.drafts, [topicId]: draft } : without(state.drafts, topicId) }));
  }

  // ---- 주제와 답의 동작 ----

  /** 주제가 이미 지워졌다는 답이면 화면에서도 뺀다. */
  async function act(topicId, call) {
    const result = await request(call);
    if (!result.stale && isGone(result.error)) dropTopic(topicId);
    return result;
  }

  /** 바뀐 칸만 고친다. 응답의 주제 전체로 덮으면 그 사이 이벤트로 온 상태를 되돌릴 수 있다. */
  function changeTopic(id, values) {
    const known = topicOf(id);
    if (!known) return;
    const topic = { ...known, ...values };
    keepTopic(topic);
    // 먼저 떠난 목록 요청이 옛 제목이나 보관한 줄을 되살리지 않도록 이벤트로 남긴다.
    const event = { type: 'topic.updated', data: { topic } };
    for (const events of journals) events.push(event);
    store.update((state) => applyEvent(state, event));
  }

  async function renameTopic(id, title) {
    const result = await act(id, () => api.renameTopic(id, title));
    if (result.ok && !result.stale) changeTopic(id, { title: result.value.title });
    return outcome(result);
  }

  const pinTopic = (id, pinned) => once(`pin ${id} ${pinned}`, async () => {
    const result = await act(id, () => api.pinTopic(id, pinned));
    if (result.ok && !result.stale) {
      const order = result.value.pin_order;
      // 같은 고정이 이미 이벤트로 왔다면 그 뒤 다른 기기에서 바꾼 상태가 더 최신이다.
      const applied = result.events.some(({ type, data }) => type === 'topic.updated' && data.topic.id === id
        && (data.topic.archived || data.topic.pin_order === order));
      if (!applied) changeTopic(id, { pin_order: order });
    }
    return outcome(result);
  });

  const archiveTopic = (id) => once(`archive ${id}`, async () => {
    const result = await act(id, () => api.archiveTopic(id));
    if (result.ok && !result.stale) {
      changeTopic(id, { archived: true, pin_order: undefined });
      if (store.get().topicId === id) {
        leaveTopic();
        openFirst();
      }
    }
    return outcome(result);
  });

  const deleteTopic = (id) => once(`delete ${id}`, async () => {
    const result = await request(() => api.deleteTopic(id));
    if (result.stale) return outcome(result);
    let isDeleted = result.ok || isGone(result.error);
    if (!isDeleted && ['network', 'server'].includes(result.error.kind)) {
      // 지우기는 다시 보내지 않는다. 결과를 모르면 주제가 남아 있는지 읽어 본다.
      const check = await request(() => api.topic(id));
      if (check.stale) return outcome(check);
      isDeleted = isGone(check.error);
    }
    if (!isDeleted) return outcome(result);
    dropTopic(id, { isMine: true });
    return { ok: true, error: null };
  });

  /**
   * 지워진 주제를 어디서나 뺀다. 삭제에는 이벤트가 없어 지운 기기와 404를 받은 기기가 각자 한다. 열려 있었다면 첫 주제로 간다.
   * 이 화면에서 지운 것(`isMine`)이 아니면 거기에 쓰던 글을 보인다.
   */
  function dropTopic(id, { isMine = false } = {}) {
    if (deleted.has(id)) return;
    deleted.add(id);
    if (lastHeadTopic?.id === id) clearHead();
    const { topicId, chat, drafts, sends } = store.get();
    const texts = [...sends.filter((item) => item.topicId === id), drafts[id]].map((item) => item?.text.trim()).filter(Boolean);
    const isOpen = topicId === id;
    const kept = recent.get(id);
    const topic = topicOf(id);
    recent.delete(id);
    replies.delete(id);
    store.update((state) => forgetMessages(removeTopic(state, id), (isOpen ? chat : kept?.chat)?.items || []));
    notify(goneListeners, id);
    if (!isMine && texts.length) offerText(texts.join('\n\n'));
    if (topic) refreshProject(topic.project_id);
    if (!isOpen) return;
    leaveTopic();
    if (store.get().projectId === null) openStart();
    else openFirst();
  }

  /** 다른 확인이 끝나면 쓰던 글과 못 보낸 글을 보인다. 답하기 전에 또 오면 이어 붙여 한 창에 보인다. */
  async function offerText(text) {
    const { epoch } = store.get();
    const shown = offered ? `${offered}\n\n${text}` : text;
    offered = shown;
    const agreed = await ui.confirm({ title: '주제가 지워졌어요', body: `닫으면 쓰던 글이 사라져요.\n\n${shown}`, action: '쓰던 글 복사', keepOpen: true });
    if (store.get().epoch !== epoch || offered !== shown) return; // 이어 붙인 창이 대신한다
    offered = '';
    if (!agreed) return;
    try {
      await window.navigator.clipboard.writeText(shown);
    } catch {
      if (store.get().epoch !== epoch) return;
      ui.toast('쓰던 글을 복사하지 못했어요.', { tone: 'error' });
      return offerText(shown);
    }
    if (store.get().epoch === epoch) ui.toast('쓰던 글을 복사했어요.');
  }

  const interrupt = (topicId) => once(`stop ${topicId}`, async () => outcome(await act(topicId, () => api.interrupt(topicId))));

  /**
   * 실패한 전달을 다시 시도한다. 성공한 뒤 다시 부르면 보내지 않고 성공으로 답한다.
   * 서버는 같은 재시도를 두 번 받아 준다. 응답을 잃었으면 다음에 누를 때 이미 시작한 답이 있는지 먼저 읽어 본다.
   */
  const retryDelivery = (id) => once(`retry ${id}`, async () => {
    if (retried.has(id)) return { ok: true, error: null };
    const { topicId, chat } = store.get();
    const failed = chat.items.find((message) => !message.reply_part && message.delivery_id === id);
    if (failed && unsureRetries.has(id)) {
      const latest = await request(() => api.messages(topicId, { limit: LIMITS.messages }));
      if (!latest.ok || latest.stale) return outcome(latest);
      if (latest.value.items.some((message) => isRetryOf(message, failed, unsureRetries.get(id)))) {
        retried.add(id);
        return { ok: true, error: null };
      }
    }
    const result = await request(() => api.retryDelivery(id));
    if (result.ok && !result.stale) {
      retried.add(id);
      putDeliveries(result.value.deliveries, { onlyKnown: true });
    } else if (['network', 'server'].includes(result.error?.kind) && !unsureRetries.has(id)) {
      unsureRetries.set(id, { since: chat.items.at(-1)?.seq ?? 0, ids: new Set(chat.items.map((message) => message.id)) });
    }
    return outcome(result);
  });

  /**
   * `since` 뒤에 같은 직원이 시작한 답이고, 다른 글의 답으로 알려진 것이 아니면 그 재시도의 답이다.
   * 그때 이미 있던 답(`ids`)도 끼워 넣기로 seq가 커질 수 있다(계약 6절 moved).
   */
  function isRetryOf(message, failed, { since, ids }) {
    if (message.author_kind !== 'agent' || message.author_profile !== failed.author_profile || message.follow_up) return false;
    if (message.seq <= since || ids.has(message.id)) return false;
    const known = Object.values(store.get().deliveries);
    const owner = known.find((list) => list.some((item) => item.id === message.delivery_id));
    return !owner || owner.some((item) => item.id === failed.delivery_id);
  }

  /** 전송·시작 응답의 전달. 이벤트보다 늦게 와도 이미 시작한 답까지 맞춘다. */
  function putDeliveries(deliveries, options) {
    store.update((state) => {
      const ids = new Set(deliveries.map((item) => item.message_id));
      const next = [...ids].reduce((all, id) => recordDeliveries(all, id, deliveries, options), state);
      return advanceDeliveries(next, next.chat.items);
    });
  }

  /** 답을 평가한다. null이면 취소. 저장에 실패하면 앞의 선택으로 돌아간다. */
  async function rate(messageId, value) {
    const { chat, ratings } = store.get();
    const message = chat.items.find((item) => item.id === messageId);
    const known = ratings[messageId];
    if (!message || known?.saving) return { ok: false, error: null };
    const before = known ? known.value : message.rating ?? null;
    rated.delete(messageId);
    patch({ ratings: { ...ratings, [messageId]: { value, saving: true, error: null } } });
    const result = await request(() => api.rate(messageId, value));
    // 그 사이 주제가 지워졌거나 메모리에서 밀려났으면 남기지 않는다.
    if (result.stale || !store.get().ratings[messageId]) return outcome(result);
    rateTime += 1;
    rated.set(messageId, rateTime);
    const saved = result.ok
      ? { value: result.value.rating ?? null, saving: false, error: null }
      : { value: before, saving: false, error: shownError(result.error) };
    store.update((state) => ({ ...state, ratings: { ...state.ratings, [messageId]: saved } }));
    return outcome(result);
  }

  // ---- 헤드가 바꾼 설정(계약 6절) ----

  function patchAnswer(key, values) {
    store.update((state) => {
      const known = state.settingAnswers[key] ?? { skipped: [], sending: false, undoSent: false };
      return { ...state, settingAnswers: { ...state.settingAnswers, [key]: { ...known, ...values } } };
    });
  }

  /** 카드에서 줄 하나의 체크를 끄거나 켠다. 상태에 두어 다시 그리거나 주제를 옮겨도 남는다. */
  function skipSetting(cardId, changeId, isSkipped) {
    const others = (store.get().settingAnswers[cardId]?.skipped ?? []).filter((id) => id !== changeId);
    patchAnswer(cardId, { skipped: isSkipped ? [...others, changeId] : others });
  }

  const answerSettingCard = (message, cardId, body) => changeSettings(message, cardId, () => api.answerSettingCard(cardId, body));
  const undoSetting = (message, changeId) => changeSettings(message, changeId, () => api.undoSetting(changeId));

  /** `message`는 그 줄이 붙은 답, `key`는 카드 id 또는 변경 id다. 보내는 중에 다시 누르면 보내지 않는다. */
  async function changeSettings({ topic_id: topicId, seq }, key, call) {
    if (store.get().settingAnswers[key]?.sending) return { ok: false, error: null };
    patchAnswer(key, { sending: true });
    const result = await request(call);
    if (result.stale) return outcome(result);
    if (result.ok) {
      const { changes, topic } = result.value;
      const undoSent = changes.some(({ id, state }) => id === key && state === 'applied');
      if (undoSent) patchAnswer(key, { sending: false, undoSent });
      else store.update((state) => ({ ...state, settingAnswers: without(state.settingAnswers, key) }));
      takeAnswer(topicId, 'setting.changed', { changes }, topic);
      reloadChanged(changes);
    } else {
      patchAnswer(key, { sending: false });
      const isOutdated = ['not_found', 'conflict'].includes(result.error.kind);
      if (isOutdated && store.get().chat.topicId === topicId) readMessages({ reach: seq });
    }
    return outcome(result);
  }

  /** 카드의 응답을 대화와 주제에 반영한다. */
  function takeAnswer(topicId, type, values, topic) {
    // 이 주제가 지워졌다(설정 카드가 지우기도 한다). 삭제에는 이벤트가 없다.
    if (topic === null) return dropTopic(topicId);
    // 응답보다 먼저 떠난 페이지 요청이 옛 상태를 되살리지 않도록 이벤트로 남긴다.
    const event = { type, data: { topic_id: topicId, ...values } };
    for (const events of journals) events.push(event);
    store.update((state) => applyEvent(state, event));
    const kept = recent.get(topicId);
    if (kept) kept.chat = applyChatEvent(kept.chat, event);
    if (topic) changeTopic(topicId, { setting_waiting: topic.setting_waiting });
  }

  /** 단추 하나를 선점한다. 응답이 불확실하면 다시 보내지 않고 같은 글을 새로 읽는다. */
  async function answerChoiceCard({ id, topic_id: topicId, seq }, cardId, optionId) {
    const { chat, choiceAnswers } = store.get();
    const current = choiceCards(chat.items.find((message) => message.id === id)).find((card) => card.id === cardId);
    if (chat.topicId !== topicId || choiceAnswers[cardId] || !current || !optionsFor(current).some((option) => option.id === optionId)) {
      return { ok: false, error: null };
    }
    const lock = (value) => store.update((state) => ({ ...state, choiceAnswers: value
      ? { ...state.choiceAnswers, [cardId]: value } : without(state.choiceAnswers, cardId) }));
    lock('sending');
    let conflict;
    const result = await request(async () => {
      try {
        const reply = await api.answerChoiceCard(topicId, cardId, optionId);
        if (reply?.topic?.id !== topicId || reply.card?.id !== cardId || reply.card.state !== 'answered' || reply.card.selected_id !== optionId) {
          throw new ApiError({ kind: 'server' });
        }
        return reply;
      } catch (error) {
        if (error.kind === 'conflict') conflict = error.details?.card;
        throw error;
      }
    });
    if (result.stale) return outcome(result);
    // 같은 주제의 다른 카드도 그 사이 닫혔을 수 있다. 접수가 늦게 왔으면 대기는 별도로 확인한다.
    const updated = result.events.some(({ type, data }) => type === 'topic.updated' && data.topic.id === topicId);
    const card = result.value?.card ?? conflict;
    if (card?.id === cardId && ['answered', 'expired', 'stale'].includes(card.state)) {
      takeAnswer(topicId, 'choice.changed', { card }, updated ? undefined : result.value?.topic);
      lock(null);
    } else lock('checking');
    if (!result.ok && store.get().chat.topicId === topicId) readMessages({ restart: true, reach: seq });
    if (!result.ok || updated) readPending();
    return outcome(result);
  }

  // ---- 헤드가 보낼 문자(계약 6절 헤드 문자) ----

  /**
   * `message`는 카드가 붙은 답, `action`은 'send'나 'deny'다. 결과를 기다리는 동안 다시 누르면 보내지 않는다.
   * 실패하면 문자가 나갔는지 모른다. 다시 보내지 않고, 대화를 다시 읽을 때까지 단추를 잠가 둔다.
   */
  async function answerSmsCard({ topic_id: topicId, seq }, cardId, action) {
    if (store.get().smsAnswers[cardId]) return { ok: false, error: null };
    store.update((state) => ({ ...state, smsAnswers: { ...state.smsAnswers, [cardId]: action } }));
    const unlock = () => store.update((state) => ({ ...state, smsAnswers: without(state.smsAnswers, cardId) }));
    const result = await request(() => api.answerSmsCard(cardId, action));
    if (result.stale) return outcome(result);
    if (result.ok) {
      unlock();
      takeAnswer(topicId, 'sms.changed', { card: result.value.card }, result.value.topic);
    } else if (store.get().chat.topicId === topicId) readMessages({ reach: seq }).finally(unlock);
    else unlock();
    return outcome(result);
  }

  /** 헤드 교체와 프로젝트 만들기·바꾸기·지우기에는 이벤트가 없다. 서버에서 바뀐 것이 있으면 목록을 다시 읽는다. */
  function reloadChanged(changes) {
    if (changes.some(({ area, state }) => area === 'server' && ['applied', 'undone'].includes(state))) reload();
  }

  // ---- 새 글(계약 6절 GET /unread-topics). 읽은 자리의 원본은 서버이고 여기는 그 사본과 이벤트다 ----

  function putReply(topicId, next, projectId = null) {
    replies.set(topicId, next);
    store.update((state) => {
      const shown = state.unread[topicId];
      if (next.latest <= next.read) return shown ? { ...state, unread: without(state.unread, topicId) } : state;
      const known = projectId ?? shown?.projectId ?? null;
      return shown?.projectId === known ? state : { ...state, unread: { ...state.unread, [topicId]: { projectId: known } } };
    });
  }

  function noteReply(topicId, { latest = 0, read = 0, projectId = null }) {
    const known = replies.get(topicId) || { latest: 0, read: 0 };
    putReply(topicId, { latest: Math.max(known.latest, latest), read: Math.max(known.read, read) }, projectId);
  }

  /** 새 글 표시를 뺀다. 이 화면에서 읽은 것은 아니므로 읽은 자리는 올리지 않는다. 올리면 서버가 다시 새 글이라고 해도 읽음을 보내 버린다. */
  function dropReply(topicId) {
    const known = replies.get(topicId);
    if (known) putReply(topicId, { ...known, latest: known.read });
  }

  /** 실패해도 바로 다시 보내지 않는다. 새 글 목록을 다음에 읽을 때 loadUnread가 보낸다. */
  const sendRead = (topicId, seq) => request(() => api.markRead(topicId, seq));

  /** 여기까지 읽었다. 읽은 자리가 앞으로 갈 때만 서버에 알린다. */
  function readReply(topicId, seq) {
    if (seq <= (replies.get(topicId)?.read ?? 0)) return;
    noteReply(topicId, { read: seq });
    sendRead(topicId, seq);
  }

  function countReply(event) {
    if (!isArrival(event)) return;
    const { topic_id: topicId, message } = event.data;
    // 통화 중인 음성 주제의 답은 소리로 들었다. 후속 답과 전달 없는 글(예약 결과)은 소리로 읽지 않는다(맥 VoiceQuietRules.swift).
    const { voice, cardProjects } = store.get();
    const isSpoken = message.delivery_id && !message.follow_up;
    if (IN_CALL.includes(voice.phase) && voice.topicId === topicId && isSpoken) return readReply(topicId, message.seq);
    const topic = topicOf(topicId);
    if (topic?.archived) return;
    noteReply(topicId, { latest: message.seq, projectId: topic?.project_id ?? cardProjects[topicId] ?? null });
    // 이어받으며 다시 온 지난 글이면 다른 기기에서 벌써 읽었을 수 있다. 프로젝트를 모르는 주제도 서버가 안다.
    const { unread, topicId: openId } = store.get();
    if (unread[topicId] && topicId !== openId) queueList(loadUnread);
  }

  /** 열린 대화의 답이 화면에 보였다. 완료 이벤트보다 먼저 불러도 뒤에 온 이벤트가 되돌리지 않는다. */
  function markSeen(topicId) {
    const { chat } = store.get();
    if (topicId === null || chat.topicId !== topicId) return;
    const last = chat.items.findLast(isReply);
    if (last) readReply(topicId, last.seq);
  }

  // ---- 결과물 보기 ----

  /** 그 판을 읽어 전체 화면으로 연다. 보기는 하나뿐이고 다시 시도도 이것을 부른다. */
  async function openArtifact({ id, version, title, kind }) {
    const run = ++artifactRuns;
    patch({ artifact: { run, id, version, title, kind, content: null, error: null, saving: false, saveError: null } });
    const { ok, value, error } = await request(() => api.artifact(id, version));
    patchArtifact(run, ok ? { content: value } : { error });
  }

  /** 그사이 닫았거나, 다른 것을 열었거나, 로그아웃했으면 아무것도 바꾸지 않는다. */
  function patchArtifact(run, values) {
    store.update((state) => (state.artifact?.run === run ? { ...state, artifact: { ...state.artifact, ...values } } : state));
  }

  function closeArtifact() {
    patch({ artifact: null });
  }

  /** 열린 결과물의 파일 사본. 실패했거나 받는 사이 보기가 바뀌었으면 null이다. */
  async function readArtifactFile() {
    const { run, id, version, saving } = store.get().artifact;
    if (saving) return null;
    patchArtifact(run, { saving: true, saveError: null });
    const { ok, value, error } = await request(() => api.artifactFile(id, version));
    patchArtifact(run, { saving: false, saveError: ok ? null : shownError(error) });
    return ok && store.get().artifact?.run === run ? value : null;
  }

  // ---- 승인·질문 응답 ----

  async function respond(pendingId, body) {
    const before = store.get();
    if (before.responding[pendingId] || !before.pending.some((item) => item.id === pendingId)) return;
    const { topicId } = before;
    unsure.delete(pendingId);
    store.update((state) => ({
      ...state, responding: { ...state.responding, [pendingId]: true }, notices: without(state.notices, pendingId),
    }));
    const { ok, stale, error } = await request(() => api.respond(pendingId, body));
    if (stale) return;
    if (ok) return finish(pendingId, { close: true });
    if (error.code === 'already_resolved') return finish(pendingId, { close: true, text: RESPOND_TEXT.resolved, topicId });
    if (error.kind === 'not_found') return finish(pendingId, { close: true, text: errorText(error), topicId });
    if (error.kind === 'network' || error.kind === 'server') {
      // 서버가 받았는지 알 수 없다. 다시 보내지 않고 대기 목록에서 확인하며, 그동안 카드는 잠가 둔다.
      unsure.set(pendingId, { topicId, error });
      return readPending();
    }
    finish(pendingId, { text: error.kind === 'unauthorized' ? null : errorText(error), topicId });
  }

  function finish(pendingId, { close = false, text = null, topicId = null }) {
    if (close) {
      // 응답보다 먼저 떠난 대기 목록 요청이 카드를 되살리지 않도록 이벤트로 남긴다.
      const event = { type: 'approval.resolved', data: { pending_id: pendingId } };
      for (const events of journals) events.push(event);
      store.update((state) => applyEvent(state, event));
    }
    store.update((state) => ({
      ...state,
      responding: without(state.responding, pendingId),
      notices: text && state.topicId === topicId ? { ...state.notices, [pendingId]: text } : state.notices,
    }));
  }

  function settleUnsure(confirmed) {
    for (const [id, { topicId, error }] of unsure) {
      const remains = store.get().pending.some((item) => item.id === id);
      let text = RESPOND_TEXT.unknown;
      if (confirmed) {
        unsure.delete(id);
        if (!remains) text = RESPOND_TEXT.gone;
        else text = error.kind === 'server' ? errorText(error) : RESPOND_TEXT.remains;
      }
      finish(id, { text, topicId });
    }
  }

  return {
    boot, login, logout, onUnauthorized, request, reload,
    setReading(topicId, seq) { reading = seq == null ? null : { topicId, seq }; },
    selectProject, selectTopic, openFromLink, clearFocus, refreshHead, loadMoreTopics, loadOlder, setDraft,
    renameTopic, pinTopic, archiveTopic, deleteTopic, interrupt, retryDelivery, rate, skipSetting, answerSettingCard, undoSetting, answerSmsCard, answerChoiceCard, markSeen,
    noteDeliveries: (deliveries) => putDeliveries(deliveries),
    /** 열린 주제의 최신 값. 보관한 주제는 topics.items에 없다. 주제가 없거나 아직 읽지 못했으면 null. */
    currentTopic: () => (openTopic?.id === store.get().topicId ? openTopic : null),
    readRecents: () => readRecents(), findTopics, clearFound, topicOf, changeTopic, isDeleted: (id) => deleted.has(id),
    openArtifact, closeArtifact, readArtifactFile, respond,
    dismissNotice: (pendingId) => store.update((state) => ({ ...state, notices: without(state.notices, pendingId) })),
    /** 화면이 다시 보이거나 네트워크가 돌아왔다. 헤드 변경은 이벤트로 오지 않는다. */
    wake() {
      const { phase, expired } = store.get();
      if (phase !== 'ready' || expired) return;
      stream.wake();
      // 다른 기기의 읽음은 스트림에 오지 않는다.
      // 복귀 전에 시작한 조회는 종료(요청 시간 초과 포함) 후 한 번만 갱신한다.
      if (!isHidden() && !listRuns.get(loadUnread)?.waking) {
        readList(loadUnread, false);
        listRuns.get(loadUnread).waking = true;
      }
      rememberHead();
      if (!headReads) refreshHead();
    },
    onLive: listen(liveListeners),
    onEvent: listen(eventListeners),
    onForget: listen(forgetListeners),
    onBeforeLogout: listen(farewellListeners),
    onTopicGone: listen(goneListeners),
    onContinuation: listen(continuationListeners),
  };
}
