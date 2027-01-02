// 화면 상태와 그 상태를 바꾸는 순수 규칙. 통신과 순서는 session.js가 맡는다.
// 상태는 불변이다. 바뀐 가지만 새 객체로 만들고, 바뀐 것이 없으면 받은 상태를 그대로 돌려준다.
import { LIMITS, initialState } from './contract.js';
import { choiceCards } from './choicecards.js';

const ACTIVITIES_MAX = 50;
const FRAME_FALLBACK_MS = 100;
const CLOCK_SKEW_MS = 5000;

// 도구를 시작할 때까지 받은 글 끝. 같은 답의 화면 사본에만 따라다니고 JSON에는 들어가지 않는다.
export const bubbleEnds = Symbol('bubbleEnds');

/** @typedef {import('./contract.js').State} State */
/** @typedef {import('./contract.js').Message} Message */

export function createStore() {
  let state = initialState();
  const listeners = new Set();
  let cancelScheduled = null;

  function flush() {
    cancelScheduled?.();
    cancelScheduled = null;
    for (const listener of [...listeners]) {
      if (!listeners.has(listener)) continue;
      try {
        listener(state);
      } catch (error) {
        // 화면 하나의 오류가 다른 화면의 갱신을 막지 않게 하되 오류는 숨기지 않는다.
        setTimeout(() => { throw error; });
      }
    }
  }

  function schedule() {
    if (cancelScheduled) return;
    // 화면이 숨겨지면 프레임이 오지 않으므로 타이머를 함께 걸고 먼저 온 쪽이 알린다.
    const frames = typeof globalThis.requestAnimationFrame === 'function';
    const timer = setTimeout(flush, frames ? FRAME_FALLBACK_MS : 0);
    const frame = frames ? globalThis.requestAnimationFrame(flush) : null;
    cancelScheduled = () => {
      clearTimeout(timer);
      if (frame !== null) globalThis.cancelAnimationFrame?.(frame);
    };
  }

  return {
    get: () => state,
    subscribe(fn) {
      listeners.add(fn);
      return () => { listeners.delete(fn); };
    },
    update(fn) {
      const next = fn(state);
      if (next === state) return;
      state = next;
      schedule();
    },
  };
}

/** 개인 내용을 모두 버리고 로그인 단계로 돌린다. epoch가 바뀌어 늦은 응답은 버려진다. */
export function clearPrivate(state) {
  return { ...initialState(), phase: 'login', epoch: state.epoch + 1 };
}

/**
 * 주제를 새로 열 때의 대화. 화면이 쓰지 않는 내부 칸이 둘 있다.
 * - streams: 진행 중인 답의 조각 {[messageId]: {first, parts, base, waiting}}
 *   first는 parts[0]의 index, base는 마지막 페이지의 본문, waiting은 페이지를 다시 읽어야 이어 붙일 수 있음.
 * - refresh: 최신 페이지를 다시 읽어야 할 때마다 1 오른다. session이 보고 다시 읽는다.
 */
export function emptyChat(topicId) {
  return { topicId, items: [], before: null, loading: topicId !== null, loadingOlder: false, error: null, streams: {}, refresh: 0 };
}

/**
 * 대기의 답할 주제와 그 프로젝트(계약 5절 origin). 헤드가 맡긴 일의 대기는 맡긴 대화다. 목록·숫자·알림이 모두 이것을 연다.
 * @param {import('./contract.js').Pending} item
 */
export function answerTopic({ origin, topic_id: topicId, project_id: projectId }) {
  return origin ? { topicId: origin.topic_id, projectId: origin.project_id } : { topicId, projectId };
}

/** 그 주제의 화면에 카드를 보이고 답을 받는 대기인가. 답할 주제뿐 아니라 대기가 생긴 직원 주제에서도 보인다. */
export const isAnswerableIn = (item, topicId) => item.topic_id === topicId || answerTopic(item).topicId === topicId;

/** 모든 프로젝트에서 내 답을 기다리는 주제의 id. 허락·질문(오래된 순) 다음에 카드다. @returns {string[]} */
export function waitingTopicIds({ pending, cardTopicIds }) {
  return [...new Set([...pending.map((item) => answerTopic(item).topicId), ...cardTopicIds])];
}

/** 내 답을 기다리는 주제의 수와, 그중 지금 화면에서 답할 수 있는 것이 있는지. */
export function waitingCount({ topicId, pending, cardTopicIds }) {
  const ids = waitingTopicIds({ pending, cardTopicIds });
  return { count: ids.length, isHere: ids.includes(topicId) || pending.some((item) => isAnswerableIn(item, topicId)) };
}

/** 원래 주제가 지워졌거나 보관된 대기에서 서버의 새 응답처럼 origin을 뺀다(계약 5절). 답할 주제가 직원 주제가 된다. @param {Set<string>} topicIds */
export function dropOrigins(state, topicIds) {
  const isGone = ({ origin }) => Boolean(origin) && topicIds.has(origin.topic_id);
  if (!state.pending.some(isGone)) return state;
  return { ...state, pending: state.pending.map((item) => {
    if (!isGone(item)) return item;
    const { origin: _, ...rest } = item;
    return rest;
  }) };
}

// ---- 이벤트 ----

/** @param {State} state @param {{type: string, data: any}} event @returns {State} */
export function applyEvent(state, event) {
  const { type, data } = event;
  switch (type) {
    case 'message.created':
      return applyRowEvent(applyMessageEvent(settleSend(state, data), event), event);
    case 'message.completed':
      return applyRowEvent(applyMessageEvent(state, event), event);
    case 'message.delta':
    case 'message.activity':
    case 'setting.changed': // 서버의 이벤트가 아니다. 카드의 응답을 session이 이 모양으로 넣는다
    case 'sms.changed':
    case 'choice.changed':
      return applyMessageEvent(state, event);
    case 'approval.requested':
    case 'question.requested':
    case 'approval.resolved':
    case 'question.resolved':
      return applyPendingEvent(state, event);
    case 'topic.updated':
      return applyRowEvent(applyPendingEvent(state, event), event);
    case 'agent.status':
      return applyAgentStatus(state, data);
    default:
      return state;
  }
}

