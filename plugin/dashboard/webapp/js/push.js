// 아이폰 알림의 등록과 해제, 보임 알리기, 앱 안 배너(계약 6절 아이폰 알림).
// 등록은 사용자가 켜기를 누를 때만 만든다. 앱을 열거나 다시 연결하거나 종류를 바꾸는 일은 등록을 만들거나 되살리지 않는다.
import { fromBase64url } from './base64.js';
import { answerTopic, isAnswerableIn, isSilent } from './store.js';

/** 종류와 문구는 맥 NotificationPolicy.swift와 같다. */
export const KINDS = Object.freeze(['approval', 'question', 'completed', 'failed']);
const TITLE = Object.freeze({ approval: '허락이 필요해요', question: '질문이 있어요', completed: '답이 끝났어요', failed: '답하지 못했어요' });
const SCHEDULE_TITLE = Object.freeze({ completed: '예약 결과가 왔어요', failed: '예약을 마치지 못했어요' });

const PRESENCE_MS = 25000;
const RETRY_MS = 5000;
const READY_MS = 10000;
const BANNER_MS = 12000;           // 맥 펫 말풍선과 같다
const HANDLED = 200;

const TEXT = Object.freeze({
  enabled: '모든 종류의 알림을 켰어요. 필요 없는 종류는 아래에서 끄세요',
  notAllowed: '알림을 허용하지 않았어요. 받으려면 다시 누르고 ‘허용’을 골라 주세요.',
  notEnabled: '알림을 켜지 못했어요. ‘다시 켜기’를 눌러 주세요.',
  disabled: '이 아이폰의 알림을 껐어요.',
  allOff: '모든 기기에서 껐어요',
  allFailed: '다른 기기의 알림을 끄지 못했어요',
  stuck: '알림을 끄지 못했어요. 설정 앱의 알림에서 HEJO를 꺼 주세요',
  kind: '종류를 저장하지 못했어요. 스위치는 지금 저장된 값이에요.',
  offline: '서버에 연결하지 못했어요. 연결되면 다시 확인할게요.',
  busy: '아직 처리 중이에요. 끝나면 열 수 있어요.',
  sent: '시험 알림을 보냈어요.',
  unknown: '서버에 이 아이폰의 등록이 없어요.',
  rejected: 'Apple 알림 서버가 받지 않았어요. 알림을 껐다가 다시 켜 주세요.',
  unreachable: '서버가 Apple 알림 서버에 연결하지 못했어요. 잠시 뒤 다시 해 주세요.',
  notSent: '시험 알림을 보내지 못했어요. 잠시 뒤 다시 해 주세요.',
});

const LOST = Object.freeze({ id: 'lost', kind: 'lost', title: '알림이 꺼졌어요', body: '계속 받으려면 다시 켜 주세요', topicId: null });
const OFF = Object.freeze({ enabled: false, kinds: [], unsure: false });

/** 지금 보일 배너. 꺼짐 안내는 닫을 때까지 남고, 그 사이 온 알림이 잠시 앞선다. */
export const bannerOf = ({ banner, lost }) => banner ?? (lost ? LOST : null);

// 고객 채널의 카드(계약 6절). 서버의 push/rules.py와 같은 규칙이고 같은 사례 표로 시험한다.
const CARD_ASKS = Object.freeze([['승인', 'approval'], ['의견', 'question']]);
const CARD_BADGES = new Map([['확인 필요', 'question'], ['못 보냄', 'failed'], ['장애', 'failed'], ['소식', 'completed']]);
const CARD_MAX_CHARS = 140;
const BLANKS = /[\t-\r \x85\xa0\u1680\u2000-\u200b\u2028\u2029\u202f\u205f\u3000]+/g;

/** 서버와 같은 자리에서 자르려고 UTF-16이 아니라 코드포인트로 센다. */
const brief = (text) => [...text.replace(BLANKS, ' ').replace(/^ | $/g, '')].slice(0, CARD_MAX_CHARS).join('');
const childrenOf = (parent, key) => (Array.isArray(parent?.[key]) ? parent[key] : []);
const isCardId = (id) => typeof id === 'string' && (id.startsWith('card:') || id.startsWith('choice:'));

