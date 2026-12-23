// 헤더의 통화 칸과 입력창 위의 통화 줄. 문구와 버튼은 맥 VoiceCallText와 같고, 맥 설정으로 가던 곳만 아이폰에서 할 방법으로 바꿨다.
import { append, h, icon } from '../dom.js';

const DEEP = '고급';
const IN_CALL = new Set(['connecting', 'listening', 'thinking', 'speaking', 'asking']);

const SETUP = {
  headMissing: { title: '헤드를 먼저 정해 주세요', detail: '맥 앱의 설정 › 관제실에서 헤드를 정하면 통화할 수 있어요.', retry: '다시 확인' },
  unsupported: { title: 'Hermes 업데이트가 필요해요', detail: '음성대화는 Hermes 1.0.4 이상과 최신 HEJO 플러그인에서 쓸 수 있어요.', retry: '다시 확인' },
  signIn: { title: 'ChatGPT 로그인이 필요해요', detail: '헤드가 쓰는 Hermes에서 ChatGPT 계정으로 로그인한 뒤 다시 확인해 주세요.', retry: '다시 확인' },
  microphoneDenied: { title: '마이크를 쓸 수 없어요', detail: '아이폰에서 HEJO의 마이크 사용을 허용해 주세요. 마이크는 통화할 때만 켜져요.', retry: '다시 시도' },
};

const FAILURE = {
  costProtection: { title: '요금 보호로 통화를 막았어요', detail: 'ChatGPT 계정으로 연결되는지 확인하지 못해 통화를 열지 않았어요.', retry: '다시 시도' },
  // 다시 걸어도 같은 이유로 막히므로 다시 시도를 권하지 않는다.
  quota: { title: 'ChatGPT 음성 한도를 다 썼어요', detail: '한도가 다시 차면 통화할 수 있어요. 글로는 계속 대화할 수 있어요.', retry: null },
  microphoneTimeout: { title: '마이크가 열리지 않았어요', detail: '마이크 연결을 확인하고 다시 시도해 주세요.', retry: '다시 시도' },
  connectionLost: { title: '통화가 끊겼어요', detail: '인터넷 연결을 확인해 주세요. 헤드가 하던 일은 계속돼요.', retry: '다시 연결' },
  startFailed: { title: '통화를 시작하지 못했어요', detail: '잠시 뒤 다시 시도해 주세요.', retry: '다시 시도' },
};

/** 저절로 끊긴 이유(voice/call.js가 남기는 것만). 사용자가 끊은 user와 spoken은 적지 않는다. 화면 잠금과 앱 전환은 구별되지 않는다. */
const END_REASON = {
  idle: '한동안 조용해서 끊었어요',
  screenLocked: '화면이 잠기거나 다른 앱으로 넘어가서 끊었어요',
  appQuit: '앱을 종료해서 끊었어요',
  headChanged: '헤드가 바뀌어 끊었어요',
  turnedOff: '음성대화를 꺼서 끊었어요',
  connectionLost: '연결이 끊겼어요',
};

/** 켜기 안내의 계정 줄. 읽지 못했거나 모르는 값이면 그렇다고 밝히고 추측하지 않는다. */
const ACCOUNT = {
  subscription: null,
  api_key: { text: '지금은 OpenAI API 키 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요.', isImportant: true },
  nous: { text: '지금은 Nous 크레딧 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요.', isImportant: true },
  auto: { text: '지금은 자동 선택이에요. 켜면 ChatGPT 계정만 쓰도록 바뀌어요.' },
};
const ACCOUNT_UNKNOWN = { text: '지금 계정 방식은 확인하지 못했어요. 켜면 ChatGPT 계정 방식이 돼요.', isImportant: true };

// ---- 문구 ----

function enablePoints(auth) {
  return [
    { text: '헤드 프로필의 다른 Hermes 음성 기능에도 적용돼요.' },
    { text: '통화 중 말소리는 OpenAI로 전송돼요.' },
    { text: 'ChatGPT 계정으로만 통화해요.' },
    Object.hasOwn(ACCOUNT, auth ?? '') ? ACCOUNT[auth] : ACCOUNT_UNKNOWN,
    { text: '맥 앱의 설정에서 끄면 켜기 전으로 되돌릴 수 있어요.' },
  ].filter(Boolean);
}