function applyMessageEvent(state, event, replay = false) {
  const chat = applyChatEvent(state.chat, event, replay);
  return chat === state.chat ? state : { ...state, chat };
}

/** 대화 하나에 메시지 이벤트를 반영한다. 열린 대화와 메모리에 둔 대화가 함께 쓴다. */
export function applyChatEvent(chat, { type, data }, replay = false) {
  if (chat.topicId === null || data.topic_id !== chat.topicId) return chat;
  if (type === 'message.created') return applyMoved(addCreated(chat, data.message), data.moved);
  if (type === 'message.delta') return addDelta(chat, data);
  if (type === 'message.activity') return addActivity(chat, data, replay);
  if (type === 'message.completed') {
    const message = data.message;
    const live = chat.items.find(item => item.id === message.id);
    const segment = replySegment(live, message, chat.items);
    if (segment === 'past' || (segment === 'same' && live && !isFinished(message) && !message.voice
        && !message.text && (live.text || live.preludes?.length))) return chat;
    return putMessage(dropStream(chat, message.id), message);
  }
  if (type === 'setting.changed') return putAttached(chat, 'setting_changes', data.changes);
  if (type === 'sms.changed') return putAttached(chat, 'sms_cards', [data.card]);
  if (type === 'choice.changed') return putAttached(chat, 'choice_cards', [data.card]);
  return chat;
}

/** 답의 `key` 칸에 붙은 카드를 id로 맞춰 새 값으로 바꾼다. */
function putAttached(chat, key, values) {
  const fresh = new Map(values.map((value) => [value.id, value]));
  const has = (message) => Array.isArray(message[key]) && message[key].some((item) => fresh.has(item?.id));
  if (!chat.items.some(has)) return chat;
  return { ...chat, items: chat.items.map((message) => (has(message)
    ? { ...message, [key]: message[key].map((value) => fresh.get(value?.id) ?? value) } : message)) };
}

/** 답했거나 닫힌 카드는 늦게 온 페이지나 완료 이벤트로 다시 열지 않는다. */
function keepClosedChoices(local, incoming) {
  if (!local?.choice_cards || !Array.isArray(incoming.choice_cards)) return incoming;
  const closed = choiceCards(local).filter(({ state }) => ['answered', 'expired', 'stale'].includes(state));
  if (!closed.length) return incoming;
  return { ...incoming, choice_cards: incoming.choice_cards.map((card) => closed.find(({ id }) => id === card?.id) ?? card) };
}

const isFinished = (message) => message.state !== 'streaming';

// 진행 중인 답의 id는 분리 뒤에도 같다. 앞 글이 조회 범위 밖이면 옛 순번까지 읽어 함께 반영한다.
function outsideReplyPage(local, message, page) {
  return page.page.before && local && !isFinished(local) && !local.voice && local.delivery_id
    && (local.text.trim() || local.preludes?.length) && local.seq < page.items[0].seq
    && local.id === message.id && local.delivery_id === message.delivery_id && local.seq < message.seq;
}

export function needsReplyPage(items, page, replace) {
  if (!page.page.before || !page.items.length) return false;
  // 410 뒤 목록을 교체할 때는 분리 신호가 먼저 와서 이미 저장된 앞 답도 같은 전달까지 다시 읽는다.
  if (replace) {
    const deliveries = new Set(page.items.map(m => m.delivery_id).filter(Boolean));
    if (items.some(m => m.reply_part && !m.voice && m.seq < page.items[0].seq && deliveries.has(m.delivery_id))) return true;
  }
  return items.some(local => !isFinished(local) && page.items.some(message => outsideReplyPage(local, message, page)));
}

// 일반 답은 id를 재사용한다. 한 순번의 본문·앞말·활동·조각만 서로 합칠 수 있다.
function replySegment(local, message, items, activityId) {
  if (!local || message.voice || isFinished(message) || !message.delivery_id
      || message.delivery_id !== local.delivery_id) return 'same';
  if (isFinished(local) || message.seq < local.seq) return 'past';
  if (message.seq > local.seq) return 'next';
  if (items.some(part => part.reply_part && part.delivery_id === message.delivery_id
      && (part.seq === message.seq || (activityId && part.activities.some(a => a.id === activityId))))) return 'past';
  return 'same';
}
const isKnown = (state, message) => state.chat.topicId === message.topic_id && state.chat.items.some((item) => item.id === message.id);
const streamsOf = (chat) => chat.streams || {};
const askRefresh = (chat) => ({ ...chat, refresh: (chat.refresh || 0) + 1 });
const setStream = (chat, id, stream) => ({ ...chat, streams: { ...streamsOf(chat), [id]: stream } });

function dropStream(chat, id) {
  if (!streamsOf(chat)[id]) return chat;
  const { [id]: _, ...streams } = chat.streams;
  return { ...chat, streams };
}

const bySeq = (a, b) => a.seq - b.seq;

/** 같은 글의 seq는 커지기만 한다(계약 6절 moved). 늦게 온 옛 값은 자리를 되돌리지 못한다. */
function withSeq(message, seq) {
  return seq > message.seq ? { ...message, seq } : message;
}

/** 완료 본문·재조회에 같은 앞말이 들어 있을 때만 그 경계를 이어 쓴다. */
function keepBubbleEnds(known, message) {
  const ends = known?.[bubbleEnds];
  if (!ends || known.delivery_id !== message.delivery_id || !message.text.startsWith(known.text.slice(0, ends.at(-1)))) return message;
  return { ...message, [bubbleEnds]: ends };
}

/**
 * 가진 글의 맨 끝에서 번호를 건너뛰어 붙은 글과 그 뒤의 글에는 afterGap을 달아 둔다. hasGap이 보고, 페이지가 이어지면 지운다.
 * 답이 옮겨져 중간에 빈 번호에는 달지 않는다.
 */