/** 첫 표지와 앞부분. 없으면 빈 글이다. 카드는 고객 채널이 쓴 그대로 오므로 모르는 모양은 건너뛴다. */
function readCard(card) {
  let [badge, caption, customer] = ['', '', ''];
  let isCustomer = false;
  const items = childrenOf(card, 'cards').flatMap((block) => childrenOf(block, 'sections')).flatMap((section) => childrenOf(section, 'items'));
  for (const item of items) {
    const { kind, role, text } = item ?? {};
    if (typeof text !== 'string') continue;
    if (kind === 'badge') {
      badge ||= text;
    } else if (role === 'caption') {
      isCustomer ||= text === '고객' || text.startsWith('고객 (');
      if (badge) caption ||= brief(text);
    } else if (role === 'body' && isCustomer) {
      customer ||= brief(text);
    }
  }
  return { badge, front: customer || caption };
}

function cardNoticeOf({ message, topic_id: topicId }, topicTitle) {
  const { card } = message;
  if (!card || message.author_kind !== 'agent' || message.delivery_id !== null) return null;
  const { badge, front } = readCard(card);
  const ask = CARD_ASKS.find(([label]) => childrenOf(card, 'next').includes(label))?.[1];
  const kind = ask ?? CARD_BADGES.get(badge);
  if (!kind) return null;
  return { id: `card:${message.id}`, kind, title: `${message.author_profile} · ${brief(badge) || '고객 카드'}`,
    body: [topicTitle, front].filter(Boolean).join(': ') || '대화를 열어 확인하세요', topicId, at: message.completed_at, isAsking: Boolean(ask) };
}

/** 이벤트 → 알림. 알림거리가 아니면 null. 대화 내용과 주제 제목은 고객 채널의 카드에만 담는다. */
export function noticeOf({ type, data }, topicTitle = null) {
  if (type === 'approval.requested' || type === 'question.requested') {
    const { pending } = data;
    if (pending.state !== 'pending') return null;
    const kind = type.slice(0, type.indexOf('.'));
    return { id: `${kind}:${pending.id}`, kind, title: `${pending.profile} · ${TITLE[kind]}`, body: pending.flight_code, topicId: answerTopic(pending).topicId, at: pending.created_at };
  }
  if (type !== 'message.created' && type !== 'message.completed') return null;
  const { message, delivery, topic_id: topicId } = data;
  if (message.reply_part) return null;
  const choices = childrenOf(message, 'choice_cards');
  if (choices.length) {
    // 예약·답 완료와 겹치지 않게 글당 한 번만 알린다. 주제와 카드 내용은 배너에 싣지 않는다.
    if (type !== (message.schedule ? 'message.created' : 'message.completed')
        || message.author_kind !== 'agent' || message.state !== 'completed'
        || !choices.some((card) => card?.state === 'waiting')) return null;
    const profile = message.author_profile ?? message.schedule?.profile ?? delivery?.recipient_profile;
    return { id: `choice:${message.id}`, kind: 'question', title: `${profile} · ${TITLE.question}`,
      body: '대화를 열어 확인하세요', topicId, at: message.completed_at };
  }
  if (type === 'message.created') {
    // 예약 결과와 고객 카드는 전달 없이 들어오므로 message.completed가 오지 않는다.
    if (!message.schedule) return cardNoticeOf(data, topicTitle);
    const kind = message.schedule.ok ? 'completed' : 'failed';
    return { id: `schedule:${message.id}`, kind, title: `${message.schedule.profile} · ${SCHEDULE_TITLE[kind]}`, body: '대화를 열어 확인하세요', topicId: data.topic_id, at: message.completed_at };
  }
  const kind = message.state;
  if ((kind !== 'completed' && kind !== 'failed') || isSilent(message)) return null;
  const profile = message.author_profile ?? delivery?.recipient_profile;
  return { id: `${kind}:${message.id}`, kind, title: `${profile} · ${TITLE[kind]}`, body: '대화를 열어 확인하세요', topicId, at: message.completed_at };
}

const withKind = (kinds, { kind, on }) => KINDS.filter((item) => (item === kind ? on : kinds.includes(item)));
const isSame = (a, b) => a.length === b.length && a.every((item) => b.includes(item));

