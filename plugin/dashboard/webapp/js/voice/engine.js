/**
 * 통화 엔진: 옮겨 온 통화 코드(controller.js, hermes/)를 브라우저의 마이크·소리에 잇고 뒤처리를 맡는다.
 * 맥 앱의 bridge.js 자리다. controller.js·korean.js·hermes/·shim/은 사본이라 고치지 않는다(scripts/webapp/sync_voice.py).
 * 서버에 직접 요청하지 않는다. SDP도 `post`로만 오간다.
 *
 *   const engine = createVoiceEngine({ post, window });   // 하나로 여러 번 통화한다. 통화는 한 번에 하나
 *
 * ## 함수와 순서
 * 1. `prime()` 누른 순간 동기로 부른다. AudioContext와 마이크 요청이 여기서 시작되고 `post`는 부르지 않는다.
 *    이미 통화가 있으면 아무것도 하지 않는다. **부른 뒤에는 통화를 열지 않기로 했더라도 `stop()`을 불러야 마이크가 닫힌다.**
 * 2. `start({greeting: boolean, history: [{role: 'user'|'assistant', text}]})` 연결을 시작한다. 결과는 `post`로 온다.
 *    `prime()`으로 연 통화에만 듣는다. `stop()` 뒤에 늦게 부른 것은 버린다(마이크가 다시 열리지 않는다).
 * 3. `send(command)` 아래 명령. 기다리지 않고 돌아온다. `prime()` 뒤면 연결 전에도 받고, 통화가 없거나 끝났으면 버린다.
 * 4. `stop() → Promise<void>` 언제 몇 번이고 불러도 된다. 마이크는 부른 즉시 닫힌다. 돌려준 약속은 연결과 소리까지
 *    닫히면 이뤄진다(상대에게 끊는다고 알리느라 최대 1초). **부른 뒤로는 `post`가 오지 않는다. `ended`도 오지 않는다.**
 *    통화가 스스로 끝났으면(`ended`) 엔진이 이미 놓고 있으므로 부르지 않아도 된다. 끝나자마자 `prime()`으로 새로 걸 수 있다.
 *
 * ## `post(message) → Promise<reply>` 엔진이 알리는 것
 * | message | 뜻 | reply |
 * | --- | --- | --- |
 * | `{type: 'phase', name, deep}` | name: `connecting`·`listening`·`thinking`·`speaking`·`asking`. deep: 고급 답 | 없음 |
 * | `{type: 'session', sdp, history: [{role, text}]}` | 요금 관문을 지나 통화를 열어 달라. history는 최근 24개·6000자까지 줄인 것 | `{ok: true, protocol, transport: {type: 'answer', sdp}}` 또는 `{ok: false, code}` |
 * | `{type: 'delegate', prompt, context, route, action}` | 헤드에게 넘길 말. route: `fast`·`deep`. action: `new`·`replace`(하던 답을 멈추고 바꾼다)·`append`(덧붙인다). context는 6000자까지 | `{turnId}`. turnId가 없으면 거절로 보고 못 전했다고 말한다 |
 * | `{type: 'cancel', turnId}` | 그 답을 멈춰 달라 | 없음 |
 * | `{type: 'caption', role, text, final}` | 자막. role: `user`·`assistant`. text는 지금까지의 전체 글 | 없음 |
 * | `{type: 'muted', on}` | 음소거가 바뀌었다(`mute`마다 한 번) | 없음 |
 * | `{type: 'ended', reason, code?}` | 끝. reason: `user`(`end` 명령)·`voice`(말로 끊음)·`error`. code는 error일 때만 | 없음 |
 *
 * 순서: `start()` 안에서 바로 `phase connecting` → 마이크가 열리면 `session` 한 번 → 연결되면 `phase listening`(카드가 열려 있으면 `asking`)
 * → 통화 중 phase·caption·delegate·cancel·muted → `ended` 한 번이 언제나 마지막이다. `delegate`는 앞의 답을 받은 뒤에 다음 것을 보낸다.
 * `start()` 전에도 `mute`에는 `muted`로, `end`에는 `ended`로 답한다. `post`가 던지면(거절된 약속) 통화를 `error`로 끝낸다.
 *
 * `ended`의 code: `microphone_denied`(사용자가 거절), `microphone_timeout`(60초 동안 열리지 않음), `connection_lost`(연결된 뒤 끊김),
 * `start_failed`(그 밖의 시작 실패), 또는 `session`을 거절할 때 준 code 그대로.
 *
 * ## `send(command)` 엔진이 받는 것
 * | command | 뜻 |
 * | --- | --- |
 * | `{type: 'mute', on}` | 음소거. 마이크가 열리기 전이면 열릴 때 적용한다 |
 * | `{type: 'stopSpeaking'}` | 지금 나는 소리만 멈춘다. 하던 일은 계속한다 |
 * | `{type: 'cancelTurn'}` | 하던 일을 멈춘다. 멈출 답마다 `cancel`이 온다 |
 * | `{type: 'deepNext', on}` | 다음 요청 하나를 고급으로 |
 * | `{type: 'turn', id, state, text, activity?}` | 답의 진행. id는 `delegate`에 준 turnId. state: `queued`·`running`·`done`·`failed`·`cancelled`. text는 지금까지의 **전체 글**. activity: `tool`·`skill`·`thinking`. `delegate`의 답보다 먼저 보내도 된다 |
 * | `{type: 'attention', open}` | 허락·질문·보안 입력 카드가 열렸거나 닫혔다. 열려 있는 동안의 말은 헤드에게 넘기지 않는다 |
 * | `{type: 'end'}` | 끊는다. `ended {reason: 'user'}`가 온다. 알림이 필요 없으면 `stop()`만 불러도 된다 |
 */