function putMessage(chat, received) {
  const index = chat.items.findIndex((item) => item.id === received.id);
  const known = chat.items[index];
  received = keepClosedChoices(known, received);
  // 이벤트에는 평가가 실리지 않는다(계약 5절). 자리가 옮겨져도 알고 있던 평가를 지우지 않는다.
  const rated = known?.rating === undefined || 'rating' in received ? received : { ...received, rating: known.rating };
  const message = keepBubbleEnds(known, rated);
  if (known && message.seq <= known.seq) {
    const kept = withSeq(message, known.seq);
    return { ...chat, items: chat.items.with(index, known.afterGap ? { ...kept, afterGap: true } : kept) };
  }
  // 아직 읽지 않은 이전 쪽의 메시지를 끼우면 그 사이가 빈 채로 보인다. 이전 페이지를 읽을 때 온다.
  if (!known && chat.before && chat.items.length && message.seq < chat.items[0].seq) return chat;
  const last = chat.items.at(-1);
  const skipped = message.seq > (last?.seq ?? 0) + 1;
  const placed = last && (skipped || last.afterGap) ? { ...message, afterGap: true } : message;
  const next = { ...chat, items: [...chat.items.filter((item) => item !== known), placed].sort(bySeq) };
  return !chat.loading && skipped ? askRefresh(next) : next;
}

/** 재생된 생성 이벤트가 이미 가진(끝났을 수 있는) 메시지를 처음으로 되돌리지 않게 한다. */
function addCreated(chat, message) {
  const known = chat.items.find((item) => item.id === message.id);
  if (!known && message.reply_part && message.delivery_id && !message.voice) {
    const live = chat.items.find(item => !isFinished(item) && item.delivery_id === message.delivery_id && item.seq === message.seq);
    if (live) {
      const activities = live.activities.filter(a => !message.activities.some(moved => moved.id === a.id));
      chat = putMessage(dropStream(chat, live.id), { ...live, text: '', preludes: undefined, [bubbleEnds]: undefined, activities });
    }
  }
  if (!known) return putMessage(chat, message);
  return message.seq > known.seq ? putMessage(chat, withSeq(known, message.seq)) : chat;
}

/** 끼워 넣은 글 아래로 옮겨진 답들. 가지지 않은 답은 읽지 않은 이전 쪽에서 맨 아래로 온 것이므로 다시 읽는다. */
function applyMoved(chat, moved = []) {
  return moved.reduce((next, { message_id: id, seq }) => {
    const known = next.items.find((item) => item.id === id);
    if (!known) return next.loading ? next : askRefresh(next);
    return seq > known.seq ? putMessage(next, withSeq(known, seq)) : next;
  }, chat);
}

function addDelta(chat, { message_id: id, index, text }) {
  const at = chat.items.findIndex((item) => item.id === id);
  const message = chat.items[at];
  if (message && isFinished(message)) return chat;

  let stream = streamsOf(chat)[id];
  if (!stream && message) {
    // 방금 만들어진 답은 0번부터 온다. 페이지에서 읽은 답은 몇 번 조각까지 담겼는지 알 수 없다.
    stream = message.text === '' ? { first: 0, parts: [], base: '', waiting: false }
      : { first: index, parts: [], base: message.text, waiting: false };
  }
  if (!stream) {
    // 읽는 중인 첫 페이지에 이 메시지가 들어 있으므로 조각만 모아 둔다.
    const next = setStream(chat, id, { first: index, parts: [text], base: '', waiting: true });
    return chat.loading ? next : askRefresh(next);
  }

  const expected = stream.first === null ? index : stream.first + stream.parts.length;
  if (index < expected) return chat;
  if (index > expected) {
    return askRefresh(setStream(chat, id, { first: index, parts: [text], base: stream.base, waiting: true }));
  }
  const grown = { ...stream, first: stream.first ?? index, parts: [...stream.parts, text] };
  const next = setStream(chat, id, grown);
  if (!message || grown.waiting) return next;
  return { ...next, items: next.items.with(at, { ...message, text: streamText(grown) }) };
}

/**
 * 페이지 본문(base)과 받은 조각을 겹치지 않게 잇는다.
 * 0번부터 모두 받았으면 둘 다 같은 글의 앞부분이므로 긴 쪽이 맞다.
 * 중간부터 받았으면 base의 끝과 일치하는 가장 긴 조각 묶음까지를 이미 담긴 것으로 본다.
 */
function streamText({ first, parts, base }) {
  const joined = parts.join('');
  if (first === 0) return joined.length >= base.length ? joined : base;
  let covered = 0;
  let length = 0;
  for (const part of parts) {
    length += part.length;
    if (length > base.length) break;
    if (base.endsWith(joined.slice(0, length))) covered = length;
  }
  return base + joined.slice(covered);
}

function addActivity(chat, { message_id: id, delivery_id: delivery, activity, prelude }, replay) {
  const at = chat.items.findIndex((item) => item.id === id);
  if (at < 0) return chat;
  const message = chat.items[at];
  // 활동에는 순번이 없다. 이미 앞 글에 속한 활동이면 그 앞말도 같은 구간에 남긴다.
  if (replay && replySegment(message, message, chat.items, activity.id) === 'past') return chat;
  const activities = message.activities || [];
  const index = activities.findIndex((item) => item.id === activity.id);
  if (index >= 0 && activity.state === 'running' && activities[index].state !== 'running') return chat;
  // 끝난 답의 활동은 완료 본문에 모두 들어 있다.
  if (index < 0 && isFinished(message)) return chat;
  const next = index >= 0 ? activities.with(index, activity) : [...activities, activity].slice(-ACTIVITIES_MAX);
  const updated = { ...message, activities: next };
  const preludes = message.preludes ?? [];
  // 계속 실행 중인 활동은 새 순번에도 남지만, 이미 반영한 시작 신호의 앞말은 따라가지 않는다.
  if (prelude && (!replay || index < 0) && message.state === 'streaming' && message.author_kind === 'agent' && delivery && message.delivery_id === delivery
    && Array.isArray(preludes) && prelude.index === preludes.length) {
    updated.preludes = [...preludes, prelude];
  }
  const stream = streamsOf(chat)[id];
  // 조각이 빠졌거나 페이지를 읽은 뒤 재생한 활동이면 글에서의 위치를 알 수 없다.
  if (!updated.preludes && !replay && stream && !stream.waiting && index < 0 && activity.state === 'running'
    && (activity.kind === 'tool' || activity.kind === 'skill') && message.author_kind === 'agent' && message.delivery_id) {
    const ends = message[bubbleEnds] ?? [];
    const text = message.text;
    // 코드·결과물 펜스부터는 기존 파서가 끝까지 한 번에 읽게 둔다.
    if (text.slice(ends.at(-1) ?? 0).trim() && !text.includes('```') && !text.includes('~~~')) {
      updated[bubbleEnds] = [...ends, text.length];
    }
  }
  return { ...chat, items: chat.items.with(at, updated) };
}

