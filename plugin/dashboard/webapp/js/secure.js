// 보안 입력 요청을 읽고 답을 보낸다. 규칙은 계약 6절 '보안 입력 카드', 문구는 맥 SecureInputCenter와 같다.
// 입력값·그림·키 번호는 함수의 인자와 결과로만 지나간다. 상태, 오류, 안내에 넣지 않는다.
import { isAnswerableIn } from './store.js';

const POLL_MS = 1500;
const MODES = ['text', 'keypad', 'picture', 'wait', 'screen'];
/** 답하는 중이거나 내 답을 기다리는 주제 상태. 이 밖이면 진행 중인 전달이 없다. */
const RUNNING = ['BOARDING', 'HOLDING', 'PAGING'];
const UNPRINTABLE = /[\p{Cc}\p{Cs}\p{Zl}\p{Zp}]/u;
const PNG_HEAD = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const KEY_IMAGE = { side: 256, bytes: 64 * 1024 };
const WAIT_IMAGE = { side: 1024, bytes: 512 * 1024 };

/** 숫자판의 자리(줄 × 3 + 칸). 첫 세 줄 세 칸과 마지막 줄 가운데다. */
export const PAD_SLOTS = Object.freeze([0, 1, 2, 3, 4, 5, 6, 7, 8, 10]);
/** 그림 숫자판에서 한 번에 보내는 키 수. */
export const PICKS = 6;

export const NOTICE = Object.freeze({
  entered: '입력을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다.',
  pressed: '숫자 버튼 누름을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다.',
  done: '완료를 알렸습니다. 인증 결과는 헤드가 사이트에서 확인합니다.',
  cancelled: '요청을 취소했습니다.',
  screenCancelled: '화면 요청을 취소했습니다. 이미 보낸 입력은 취소되지 않습니다.',
  notDelivered: '전달되지 않았습니다. 서버가 요청 형식을 받지 않아 아무것도 입력하지 않았습니다. 고쳐서 다시 보내거나 취소할 수 있습니다.',
  stale: '전달되지 않았습니다. 입력 대상이 바뀌어 보내지 않았습니다.',
  rejected: '전달되지 않았습니다. 입력칸의 제한 때문에 보내지 않았습니다.',
  keypadNotFound: '전달되지 않았습니다. 숫자 버튼을 확인할 수 없어 누르지 않았습니다.',
  alreadyClosed: '요청이 이미 닫혔습니다. 다시 보내지 마세요.',
  unconfirmed: '결과 불명: 전달됐는지 확인할 수 없습니다. 다시 보내지 마세요.',
  stillOpen: '응답을 받지 못했습니다. 요청이 아직 열려 있어 직접 다시 보낼 수 있습니다.',
  expired: '요청이 만료됐습니다.',
  replaced: '이 요청은 이미 닫혔거나 새 요청으로 바뀌었습니다.',
  cancelFailed: '요청이 취소됐는지 확인할 수 없습니다.',
  cancelClosed: '요청이 이미 닫혔습니다.',
  invalidValue: '입력 형식이 맞지 않아 보내지 않았습니다.',
  incompleteKeys: '그림 키 여섯 개를 골라야 보낼 수 있습니다.',
  wrongAction: '이 카드에서는 할 수 없는 동작입니다.',
});

/** 서버가 결과를 정한 거절. 카드를 닫는다. */
const CLOSING = new Map([
  ['secure_input_stale', NOTICE.stale],
  ['secure_input_rejected', NOTICE.rejected],
  ['keypad_not_found', NOTICE.keypadNotFound],
  ['secure_input_not_found', NOTICE.alreadyClosed],
  ['secure_input_unconfirmed', NOTICE.unconfirmed],
]);

/** 보내기 전의 형식 검사. 서버와 같다. */
export function isValidValue(value, mode) {
  if (mode === 'keypad') return /^[0-9]{1,12}$/.test(value);
  return mode === 'text' && value !== '' && isLine(value, 64);
}