import { createController } from './controller.js';
import { VoiceLiveSession } from './hermes/voice-live.js';
import * as korean from './korean.js';
import { setSessionOpener } from './shim/client.js';
import { useLanguage } from './shim/language.js';

const MICROPHONE = { audio: { autoGainControl: true, echoCancellation: true, noiseSuppression: true } };
/** 맥은 권한을 얻은 뒤 5초지만, 웹에서는 사용자가 허락 창을 보고 있는 시간이 들어간다. */
const MIC_TIMEOUT_MS = 60_000;
/** 끊는다는 말이 상대에게 나갈 시간을 주고 연결을 놓는다. */
const CLOSE_GRACE_MS = 1_000;

/** 제어기가 `ended`의 코드로 그대로 쓰는 오류. */
const callError = (code) => Object.assign(new Error(code), { callCode: code });

/** 값을 잠시 바꾼다. 돌려준 함수가 원래대로 되돌린다. */
function override(target, name, value) {
  const before = Object.getOwnPropertyDescriptor(target, name);
  Object.defineProperty(target, name, { configurable: true, value, writable: true });
  return () => {
    if (before) Object.defineProperty(target, name, before);
    else delete target[name];
  };
}

/** 통화 하나가 쓰는 마이크 하나. */
function createMicrophone(window) {
  const devices = window.navigator.mediaDevices;
  const open = devices?.getUserMedia;
  let request = null;
  let stream = null;
  let isTaken = false;
  let isClosed = false;
  let abandon = () => {};
  const stopTracks = (opened) => opened.getTracks().forEach((track) => track.stop());

  function ask() {
    if (request || !open) return;
    request = new Promise((resolve) => resolve(open.call(devices, MICROPHONE))).then((opened) => {
      // 끊은 뒤에 늦게 허락된 마이크는 바로 닫는다.
      if (isClosed) {
        stopTracks(opened);
        throw callError('start_failed');
      }
      stream = opened;
      return opened;
    });
    request.catch(() => {}); // 거절은 take()를 부른 쪽이 받는다.
  }

  return {
    ask,
    /**
     * 통화 코드가 부르는 getUserMedia 자리. 누른 순간 연 것을 건넨다.
     * 끼어들기를 빨리 알아채려고 하나 더 여는 요청은 거절한다. 아이폰에서는 두 번째 마이크가 첫 번째를 조용하게 만들 수 있고,
     * 거절하면 통화 코드가 둘째 마이크 없이 이어 간다.
     */
    take() {
      if (isTaken || isClosed) return Promise.reject(callError('start_failed'));
      isTaken = true;
      ask();
      return new Promise((resolve, reject) => {
        const timer = window.setTimeout(() => reject(callError('microphone_timeout')), MIC_TIMEOUT_MS);
        abandon = () => {
          window.clearTimeout(timer);
          reject(callError('start_failed'));
        };
        request.then(resolve, reject).finally(() => window.clearTimeout(timer));
      });
    },
    close() {
      isClosed = true;
      abandon();
      if (stream) stopTracks(stream);
    },
  };
}

/** 통화 하나가 쓰는 AudioContext들. 누른 순간 만든 것을 통화 코드에 먼저 건네고, 멈추면 다시 켠다. */
function createSpeakers(window) {
  const Native = window.AudioContext;
  const opened = [];
  let ready = null;

  function open(options) {
    const context = new Native(options);
    const close = context.close.bind(context);
    let closing = null;
    // 통화 코드와 엔진이 모두 닫는다. 두 번째는 오류가 아니라 같은 약속을 받는다.
    context.close = () => (closing ??= close());
    const wake = () => {
      if (!closing && (context.state === 'suspended' || context.state === 'interrupted')) context.resume().catch(() => {});
    };
    context.addEventListener('statechange', wake);
    opened.push(context);
    wake();
    return { context, wake };
  }

  return {
    isSupported: Boolean(Native),
    prime() {
      try {
        ready = open();
      } catch {
        // 소리 크기를 재지 못해도 통화는 된다. 통화 코드가 다시 만들어 본다.
      }
    },
    /** 통화 코드가 부르는 `new AudioContext(options)` 자리. */
    take(options) {
      const early = options ? null : ready;
      if (!early) return open(options).context;
      ready = null;
      early.wake(); // 사파리는 누른 순간이 아니면 마이크가 열린 뒤에만 켜 준다. 여기서는 이미 열려 있다.
      return early.context;
    },
    close: () => Promise.all(opened.map((context) => context.close().catch(() => {}))),
  };
}