const fileKey = (files) => (files || []).map((file) => file.id).sort().join();

/**
 * 새 글 이벤트에 맞는 대기를 '전달 확인 중'으로 둔다. client_message_id가 있으면 그 대기만 맞고,
 * 페이지를 먼저 읽어 본문과 첨부만으로 다른 대기를 골랐었다면 되돌린다. 값이 없으면(옛 서버) 본문과 첨부로 고른다.
 */
function settleSend(state, { message, client_message_id: clientId }) {
  if (!clientId) return isKnown(state, message) ? state : markDelivered(state, message);
  if (!state.sends.some((send) => (send.id === clientId) !== (send.messageId === message.id))) return state;
  return { ...state, sends: state.sends.map((send) => {
    if (send.id === clientId) return { ...send, maybeDelivered: true, messageId: message.id };
    return send.messageId === message.id ? { ...send, maybeDelivered: false, messageId: null } : send;
  }) };
}

/**
 * 본문과 첨부가 같은 대기 하나를 '전달 확인 중'으로 둔다. 지우는 것은 outbox가 서버 응답으로만 한다.
 * 어느 글로 확인했는지 messageId에 남겨 한 글이 대기 둘을 바꾸지 않게 한다.
 */
function markDelivered(state, message, writtenAt = Infinity) {
  if (message.author_kind !== 'user' || state.sends.some((send) => send.messageId === message.id)) return state;
  const index = state.sends.findIndex((send) => !send.maybeDelivered && send.topicId === message.topic_id
    && send.text.trim() === message.text.trim() && fileKey(send.attachments) === fileKey(message.attachments) && writtenAt >= send.createdAt);
  if (index < 0) return state;
  return { ...state, sends: state.sends.with(index, { ...state.sends[index], maybeDelivered: true, messageId: message.id }) };
}

function dropCard(state, id) {
  const { [id]: _, ...cardProjects } = state.cardProjects;
  const { [id]: _createdAt, ...cardCreatedAt } = state.cardCreatedAt;
  return { ...state, cardTopicIds: state.cardTopicIds.filter((item) => item !== id), cardProjects, cardCreatedAt };
}

/** /pending과 같은 생성 시각·주제 번호 오름차순. 다른 프로젝트의 주제도 함께 비교한다. */
function addCard(state, { id, project_id: projectId, created_at: createdAt }) {
  const cardTopicIds = [...state.cardTopicIds];
  const index = cardTopicIds.findIndex((other) => {
    const time = state.cardCreatedAt[other];
    return createdAt < time || (createdAt === time && id < other);
  });
  cardTopicIds.splice(index < 0 ? cardTopicIds.length : index, 0, id);
  return {
    ...state, cardTopicIds,
    cardProjects: { ...state.cardProjects, [id]: projectId },
    cardCreatedAt: { ...state.cardCreatedAt, [id]: createdAt },
  };
}

function applyPendingEvent(state, { type, data }) {
  if (type === 'topic.updated') {
    const { id, archived, status, pending_count: count, dev_link: link, setting_waiting: isSetting } = data.topic;
    // 허락·질문 없이 HOLDING이면 고객 카드가, 개발 짝에 attention이 있으면 개발 결정이, setting_waiting이면 설정 카드가 답을 기다린다(계약 8절).
    const waits = !archived && ((status === 'HOLDING' && count === 0) || Boolean(link?.attention) || isSetting === true);
    const next = archived ? dropOrigins(state, new Set([id])) : state;
    if (waits === next.cardTopicIds.includes(id)) return next;
    return waits ? addCard(next, data.topic) : dropCard(next, id);
  }
  if (type === 'approval.resolved' || type === 'question.resolved') {
    const pending = state.pending.filter((item) => item.id !== data.pending_id);
    return pending.length === state.pending.length ? state : { ...state, pending };
  }
  if (type !== 'approval.requested' && type !== 'question.requested') return state;
  const index = state.pending.findIndex((item) => item.id === data.pending.id);
  return { ...state, pending: index < 0 ? [...state.pending, data.pending] : state.pending.with(index, data.pending) };
}

const byFlight = (a, b) => b.flight_no - a.flight_no;

function applyTopicEvent(state, event) {
  const { projectId, topics } = state;
  if (projectId === null) return state;
  const items = changeRows(topics.items, event, (topic) => topic.project_id === projectId, { compare: byFlight });
  return items === topics.items ? state : { ...state, topics: { ...topics, items } };
}

// 최근 대화(recents)와 찾은 목록(found)의 줄. 넣고 빼는 규칙과 순서는 서버와 같다(계약 6절 GET /recent-topics).

const CUSTOMER_WAITS = Object.freeze(['HOLDING', 'PAGING']);
const descending = (a, b) => (a < b ? 1 : a > b ? -1 : 0);
/** 마지막 글의 최근순 */
export const byRecent = (a, b) => descending(a.last_message_at ?? a.created_at, b.last_message_at ?? b.created_at) || descending(a.created_at, b.created_at);

/** 계약 6절의 맡긴 일 또는 개발 중인 짝. */
export const hasOpenWork = (topic) => Boolean(topic.waiting_on?.length)
  || (topic.dev_link != null && topic.dev_link.status !== 'departed');

