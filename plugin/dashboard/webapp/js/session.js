// 로그인, 스트림과 다시 읽기의 순서, 사용자의 선택과 승인 응답. 상태를 바꾸는 규칙은 store.js에 있다.
import { ApiError } from './api.js';
import { LIMITS, errorText } from './contract.js';
import {
  applyEvent, clearPrivate, emptyChat, hasGap, holdStreams, mergeMessagePage, mergePending, mergeProjects, mergeTopicPage,
  putProject, replayMessages,
} from './store.js';

/** 끊긴 동안의 빈틈을 메우려고 더 읽는 이전 페이지 수. 넘으면 최신 페이지로 바꾼다. */
const GAP_PAGES = 3;
const PENDING_RETRY_MS = 5000;

const RESPOND_TEXT = Object.freeze({
  resolved: '이미 처리됐어요.',
  gone: '전달됐는지 확인했어요. 이미 처리됐어요.',
  remains: '응답이 전달되지 않았어요. 확인하고 다시 눌러 주세요.',
  unknown: '전달됐는지 확인하지 못했어요. 연결되면 다시 확인할게요.',
});

const toInfo = (error) => ({ kind: error?.kind || 'server', code: typeof error?.code === 'string' ? error.code : null });
const without = (object, key) => {
  const { [key]: _, ...rest } = object;
  return rest;
};