class CallSession extends VoiceLiveSession {
  constructor(handlers, window) {
    super(handlers);
    this.window = window;
    this.finished = new Promise((resolve) => { this.settle = resolve; });
  }

  close() {
    super.close();
    if (!this.finalized) this.window.setTimeout(() => this.finish('close_requested', null), CLOSE_GRACE_MS);
  }

  finish(reason, seconds) {
    super.finish(reason, seconds);
    this.settle();
  }
}

/** 통화 하나. 끝나면 버리고 다음 통화는 새로 만든다. */
function createCall({ post, window }) {
  const microphone = createMicrophone(window);
  const speakers = createSpeakers(window);
  let session = null;
  let undo = null;     // 통화 동안 바꾼 전역을 되돌리는 함수들. start() 전에는 null
  let isOver = false;
  let closed = null;

  const controller = createController({
    bridge: { post: relay },
    clock: {
      clearInterval: (id) => window.clearInterval(id),
      clearTimeout: (id) => window.clearTimeout(id),
      now: () => Date.now(),
      setInterval: (run, ms) => window.setInterval(run, ms),
      setTimeout: (run, ms) => window.setTimeout(run, ms),
    },
    korean,
    transport: (handlers) => (session = new CallSession(handlers, window)),
  });

  async function relay(message) {
    if (isOver) return undefined;
    if (message.type === 'ended') close();
    return post(message);
  }

  async function openSession({ history, sdp }) {
    const turns = history.map(({ content, role }) => ({ role, text: content.map((part) => part.text).join('') }));
    const answer = await relay({ type: 'session', sdp, history: turns }).catch(() => null);
    if (answer?.ok !== true || !answer.transport?.sdp) {
      throw callError(typeof answer?.code === 'string' && answer.code ? answer.code : 'start_failed');
    }
    return { ok: true, protocol: answer.protocol, transport: answer.transport };
  }

  /** 통화 코드가 이름으로 쓰는 것들을 이 통화의 것으로 바꾼다. */
  function install() {
    const devices = window.navigator.mediaDevices;
    undo = [];
    if (devices?.getUserMedia) undo.push(override(devices, 'getUserMedia', () => microphone.take()));
    if (speakers.isSupported) {
      undo.push(override(window, 'AudioContext', function AudioContext(options) { return speakers.take(options); }));
    }
    setSessionOpener(openSession);
    undo.push(() => setSessionOpener(async () => { throw callError('start_failed'); }));
    useLanguage({
      isCancel: korean.isCancel,
      isRequest: korean.isRequest,
      isStatusQuestion: korean.isStatusQuestion,
      isStop: korean.isStop,
      promisesWork: korean.promisesWork,
    });
    undo.push(() => useLanguage({}));
  }

  function close() {
    if (isOver) return closed;
    isOver = true;
    microphone.close();
    controller.receive({ type: 'end' }); // 스스로 끝난 통화면 아무 일도 하지 않는다.
    for (const back of undo ?? []) back();
    closed = Promise.all([session?.finished, speakers.close()]);
    return closed;
  }

  return {
    isOver: () => isOver,
    prime() {
      if (speakers.isSupported) speakers.prime();
      microphone.ask();
    },
    start({ greeting = false, history = [] }) {
      if (undo) return;
      install();
      controller.receive({ type: 'start', greeting, history });
    },
    send(command) {
      if (command?.type !== 'start') controller.receive(command);
    },
    close,
  };
}

/** @param {{post: (message: object) => Promise<object|undefined>, window: Window}} options 머리말의 약속을 따른다. */
export function createVoiceEngine({ post, window }) {
  let call = null;
  let closing = Promise.resolve();
  const current = () => (call && !call.isOver() ? call : null);

  return {
    prime() {
      if (current()) return;
      // 앞 통화가 아직 연결을 놓는 중일 수 있다. stop()은 그것까지 기다린다.
      closing = Promise.all([closing, call?.close()]);
      call = createCall({ post, window });
      call.prime();
    },
    start(options = {}) { current()?.start(options); },
    send(command) { current()?.send(command); },
    async stop() { await Promise.all([closing, call?.close()]); },
  };
}
