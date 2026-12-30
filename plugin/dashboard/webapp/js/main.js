import { mountDevHub } from "./devhub.js";
// 조립만 한다: 통신 → 상태 → 동작 → 화면. 화면 규칙은 views/, 동기화 규칙은 session.js가 가진다.
import { createApi, originBase } from './api.js';
import { createAttach } from './attach.js';
import { createCommands } from './commands.js';
import { h } from './dom.js';
import { createEventStream } from './events.js';
import { createGroups } from './groups.js';
import { createStarts } from './newtopic.js';
import { createOutbox } from './outbox.js';
import { createPush } from './push.js';
import { createSecure } from './secure.js';
import { createScreen } from './securescreen.js';
import { createSession, watchVersion } from './session.js';
import { createSettings } from './settings.js';
import { createSigning } from './signing.js';
import { createStore } from './store.js';
import { createUi } from './ui.js';
import { bindKeys, bindViewport } from './viewport.js';
import { mountApprovals } from './views/approvals.js';
import { mountArtifact } from './views/artifact.js';
import { sheets as attachmentSheets } from './views/attachments.js';
import { sheets as cardSheets } from './views/card.js';
import { mountChat } from './views/chat.js';
import { sheets as chatheadSheets } from './views/chathead.js';
import { mountComposer } from './views/composer.js';
import { mountDrawer } from './views/drawer.js';
import { sheets as groupSheets } from './views/groups.js';
import { mountHeader } from './views/header.js';
import { mountLogin } from './views/login.js';
import { createMacPreview } from './views/macpreview.js';
import { sheets as menuSheets } from './views/menu.js';
import { sheets as newtopicSheets } from './views/newtopic.js';
import { mountBanner, sheets as notifySheets } from './views/notify.js';
import { mountOffice } from './views/office.js';
import { sheets as passkeySheets } from './views/passkey.js';
import { mountSecure } from './views/secure.js';
import { sheets as screenSheets } from './views/securescreen.js';
import { sheets as settingSheets } from './views/settings.js';
import { mountSheet } from './views/sheet.js';
import { sheets as topicSheets } from './views/topics.js';
import { mountCallButton, mountVoiceBar, sheets as voiceSheets } from './views/voice.js';
import { createVoice } from './voice/call.js';
import { xhrFetch } from './xhr.js';

const SHEETS = {
  ...notifySheets, ...topicSheets, ...newtopicSheets, ...chatheadSheets, ...settingSheets, ...groupSheets,
  ...menuSheets, ...attachmentSheets, ...cardSheets, ...screenSheets, ...voiceSheets, ...passkeySheets,
};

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

/** 위에 덮은 것이 있으면 그 아래를 조작하지 못하게 한다. 위에서부터 로그인, 확인 창, 창, 결과물, 서랍, 대화 화면이다. */
function bindLayers(app, byId, { store, ui }) {
  const apply = () => {
    const { phase, expired, sheet, artifact, drawer, confirm } = store.get();
    app.dataset.phase = phase;
    const isCovered = phase !== 'ready' || expired;
    byId('confirm').inert = isCovered;
    byId('banner').inert = isCovered;
    byId('sheet').inert = isCovered || confirm !== null;
    byId('artifact').inert = isCovered || confirm !== null || sheet !== null;
    const isUnder = isCovered || confirm !== null || sheet !== null || artifact !== null;
    byId('drawer').inert = isUnder || !drawer;
    byId('room').inert = isUnder || Boolean(drawer);
  };
  apply();
  ui.onChange(apply); // 창 부품보다 먼저 등록한다. 뒤 화면이 풀린 다음에 초점이 돌아간다.
  store.subscribe(apply);
}

/** 화면 모듈이 받는 `deps`를 만든다. 서로를 쓰는 것이 있어 하나의 객체를 함께 가진다(contracts 1절). */
function createDeps() {
  const api = createApi({ fetch: window.fetch.bind(window), openStream: xhrFetch, base: originBase(import.meta.url) });
  const store = createStore();
  const ui = createUi({ store });
  const session = createSession({ api, store, ui, window, createEventStream });
  const tools = {
    api, store, session, ui, window,
    now: () => Date.now(),
    newId: () => crypto.randomUUID(),
    random: (bytes) => crypto.getRandomValues(new Uint8Array(bytes)),
    timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (id) => clearTimeout(id) },
  };
  const signing = createSigning(tools);
  const outbox = createOutbox({ ...tools, onUnauthorized: () => session.onUnauthorized(), onSent: signing.remember });
  session.onLive(() => outbox.onLive());
  const attach = createAttach(tools);
  session.onTopicGone((topicId) => attach.clear(topicId));
  const deps = {
    ...tools, outbox, attach, signing,
    groups: createGroups(tools),
    starts: createStarts({ ...tools, attach }),
    settings: createSettings(tools),
    secure: createSecure(tools),
    screen: createScreen(tools),
    macPreview: createMacPreview(tools),
    voice: createVoice({ ...tools, loadEngine: () => import('./voice/engine.js') }),
    push: createPush(tools),
  };
  deps.commands = createCommands({ deps });
  return deps;
}

/** 서버에 지금 있는 이 파일의 판(etag). 설치할 때마다 바뀐다. */
async function readVersion() {
  try {
    const { ok, headers } = await fetch(import.meta.url, { cache: 'no-store' });
    return ok ? headers.get('ETag') : null;
  } catch {
    return null;
  }
}

function start() {
  const app = document.getElementById('app');
  const byId = (id) => document.getElementById(id);
  const deps = createDeps();
  const { store, session, push, ui } = deps;

  deps.devHub = mountDevHub(byId('room'), deps);
  bindLayers(app, byId, deps);
  mountNotice(byId('notice'), deps);
  const office = mountOffice(byId('office'), deps);
  mountHeader({ bar: byId('headbar'), tools: byId('headtools'), call: byId('callbutton') }, deps, { office });
  mountCallButton(byId('callbutton'), deps);
  mountChat(byId('chat'), deps);
  mountApprovals(byId('approvals'), deps);
  mountSecure(byId('secure'), deps);
  mountVoiceBar(byId('voicebar'), deps);
  deps.composer = mountComposer(byId('composer'), deps);
  mountArtifact(byId('artifact'), deps);
  mountSheet(byId('sheet'), deps, SHEETS, { confirmRoot: byId('confirm'), app, room: byId('room'), drawer: byId('drawer') });
  mountDrawer(byId('drawer'), deps, { room: byId('room') });
  mountBanner(byId('banner'), deps);
  mountLogin(byId('login'), deps);
  bindViewport({ window, root: document.documentElement });
  bindKeys({ document, root: document.documentElement });

  // 화면 잠금·앱 전환에서 돌아오거나 네트워크가 돌아오면 스트림을 바로 확인한다.
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') session.wake(); });
  window.addEventListener('pageshow', () => session.wake());
  window.addEventListener('online', () => session.wake());
  // 듣는 것이 하나라도 있어야 사파리가 누르는 순간 :active를 그린다.
  document.addEventListener('touchstart', () => {}, { passive: true });

  app.hidden = false;
  push.start();
  watchVersion({ store, session, ui, readVersion, reopen: () => window.location.reload() });
  session.boot();
}

// 다른 페이지가 틀 안에 넣어 승인 버튼을 가로채지 못하게 한다(CSP meta의 frame-ancestors는 동작하지 않는다).
if (window.top === window.self) start();