/** 통화 중의 글자·색·물결과 첫 버튼. 음소거와 끊기는 늘 있다. */
function callContent({ phase, muted, deepNext, deep, caption }) {
  // 자막은 한 줄이라 줄바꿈을 빈칸으로 바꾼다.
  const words = caption ? caption.text.trim().replace(/\s+/g, ' ') : '';
  switch (phase) {
    case 'connecting':
      return { title: '연결하는 중', detail: '마이크와 음성 엔진을 준비하고 있어요', tone: 'quiet', wave: 'pulsing' };
    case 'thinking':
      return deep
        ? { title: '고급 모델로 생각하는 중', detail: '더 말하면 이 답 다음에 이어서 답해요', caption: words, tone: 'accent', wave: 'pulsing', action: 'cancel' }
        : { title: '답을 준비하는 중', detail: '잠시만 기다려 주세요', caption: words, tone: 'quiet', wave: 'pulsing', action: 'deep' };
    case 'speaking':
      // 직전에 내가 한 말이 헤드의 말처럼 보이지 않게 헤드 자막만 쓴다.
      return { title: '말하는 중', detail: '헤드가 답을 읽고 있어요', caption: caption?.role === 'assistant' ? words : '',
        tone: 'speaking', wave: 'moving', isDeep: deep, action: 'skip' };
    case 'asking':
      return { title: '화면에서 확인해 주세요', detail: '말로는 답할 수 없어요. 채팅의 카드에서 골라 주세요', tone: 'accent', wave: 'still' };
    default:
      if (muted) return { title: '음소거됨', detail: '마이크가 꺼져 있어요. 헤드는 내 말을 듣지 못해요', tone: 'quiet', wave: 'still', action: 'deep' };
      return {
        title: '듣는 중', detail: deepNext ? '다음 요청은 고급 모델로 답해요. 말씀하세요' : '말씀하세요',
        // 헤드가 마지막으로 한 말은 대화에 남아 있다. 고급을 고른 뒤에는 새로 말하기 전까지 안내를 보인다.
        caption: caption?.role === 'user' && !(deepNext && caption.final) ? words : '',
        tone: 'ok', wave: 'moving', action: 'deep',
      };
  }
}

/** 헤더 칸과 다른 주제에서 보는 통화 표시. null이면 '헤드 통화' 버튼이다. 돌아갈 주제가 없는 실패는 통화 줄이 이유를 보인다. */
function pillContent(voice) {
  const { phase, failure, topicId, muted } = voice;
  if (phase === 'failed') return topicId === null ? null : { title: failure === 'connectionLost' ? '통화 끊김' : '통화 안 됨', tone: 'error', wave: 'still' };
  if (!IN_CALL.has(phase)) return null;
  const { title, tone, wave } = callContent(voice);
  if (phase === 'connecting') return { title: '연결 중', tone, wave };
  if (muted) return { title: '음소거됨', state: title, tone: phase === 'asking' ? 'accent' : 'quiet', wave: 'still' };
  return { title: '통화 중', state: title, tone, wave };
}

/** 통화 줄의 자리. 통화 중에는 음성 주제에만, 준비할 일과 실패는 보고 있는 대화에 보인다. */
const showsBar = ({ phase, topicId }, shownTopicId) => !IN_CALL.has(phase) || topicId === null || topicId === shownTopicId;

/** `00:31`, 한 시간부터 `1:02:03`. */
function clockText(ms) {
  const total = Math.floor(ms / 1000);
  const pad = (value) => String(value).padStart(2, '0');
  const rest = `${pad(Math.floor(total / 60) % 60)}:${pad(total % 60)}`;
  return total >= 3600 ? `${Math.floor(total / 3600)}:${rest}` : rest;
}