/** 진행 중인 주제(계약 6절 filter=active). */
export const isActive = (topic) => topic.status !== 'DEPARTED' || hasOpenWork(topic);

/** 계약 6절 priority=true의 자리: 0 진행 중·새 글('지금 볼 것'), 1 고정, 2 나머지. 위로 올라간 고정 주제는 0이다. */
export const rankOf = (topic, unread) => (isActive(topic) || unread[topic.id] ? 0 : topic.pin_order != null ? 1 : 2);

/** 계약 6절 priority=true의 순서. 고정은 고정한 순서이고 나머지 둘은 각각 최근순이다. */
export const byPriority = (unread) => (a, b) => {
  const rank = rankOf(a, unread);
  return rank - rankOf(b, unread) || (rank === 1 ? a.pin_order - b.pin_order : 0) || byRecent(a, b);
};

/** 이벤트 하나를 줄에 반영한다. 목록에 없던 주제는 `canAdd(topic)`일 때만 넣는다. 바뀐 것이 없으면 받은 배열을 그대로 돌려준다. */
function changeRows(items, { type, data }, canAdd, { isHidden = () => false, compare = byRecent } = {}) {
  if (type !== 'topic.updated' && type !== 'message.created' && type !== 'message.completed') return items;
  const id = type === 'topic.updated' ? data.topic.id : data.topic_id;
  const index = items.findIndex((item) => item.id === id);
  const known = items[index];
  if (type !== 'topic.updated') {
    const at = type === 'message.completed' ? data.message.completed_at ?? data.message.created_at : data.message.created_at;
    if (!known || !at || at <= (known.last_message_at ?? '')) return items;
    const updated = items.with(index, { ...known, last_message_at: at });
    return compare === byFlight ? updated : updated.sort(compare);
  }
  if (data.topic.archived || isHidden(data.topic)) return known ? items.filter((item) => item !== known) : items;
  if (!known) return canAdd(data.topic) ? [data.topic, ...items].sort(compare) : items;
  // 늦은 주제 이벤트가 마지막 글의 때를 되돌리지 않는다.
  const { last_message_at: last } = known;
  const next = (last ?? '') > (data.topic.last_message_at ?? '') ? { ...data.topic, last_message_at: last } : data.topic;
  return items.with(index, next).sort(compare);
}

function applyRecentEvent(state, event) {
  const { recents, projects } = state;
  const isQuietCustomer = (topic) => topic.pin_order == null && topic.origin?.kind === 'customer' && !CUSTOMER_WAITS.includes(topic.status);
  // 내장 금융 공간은 보고 있을 때 projects에 들어 있을 수 있지만 최근 대화에는 나오지 않는다.
  const canAdd = (topic) => projects.some((item) => item.id === topic.project_id && item.kind !== 'finance');
  const items = changeRows(recents.items, event, canAdd, { isHidden: isQuietCustomer });
  if (items === recents.items) return state;
  // 서버와 같이 고정한 주제는 한도를 넘어도 모두 남기고, 남는 자리에 진행 중·새 글부터 둔다.
  const isPinned = (topic) => topic.pin_order != null;
  const pins = items.filter(isPinned);
  if (items.length <= Math.max(LIMITS.recents, pins.length)) return { ...state, recents: { ...recents, items } };
  const others = items.filter((topic) => !isPinned(topic)).sort(byPriority(state.unread));
  const kept = new Set([...pins, ...others.slice(0, Math.max(0, LIMITS.recents - pins.length))]);
  return { ...state, recents: { ...recents, items: items.filter((topic) => kept.has(topic)), truncated: true } };
}

function applyFoundEvent(state, event) {
  const { found } = state;
  if (!found) return state;
  const items = changeRows(found.items, event, (topic) => !found.q && topic.project_id === found.projectId);
  return items === found.items ? state : { ...state, found: { ...found, items } };
}

/** 묶음 화면의 줄. 프로젝트의 보관하지 않은 주제 전부이며 차례는 표시할 때 정한다. */
function applyGroupEvent(state, event) {
  const { grouping } = state;
  if (!grouping) return state;
  const rows = changeRows(grouping.rows, event, (topic) => topic.project_id === grouping.projectId);
  return rows === grouping.rows ? state : { ...state, grouping: { ...grouping, rows } };
}

const applyRowEvent = (state, event) => applyGroupEvent(applyFoundEvent(applyRecentEvent(applyTopicEvent(state, event), event), event), event);

/** 묶음 화면의 줄에 읽은 쪽을 더하고(`replace`면 바꾸고) 요청 중에 온 이벤트를 다시 적용한다. */
export function mergeGroupRows(state, items, events, { replace = false, ...values } = {}) {
  const rows = new Map(replace ? [] : state.grouping.rows.map((topic) => [topic.id, topic]));
  for (const topic of items) rows.set(topic.id, topic);
  const kept = [...rows.values()];
  const next = kept.length > LIMITS.fullRows ? kept.map(slimTopic) : kept;
  return alignGroups(events.reduce(applyGroupEvent, { ...state, grouping: { ...state.grouping, ...values, rows: next } }));
}

/** 주제가 많으면 목록에 그리고 찾는 데 쓰는 값만 남긴다. 주제를 열 때는 `isPartial`을 보고 다시 읽는다. */
const slimTopic = ({ id, project_id, title, flight_no, flight_code, status, archived, created_at, last_message_at, origin, pin_order, secret, waiting_on, dev_link, group_id }) => ({
  id, project_id, title, flight_no, flight_code, status, archived, created_at, last_message_at, origin, isPartial: true,
  ...(pin_order != null && { pin_order }), ...(secret && { secret }), ...(group_id !== undefined && { group_id }),
  ...(waiting_on?.length && { waiting_on }), ...(dev_link && { dev_link: { status: dev_link.status, attention: dev_link.attention } }),
});