/** 화면 조작의 expires 0은 연결된 동안 시한이 없다는 뜻이다. */
export const isExpired = ({ mode, expires }, now) => !(mode === 'screen' && expires === 0) && now >= expires * 1000;

export function remainingText(expires, now) {
  const seconds = Math.ceil(expires - now / 1000);
  return seconds > 0 ? `남은 시간 ${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}` : '만료됨';
}

const isLine = (value, max) => typeof value === 'string' && [...value].length <= max && !UNPRINTABLE.test(value);

/** 모르는 방식이나 모양이 틀린 항목은 카드로 보이지 않는다. */
function cleanItem(raw) {
  const { id, mode, label, origin, expires } = raw ?? {};
  if (!MODES.includes(mode) || !isLine(id, 256) || ['', '.', '..'].includes(id)) return null;
  if (!isLine(label, 80) || !label.trim() || !isLine(origin, 2048)) return null;
  if (!Number.isFinite(expires) || expires < 0 || (expires === 0 && mode !== 'screen')) return null;
  return { id, mode, label: label.trim(), origin, expires, image: mode === 'wait' && raw.image === true };
}

const cleanItems = (body) => (Array.isArray(body?.items) ? body.items.map(cleanItem).filter(Boolean) : null);

const without = (object, key) => {
  const { [key]: _, ...rest } = object;
  return rest;
};