/** `3분 12초`, `1시간 5분`. */
function durationText(ms) {
  const total = Math.floor(ms / 1000);
  const [hours, minutes, seconds] = [Math.floor(total / 3600), Math.floor(total / 60) % 60, total % 60];
  const parts = hours ? [[hours, '시간'], [minutes, '분']] : [[minutes, '분'], [seconds, '초']];
  return parts.filter(([value]) => value).map(([value, unit]) => `${value}${unit}`).join(' ');
}

// ---- 부품 ----

/** 남는 노드는 떼지 않는다. 누르는 사이 상태가 바뀌어도 그 누름과 초점이 살아 있다. */
function arrange(parent, nodes) {
  for (const child of [...parent.children]) if (!nodes.includes(child)) child.remove();
  nodes.forEach((node, index) => { if (parent.children[index] !== node) parent.insertBefore(node, parent.children[index] ?? null); });
}

function setText(node, text) {
  if (node.textContent !== text) node.textContent = text;
}

const createWave = () => h('span', { class: 'voice-wave', 'aria-hidden': 'true' }, Array.from({ length: 5 }, () => h('span')));

function setWave(node, { tone, wave }) {
  if (node.dataset.tone !== tone) node.dataset.tone = tone;
  if (node.dataset.wave !== wave) node.dataset.wave = wave;
}

/** 통화 시간. 초가 바뀌는 때에 맞춰 자기 글자만 바꾼다. */
function createClock(now) {
  const text = document.createTextNode('');
  const node = h('span', { class: 'voice-time', role: 'timer', hidden: true }, h('span', { class: 'sr-only' }, '통화 시간 '), text);
  let startedAt = null;
  let timer = null;
  function tick() {
    const elapsed = Math.max(0, now() - startedAt);
    text.data = clockText(elapsed);
    timer = setTimeout(tick, 1000 - (elapsed % 1000));
  }
  return {
    node,
    set(value) {
      if (value === startedAt) return;
      clearTimeout(timer);
      startedAt = value;
      node.hidden = value === null;
      if (value !== null) tick();
    },
    stop: () => clearTimeout(timer),
  };
}

function createMute(voice) {
  const node = h('button', { class: 'voice-round press tap', type: 'button', testid: 'voice-mute', 'aria-label': '음소거', on: { click: () => voice.toggleMute() } });
  let shown = null;
  return {
    node,
    set(muted) {
      if (muted === shown) return;
      shown = muted;
      node.setAttribute('aria-pressed', String(muted));
      node.replaceChildren(icon(muted ? 'mic-off' : 'mic'));
    },
  };
}

const hangUpButton = (voice) => h('button', {
  class: 'voice-round voice-end press tap', type: 'button', testid: 'voice-hangup', 'aria-label': '통화 끊기', on: { click: () => voice.hangUp() },
}, icon('phone-down'));

// 사파리는 누른 순간의 처리 안에서만 마이크를 열어 준다. start를 기다림 뒤로 미루지 않는다.
const againButton = (voice, label) => h('button', {
  class: 'voice-text press tap', type: 'button', testid: 'voice-again', on: { click: () => voice.start() },
}, label);

const closeButton = (close) => h('button', {
  class: 'voice-round voice-close press tap', type: 'button', testid: 'voice-dismiss', 'aria-label': '닫기', on: { click: close },
}, icon('close'));

// ---- 헤더의 통화 칸 ----

/** 통화 중의 칸. 개수 칸처럼 이름 아래에 값을 두고, 시간이 없는 동안은 물결을 보인다. 음소거와 끊기는 입력창 위에 늘 있다. */
function createCell({ voice, now }) {
  const title = h('span');
  const wave = createWave();
  const clock = createClock(now);
  const node = h('button', { class: 'box press-row header-count voice-cell', type: 'button', testid: 'voice-topic', on: { click: () => voice.openTopic() } },
    title, wave, clock.node);
  return {
    node,
    /** `isHere`: 돌아갈 주제가 이미 열려 있거나 아직 없다. 누를 곳이 없으므로 표시로만 둔다. */
    update(content, { startedAt }, isHere) {
      setWave(wave, content);
      setText(title, content.title);
      node.dataset.tone = content.tone;
      node.setAttribute('aria-label', `${spoken(content)}${isHere ? '' : '. 음성대화로 돌아가기'}`);
      node.disabled = isHere;
      clock.set(startedAt);
      wave.hidden = startedAt !== null;
    },
    stop: clock.stop,
  };
}