/** 다른 목록의 줄이 가진 묶음을 방금 읽은 묶음 화면의 것에 맞춘다. */
function alignGroups(state) {
  const groups = new Map(state.grouping.rows.map((topic) => [topic.id, topic.group_id]));
  const isOld = (topic) => groups.has(topic.id) && groups.get(topic.id) !== topic.group_id;
  const align = (list) => (list?.items.some(isOld)
    ? { ...list, items: list.items.map((topic) => (isOld(topic) ? { ...topic, group_id: groups.get(topic.id) } : topic)) } : list);
  return { ...state, topics: align(state.topics), recents: align(state.recents), found: align(state.found) };
}

/** `GET /recent-topics` 응답으로 바꾸고 요청 중에 온 이벤트를 다시 적용한다. */
export function mergeRecents(state, { items, truncated }, events) {
  return events.reduce(applyRecentEvent, { ...state, recents: { items, truncated: Boolean(truncated), loaded: true, loading: false, error: null } });
}

/** 위와 같다. 무엇을 찾던 것인지(projectId, q)는 그대로 둔다. */
export function mergeFound(state, { items, truncated }, events) {
  return events.reduce(applyFoundEvent, { ...state, found: { ...state.found, items, truncated: Boolean(truncated), loading: false, error: null } });
}

/** 두 목록에서 `isGone(topic)`인 줄을 뺀다. */
export function dropRows(state, isGone) {
  const left = (list) => list && { ...list, items: list.items.filter((topic) => !isGone(topic)) };
  const { grouping } = state;
  return { ...state, recents: left(state.recents), found: left(state.found),
    grouping: grouping && { ...grouping, rows: grouping.rows.filter((topic) => !isGone(topic)) } };
}

function applyAgentStatus(state, { project_id: projectId, profile, status }) {
  const at = state.projects.findIndex((project) => project.id === projectId);
  const member = at < 0 ? -1 : state.projects[at].members.findIndex((item) => item.profile === profile);
  if (member < 0 || state.projects[at].members[member].status === status) return state;
  const project = state.projects[at];
  const members = project.members.with(member, { ...project.members[member], status });
  return { ...state, projects: state.projects.with(at, { ...project, members }) };
}

// ---- 페이지 ----

/**
 * 최신 페이지와 가진 대화 사이에 빠진 메시지가 있을 수 있는가.
 * 옮겨진 답이 비운 번호가 있어 가진 글끼리의 번호는 견주지 않는다. 빠짐없이 받은 마지막 글(afterGap이 없는 끝)에 페이지가 닿는지만 본다.
 * 그 바로 뒤 번호가 비었으면 빠진 글과 구분할 수 없어 true이고, session이 이전 페이지를 이어 읽으면 풀린다.
 */
export function hasGap(items, page) {
  if (!page.items.length || !page.page.before) return false;
  const held = items.findLast((item) => !item.afterGap) ?? items[0];
  return held !== undefined && held.seq < page.items[0].seq - 1;
}

/** 페이지 끝에 번호가 이어지는 글까지는 빠진 것이 없으므로 afterGap을 지운다. */
function joinPage(items, page) {
  let end = page.items.at(-1)?.seq ?? 0;
  return items.map((item) => {
    if (!item.afterGap || item.seq > end + 1) return item;
    end = Math.max(end, item.seq);
    const { afterGap: _, ...rest } = item;
    return rest;
  });
}

/**
 * @param {State} state
 * @param {string} topicId
 * @param {import('./contract.js').Page} page
 * @param {'latest'|'older'|'replace'} mode
 * @returns {State}
 */
export function mergeMessagePage(state, topicId, page, mode) {
  const chat = state.chat;
  if (chat.topicId !== topicId) return state;
  const known = new Map(chat.items.map((item) => [item.id, item]));
  const streams = { ...streamsOf(chat) };
  // 이어 읽는 사이 답이 옮겨지면 한 글이 두 번 들어 있을 수 있어 id로 한 번만 둔다.
  const incoming = new Map();
  for (const message of page.items) {
    let local = incoming.get(message.id) || known.get(message.id);
    const segment = replySegment(local, message, chat.items);
    if (segment === 'past' || outsideReplyPage(local, message, page)) {
      incoming.set(message.id, local);
      continue;
    }
    // 재연결 전의 앞말·활동은 이미 다른 순번으로 옮겨졌을 수 있다. 조회 중 온 이벤트는 뒤에서 재생한다.
    if (segment === 'next' || (streams[message.id]?.waiting && local && !isFinished(local) && !isFinished(message) && !message.voice)) {
      if (!streams[message.id]?.waiting) delete streams[message.id];
      local = undefined;
    }
    const reply = keepBubbleEnds(local, mergeMessage(local, message, streams));
    const merged = withSeq(reply, Math.max(message.seq, local?.seq ?? 0));
    // 옮겨지기 전에 읽은 페이지는 옮겨진 자리의 앞이 이어졌는지 알려 주지 않는다.
    incoming.set(message.id, local?.afterGap && local.seq > message.seq ? { ...merged, afterGap: true } : merged);
  }

  // 빈틈이 남은 채로 합치면 빠진 구간이 보이지 않으므로 최신 페이지로 바꾼다.
  const replace = mode === 'replace' || (mode === 'latest' && hasGap(chat.items, page));
  const kept = replace ? [] : chat.items.filter((item) => !incoming.has(item.id));
  const items = joinPage([...kept, ...incoming.values()].sort(bySeq), page);

  let before = page.page.before;
  if (!replace && mode === 'latest' && page.items.length && kept.some((item) => item.seq < page.items[0].seq)) before = chat.before;

  if (replace) {
    const present = new Set(items.map((item) => item.id));
    for (const id of Object.keys(streams)) if (!present.has(id) && !streams[id].waiting) delete streams[id];
  }
  let next = { ...state, chat: { ...chat, items, before, streams, error: null, loading: mode === 'older' ? chat.loading : false } };
  if (mode !== 'older') {
    next.chat.deliveryQueue = checkedDeliveryQueue(page.delivery_queue, chat.deliveryQueue !== undefined);
    // 재연결 전 카드의 대상은 현재 세대의 최신 페이지에서만 다시 확인한다.
    if (chat.latestUnconfirmed) {
      const last = chat.items.at(-1);
      next.chat.latestUnconfirmed = Boolean(last) && !page.items.some((item) =>
        item.seq > last.seq || (item.seq === last.seq && item.id === last.id));
    }
    for (const message of page.items) {
      // 페이지에는 예전 글도 있으므로 보내기 시작한 뒤에 만들어진 글만 본다.
      if (!known.has(message.id)) next = markDelivered(next, message, Date.parse(message.created_at) + CLOCK_SKEW_MS);
    }
  }
  return next;
}