export function createSession({ api, store, createEventStream }) {
  const liveListeners = new Set();
  let booting = null;
  let logins = 0;            // 로그인 세대. 다시 로그인하기 전에 보낸 요청의 401을 새 만료로 보지 않는다.
  let artifactRuns = 0;      // 결과물을 연 횟수. 지금 열린 것이 아닌 응답은 버린다.

  // 아래는 한 사용자의 것이라 forget()이 모두 버린다.
  let stream = null;
  let journals = new Set();  // 진행 중인 요청마다, 그 사이 온 이벤트. 뒤늦은 응답 위에 다시 적용한다.
  let loaded = false;        // 전체를 한 번 읽었다. 그 전에는 이어받기여도 전부 읽는다.
  let openTopic = null;      // 열린 주제. 목록에서 다른 프로젝트를 보다가 닫으면 이 프로젝트로 돌아온다.
  let messageRun = null;
  let seenRefresh = 0;
  let pendingRun = 0;
  let topicsRun = 0;
  let projectsRun = 0;
  let projectRuns = new Map();
  let syncRun = 0;
  let unsure = new Map();    // 응답을 잃은 승인: 대기 id → {topicId, error}

  const patch = (values) => store.update((state) => ({ ...state, ...values }));
  const patchChat = (values) => store.update((state) => ({ ...state, chat: { ...state.chat, ...values } }));
  const patchTopics = (values) => store.update((state) => ({ ...state, topics: { ...state.topics, ...values } }));

  function forget() {
    stream?.stop();
    stream = null;
    journals = new Set();
    loaded = false;
    openTopic = null;
    messageRun = null;
    seenRefresh = 0;
    pendingRun += 1;
    topicsRun += 1;
    projectsRun += 1;
    projectRuns = new Map();
    syncRun += 1;
    unsure = new Map();
    store.update(clearPrivate);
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
        patch({ expired: false, logoutUnconfirmed: false });
        stream.start();
        const { artifact } = store.get();
        if (artifact?.error) openArtifact(artifact);
        return;
      }
      forget();
    }
    try {
      await enter(user);
    } catch (error) {
      if (toInfo(error).kind === 'unauthorized') throw error;
      block(error);
    }
  }

  async function logout() {
    forget();
    const { epoch } = store.get();
    try {
      await api.logout();
    } catch (error) {
      // 401이면 서버에 남은 로그인이 없다.
      if (toInfo(error).kind === 'unauthorized') return;
      const state = store.get();
      if (state.epoch === epoch && state.phase === 'login') patch({ logoutUnconfirmed: true });
    }
  }

  function onUnauthorized() {
    const { phase, expired } = store.get();
    if (phase === 'login' || expired) return;
    if (phase !== 'ready') return patch({ phase: 'login', blockedReason: null });
    patch({ expired: true });
    stream?.stop();
  }

  // ---- 스트림 ----

  function openStream() {
    const own = createEventStream({
      openEvents: (options) => api.openEvents(options),
      onReady: ({ resumed }) => { if (own === stream) onReady(!resumed, false); },
      onReset: () => { if (own === stream) onReady(true, true); },
      onEvent: (event) => { if (own === stream) onEvent(event); },
      onState: (value) => { if (own === stream) patch({ stream: value }); },
      onUnauthorized: () => { if (own === stream) onUnauthorized(); },
    });
    stream = own;
    own.start();
  }

  function onReady(full, reset) {
    const run = ++syncRun;
    store.update(holdStreams);
    // onReset은 onReady에 바로 이어서 온다. 한 번 미뤄 둘을 한 번의 읽기로 합친다.
    queueMicrotask(async () => {
      if (run !== syncRun) return;
      await readAll(full || !loaded, reset);
      if (run !== syncRun || store.get().expired) return;
      for (const listener of [...liveListeners]) listener();
    });
  }

  function onEvent(event) {
    for (const events of journals) events.push(event);
    store.update((state) => applyEvent(state, event));
    if (event.type === 'topic.updated') {
      const { topic, previous_status: previous, reason } = event.data;
      if (openTopic?.id === topic.id) openTopic = topic;
      // 프로젝트의 요약 상태와 주제 수에는 이벤트가 없다(계약 8절).
      const changed = previous !== topic.status || ['created', 'archived', 'unarchived'].includes(reason);
      if (changed || !store.get().projects.some((item) => item.id === topic.project_id)) refreshProject(topic.project_id);
    }
    if (!messageRun && store.get().chat.refresh !== seenRefresh) readMessages();
  }

  // ---- 읽기 ----

  async function readAll(full, reset) {
    const jobs = [readPending(), readMessages({ replace: reset, restart: true })];
    if (full) {
      if (store.get().projectId !== null) jobs.push(readTopics());
      jobs.push(readProjects());
    }
    await Promise.all(jobs);
  }

  async function readProjects() {
    const run = ++projectsRun;
    const [list, head] = await Promise.all([request(() => api.projects()), request(readHead)]);
    if (list.stale || run !== projectsRun) return;
    // 함께 시작했으므로 늦게 끝난 쪽이 모은 이벤트가 다른 쪽을 포함한다.
    const events = head.events.length > list.events.length ? head.events : list.events;
    store.update((state) => {
      // 읽지 못한 쪽은 알고 있던 것을 남긴다.
      const knownHead = state.projects.find((item) => item.id === state.headProjectId) || null;
      const others = state.projects.filter((item) => item !== knownHead);
      return mergeProjects(state, list.ok ? list.value : others, head.ok ? head.value : knownHead, events);
    });
    loaded = list.ok;
    const { projects, projectId, topicId } = store.get();
    if (!projects.length && !list.ok) patchTopics({ error: shownError(list.error) });
    if (!projects.length || topicId !== null || projects.some((item) => item.id === projectId)) return;
    patch({ listOpen: true });
    await showProject(projects[0].id);
  }

  async function readHead() {
    const { project_id: id } = await api.head();
    return id ? api.project(id) : null;
  }

  async function refreshProject(id) {
    const runs = projectRuns;
    if (runs.has(id)) {
      runs.set(id, true);
      return;
    }
    do {
      runs.set(id, false);
      const result = await request(() => api.project(id));
      if (result.stale) return;
      if (result.ok) store.update((state) => putProject(state, result.value, result.events));
    } while (runs.get(id));
    runs.delete(id);
  }

  async function readTopics() {
    const { projectId } = store.get();
    const run = ++topicsRun;
    patchTopics({ loading: true, error: null });
    takeTopics(run, projectId, 'first', await request(() => api.topics(projectId, { limit: LIMITS.topics })));
  }

  function takeTopics(run, projectId, mode, result) {
    if (result.stale || run !== topicsRun) return;
    if (!result.ok) return patchTopics({ loading: false, error: shownError(result.error) });
    store.update((state) => mergeTopicPage(state, projectId, result.value, mode, result.events, openTopic));
    const { topics, topicId } = store.get();
    openTopic = topics.items.find((item) => item.id === topicId) || openTopic;
  }

  function showProject(projectId) {
    const mine = openTopic && openTopic.project_id === projectId && !openTopic.archived ? [openTopic] : [];
    patch({ projectId, topics: { items: mine, after: null, loading: true, error: null } });
    if (!store.get().projects.some((item) => item.id === projectId)) refreshProject(projectId);
    return readTopics();
  }

  /** 열린 주제의 최신 페이지를 읽는다. 한 번에 하나만 돌고, 도는 중에 다시 부르면 끝난 뒤 한 번 더 읽는다. */
  function readMessages({ replace = false, restart = false } = {}) {
    const { topicId } = store.get().chat;
    if (topicId === null) return Promise.resolve();
    const current = messageRun?.topicId === topicId ? messageRun : null;
    if (current && !restart) {
      current.again = true;
      return current.done;
    }
    const run = { topicId, replace: replace || Boolean(current?.replace), again: false, done: null };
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
        const result = await request(() => latestPage(run));
        if (result.stale || messageRun !== run || store.get().chat.topicId !== run.topicId) return;
        if (!result.ok) return patchChat({ loading: false, error: shownError(result.error) });
        const mode = run.replace ? 'replace' : 'latest';
        run.replace = false;
        store.update((state) => replayMessages(mergeMessagePage(state, run.topicId, result.value, mode), result.events));
      } while (run.again || store.get().chat.refresh !== seenRefresh);
    } finally {
      // 여기서 바로 비워야 끝난 직후에 온 빈틈 이벤트가 새 읽기를 시작한다.
      if (messageRun === run) messageRun = null;
    }
  }

  /** 최신 페이지. 가진 대화와 사이가 비면 이전 페이지를 이어 읽는다. 끝내 못 메우면 mergeMessagePage가 교체한다. */
  async function latestPage({ topicId, replace }) {
    let page = await api.messages(topicId, { limit: LIMITS.messages });
    for (let count = 0; !replace && count < GAP_PAGES && hasGap(store.get().chat.items, page); count += 1) {
      let older;
      try {
        older = await api.messages(topicId, { before: page.page.before, limit: LIMITS.messages });
      } catch (error) {
        if (toInfo(error).kind === 'unauthorized') throw error;
        break;
      }
      if (!older.items.length) break;
      page = { items: [...older.items, ...page.items], page: { ...page.page, before: older.page.before } };
    }
    return page;
  }

  async function loadOlder() {
    const { topicId, before, loading, loadingOlder } = store.get().chat;
    if (before === null || loading || loadingOlder) return;
    patchChat({ loadingOlder: true, error: null });
    const result = await request(() => api.messages(topicId, { before, limit: LIMITS.messages }));
    const { chat } = store.get();
    if (result.stale || chat.topicId !== topicId) return;
    patchChat({ loadingOlder: false });
    // 그 사이 최신 페이지로 바뀌었으면 이 페이지는 이어지지 않는다.
    if (chat.before !== before) return;
    if (result.ok) {
      store.update((state) => replayMessages(mergeMessagePage(state, topicId, result.value, 'older'), result.events));
    } else if (result.error.kind === 'expired') {
      await readMessages({ replace: true, restart: true });
    } else {
      patchChat({ error: shownError(result.error) });
    }
  }

  async function loadMoreTopics() {
    const { projectId, topics } = store.get();
    if (topics.after === null || topics.loading) return;
    const run = ++topicsRun;
    patchTopics({ loading: true, error: null });
    const result = await request(() => api.topics(projectId, { after: topics.after, limit: LIMITS.topics }));
    if (!result.stale && run === topicsRun && result.error?.kind === 'expired') return readTopics();
    takeTopics(run, projectId, 'more', result);
  }

  async function readPending() {
    const run = ++pendingRun;
    const result = await request(() => api.pending());
    if (result.stale || run !== pendingRun) return;
    if (result.ok) store.update((state) => mergePending(state, result.value, result.events));
    settleUnsure(result.ok);
    if (result.ok) return;
    // 승인 카드가 빠진 것은 화면에서 알 수 없다. 스트림이 이어진 동안은 읽힐 때까지 다시 읽는다.
    setTimeout(() => {
      if (run === pendingRun && store.get().stream === 'live') readPending();
    }, PENDING_RETRY_MS);
  }

  // ---- 선택 ----

  function selectProject(id) {
    patch({ listOpen: true });
    return id === store.get().projectId ? readTopics() : showProject(id);
  }

  async function selectTopic(id) {
    const state = store.get();
    if (id === state.topicId) {
      if (state.chat.error) readMessages({ restart: true });
      return closeList();
    }
    const known = state.topics.items.find((item) => item.id === id) || null;
    openTopic = known;
    seenRefresh = 0;
    patch({ topicId: id, listOpen: false, notices: {}, chat: emptyChat(id), artifact: null });
    const jobs = [readMessages({ restart: true })];
    if (!known) {
      const waiting = state.pending.find((item) => item.topic_id === id);
      const origin = state.pending.find((item) => item.origin?.topic_id === id)?.origin;
      const projectId = waiting?.project_id || origin?.project_id;
      if (projectId && projectId !== state.projectId) jobs.push(showProject(projectId));
      jobs.push(findTopic(id));
    }
    await Promise.all(jobs);
  }

  /** 목록에 없는 주제를 읽어 프로젝트를 맞춘다. */
  async function findTopic(id) {
    const result = await request(() => api.topic(id));
    if (result.stale || store.get().topicId !== id) return;
    if (!result.ok) {
      if (result.error.kind === 'not_found') patchChat({ loading: false, error: result.error });
      return;
    }
    const updated = result.events.filter((event) => event.type === 'topic.updated' && event.data.topic.id === id).at(-1);
    openTopic = updated ? updated.data.topic : result.value;
    const { listOpen, projectId } = store.get();
    if (projectId === openTopic.project_id) {
      store.update((state) => applyEvent(state, { type: 'topic.updated', data: { topic: openTopic } }));
    } else if (!listOpen) {
      await showProject(openTopic.project_id);
    }
  }

  function openList() {
    patch({ listOpen: true });
  }

  function closeList() {
    patch({ listOpen: false });
    const { topicId, projectId } = store.get();
    if (openTopic && openTopic.id === topicId && openTopic.project_id !== projectId) showProject(openTopic.project_id);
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
    boot, login, logout, selectProject, selectTopic, openList, closeList, loadMoreTopics, loadOlder, reload, respond, setDraft,
    openArtifact, closeArtifact, readArtifactFile, onUnauthorized,
    dismissNotice: (pendingId) => store.update((state) => ({ ...state, notices: without(state.notices, pendingId) })),
    wake() {
      if (!store.get().expired) stream?.wake();
    },
    onLive(fn) {
      liveListeners.add(fn);
      return () => { liveListeners.delete(fn); };
    },
  };
}