export function createSecure({ api, store, session, timers, window, now }) {
  const running = new Map();   // 진행 중인 헤드 전달 id → 주제 id. 나중에 시작한 것이 뒤에 있다
  const sending = new Set();   // 답을 기다리는 카드. 주제를 오가도 남아 같은 카드를 두 번 보내지 않게 한다
  const closed = new Set();    // 끝난 카드. 늦은 목록이 되살리지 못하게 한다
  let head = { profile: null, projectId: null };
  let watched = null;          // 목록을 읽는 주제
  let hasRead = false;         // 그 주제의 목록을 한 번은 읽었다
  let isReading = false;
  let run = 0;                // 읽기 세대. 멈춘 뒤에 온 목록은 버린다
  let timer = null;
  let seen = [];

  const change = (fn) => store.update((state) => {
    const secure = fn(state.secure);
    return secure === state.secure ? state : { ...state, secure };
  });
  const note = (id, text) => change((secure) => ({ ...secure, notices: { ...secure.notices, [id]: text } }));
  const findItem = (id) => store.get().secure.items.find((item) => item.id === id);
  /** 열려 있는 다른 카드의 안내만 남긴다. */
  const openNotices = ({ notices, items }, except = null) =>
    Object.fromEntries(Object.entries(notices).filter(([id]) => id !== except && items.some((item) => item.id === id)));

  // ---- 어느 주제를 읽는가 ----

  function drop(topicId) {
    for (const [id, topic] of running) if (topic === topicId) running.delete(id);
  }

  /** 헤드 전달의 시작과 끝을 이벤트로 따라간다(맥 HeadDeliveryWatch). 전달과 주제의 id만 기억한다. */
  function observe({ type, data }) {
    const { profile, projectId } = head;
    if (profile === null) return;
    // 이미 아는 전달은 자리를 옮기지 않는다. 옮기면 두 주제가 함께 답할 때 읽는 주제가 조각마다 바뀐다.
    const mark = (id, topicId) => { if (id && !running.has(id)) running.set(id, topicId); };
    if (type === 'message.created') {
      for (const item of data.deliveries || []) {
        if (item.recipient_profile === profile && ['queued', 'running'].includes(item.state)) mark(item.id, data.topic_id);
      }
      const { message } = data;
      if (message.author_kind === 'agent' && message.author_profile === profile && message.state === 'streaming') mark(message.delivery_id, data.topic_id);
    } else if (type === 'message.delta' || type === 'message.activity') {
      if (data.author_profile === profile) mark(data.delivery_id, data.topic_id);
    } else if (type === 'message.completed') {
      running.delete(data.delivery?.id);
      running.delete(data.message.delivery_id);
    } else if (type === 'topic.updated') {
      const { topic } = data;
      if (!RUNNING.includes(topic.status)) drop(topic.id);
      else if (topic.project_id === projectId && ![...running.values()].includes(topic.id)) mark(`topic:${topic.id}`, topic.id);
    } else if (type === 'agent.status' && data.profile === profile && ['STANDBY', 'DELAYED'].includes(data.status) && data.topic_id) {
      drop(data.topic_id);
    } else return;
    sync();
  }

  /** 끊긴 동안 끝난 전달은 이벤트로 알 수 없다. 따라가던 주제가 아직 답하는 중인지 확인한다. */
  async function recheck() {
    for (const topicId of new Set(running.values())) {
      const known = store.get().topics.items.find((topic) => topic.id === topicId);
      const result = known ? { ok: true, value: known } : await session.request(() => api.topic(topicId));
      if (result.stale) return;
      if (result.ok ? !RUNNING.includes(result.value.status) : result.error.kind === 'not_found') drop(topicId);
    }
    sync();
  }

  /** 답하는 중인 헤드 주제를 먼저, 그중에서도 보고 있는 것을 먼저 읽는다. 없으면 보고 있는 헤드 주제를 읽는다. */
  function target({ topicId, projectId, topics }) {
    if (head.profile === null) return null;
    const listed = topics.items.filter((topic) => topic.project_id === head.projectId && RUNNING.includes(topic.status)).map((topic) => topic.id);
    const active = [...listed.reverse(), ...running.values()];
    if (active.includes(topicId)) return topicId;
    return active.at(-1) ?? (projectId === head.projectId ? topicId : null);
  }

  // ---- 목록 읽기 ----

  function halt() {
    isReading = false;
    run += 1;
    timers.clear(timer);
  }

  async function poll(own) {
    const result = await session.request(() => api.secureInputs(watched));
    if (own !== run) return;
    const list = result.ok ? cleanItems(result.value) : null;
    take(list);
    hasRead ||= list !== null;
    timer = timers.set(() => poll(own), POLL_MS);
    settleFocus();
  }

  /**
   * '확인 필요'에서 연 주제에 카드가 하나도 없으면(고객 카드 대기만 있는 주제) 초점을 옮기지 않고 표시만 지운다.
   * 대기나 보안 입력 목록을 아직 읽지 못했으면 카드가 올 수 있으므로 기다린다.
   */
  function settleFocus() {
    const state = store.get();
    const { topicId } = state;
    if (topicId === null || state.focusPending !== topicId || !state.pendingInfo.loaded || state.head.state === 'loading') return;
    if (watched === topicId && (!hasRead || state.secure.items.length)) return;
    if (state.pending.some((item) => isAnswerableIn(item, topicId))) return;
    session.clearFocus(topicId);
  }

  /** 새 목록을 반영한다. 읽지 못했으면 보이던 카드를 두되 만료된 것은 뺀다. */
  function take(list) {
    const at = now();
    change((secure) => {
      const items = (list ?? secure.items).filter((item) => !closed.has(item.id) && !isExpired(item, at));
      if (JSON.stringify(items) === JSON.stringify(secure.items)) return secure;
      let { notices } = secure;
      if (items.some((item) => !secure.items.some((old) => old.id === item.id))) notices = openNotices(secure);
      for (const item of secure.items) if (isExpired(item, at)) notices = { ...notices, [item.id]: NOTICE.expired };
      return { ...secure, items, notices };
    });
  }

  /** 읽을 주제와 읽어도 되는 때를 지금 상태에 맞춘다. 여러 번 불러도 된다. */
  function sync() {
    const state = store.get();
    // 다시 읽는 중이거나 읽지 못한 헤드는 바뀐 것이 아니다.
    if (['ready', 'missing'].includes(state.head.state)) {
      if (state.head.profile !== head.profile) running.clear();
      head = state.head;
    }
    const topicId = target(state);
    if (topicId !== watched) {
      halt();
      watched = topicId;
      hasRead = false;
    }
    change((secure) => {
      if (topicId === secure.topicId) return secure;
      if (topicId !== null || secure.topicId !== state.topicId) return { topicId, items: [], busy: {}, notices: {} };
      // 답이 끝나 읽을 것이 없어져도, 보고 있는 주제의 결과 안내와 보내는 중인 카드는 남긴다.
      const items = secure.items.filter((item) => sending.has(item.id));
      return items.length === secure.items.length ? secure : { ...secure, items };
    });
    // 보내는 동안에는 읽지 않는다. 결과를 모를 때의 확인 읽기와 겹치지 않고, 끝나면 바로 새로 읽는다.
    const isOn = watched !== null && state.phase === 'ready' && !state.expired && sending.size === 0
      && window.document.visibilityState !== 'hidden';
    if (!isOn && isReading) halt();
    if (isOn && !isReading) {
      isReading = true;
      poll(run);
    }
    settleFocus();
  }

  // ---- 보내기 ----

  /** 보낼 수 있는 카드. 아니면 이유를 안내한다. 보내는 중이면 카드가 이미 그렇게 보인다. */
  function ready(id) {
    if (sending.has(id)) return null;
    const item = findItem(id);
    if (!item) {
      note(id, closed.has(id) ? NOTICE.alreadyClosed : NOTICE.replaced);
      return null;
    }
    if (!isExpired(item, now())) return item;
    closed.add(id);
    change((secure) => ({ ...secure, items: secure.items.filter((one) => one.id !== id), notices: { ...secure.notices, [id]: NOTICE.expired } }));
    return null;
  }

  /** 한 번만 보낸다. `judge`가 결과를 안내 문구와 카드를 남길지로 바꾼다. */
  async function send({ id }, call, judge) {
    const { epoch, secure: { topicId } } = store.get();
    sending.add(id);
    change((secure) => ({ ...secure, busy: { ...secure.busy, [id]: true }, notices: openNotices(secure, id) }));
    sync();
    const result = await session.request(call);
    if (result.stale) return;
    const { text, isOpen = false } = await judge(result, topicId);
    if (store.get().epoch !== epoch) return;
    sending.delete(id);
    if (!isOpen) closed.add(id);
    change((secure) => (secure.topicId !== topicId ? secure : {
      ...secure,
      items: isOpen ? secure.items : secure.items.filter((item) => item.id !== id),
      busy: without(secure.busy, id),
      notices: { ...secure.notices, [id]: text },
    }));
    sync();
  }

  /** 전달되지 않았다고 말하는 것은 서버가 그렇게 답했을 때뿐이다. 모르면 목록에 남아 있는지 보고, 다시 보내지는 않는다. */
  const judgeSubmit = (id, state, text) => async (result, topicId) => {
    if (result.ok && result.value?.state === state) return { text };
    const code = result.error?.code;
    if (code === 'invalid_request') return { text: NOTICE.notDelivered, isOpen: true };
    if (CLOSING.has(code)) return { text: CLOSING.get(code) };
    const list = await session.request(() => api.secureInputs(topicId));
    const isOpen = list.ok && Boolean(cleanItems(list.value)?.some((item) => item.id === id));
    return { text: isOpen ? NOTICE.stillOpen : NOTICE.unconfirmed, isOpen };
  };

  const judgeCancel = ({ mode }) => (result) => {
    if (result.ok && result.value?.state === 'cancelled') return { text: mode === 'screen' ? NOTICE.screenCancelled : NOTICE.cancelled };
    if (result.error?.code === 'secure_input_not_found') return { text: NOTICE.cancelClosed };
    return { text: NOTICE.cancelFailed, isOpen: true };
  };

  // ---- 그림 ----

  /** 머리와 크기를 확인한 PNG만 푼다. */
  function decode(text, { side, bytes: limit }) {
    const bytes = Uint8Array.from(window.atob(text), (char) => char.charCodeAt(0));
    if (bytes.length < 24 || bytes.length > limit || PNG_HEAD.some((byte, index) => bytes[index] !== byte)) throw new RangeError('png');
    const size = new DataView(bytes.buffer, 16, 8);
    for (const length of [size.getUint32(0), size.getUint32(4)]) if (length < 1 || length > side) throw new RangeError('png');
    return window.createImageBitmap(new Blob([bytes], { type: 'image/png' }));
  }

  /** 열 자리에 하나씩, 서로 다른 번호로 온 키만 받는다. */
  async function decodeKeys(list) {
    const slotOf = ({ row, column }) => ([0, 1, 2].includes(column) ? row * 3 + column : -1);
    const slots = new Set(list.map(slotOf));
    const ids = new Set(list.map((key) => key.id).filter((id) => /^[0-9a-f]{32}$/.test(id)));
    const isWhole = [list.length, slots.size, ids.size].every((count) => count === PAD_SLOTS.length) && PAD_SLOTS.every((slot) => slots.has(slot));
    if (!isWhole) throw new RangeError('keys');
    return Promise.all(list.map(async (key) => ({ id: key.id, slot: slotOf(key), image: await decode(key.png, KEY_IMAGE) })));
  }

  const canPicture = (item) => item && !sending.has(item.id) && (item.mode === 'picture' || item.image);

  session.onEvent(observe);
  session.onLive(recheck);
  session.onForget(() => {
    halt();
    running.clear();
    sending.clear();
    closed.clear();
    head = { profile: null, projectId: null };
    watched = null;
  });
  window.document.addEventListener('visibilitychange', sync);
  store.subscribe((state) => {
    // 답이 조각으로 들어오는 동안에는 상관없는 알림이 잦다.
    const next = [state.head, state.projectId, state.topicId, state.topics.items, state.phase, state.expired, state.focusPending, state.pending, state.pendingInfo];
    if (next.every((value, index) => value === seen[index])) return;
    seen = next;
    sync();
  });

  return {
    /** `input`은 text·keypad의 값 또는 picture의 키 번호 여섯 개다. 부른 쪽은 결과를 기다리지 않고 바로 지운다. */
    async submit(id, input) {
      const item = ready(id);
      if (!item) return;
      const isPicture = item.mode === 'picture';
      if (isPicture && !(Array.isArray(input) && input.length === PICKS)) return note(id, NOTICE.incompleteKeys);
      if (!isPicture && !(typeof input === 'string' && isValidValue(input, item.mode))) return note(id, NOTICE.invalidValue);
      const body = isPicture ? { keys: [...input] } : { value: input };
      await send(item, () => api.submitSecure(id, body), judgeSubmit(id, 'entered', item.mode === 'text' ? NOTICE.entered : NOTICE.pressed));
    },
    /** 대기 카드만. 화면 조작의 완료에는 제어 값이 필요해 securescreen.js가 보낸다. */
    async done(id) {
      const item = ready(id);
      if (!item) return;
      if (item.mode !== 'wait') return note(id, NOTICE.wrongAction);
      await send(item, () => api.submitSecure(id, { action: 'done' }), judgeSubmit(id, 'done', NOTICE.done));
    },
    async cancel(id) {
      const item = ready(id);
      if (item) await send(item, () => api.cancelSecure(id), judgeCancel(item));
    },
    /**
     * 카드의 그림. 받지 못했거나 그 사이 카드가 끝났으면 null. 받은 쪽이 그린 뒤 `close()`한다.
     * @returns {Promise<{keys: {id: string, slot: number, image: ImageBitmap}[]}|{image: ImageBitmap}|null>}
     */
    async picture(id) {
      const item = findItem(id);
      if (!canPicture(item)) return null;
      const result = await session.request(() => api.securePicture(id));
      if (!result.ok || !canPicture(findItem(id))) return null;
      try {
        if (item.mode === 'wait') return { image: await decode(result.value.image, WAIT_IMAGE) };
        return { keys: await decodeKeys(result.value.keys) };
      } catch {
        return null;
      }
    },
  };
}