/** 누락은 구판, null은 확인 중 또는 잘못된 응답, 배열은 서버 순서 그대로다. */
function checkedDeliveryQueue(queue, supported) {
  if (queue === undefined && !supported) return undefined;
  if (!Array.isArray(queue)) return null;
  const ids = new Set();
  for (const row of queue) {
    if (!row || !['queued', 'running'].includes(row.state)
        || ![row.id, row.message_id, row.recipient_profile, row.topic_session_id].every((value) => typeof value === 'string' && value)
        || ids.has(row.id)) return null;
    ids.add(row.id);
  }
  return queue;
}

/** `streams`는 호출한 쪽의 사본이며 이 메시지의 조각 상태를 함께 맞춘다. */
function mergeMessage(local, message, streams) {
  if (isFinished(message)) {
    delete streams[message.id];
    return keepClosedChoices(local, message);
  }
  if (local && isFinished(local)) return local;
  const stream = streams[message.id];
  let text = message.text;
  if (stream?.parts.length) {
    const merged = { ...stream, base: message.text, waiting: false };
    streams[message.id] = merged;
    text = streamText(merged);
  } else {
    delete streams[message.id];
  }
  const merged = { ...message, text, activities: mergeActivities(local?.activities || [], message.activities || []) };
  if (local?.preludes?.length > (message.preludes?.length ?? 0)) merged.preludes = local.preludes;
  return merged;
}

/** 페이지보다 먼저 도착한 활동 이벤트를 되돌리지 않는다. */
function mergeActivities(local, incoming) {
  const known = new Map(local.map((item) => [item.id, item]));
  const ids = new Set(incoming.map((item) => item.id));
  const last = incoming.at(-1)?.started_at ?? '';
  const merged = incoming.map((item) => {
    const mine = known.get(item.id);
    return mine && mine.state !== 'running' && item.state === 'running' ? mine : item;
  });
  // 마지막보다 오래된 것은 서버가 50개를 넘겨 버린 활동이다.
  return [...merged, ...local.filter((item) => !ids.has(item.id) && item.started_at >= last)].slice(-ACTIVITIES_MAX);
}

/** 페이지 요청 중에 온 메시지 이벤트를 다시 적용한다. 조각은 streams에 있고 대기 표시는 이미 끝났다. */
export function replayMessages(state, events) {
  return events.filter((event) => event.type !== 'message.delta').reduce((next, event) => applyMessageEvent(next, event, true), state);
}

/** 연결이 끊겼던 동안의 조각은 다시 오지 않는다. 진행 중인 답은 페이지를 읽을 때까지 새 조각을 모으기만 한다. */
export function holdStreams(chat) {
  const streams = {};
  for (const item of chat.items) {
    if (!isFinished(item)) streams[item.id] = { first: null, parts: [], base: item.text, waiting: true };
  }
  return { ...chat, streams, latestUnconfirmed: true, deliveryQueue: chat.deliveryQueue === undefined ? undefined : null };
}

/** `GET /pending` 응답으로 바꾸고 요청 중에 온 이벤트를 다시 적용한다. */
export function mergePending(state, result, events) {
  const cards = result.card_topics || [];
  const next = {
    ...state,
    pending: result.items,
    pendingInfo: { loaded: true, truncated: Boolean(result.truncated) },
    cardTopicIds: cards.map((item) => item.topic_id),
    cardProjects: Object.fromEntries(cards.map((item) => [item.topic_id, item.project_id])),
    cardCreatedAt: Object.fromEntries(cards.map((item) => [item.topic_id, item.created_at])),
  };
  return events.reduce(applyPendingEvent, next);
}

/**
 * 주제 페이지를 합친다. mode 'first'는 목록을 바꾸고 'more'는 아래에 더한다.
 * `open`(열린 주제)은 첫 페이지에 없어도 제목과 받는 직원을 보여야 하므로 남긴다.
 */
export function mergeTopicPage(state, projectId, page, mode, events, open = null) {
  if (state.projectId !== projectId) return state;
  const items = new Map(mode === 'more' ? state.topics.items.map((item) => [item.id, item]) : []);
  if (open && open.project_id === projectId && !open.archived && page.page.after) items.set(open.id, open);
  for (const topic of page.items) items.set(topic.id, topic);
  const { after } = page.page;
  const topics = { items: [...items.values()].sort(byFlight), after, loading: false, error: null, complete: after === null };
  return events.reduce(applyTopicEvent, { ...state, topics });
}

/**
 * 프로젝트 목록을 바꾸고 요청 중에 온 직원 상태를 다시 적용한다.
 * 헤드 프로젝트와 내장 공간은 `GET /projects`에 나오지 않으므로, 가진 헤드는 맨 앞에 두고 지금 보는 것은 남긴다.
 */
export function mergeProjects(state, projects, events) {
  const listed = new Set(projects.map((item) => item.id));
  const kept = state.projects.filter((item) => !listed.has(item.id) && (item.kind === 'head' || item.id === state.projectId));
  const isHead = (item) => item.kind === 'head';
  const next = { ...state, projects: [...kept.filter(isHead), ...projects, ...kept.filter((item) => !isHead(item))] };
  return replayAgents(next, events);
}

/** 프로젝트 하나를 새 값으로 바꾸거나 더한다. */
export function putProject(state, project, events) {
  const at = state.projects.findIndex((item) => item.id === project.id);
  let projects;
  if (at >= 0) projects = state.projects.with(at, project);
  else projects = project.kind === 'head' ? [project, ...state.projects] : [...state.projects, project];
  return replayAgents({ ...state, projects }, events);
}