/** 칸에는 '통화 중'만 보여도 읽을 때는 지금 상태까지 알린다. */
const spoken = ({ title, state }) => (state && state !== title ? `${title}, ${state}` : title);

/** @param {HTMLElement} root #callbutton */
export function mountCallButton(root, deps) {
  const { store, voice } = deps;
  const label = h('button', { class: 'box press-row header-count voice-cell voice-start', type: 'button', testid: 'voice-call', 'aria-label': '헤드와 통화', on: { click: () => voice.start() } },
    h('span', {}, '헤드 통화'), icon('phone'));
  const cell = createCell(deps);
  let shown = null;
  let shownTopicId = null;
  let preparedFor = null;

  /** 누른 순간 마이크를 열 수 있게 버튼이 보이면 미리 준비한다. 첫 화면이 다 읽힌 뒤, 헤드마다 한 번이다. */
  function prepare(state) {
    if (state.phase !== 'ready' || state.expired || pillContent(state.voice)) {
      preparedFor = null;
      return;
    }
    if (state.head.state === 'loading' || state.topics.loading || state.chat.loading) return;
    const key = `${state.epoch}/${state.head.profile}`;
    if (key === preparedFor) return;
    preparedFor = key;
    voice.prepare();
  }

  function render() {
    const state = store.get();
    if (state.voice !== shown || state.topicId !== shownTopicId) {
      shown = state.voice;
      shownTopicId = state.topicId;
      const content = pillContent(shown);
      label.disabled = shown.enabling;
      if (content) cell.update(content, shown, shown.topicId === null || shown.topicId === shownTopicId);
      else cell.stop();
      arrange(root, [content ? cell.node : label]);
    }
    prepare(state);
  }

  render();
  const off = store.subscribe(render);
  return () => {
    off();
    cell.stop();
    root.replaceChildren();
  };
}

// ---- 통화 줄 ----

function createCall({ voice, now }) {
  const wave = createWave();
  const title = h('span', { class: 'voice-title' });
  const badge = h('span', { class: 'voice-badge', role: 'img', 'aria-label': '고급 모델의 답', hidden: true }, DEEP);
  const clock = createClock(now);
  const detail = h('p', { class: 'voice-detail' });
  const words = h('span', { class: 'voice-words', testid: 'voice-caption' });
  const caption = h('p', { class: 'voice-caption' }, h('span', { class: 'sr-only' }, '자막, '), words);
  const deep = h('button', { class: 'voice-text voice-soft press tap', type: 'button', testid: 'voice-deep', 'aria-label': '다음 요청은 고급 모델로', on: { click: () => voice.toggleDeepNext() } }, DEEP);
  const first = {
    deep,
    cancel: h('button', { class: 'voice-text press tap', type: 'button', testid: 'voice-cancel', 'aria-label': '답 취소', on: { click: () => voice.cancelTurn() } }, '취소'),
    skip: h('button', { class: 'voice-text press tap', type: 'button', testid: 'voice-skip', 'aria-label': '말 멈추기', on: { click: () => voice.stopSpeaking() } }, '멈추기'),
  };
  const mute = createMute(voice);
  const hangUp = hangUpButton(voice);
  const actions = h('div', { class: 'voice-actions' });
  const line = h('div', { class: 'voice-line' },
    h('div', { class: 'voice-state' }, h('div', { class: 'voice-main' }, h('span', { class: 'voice-name' }, title, badge), wave), clock.node), actions);
  const node = h('section', { class: 'voice-bar', testid: 'voice-bar', 'aria-label': '음성 통화' }, line);
  return {
    node,
    update(state) {
      const content = callContent(state);
      node.dataset.phase = state.phase;
      setWave(wave, content);
      setText(title, content.title);
      badge.hidden = !content.isDeep;
      clock.set(state.startedAt);
      deep.setAttribute('aria-pressed', String(state.deepNext));
      mute.set(state.muted);
      arrange(actions, [first[content.action], mute.node, hangUp].filter(Boolean));
      if (content.caption) setText(words, content.caption);
      else setText(detail, content.detail);
      arrange(node, [line, content.caption ? caption : detail]);
    },
    stop: clock.stop,
  };
}

