// 조립만 한다: 통신 → 상태 → 화면. 화면 규칙은 views/, 동기화 규칙은 session.js가 가진다.
import { createApi, originBase } from './api.js';
import { createEventStream } from './events.js';
import { createStore } from './store.js';
import { createSession } from './session.js';
import { createOutbox } from './outbox.js';
import { bindViewport } from './viewport.js';
import { h } from './dom.js';
import { mountLogin } from './views/login.js';
import { mountTopics } from './views/topics.js';
import { mountChat } from './views/chat.js';
import { mountComposer } from './views/composer.js';
import { mountApprovals } from './views/approvals.js';
import { mountArtifact } from './views/artifact.js';
import { xhrFetch } from './xhr.js';

const BLOCKED_TEXT = {
  gate_off: ['로그인을 켜야 해요', 'Hermes에서 비밀번호 로그인을 켠 뒤 다시 열어 주세요.'],
  plugin_off: ['HEJO 플러그인이 꺼져 있어요', 'Hermes에서 hejo_app 플러그인을 켜 주세요.'],
  network: ['연결하지 못했어요', 'Tailscale이 켜져 있는지, 서버 Mac이 켜져 있는지 확인해 주세요.'],
  server: ['서버에서 오류가 났어요', '잠시 뒤 다시 시도해 주세요.'],
};

/** 시작 확인 중이거나 막혔을 때의 안내. 로그인·대화 화면이 보일 때는 비어 있다. */
function mountNotice(root, { store, session }) {
  let shown;
  const render = () => {
    const { phase, blockedReason } = store.get();
    const key = phase === 'blocked' ? blockedReason : phase === 'boot' ? 'boot' : null;
    if (key === shown) return;
    shown = key;
    if (key === null) return root.replaceChildren();
    if (key === 'boot') return root.replaceChildren(h('p', { class: 'notice-text', role: 'status' }, '연결 확인 중…'));
    const [title, body] = BLOCKED_TEXT[key] || BLOCKED_TEXT.server;
    root.replaceChildren(h('section', { class: 'notice-card', testid: 'blocked', role: 'alert' },
      h('h1', {}, title), h('p', {}, body),
      h('button', { class: 'btn btn-primary', type: 'button', testid: 'blocked-retry', on: { click: () => session.boot() } }, '다시 연결')));
  };
  render();
  return store.subscribe(render);
}

function start() {
  const app = document.getElementById('app');
  const api = createApi({ fetch: window.fetch.bind(window), openStream: xhrFetch, base: originBase(import.meta.url) });
  const store = createStore();
  const session = createSession({ api, store, createEventStream });
  const outbox = createOutbox({
    api, store,
    onUnauthorized: () => session.onUnauthorized(),
    newId: () => crypto.randomUUID(),
    now: () => Date.now(),
  });
  session.onLive(() => outbox.onLive());

  const deps = { store, session, outbox };
  const byId = (id) => document.getElementById(id);
  const phase = () => {
    const state = store.get();
    app.dataset.phase = state.phase;
    // 로그인 창이나 전체 화면(주제 목록, 결과물)이 덮은 동안 뒤 화면을 조작하지 못하게 한다.
    const covered = state.phase !== 'ready' || state.expired;
    byId('room').inert = covered;
    for (const id of ['chat', 'approvals', 'composer']) byId(id).inert = state.listOpen || state.artifact !== null;
    byId('topics').inert = state.artifact !== null;
  };
  phase();
  store.subscribe(phase);

  mountNotice(byId('notice'), deps);
  mountTopics(byId('topics'), deps);
  mountChat(byId('chat'), deps);
  mountApprovals(byId('approvals'), deps);
  mountComposer(byId('composer'), deps);
  mountArtifact(byId('artifact'), deps);
  mountLogin(byId('login'), deps);
  bindViewport({ window, root: document.documentElement });

  // 화면 잠금·앱 전환에서 돌아오거나 네트워크가 돌아오면 스트림을 바로 확인한다.
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') session.wake(); });
  window.addEventListener('pageshow', () => session.wake());
  window.addEventListener('online', () => session.wake());

  app.hidden = false;
  session.boot();
}

// 다른 페이지가 틀 안에 넣어 승인 버튼을 가로채지 못하게 한다(CSP meta의 frame-ancestors는 동작하지 않는다).
if (window.top === window.self) start();
