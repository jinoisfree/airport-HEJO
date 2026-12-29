// 브라우저 조작 화면: 화면 읽기와 입력을 한 번에 하나씩 차례로 보낸다. 규칙은 계약 6절 '브라우저 제어권과 화면 중계'다.
// 그림은 메모리와 canvas에만, 보낼 글자는 보낼 때까지만 가진다. 둘 다 상태에 넣지 않는다.
import { errorText } from './contract.js';

const CONTROL_BYTES = 32;
const IDLE_MS = 15000;        // 서버는 화면 읽기가 이만큼 끊기면 요청을 버린다
const SETTLE_MS = 7000;       // 응답을 잃은 뒤 서버가 아직 그 요청을 처리하고 있을 수 있는 시간
const RETRY_MS = 1000;
const FRAME_MS = 600;
const ACTIVE_FRAME_MS = 180;  // 화면이 막 바뀌었거나 입력한 직후의 간격
const ACTIVE_MS = 1500;
const QUEUE_MAX = 64;
const SCROLL_MAX = 800;
const MAX_PIXELS = 8192 * 4320;
const PNG_HEAD = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const KEYS = ['Enter', 'Backspace', 'Delete', 'Tab', 'Escape', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'];

const TEXT = Object.freeze({
  changed: '화면이 바뀌어 입력을 멈췄습니다. 같은 탭을 다시 확인합니다.',
  refreshing: '화면 갱신 중이라 클릭하지 않았습니다. 갱신 후 화면을 확인하세요.',
  unavailable: '현재 탭을 확인할 수 없습니다. 작업하던 탭이 열려 있는지 확인하세요.',
  taken: '화면을 가져오지 못했습니다. 다른 기기에서 먼저 열었거나 작업하던 탭이 바뀌었습니다.',
  expired: '화면이 만료됐습니다. 닫고 다시 열어 주세요.',
  closed: '요청이 이미 닫혔습니다. 다시 보내지 마세요.',
  unconfirmed: '결과 불명: 전달됐는지 확인할 수 없습니다. 다시 보내지 마세요.',
  unknown: '결과 불명: 전달됐는지 확인할 수 없습니다. 새 화면에서 확인하세요.',
  invalid: '입력 형식이 맞지 않아 보내지 않았습니다. 글자는 한 번에 2,000자까지 보낼 수 있습니다.',
  sending: '보내는 중입니다. 결과를 기다려 주세요.',
});

/** 그림을 비율대로 상자 가운데에 맞춘 자리. @returns {{left: number, top: number, width: number, height: number}} */
export function placeOf(size, box) {
  const scale = Math.min(box.width / size.width, box.height / size.height);
  const width = size.width * scale;
  const height = size.height * scale;
  return { left: (box.width - width) / 2, top: (box.height - height) / 2, width, height };
}

/** 상자 안의 점 → 그림의 왼쪽 위 기준 비율(0 이상 1 미만). 그림 밖의 여백이면 null. */
export function pointIn(point, size, box) {
  const { left, top, width, height } = placeOf(size, box);
  const x = (point.x - left) / width;
  const y = (point.y - top) / height;
  return isRatio(x) && isRatio(y) ? { x, y } : null;
}

const isRatio = (value) => Number.isFinite(value) && value >= 0 && value < 1;
const isId = (value) => typeof value === 'string' && /^[\x21-\x7e]{1,256}$/.test(value);
const isLength = (value) => Number.isInteger(value) && value > 0;
const isText = (value) => typeof value === 'string' && /^(?:[\n\t]|[^\p{Cc}\p{Cs}\p{Zl}\p{Zp}]){1,2000}$/u.test(value);
const hex = (bytes) => Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');

function isOrigin(value) {
  try {
    const url = new URL(value);
    return url.protocol === 'https:' && url.origin === value;
  } catch {
    return false;
  }
}

/** 화면 응답 하나를 검사한다. 모르는 모양이면 null. */
function parse({ state = 'live', origin, png, width, height, frame_id: frameId, confirmation_id: confirmationId }) {
  if (state === 'waiting') return { state };
  if (!isOrigin(origin)) return null;
  if (state === 'confirm') return isId(confirmationId) ? { state, origin, confirmationId } : null;
  if (state !== 'preview' && !(state === 'live' && isId(frameId))) return null;
  if (typeof png !== 'string' || !isLength(width) || !isLength(height) || width * height > MAX_PIXELS) return null;
  return { state, origin, png, width, height, frameId };
}

/** 서버의 48자리 화면 번호는 앞 16자리가 문서 표식이다. 표식이 없으면 출처로만 가른다. */
const documentOf = ({ origin, frameId }) => (/^[0-9a-f]{48}$/i.test(frameId) ? `${origin}#${frameId.slice(0, 16)}` : origin);

/** 실패가 뜻하는 것. unknown은 서버가 처리했는지 모른다는 뜻이다. */
function failureOf({ kind, code }) {
  if (code === 'secure_input_unconfirmed') return 'unconfirmed';
  if (kind === 'not_found') return 'closed';
  if (kind === 'conflict') return 'stale';
  if (kind === 'invalid') return 'invalid';
  return ['unauthorized', 'forbidden', 'plugin_off'].includes(kind) ? 'denied' : 'unknown';
}

export function createScreen({ api, store, session, random, timers, now, window }) {
  // 카드 id → {control, claimed, lostAt, busy}. 화면을 닫았다 다시 열어도 같은 제어 값을 쓴다. 다른 값은 서버가 거절한다.
  const cards = new Map();
  const listeners = new Set();
  let current = null;      // 열린 화면
  let image = null;        // 보이는 그림 {bitmap, width, height}
  let listed = store.get().secure;

  function cardOf(id) {
    if (!cards.has(id)) cards.set(id, { control: hex(random(CONTROL_BYTES)), claimed: false, lostAt: -Infinity, busy: null });
    return cards.get(id);
  }

  function patch(own, change) {
    if (own !== current) return;
    store.update((state) => {
      const { secureScreen } = state;
      if (!secureScreen || Object.keys(change).every((key) => secureScreen[key] === change[key])) return state;
      return { ...state, secureScreen: { ...secureScreen, ...change } };
    });
  }

  function show(next) {
    if (next === image) return;
    const previous = image;
    image = next;
    for (const fn of [...listeners]) fn(image);
    previous?.bitmap.close();
  }

  /** PNG가 서버가 말한 크기와 같을 때만 그림으로 푼다. */
  async function decode({ png, width, height }) {
    const raw = atob(png);
    const bytes = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i += 1) bytes[i] = raw.charCodeAt(i);
    const head = new DataView(bytes.buffer);
    if (PNG_HEAD.some((byte, i) => bytes[i] !== byte) || head.getUint32(16) !== width || head.getUint32(20) !== height) return null;
    const bitmap = await window.createImageBitmap(new Blob([bytes], { type: 'image/png' }));
    if (bitmap.width === width && bitmap.height === height) return { bitmap, width, height };
    bitmap.close();
    return null;
  }

  /** 서버는 한 카드의 요청이 겹치면 닫힌 요청처럼 404로 답한다. 그래서 카드마다 마지막 요청을 기억해 두고 끝난 뒤에 보낸다. */
  async function exchange({ card }, call) {
    const sent = session.request(() => call(card.control));
    card.busy = sent;
    const result = await sent;
    if (!result.ok && failureOf(result.error) === 'unknown') card.lostAt = now();
    return result;
  }

  // ---- 차례 ----

  /** 맨 앞의 것을 지금 보낼 수 있는가. 입력은 화면 한 장에 하나씩만 보낸다. */
  function ready(own) {
    const [next] = own.queue;
    if (!next) return false;
    if (next.kind === 'approve') return own.confirmation !== null;
    return own.frame !== null && (next.kind === 'done' || !own.spent);
  }

  async function run(own) {
    await own.card.busy;
    while (own === current && !own.over) {
      if (ready(own)) {
        await post(own);
        continue;
      }
      await read(own);
      if (own === current && !own.over && !ready(own)) await pause(own);
    }
  }

  function pause(own) {
    let ms = RETRY_MS;
    if (own.failures === 1) ms = ACTIVE_FRAME_MS;
    else if (own.frame) ms = now() < own.activeUntil ? ACTIVE_FRAME_MS : FRAME_MS;
    return new Promise((resolve) => {
      own.wake = () => {
        timers.clear(timer);
        own.wake = null;
        resolve();
      };
      const timer = timers.set(own.wake, ms);
    });
  }

  function enqueue(own, item) {
    if (own.queue.length >= QUEUE_MAX) {
      patch(own, { error: TEXT.sending });
      return false;
    }
    own.queue.push(item);
    own.isReadError = false;
    patch(own, { sending: true, error: null });
    own.wake?.();
    return true;
  }

  /** `keep`이 고르지 않은 입력을 버린다. 버린 것은 다시 보내지 않는다. */
  function drop(own, keep = () => false) {
    const dropped = own.queue.filter((item) => !keep(item));
    own.queue = own.queue.filter(keep);
    for (const item of dropped) item.resolve?.({ ok: false });
    if (dropped.some((item) => item.kind === 'done')) own.isFinishing = false;
    return dropped;
  }

  /** 읽기를 멈춘다. 카드가 끝난 것이 확실할 때만 `isClosed`로 제어 값도 버린다. */
  function end(own, error, isClosed = false) {
    if (isClosed) cards.delete(own.id);
    own.over = true;
    own.frame = own.confirmation = null;
    drop(own);
    if (own !== current) return;
    show(null);
    patch(own, { state: 'ended', origin: null, sending: false, error });
  }

  // ---- 읽기 ----

  async function read(own) {
    const result = await exchange(own, (control) => api.secureScreen(own.id, control));
    if (own !== current) return;
    const next = result.ok ? parse(result.value) : null;
    let picture = null;
    if (next?.png) {
      const isSame = image !== null && own.png === next.png && image.width === next.width && image.height === next.height;
      picture = isSame ? image : await decode(next).catch(() => null);
      if (own !== current) return void picture?.bitmap.close();
    }
    if (next && (picture || !next.png)) receive(own, next, picture);
    else failRead(own, result.error ?? { kind: 'server', code: 'bad_response' });
  }

  function receive(own, next, picture) {
    const { state, origin = null, png = null } = next;
    own.card.claimed = true;
    own.failures = 0;
    own.failingSince = null;
    own.spent = false;
    own.confirmation = state === 'confirm' ? { id: next.confirmationId, origin } : null;
    own.frame = state === 'live' ? { ...next, document: documentOf(next) } : null;
    if (own.png !== png) own.activeUntil = now() + ACTIVE_MS;
    own.png = png;
    show(picture);

    const { frame, confirmation } = own;
    // 글자·키·스크롤은 같은 문서에만, 누름은 사용자가 본 것과 똑같은 그림에만 보낸다.
    const fits = ({ kind, seen, isExact }) => {
      if (kind === 'approve') return confirmation?.origin === seen;
      if (kind === 'done' || !frame) return frame !== null;
      return seen.document === frame.document && seen.width === frame.width && seen.height === frame.height
        && (!isExact || seen.png === frame.png);
    };
    const dropped = drop(own, fits);
    const change = { state, origin, sending: own.queue.length > 0 };
    if (dropped.length) change.error = dropped[0].isExact && frame ? TEXT.refreshing : TEXT.changed;
    else if (own.isReadError) change.error = null;
    own.isReadError = false;
    patch(own, change);
  }

  function failRead(own, error) {
    const failure = failureOf(error);
    if (failure === 'denied') return end(own, errorText(error));
    if (failure === 'unconfirmed') return end(own, TEXT.unconfirmed, true);
    if (failure === 'closed' && now() - own.card.lostAt >= SETTLE_MS) return end(own, TEXT.closed, true);

    own.failures += 1;
    own.failingSince ??= now();
    own.spent = false;
    own.frame = own.confirmation = null;
    // 서버는 같은 사이트의 새 문서로 넘어갈 때마다 409를 한 번 준다. 잃은 제어권과 구별되지 않으므로 같은 값으로 다시 읽어 본다.
    const isStale = failure === 'stale';
    const isRefused = isStale && !own.card.claimed && own.failures > 1;
    if (isRefused || now() - own.failingSince >= IDLE_MS) {
      if (!isStale) return end(own, TEXT.expired);
      return end(own, own.card.claimed ? TEXT.unavailable : TEXT.taken);
    }
    const hasLostInput = drop(own).length > 0;
    const change = { state: 'connecting', sending: false };
    if (failure !== 'unknown' || own.failures > 1) {
      own.png = null;
      show(null);
      change.origin = null;
    }
    if (hasLostInput || (isStale && own.failures > 1)) change.error = TEXT.changed;
    else if (failure === 'unknown') change.error = errorText(error);
    if (change.error) own.isReadError = !hasLostInput;
    patch(own, change);
  }

  // ---- 보내기 ----

  async function post(own) {
    const { kind, body, resolve } = own.queue.shift();
    const isDone = kind === 'done';
    const payload = kind === 'approve' ? { confirmation_id: own.confirmation.id } : { frame_id: own.frame.frameId, ...body };
    own.confirmation = null;
    own.spent = true;
    const result = await exchange(own, (control) => (isDone
      ? api.submitSecure(own.id, { action: 'done' }, control)
      : api.secureScreenInput(own.id, control, payload)));

    const isApplied = result.ok && (isDone ? result.value.state === 'done' : result.value.applied === true);
    if (!isApplied) failPost(own, result.error);
    else if (isDone) end(own, null, true);
    else own.activeUntil = now() + ACTIVE_MS;
    resolve?.({ ok: isApplied && !result.stale });
  }

  /** 실패한 입력과 그 뒤에 기다리던 입력은 버린다. 닫힌 것이 아니면 새 화면을 읽어 사용자가 보고 판단하게 한다. */
  function failPost(own, error) {
    const failure = error ? failureOf(error) : 'unknown';
    if (failure === 'unconfirmed') return end(own, TEXT.unconfirmed, true);
    if (failure === 'denied') return end(own, errorText(error));
    if (failure === 'closed' && now() - own.card.lostAt >= SETTLE_MS) return end(own, TEXT.closed, true);
    drop(own);
    own.isFinishing = false;
    patch(own, { error: { stale: TEXT.changed, invalid: TEXT.invalid }[failure] ?? TEXT.unknown });
  }

  function input(body, isExact = false) {
    const own = current;
    if (!own?.frame || own.isFinishing) return false;
    if (isExact && (own.spent || own.queue.length)) {
      patch(own, { error: TEXT.refreshing });
      return false;
    }
    return enqueue(own, { kind: 'input', body, seen: own.frame, isExact });
  }

  function close() {
    const own = current;
    if (!own) return;
    current = null;
    if (own.isGone) cards.delete(own.id);
    drop(own);
    own.wake?.();
    show(null);
    store.update((state) => (state.secureScreen ? { ...state, secureScreen: null } : state));
  }

  session.onForget(() => {
    cards.clear();
    close();
  });

  // 같은 주제의 목록에서 사라진 카드는 끝났거나 취소됐다. 주제가 바뀌어 비워진 목록은 근거가 아니다.
  store.subscribe(({ secure }) => {
    const before = listed;
    listed = secure;
    if (before === secure || before.topicId !== secure.topicId) return;
    for (const { id } of before.items) {
      if (secure.items.some((item) => item.id === id)) continue;
      if (current?.id === id) current.isGone = true;
      else cards.delete(id);
    }
  });

  return {
    /** 사용자가 "화면 열기"를 눌렀을 때만 부른다. 첫 읽기가 이 기기에 제어권을 준다. */
    open(id) {
      if (current?.id === id && !current.over) return;
      close();
      const own = {
        id, card: cardOf(id), queue: [], frame: null, confirmation: null, png: null, spent: false, over: false,
        failures: 0, failingSince: null, activeUntil: 0, wake: null, isReadError: false, isFinishing: false, isGone: false,
      };
      current = own;
      store.update((state) => ({ ...state, secureScreen: { id, state: 'connecting', origin: null, sending: false, error: null } }));
      run(own);
    },
    close,

    /** x, y는 그림의 왼쪽 위 기준 비율(pointIn). 아래 입력은 보내기로 했으면 true다. */
    tap: (x, y) => isRatio(x) && isRatio(y) && input({ x, y }, true),
    /** dy는 서버 화면의 픽셀. 양수면 아래로 내려간다. */
    scroll(x, y, dy) {
      const scroll = Math.max(-SCROLL_MAX, Math.min(SCROLL_MAX, Math.round(dy)));
      return isRatio(x) && isRatio(y) && Boolean(scroll) && input({ scroll, x, y });
    },
    /** 거짓이면 보내지 않았다. 부른 쪽은 참일 때만 입력칸을 비운다. */
    text(value) {
      if (isText(value)) return input({ text: value });
      if (current) patch(current, { error: TEXT.invalid });
      return false;
    },
    key: (name) => KEYS.includes(name) && input({ key: name }),
    /** 지금 보이는 새 주소를 한 번 승인한다. */
    approve() {
      const own = current;
      return Boolean(own?.confirmation) && !own.queue.length && enqueue(own, { kind: 'approve', seen: own.confirmation.origin });
    },
    /** 앞의 입력을 모두 보낸 뒤 권한을 넘긴다. @returns {Promise<{ok: boolean}>} 실패한 이유는 상태의 error에 있다 */
    done(id) {
      const own = current;
      if (own?.id !== id || !own.frame || own.isFinishing) return Promise.resolve({ ok: false });
      return new Promise((resolve) => {
        own.isFinishing = enqueue(own, { kind: 'done', resolve });
        if (!own.isFinishing) resolve({ ok: false });
      });
    },
    /** 새 그림마다 부르고 지워야 하면 null을 준다. 그림은 부른 동안에만 유효하다. */
    onFrame(fn) {
      listeners.add(fn);
      if (image) fn(image);
      return () => { listeners.delete(fn); };
    },
  };
}