function replayAgents(state, events) {
  return events.filter((event) => event.type === 'agent.status').reduce((next, event) => applyAgentStatus(next, event.data), state);
}

/** 메모리에서 내보낸 대화의 전달과 평가를 버린다. */
export function forgetMessages(state, items) {
  const ids = new Set(items.map((item) => item.id));
  const keep = (branch) => {
    const left = Object.entries(branch).filter(([id]) => !ids.has(id));
    return left.length === Object.keys(branch).length ? branch : Object.fromEntries(left);
  };
  const deliveries = keep(state.deliveries);
  const ratings = keep(state.ratings);
  return deliveries === state.deliveries && ratings === state.ratings ? state : { ...state, deliveries, ratings };
}

/** 지워진 주제의 흔적을 모두 뺀다. 그 주제가 맡긴 일의 대기는 직원 주제에 남는다. 열려 있었다면 대화를 닫는 것은 session이 한다. */
export function removeTopic(state, id) {
  const others = (items, key) => items.filter((item) => item[key] !== id);
  const { [id]: _draft, ...drafts } = state.drafts;
  const { [id]: _unread, ...unread } = state.unread;
  return {
    ...dropCard(dropRows(state, (topic) => topic.id === id), id), drafts, unread,
    topics: { ...state.topics, items: others(state.topics.items, 'id') },
    pending: others(dropOrigins(state, new Set([id])).pending, 'topic_id'),
    sends: others(state.sends, 'topicId'),
  };
}

// ---- 전달(맥 ReadReceiptLedger.swift) ----
// 기록이 없는 글은 이번에 열기 전의 지난 글이므로 읽은 것으로 본다. 그래서 언제 기록을 새로 만드는지가 규칙이다.

const DELIVERY_RANK = Object.freeze({ queued: 0, running: 1, done: 2, failed: 2 });
const REPLY_DELIVERY = Object.freeze({ streaming: 'running', completed: 'done', failed: 'failed', cancelled: 'failed' });

/** 늦게 온 queued가 running·done을 되돌리지 않는다. */
function putDelivery(list, delivery) {
  const at = list.findIndex((item) => item.id === delivery.id);
  if (at < 0) return [...list, delivery];
  const known = list[at];
  const isAhead = DELIVERY_RANK[delivery.state] > DELIVERY_RANK[known.state];
  if (!isAhead && (known.reply_message_id || !delivery.reply_message_id)) return list;
  const reply = delivery.reply_message_id || known.reply_message_id;
  return list.with(at, { ...known, ...(isAhead ? delivery : {}), reply_message_id: reply });
}

/** 글 하나의 전달을 적는다. `onlyKnown`이면 기록이 있는 글에만 더한다(다시 시도 응답). */
export function recordDeliveries(state, messageId, deliveries, { onlyKnown = false } = {}) {
  const known = state.deliveries[messageId];
  if (!known && onlyKnown) return state;
  const next = deliveries.filter((item) => item.message_id === messageId).reduce(putDelivery, known || []);
  return next === known ? state : { ...state, deliveries: { ...state.deliveries, [messageId]: next } };
}

/** 직원의 답이 시작했거나 끝난 만큼 아는 전달을 올린다. 끊긴 동안 놓친 이벤트도 페이지의 답으로 맞춰진다. */
export function advanceDeliveries(state, messages) {
  const replies = new Map(messages.filter((item) => item.author_kind === 'agent' && item.delivery_id && !item.reply_part).map((item) => [item.delivery_id, item]));
  if (!replies.size) return state;
  const deliveries = { ...state.deliveries };
  let isChanged = false;
  for (const [id, list] of Object.entries(state.deliveries)) {
    const next = list.filter((item) => replies.has(item.id)).reduce((all, item) => {
      const reply = replies.get(item.id);
      return putDelivery(all, { ...item, state: REPLY_DELIVERY[reply.state], reply_message_id: reply.id });
    }, list);
    if (next !== list) {
      deliveries[id] = next;
      isChanged = true;
    }
  }
  return isChanged ? { ...state, deliveries } : state;
}

/** 메시지 이벤트에 실린 전달. 모르는 글은 시작했거나 끝난 전달일 때만 새로 적는다. */
export function applyDeliveryEvent(state, { type, data }) {
  if (type === 'message.created') {
    const { message } = data;
    return message.author_kind === 'user' ? recordDeliveries(state, message.id, data.deliveries || []) : advanceDeliveries(state, [message]);
  }
  const delivery = type === 'message.completed' ? data.delivery : null;
  // 같은 원문을 가리켜도 후속 답은 원래 질문의 전송 결과를 바꾸지 않는다.
  if (!delivery || data.message?.follow_up) return state;
  return recordDeliveries(state, delivery.message_id, [delivery], { onlyKnown: !['running', 'done'].includes(delivery.state) });
}

// ---- 새 글(침묵 판정은 맥 SilentReply.swift) ----

const SILENT_REPLIES = Object.freeze(['[silent]', 'silent', 'no_reply', 'no reply']);
const SILENT_CHARS = 64;

const isSilentText = (text) => text.length <= SILENT_CHARS && SILENT_REPLIES.includes(text.trim().toLowerCase());

/** Hermes의 '답하지 않음' 표시뿐인 답. 실패한 답과 설정 줄이나 카드가 붙은 답은 보여야 한다. */
export function isSilent(message) {
  return message.author_kind === 'agent' && message.state !== 'failed' && !message.card && !message.setting_changes && !message.sms_cards
    && !choiceCards(message).length && isSilentText(message.text);
}

/** 글은 '답하지 않음' 표시뿐이면 문자·고르기 카드만 보인다. */
export const isCardOnly = (message) => Boolean(message.sms_cards || choiceCards(message).length) && isSilentText(message.text);

/** 읽음을 세는 글: 끝까지 쓴 직원 글. 고객 채널에서 가져온 글과 예약 결과처럼 전달이 없는 글도 센다(계약 6절 GET /unread-topics). */
export const isReply = (message) => message.author_kind === 'agent' && message.state === 'completed' && !message.reply_part;