export function createPush({ api, store, session, ui, window, now, timers }) {
  const { navigator, document } = window;
  const container = navigator.serviceWorker;

  let life = 0;             // 로그아웃·사용자 변경마다 는다. 다르면 하던 일은 모두 무효다.
  let number = 0;           // 작업 번호. 동작이 시작하거나 끝날 때마다 는다. 보낸 때와 다르면 답을 버린다.
  let line = Promise.resolve();
  let working = 0;
  let enabling = false;
  let released = false;     // 로그아웃이 쿠키가 살아 있을 때 이미 지웠다.

  let key = null;           // GET /push의 {public_key, gate}. 켜기는 이것이 있을 때만 된다.
  let keyRun = 0;
  let address = null;       // 이 기기의 등록 주소
  let row = null;           // 서버에 저장된 {id, rev, kinds}
  let wishes = [];          // 아직 답을 받지 못한 종류 바꾸기. 화면은 이것까지 더해 보인다.
  let dead = null;          // 꺼진 것으로 정한 주소. 아이폰이 아직 놓지 않았어도 다시 확인하지 않는다.
  let stuck = null;         // 아이폰에서 해제하지 못해 다시 해 보는 주소

  let handled = new Set();
  const returningCards = new Map(); // 표시 여부가 정해지지 않은 카드는 다시 숨겨져도 남긴다.
  let cardLookup = null;           // 이번 복귀의 아이폰 알림 조회
  let entered = null;
  let openTopic = null;
  let badge = null;
  let badgeUnread, badgePending, badgeCards;
  let missedUntil = 0;      // 카드 외의 알림은 발생 시각과 복귀 시각을 비교한다.
  let toldHidden = false;
  let ticker = null;
  let bannerTimer = null;

  const patch = (values) => store.update((state) => (
    Object.entries(values).every(([name, value]) => Object.is(state.push[name], value)) ? state : { ...state, push: { ...state.push, ...values } }));
  const isIn = () => store.get().phase === 'ready' && !store.get().expired;
  const isVisible = () => document.visibilityState === 'visible';
  const isSheetOpen = () => store.get().sheet?.name === 'notify';

  // ---- 이 기기 ----

  function facts() {
    const supported = Boolean(container) && 'PushManager' in window && 'Notification' in window;
    return {
      supported,
      installed: navigator.standalone === true || Boolean(window.matchMedia?.('(display-mode: standalone)').matches),
      permission: supported ? window.Notification.permission : 'default',
    };
  }

  /** 이 웹앱의 워커만 본다. 같은 출처의 다른 앱이 만든 등록은 건드리지 않는다. */
  async function readRegistration() {
    const found = await container?.getRegistration();
    return found?.scope === new URL('./', window.location.href).href ? found : null;
  }

  /** 없으면 null, 읽지 못했으면 undefined. */
  async function readSubscription() {
    try {
      return (await (await readRegistration())?.pushManager.getSubscription()) ?? null;
    } catch {
      return undefined;
    }
  }

  /** 그 주소의 등록이 이 기기에 남아 있지 않으면 true. 다른 주소의 등록은 건드리지 않는다. */
  async function unsubscribe(endpoint) {
    const subscription = await readSubscription();
    if (subscription?.endpoint === endpoint) {
      try {
        await subscription.unsubscribe();
      } catch {
        // 남았는지는 아래에서 다시 읽어 가린다.
      }
    }
    const left = await readSubscription();
    return left !== undefined && left?.endpoint !== endpoint;
  }

  /** 등록 하나를 끈 것으로 정하고 해제한다. 실패하면 페이지가 열려 있는 동안 다시 해 본다. */
  async function drop(endpoint) {
    dead = endpoint;
    if (await unsubscribe(endpoint)) return true;
    stuck = endpoint;
    retryDrop(endpoint);
    return false;
  }

  function retryDrop(endpoint) {
    timers.set(() => inLine(async () => {
      if (stuck !== endpoint) return;
      if (!(await unsubscribe(endpoint))) return retryDrop(endpoint);
      stuck = null;
      if (address === endpoint) turnOff();
      if (store.get().push.error === TEXT.stuck) patch({ error: null });
    }), RETRY_MS);
  }

  const warnStuck = () => ui.toast(TEXT.stuck, { tone: 'error' });

  function turnOff(values = {}) {
    address = null;
    row = null;
    wishes = [];
    patch({ ...OFF, ...values });
  }

  /** 서버가 준 등록을 받아 적는다. */
  function take({ id, rev, kinds }) {
    row = { id, rev, kinds: KINDS.filter((kind) => kinds.includes(kind)) };
    showKinds({ enabled: true, unsure: false });
  }

  function showKinds(values = {}) {
    const kinds = wishes.reduce(withKind, row.kinds);
    const shown = store.get().push.kinds;
    patch({ ...values, kinds: isSame(kinds, shown) ? shown : kinds });
  }

  // ---- 줄 ----

  /** 한 번에 하나씩 한다. 줄에 있는 동안 로그아웃하면 시작하지 않는다. `work`는 기다린 뒤마다 `isAlive()`를 본다. */
  function inLine(work) {
    const own = life;
    const isAlive = () => own === life;
    const done = line.then(async () => {
      if (!isAlive()) return undefined;
      number += 1;
      try {
        return await work(isAlive);
      } finally {
        if (isAlive()) number += 1;
      }
    });
    line = done.catch(() => {});
    return done;
  }

  /** 사용자가 누른 동작. `busy`는 끝날 때까지 다시 누르지 못할 큰 동작의 이름이다. */
  function act(busy, work) {
    const own = life;
    working += 1;
    patch({ saving: true, error: null, notice: null, test: null, allFailed: false, ...(busy && { busy }) });
    return inLine(work).finally(() => {
      if (own !== life) return;
      working -= 1;
      patch({ saving: working > 0, ...(busy && { busy: null }) });
    });
  }

  // ---- 확인 ----

  /** 켜기에 쓸 열쇠를 새로 읽는다. 읽는 동안에는 켤 수 없다. 읽었으면 true. */
  async function loadKey() {
    const own = life;
    const run = ++keyRun;
    key = null;
    patch({ checking: true });
    const { ok, stale, value } = await session.request(() => api.pushKey());
    if (stale || own !== life || run !== keyRun) return false;
    const { error } = store.get().push;
    if (!ok) {
      patch({ error: error ?? TEXT.offline });
      timers.set(() => { if (run === keyRun && isSheetOpen() && isIn()) loadKey(); }, RETRY_MS);
      return false;
    }
    key = value;
    patch({ available: Boolean(value.public_key && value.gate), checking: false, error: error === TEXT.offline ? null : error });
    return true;
  }

  /**
   * 등록이 있으면 앱이 보이는지 알리고 서버의 값을 받는다. 등록이 없으면 아무것도 보내지 않는다.
   * 실패한 답은 아무것도 바꾸지 않는다. '없음'은 서버가 200으로 준 id: null뿐이다.
   */
  async function check() {
    if (!isIn() || enabling) return;
    const own = life;
    const subscription = await readSubscription();
    // 켜는 중에는 새 주소가 아직 서버에 없다.
    if (own !== life || enabling || subscription === undefined) return;
    if (subscription === null) return turnOff();
    const { endpoint } = subscription;
    if (endpoint === dead) return;
    address = endpoint;
    if (!row) patch({ unsure: true });
    const at = number;
    const visible = isVisible();
    const { ok, stale, value } = await session.request(() => api.pushPresence({ endpoint, visible }));
    if (!ok || stale || own !== life) return;
    if (!visible) toldHidden = true;
    if (at !== number || address !== endpoint) return;
    if (value.id === null) await inLine((isAlive) => lose(endpoint, isAlive));
    else if (row?.id !== value.id || value.rev >= row.rev) take(value);
  }

  /** 서버에 이 기기의 등록이 없다. 다시 등록하지 않고 꺼짐으로 바꾼다. 서버가 알림을 쓸 수 없는 상태면 그대로 둔다. */
  async function lose(endpoint, isAlive) {
    if (address !== endpoint) return;
    if (!(await loadKey()) || !isAlive() || address !== endpoint || !key?.public_key) return;
    await drop(endpoint);
    if (isAlive()) turnOff({ lost: true });
  }

  async function refresh() {
    patch({ ...facts(), error: null, notice: null, test: null, allFailed: false });
    await Promise.all([loadKey(), check()]);
  }

  // ---- 켜기와 끄기 ----

  async function subscribe(publicKey) {
    const registration = await container.register('./sw.js', { updateViaCache: 'none' });
    let timer;
    const late = new Promise((_, reject) => { timer = timers.set(() => reject(new Error('워커가 준비되지 않았다')), READY_MS); });
    await Promise.race([container.ready, late]).finally(() => timers.clear(timer));
    const old = await registration.pushManager.getSubscription();
    if (old) {
      if (!(await unsubscribe(old.endpoint))) throw new Error('옛 등록이 남아 있다');
      dead = old.endpoint; // 켜기 전에 읽기 시작한 확인이 옛 주소를 되살리지 못한다.
    }
    return registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: fromBase64url(publicKey) });
  }

  /** 누름 처리 안에서 불러야 한다. 네트워크나 줄을 기다린 뒤에 물으면 iOS가 사용자의 누름으로 보지 않는다. */
  async function enable() {
    if (!key?.public_key || !facts().supported) return;
    const { public_key: publicKey, gate } = key;
    const asked = Promise.resolve(window.Notification.requestPermission()).catch(() => window.Notification.permission);
    const own = life;
    const isTried = await act('enable', async (isAlive) => {
      const permission = await asked;
      if (!isAlive()) return false;
      patch({ permission });
      if (permission !== 'granted') {
        patch({ error: permission === 'default' ? TEXT.notAllowed : null });
        return false;
      }
      enabling = true;
      try {
        await register(publicKey, gate, isAlive);
      } finally {
        if (isAlive()) enabling = false;
      }
      return true;
    });
    if (!isTried || own !== life) return;
    badge = null;
    syncBadge(store.get());
    await (row ? check() : loadKey());
  }

  async function register(publicKey, gate, isAlive) {
    let endpoint = null;
    let result = null;
    try {
      const made = await subscribe(publicKey);
      endpoint = made.endpoint;
      if (isAlive()) {
        address = endpoint;
        const { p256dh, auth } = made.toJSON().keys;
        result = await session.request(() => api.putPush({ gate, endpoint, p256dh, auth, kinds: [...KINDS] }));
      }
    } catch {
      // 아이폰이 등록을 거절했다. 아래에서 꺼짐으로 둔다.
    }
    if (!isAlive()) {
      // 그사이 로그아웃했다. 새로 켠 등록이 아니면 바로 해제한다.
      if (endpoint && address !== endpoint && !(await drop(endpoint))) warnStuck();
      return;
    }
    if (result?.ok && !result.stale && result.value.id) {
      if (dead === endpoint) dead = null;
      take(result.value);
      patch({ notice: TEXT.enabled, lost: false });
      return;
    }
    if (endpoint) await drop(endpoint);
    if (isAlive()) turnOff({ error: TEXT.notEnabled });
  }

  function disable() {
    return act('disable', async (isAlive) => {
      const endpoint = (await readSubscription())?.endpoint ?? address;
      if (!isAlive()) return;
      if (!endpoint) return turnOff({ notice: TEXT.disabled });
      const removing = session.request(() => api.deletePush({ endpoint }));
      const isDropped = await drop(endpoint);
      if (!isAlive()) return;
      if (isDropped) turnOff({ notice: TEXT.disabled });
      const { ok } = await removing;
      if (!isAlive() || isDropped) return;
      if (ok) turnOff();
      else dead = null; // 양쪽 모두 남아 있다. 아직 켜진 것이다.
      patch({ error: TEXT.stuck });
    });
  }

  /** 이 기기가 알림을 쓸 수 없어도 된다. 서버가 받았다고 답한 뒤에만 껐다고 말한다. */
  async function disableAll() {
    const own = life;
    await act('all', async (isAlive) => {
      const removing = session.request(() => api.deletePush({ all: true }));
      const endpoint = (await readSubscription())?.endpoint ?? address;
      const isDropped = !endpoint || await drop(endpoint);
      if (isAlive() && isDropped) turnOff();
      const { ok, stale } = await removing;
      if (!isAlive() || stale) return;
      if (ok) return turnOff({ notice: TEXT.allOff, error: isDropped ? null : TEXT.stuck });
      if (!isDropped) dead = null;
      patch({ allFailed: true, error: TEXT.allFailed });
    });
    // 전체 끄기는 gate를 바꾼다. 결과를 몰라도 바뀌었을 수 있다.
    if (own === life) await loadKey();
  }

  async function setKind(kind, on) {
    if (!row) return;
    const wish = { kind, on };
    wishes.push(wish);
    const work = act(null, async (isAlive) => {
      if (!row) return true;
      const endpoint = address;
      const kinds = withKind(row.kinds, wish); // 앞 요청의 답에서 만든다.
      const { ok, stale, value } = await session.request(() => api.putPush({ id: row.id, rev: row.rev, kinds }));
      if (!isAlive()) return true;
      wishes = wishes.filter((item) => item !== wish);
      if (ok && !stale && value.id === null) {
        await lose(endpoint, isAlive);
        if (isAlive() && row) showKinds({ error: TEXT.kind });
        return true;
      }
      if (ok && !stale) take(value);
      else showKinds();
      if (!ok || stale || !isSame(row.kinds, kinds)) patch({ error: TEXT.kind });
      return ok;
    });
    showKinds();
    if (!(await work)) await check();
  }

  async function test() {
    if (!row || store.get().push.testing) return;
    const own = life;
    const { id } = row;
    patch({ testing: true, test: null, notice: null, error: null });
    const { ok, stale, value } = await session.request(() => api.pushTest({ id }));
    if (own !== life || stale) return;
    patch({ testing: false });
    if (row?.id !== id) return;
    if (ok && value.sent) return patch({ test: TEXT.sent });
    patch({ error: (ok && TEXT[value.reason]) || TEXT.notSent });
    if (ok && value.reason === 'unknown') await check();
  }

  /** 줄을 기다리지 않고 하던 일을 모두 무효로 한다. 서버가 느려도 아이폰 쪽은 바로 해제한다. */
  async function release() {
    const known = address;
    life += 1;
    number += 1;
    keyRun += 1;
    line = Promise.resolve();
    working = 0;
    enabling = false;
    key = null;
    address = null;
    row = null;
    wishes = [];
    tidy(() => true);
    const endpoint = (await readSubscription())?.endpoint ?? known;
    if (!endpoint) return;
    await Promise.all([
      drop(endpoint).then((isDropped) => { if (!isDropped) warnStuck(); }),
      session.request(() => api.deletePush({ endpoint })),
    ]);
  }

  function forget() {
    if (released) released = false;
    else release(); // 다른 사용자로 로그인했다.
    handled = new Set();
    returningCards.clear();
    cardLookup = null;
    missedUntil = 0;
    timers.clear(bannerTimer);
    badgeUnread = badgePending = badgeCards = null;
    setBadge(0);
    // 상태가 비워지면서 안내도 사라졌다.
    if (stuck) queueMicrotask(warnStuck);
  }

  // ---- 앱 안 배너 ----

  /** 그 대화가 가려지지 않고 보이는가. 보고 있는 대화의 일은 따로 알리지 않는다. */
  const isOnScreen = (state, topicId) => state.topicId === topicId && !state.sheet && !state.artifact && !state.confirm;
  const kindOff = ({ enabled, kinds }, kind) => enabled && !kinds.includes(kind);

  /** 그 주제로 통화 중인가. 끝난 답은 소리로 들었다. 소리로 읽지 않는 후속 답은 알린다(맥 VoiceQuietRules.swift). */
  const isInCall = ({ voice }, topicId) => (voice.phase === 'connecting' || voice.startedAt !== null) && voice.topicId === topicId;

  /** 배너가 알린 일에 답했는가. 승인·의견을 고르는 고객 카드에는 답했다는 이벤트가 없어, 서버처럼 뒤에 글이 오거나 주제를 보관하면 답한 것으로 본다. */
  function isAnswered({ id, topicId, isAsking }, { type, data }) {
    if (id.startsWith('choice:')) {
      // 고르기는 같은 주제에서 여러 글이 함께 기다릴 수 있다.
      return type === 'topic.updated' && data.topic.id === topicId && (data.topic.archived || !data.topic.setting_waiting);
    }
    if (type === 'approval.resolved' || type === 'question.resolved') return id.slice(id.indexOf(':') + 1) === data.pending_id;
    if (!isAsking) return false;
    if (type === 'message.created') return data.topic_id === topicId && id !== `card:${data.message.id}`;
    return type === 'topic.updated' && data.topic.id === topicId && data.topic.archived;
  }

  function remember(id) {
    handled.add(id);
    if (handled.size > HANDLED) handled.delete(handled.values().next().value);
  }

  function cardShown(id) {
    if (!isCardId(id)) return;
    remember(id);
    returningCards.delete(id);
  }

  function hear(event) {
    const state = store.get();
    for (const [id, card] of returningCards) if (isAnswered(card, event)) returningCards.delete(id);
    const { banner } = state.push;
    if (banner && isAnswered(banner, event)) closeBanner();

    const notice = noticeOf(event, session.topicOf(event.data.topic_id)?.title);
    if (!notice || handled.has(notice.id)) return;
    remember(notice.id);
    // 대기가 생긴 직원 주제를 보고 있어도 카드가 보인다.
    const { pending } = event.data;
    const seenIn = pending && isAnswerableIn(pending, state.topicId) ? state.topicId : notice.topicId;
    if (!isVisible() || kindOff(state.push, notice.kind) || isOnScreen(state, seenIn)) return;
    if (notice.kind === 'completed' && !event.data.message.follow_up && isInCall(state, notice.topicId)) return;
    // 카드 시각은 원문 작성 시각일 수 있다. 시스템 알림의 태그와 워커가 전한 번호로만 가른다.
    const isCard = isCardId(notice.id);
    // 사용자가 누른 알림은 열거나 닫을 때까지 유지하고, 카드만 기다렸다가 보인다.
    if (banner?.kind === 'open' || (isCard && cardLookup)) {
      if (isCard) returningCards.set(notice.id, notice);
      return;
    }
    if (!isCard && state.push.enabled && Date.parse(notice.at) < missedUntil) return;
    showNotice(notice);
  }

  function showNextCard() {
    const state = store.get();
    if (cardLookup || state.push.banner || !isIn() || !isVisible()) return;
    for (const [id, card] of returningCards) {
      // 같은 화면 갱신 전에 다른 배너가 덮을 수 있다. 표시 확인은 watch에서 한다.
      if (!isOnScreen(state, card.topicId) && !kindOff(state.push, card.kind)) return showNotice(card);
      returningCards.delete(id);
    }
  }

  function showNotice(notice) {
    const { at, ...shown } = notice;
    showBanner(shown);
    bannerTimer = timers.set(closeBanner, BANNER_MS);
  }

  function showBanner(banner) {
    timers.clear(bannerTimer);
    patch({ banner });
  }

  function closeBanner() {
    timers.clear(bannerTimer);
    patch({ banner: null });
    showNextCard();
  }

  function dismissBanner() {
    const { banner } = store.get().push;
    if (!banner) return patch({ lost: false });
    returningCards.delete(banner.id);
    closeBanner();
  }

  /** 배너의 버튼. 꺼짐 안내는 알림 창만 연다. 등록은 그 창의 켜기에서만 만든다. */
  function openBanner() {
    const shown = bannerOf(store.get().push);
    if (!shown) return;
    if (shown.topicId) return open(shown.topicId);
    if (!clearWay()) return ui.toast(TEXT.busy);
    dismissBanner();
    ui.open('notify');
  }

  /** 확인 창은 '아니요'로 끝낸다. 결과를 기다리는 창이 있으면 false. */
  function clearWay() {
    if (!ui.canClose()) return false;
    if (store.get().confirm) ui.answer(false);
    return true;
  }

  function open(topicId) {
    if (!topicId) return;
    if (!clearWay()) {
      const { banner } = store.get().push;
      if (banner?.kind === 'open' && banner.topicId === topicId) return ui.toast(TEXT.busy);
      return showBanner({ id: `open:${topicId}`, kind: 'open', title: '알림의 대화가 기다려요', body: '하던 일이 끝나면 열어 주세요', topicId });
    }
    closeBanner();
    ui.close({ all: true });
    ui.closeDrawer();
    if (store.get().artifact) session.closeArtifact();
    session.openFromLink({ topicId });
  }

  /** 알림에서 새로 열렸거나, 답이 늦어 워커가 주소로 전한 주제. 읽은 뒤 주소에서 지운다. */
  function readLink() {
    const { hash, pathname, search } = window.location;
    const found = /^#topic=([\w-]+)$/.exec(hash);
    if (!found) return;
    window.history.replaceState(null, '', pathname + search);
    open(found[1]);
  }

  // ---- 아이콘 숫자와 지난 알림 ----

  function setBadge(count) {
    if (count === badge) return;
    badge = count;
    const done = count ? navigator.setAppBadge?.(count) : navigator.clearAppBadge?.();
    done?.catch(() => {}); // 알림을 허용하지 않은 아이폰은 거절한다.
  }

  function syncBadge({ phase, pending, pendingInfo, cardTopicIds, unread, unreadLoaded }) {
    if (phase !== 'ready' || !pendingInfo.loaded || pendingInfo.loading || pendingInfo.truncated) return;
    if (badge !== null && unread === badgeUnread && pending === badgePending && cardTopicIds === badgeCards) return;
    const topics = new Set([...Object.keys(unread), ...cardTopicIds]);
    let separate = 0;
    for (const item of pending) {
      const { topicId } = answerTopic(item);
      if (topicId) topics.add(topicId);
      else separate += 1;
    }
    const count = topics.size + separate;
    if (count === 0 && !unreadLoaded) return;
    badgeUnread = unread;
    badgePending = pending;
    badgeCards = cardTopicIds;
    setBadge(count);
  }

  /** 떠 있는 아이폰 알림 중 고른 것을 치운다. */
  async function tidy(isDone) {
    try {
      const shown = (await (await readRegistration())?.getNotifications()) ?? [];
      for (const item of shown) if (isDone(item)) item.close();
    } catch {
      // 치우지 못한 알림은 사용자가 지운다.
    }
  }

  async function tidyOpen(returned = false) {
    const { topicId, push } = store.get();
    if (!isVisible()) return;
    const checkCards = returned && (push.enabled || returningCards.size > 0);
    if (!topicId && !checkCards) return;
    const own = life;
    const lookup = tidy((item) => {
      if (own !== life || (checkCards && lookup !== cardLookup)) return false;
      cardShown(item.tag);
      return topicId && item.data?.topicId === topicId;
    });
    if (!checkCards) return;
    cardLookup = lookup;
    await lookup;
    if (lookup !== cardLookup) return;
    cardLookup = null;
    showNextCard();
  }

  // ---- 앱의 변화 ----

  function watch(state) {
    const epoch = state.phase === 'ready' ? state.epoch : null;
    if (epoch !== entered) {
      entered = epoch;
      if (epoch !== null) enter();
    }
    syncBadge(state);
    if (state.topicId !== openTopic) {
      openTopic = state.topicId;
      tidyOpen();
    }
    const { banner } = state.push;
    // 배너 화면이 먼저 구독하므로 이번 갱신에서 실제로 그린 카드만 대기에서 뺀다.
    if (banner && isVisible()) returningCards.delete(banner.id);
    if (banner?.topicId && isOnScreen(state, banner.topicId)) closeBanner();
  }

  /** 앱을 연 직후. 등록이 있을 때만 서버에 묻는다. */
  async function enter() {
    patch(facts());
    if (await readSubscription()) await Promise.all([loadKey(), check()]);
  }

  function turn() {
    timers.clear(ticker);
    cardLookup = null;
    if (isVisible()) {
      missedUntil = toldHidden ? now() : 0;
      patch(facts()); // 설정 앱에서 허용을 바꾸고 돌아왔을 수 있다.
      badge = null;   // 숨어 있던 동안 워커가 숫자를 바꿨을 수 있다.
      syncBadge(store.get());
      tidyOpen(true);
      tick();
    }
    toldHidden = false;
    check();
  }

  function tick() {
    ticker = timers.set(() => { check(); tick(); }, PRESENCE_MS);
  }

  function live() {
    check();
    if (isSheetOpen() && !key) loadKey();
  }

  function start() {
    patch(facts());
    store.subscribe(watch);
    session.onEvent(hear);
    session.onLive(live);
    session.onForget(forget);
    session.onBeforeLogout(() => { released = true; return release(); });
    document.addEventListener('visibilitychange', turn);
    if (isVisible()) tick();
    container?.addEventListener('message', ({ data, ports }) => {
      if (data?.type === 'cardShown' && isIn()) return cardShown(data.id);
      if (data?.type !== 'open') return;
      ports[0]?.postMessage({ type: 'opened' });
      open(data.topicId);
    });
    window.addEventListener('hashchange', readLink);
    readLink();
  }

  return { refresh, enable, disable, disableAll, setKind, test, open, start, openBanner, dismissBanner };
}