/** 다른 주제를 보는 동안의 통화 표시. 음소거와 끊기가 여기에만 있으므로 키보드가 열려도 보인다. */
function createAway({ voice, now }) {
  const wave = createWave();
  const title = h('span');
  const clock = createClock(now);
  const topic = h('button', { class: 'voice-topic press tap', type: 'button', testid: 'voice-topic', on: { click: () => voice.openTopic() } }, wave, title, clock.node);
  const mute = createMute(voice);
  return {
    node: h('div', { class: 'voice-away' },
      h('div', { class: 'voice-pill', role: 'group', 'aria-label': '진행 중인 통화' }, topic, mute.node, hangUpButton(voice))),
    update(state) {
      const content = pillContent(state);
      setWave(wave, content);
      setText(title, content.title);
      topic.setAttribute('aria-label', `${spoken(content)}. 음성대화로 돌아가기`);
      clock.set(state.startedAt);
      mute.set(state.muted);
    },
    stop: clock.stop,
  };
}

function createFailure({ voice }, { failure }) {
  const { title, detail, retry } = FAILURE[failure];
  const wave = createWave();
  setWave(wave, { tone: 'error', wave: 'still' });
  return {
    node: h('section', { class: 'voice-bar voice-bar-error', testid: 'voice-bar', data: { phase: 'failed' }, 'aria-label': '음성 통화' },
      h('div', { class: 'voice-line' },
        h('div', { class: 'voice-state' }, h('div', { class: 'voice-main' }, h('span', { class: 'voice-name' }, h('span', { class: 'voice-title', 'aria-hidden': 'true' }, title)), wave)),
        h('div', { class: 'voice-actions' }, retry && againButton(voice, retry), closeButton(() => voice.dismiss()))),
      h('p', { class: 'voice-detail', testid: 'voice-error', role: 'alert' }, h('span', { class: 'sr-only' }, `${title}. `), detail)),
  };
}

function createSetup({ voice, ui }, { need }) {
  const { title, detail, retry } = SETUP[need];
  return {
    node: h('section', { class: 'voice-bar voice-setup', testid: 'voice-bar', data: { phase: 'needsSetup' }, 'aria-label': '음성 통화' },
      h('div', { class: 'voice-head' }, h('span', { class: 'voice-title', 'aria-hidden': 'true' }, title), closeButton(() => voice.dismiss())),
      h('p', { class: 'voice-detail', testid: 'voice-error', role: 'alert' }, h('span', { class: 'sr-only' }, `${title}. `), detail),
      h('div', { class: 'voice-actions' },
        need === 'microphoneDenied' && h('button', { class: 'voice-text press tap', type: 'button', on: { click: () => ui.open('voicesetup') } }, '허용 방법 보기'),
        againButton(voice, retry))),
  };
}

/** 켜기 전에 보이는 영향 안내. 여기의 버튼을 눌러야만 서버 설정이 바뀐다. */
function createEnable({ voice }) {
  const points = h('ul', { class: 'voice-points' });
  const close = closeButton(() => voice.dismiss());
  const enable = h('button', { class: 'voice-text voice-filled press tap', type: 'button', testid: 'voice-enable', on: { click: () => voice.enable() } });
  let shownAuth;
  return {
    node: h('section', { class: 'voice-bar voice-setup voice-guide', testid: 'voice-bar', data: { phase: 'needsSetup' }, 'aria-label': '음성 통화' },
      h('div', { class: 'voice-head' }, h('h3', { class: 'voice-title' }, '음성대화를 켤까요?'), close),
      points, h('div', { class: 'voice-actions' }, enable)),
    update({ settings, enabling }) {
      const auth = settings?.auth ?? null;
      if (auth !== shownAuth) {
        shownAuth = auth;
        points.replaceChildren(...enablePoints(auth).map(({ text, isImportant }) => h('li', { class: isImportant && 'voice-important' }, text)));
      }
      setText(enable, enabling ? '켜는 중…' : '음성대화 켜기');
      enable.disabled = enabling;
      close.disabled = enabling;
    },
  };
}

function createEnded({ voice }, { reason, duration }, close) {
  const time = durationText(duration);
  const why = END_REASON[reason];
  const again = againButton(voice, '다시 통화');
  return {
    node: h('section', { class: 'voice-ended', testid: 'voice-ended', data: { reason }, 'aria-label': '끝난 통화' },
      h('div', { class: 'voice-ended-line' }, icon('phone'), h('span', {}, time ? `통화 종료 · ${time}` : '통화 종료'), again),
      why && h('p', {}, why),
      closeButton(close)),
    update({ enabling }) { again.disabled = enabling; },
  };
}

/** @param {HTMLElement} root #voicebar */
export function mountVoiceBar(root, deps) {
  const { store, voice } = deps;
  let shown = null;
  let shownTopicId = null;
  let closed = null;   // 닫은 종료 기록
  let view = null;     // {key, node, update?, stop?}

  /** 맥에서는 대화와 함께 올라가 사라지는 줄이다. 여기서는 입력창 위에 붙어 있어 닫을 수 있게 한다. 기록은 통화가 갖고 여기서는 가리기만 한다. */
  function closeEnded() {
    closed = store.get().voice.ended;
    voice.dismiss();
    draw();
  }

  /** 지금 보일 것의 이름과 만드는 함수. 이름이 같은 동안은 만들어 둔 것을 고쳐 쓴다. */
  function pick(state, topicId) {
    const { phase, need, failure, ended } = state;
    if (IN_CALL.has(phase)) return showsBar(state, topicId) ? ['call', () => createCall(deps)] : ['away', () => createAway(deps)];
    if (phase === 'failed') return [`failed/${failure}`, () => createFailure(deps, state)];
    if (phase === 'needsSetup') return [`setup/${need}`, () => (need === 'enable' ? createEnable(deps) : createSetup(deps, state))];
    return ended && ended !== closed && ended.topicId === topicId ? [`ended/${ended.endedAt}`, () => createEnded(deps, ended, closeEnded)] : null;
  }

  function draw() {
    const { voice: state, topicId } = store.get();
    const [key, create] = pick(state, topicId) ?? [null];
    if (key !== (view?.key ?? null)) {
      view?.stop?.();
      view = key === null ? null : { key, ...create() };
      arrange(root, view ? [view.node] : []);
    }
    view?.update?.(state);
  }

  function render() {
    const state = store.get();
    if (state.voice === shown && state.topicId === shownTopicId) return;
    shown = state.voice;
    shownTopicId = state.topicId;
    draw();
  }

  render();
  const off = store.subscribe(render);
  return () => {
    off();
    view?.stop?.();
    root.replaceChildren();
  };
}

export const sheets = {
  voicesetup: {
    title: '마이크 허용 방법',
    kind: 'sheet',
    mount(body) {
      append(body, [
        h('ol', { class: 'voice-steps' },
          h('li', {}, 'HEJO를 완전히 닫았다가 다시 열어 주세요.'),
          h('li', {}, "'헤드 통화'를 누르고, 마이크를 써도 되는지 물으면 '허용'을 눌러 주세요."),
          h('li', {}, "묻지 않고 계속 막히면 아이폰의 설정 › 앱 › Safari › 마이크에서 '묻기'나 '허용'을 골라 주세요. iOS 17 이하는 설정 › Safari › 마이크예요.")),
        h('p', { class: 'voice-steps-note' }, '마이크는 통화할 때만 켜져요.'),
      ]);
    },
  },
};
