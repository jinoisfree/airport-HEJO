// 통화 하나가 헤드에게 넘긴 요청과 그 답(맥 VoiceTurnDesk). 서버의 전달·메시지 id는 여기서만 알고, 엔진에는 t1부터 매긴 번호만 나간다.
import { createReplyText } from './replytext.js';

/** 답 글을 묶어 보내는 간격. 새 턴의 첫 소식이 delegate의 답보다 먼저 닿지 않게 하는 여유이기도 하다. */
const FLUSH_MS = 80;
/** 결과를 모르는 전송을 같은 번호로 한 번 더 보내기 전에 기다리는 시간. */
const RETRY_MS = 1000;
/** 답이 끝났는데 끼워 넣은 전달의 끝 소식이 없을 때 기다리는 시간. 서버는 끼워 넣기 실패를 이벤트로 알리지 않는다. */
const STEER_GRACE_MS = 3000;
const RECOVER_MS = 2000;
const RECOVER_ATTEMPTS = 3;
const EARLY_LIMIT = 4000;
const CONTEXT_CHARS = 6000; // 서버의 VOICE_CONTEXT_MAX_CHARS
export const RECENT_MESSAGES = 30;

/** 서버가 받았는지 알 수 없는 실패. */
const UNSURE_KINDS = ['network', 'server'];
const RUNNING_STATES = ['queued', 'running'];
const OUTCOME = { failed: 'failed', cancelled: 'cancelled' };

const refused = (error) => ({ error });

/** 뒤쪽(최근 말)만 남긴다. 한도는 코드 포인트로 센다. */
function voiceOf(route, context) {
  const recent = [...context].slice(-CONTEXT_CHARS).join('');
  return recent.trim() ? { route, context: recent } : { route };
}

/**
 * @param {object} options
 * @param {string} options.topicId
 * @param {string} options.head
 * @param {() => Promise<boolean>} options.confirmHead  말을 넘기기 직전에 부른다. 거짓이면 보내지 않는다
 * @param {(command: {type: 'turn', id: string, state: string, text: string, activity: string|undefined}) => void} options.post  text는 지금까지의 전체 글
 * @param {() => void} options.onWork  헤드의 일이 시작되거나 끝났을 때
 */
export function createDesk({ topicId, head, api, session, timers, newId, confirmHead, post, onWork }) {
  let turns = [];
  let turnCount = 0;
  const abandoned = new Set();  // 시작 전에 취소한 전달. 시작하면 멈춘다.
  const running = new Set();    // 이 주제에서 진행 중인 헤드의 전달(글로 보낸 것 포함)
  let isReplying = false;       // 이벤트를 놓친 뒤 조회한 글에 쓰는 중인 답이 있었다
  let sending = false;
  let early = [];               // 보내는 동안 먼저 도착한, 주인을 모르는 이벤트
  let missedWhileSending = false;
  let outbox = new Set();
  let flushTimer = null;
  let tail = Promise.resolve();
  let closed = false;

  const sleep = (ms) => new Promise((resolve) => { timers.set(resolve, ms); });
  const isWorking = () => sending || turns.length > 0 || running.size > 0 || isReplying;
  const interrupt = () => session.request(() => api.interrupt(topicId, [head]));

  /** 중단은 전달이 아니라 헤드 전체에 걸리므로, 보내기와 중단이 엇갈려 새 답을 멈추지 않게 온 순서대로 하나씩 한다. */
  function inOrder(work) {
    const done = tail.then(work);
    tail = done.catch(() => {});
    return done;
  }

  // ---- 엔진의 요청 ----

  async function submit(text, voice, action) {
    if (closed) return refused('ended');
    if (!(await confirmHead()) || closed) return refused('ended'); // 확인하는 사이 끊었으면 보내지 않는다.
    if (action === 'replace') await stop(turns);
    if (closed) return refused('ended'); // 앞의 답을 멈추는 사이 끊었다.
    const target = action === 'append' ? turns.at(-1) : undefined;
    if (target) target.holds += 1; // 덧붙이는 동안은 답이 끝나도 닫지 않는다.
    sending = true;
    onWork();
    const result = await send(text, voice, Boolean(target));
    sending = false;
    if (closed) return refused('send_failed'); // 끊은 통화의 턴은 더 잇지 않는다.
    if (target) target.holds -= 1;
    const waiting = early;
    early = [];

    const delivery = result?.deliveries.find((item) => item.recipient_profile === head);
    const turn = settleSend(target, delivery);
    if (!turn) {
      onWork();
      return refused('send_failed');
    }
    for (const event of waiting) route(event, false);
    if (missedWhileSending) {
      missedWhileSending = false;
      recover();
    }
    onWork();
    return { turnId: turn.id };
  }

  /** 보낸 말이 속한 턴. 진행 중인 답에 끼워 들어갔으면 그 턴이고, 아니면 새로 만든다. */
  function settleSend(target, delivery) {
    const replyId = delivery?.reply_message_id;
    const last = target?.replies.at(-1);
    const isSteered = target && delivery?.state === 'running' && replyId && (!last || last.messageId === replyId);
    if (isSteered) {
      target.deliveries.set(delivery.id, true);
      begin(target, replyId);
    }
    if (target) settle(target);
    if (!delivery) return null;
    // 새 턴의 첫 소식이 이 요청의 답보다 앞서지 않게, 밀린 것은 지금 보내고 간격을 새로 잰다.
    flush();
    if (isSteered) return target;
    turnCount += 1;
    const turn = {
      id: `t${turnCount}`,
      deliveries: new Map([[delivery.id, false]]), // 끝나지 않은 전달 id → 끼워 넣은 것인가
      replies: [],                                 // {messageId, text}. 끼워 넣은 말이 따로 답을 받으면 둘 이상이다
      state: 'queued',
      outcome: null,                               // 마지막 답이 끝난 결과
      activities: [],
      holds: 0,
      lastSent: null,
    };
    turns.push(turn);
    push(turn);
    return turn;
  }

  /** 끼워 넣기가 거절되면 새 글로 보낸다. 결과를 모르는 실패는 같은 번호로 한 번만 더 보낸다(서버가 처음 응답을 돌려준다). */
  async function send(text, voice, steer) {
    const clientMessageId = `voice-${newId()}`;
    for (let attempt = 0; attempt < 2; attempt += 1) {
      if (attempt > 0) {
        await sleep(RETRY_MS);
        if (closed) return null;
      }
      const { ok, stale, value, error } = await session.request(() => api.send(topicId, {
        text, to: [head], clientMessageId, voice, mode: steer ? 'steer' : undefined,
      }));
      if (stale) return null;
      if (ok) {
        session.noteDeliveries(value.deliveries);
        return value;
      }
      if (closed) return null; // 기다리는 사이 끊었으면 새 글로도 다시 보내지 않는다.
      if (!UNSURE_KINDS.includes(error.kind)) return steer ? send(text, voice, false) : null;
    }
    return null;
  }

  /** 시작한 답은 중단을 보내고 서버의 끝 소식을 기다린다. 아직 대기 중인 것은 서버가 멈추지 못해 시작할 때 멈춘다. */
  async function stop(list) {
    const hasStarted = list.some((turn) => turn.replies.length);
    for (const turn of list.filter((item) => !item.replies.length)) {
      for (const id of turn.deliveries.keys()) abandoned.add(id);
      finish(turn, 'cancelled');
    }
    if (hasStarted) await interrupt();
  }

  // ---- 이벤트 ----

  function handle(event) {
    if (closed || event.data.topic_id !== topicId) return;
    const before = isWorking();
    watch(event);
    route(event, sending);
    if (before !== isWorking()) onWork();
  }

  function watch({ type, data }) {
    if (type === 'message.created') {
      for (const item of data.deliveries) if (item.recipient_profile === head && RUNNING_STATES.includes(item.state)) running.add(item.id);
      const { author_profile: author, state, delivery_id: id } = data.message;
      if (author === head && state === 'streaming' && id) running.add(id);
    } else if (type === 'message.delta' || type === 'message.activity') {
      if (data.author_profile === head) running.add(data.delivery_id);
    } else if (type === 'message.completed') {
      running.delete(data.delivery.id);
      running.delete(data.message.delivery_id);
      if (data.delivery.recipient_profile === head) isReplying = false;
    } else if (type === 'agent.status' && data.profile === head && ['STANDBY', 'DELAYED'].includes(data.status)) {
      running.clear();
      isReplying = false;
    }
  }

  function route(event, isSending) {
    const { type, data } = event;
    const keep = () => { if (isSending && early.length < EARLY_LIMIT) early.push(event); };
    if (type === 'message.created') {
      const { id, author_kind: kind, author_profile: author, delivery_id: deliveryId } = data.message;
      if (kind !== 'agent' || author !== head || !deliveryId) return;
      if (abandoned.has(deliveryId)) return stopAbandoned(deliveryId);
      const turn = turnOf(deliveryId, id);
      if (!turn) return keep();
      begin(turn, id);
    } else if (type === 'message.delta' || type === 'message.activity') {
      if (data.author_profile !== head) return;
      const turn = turnOf(data.delivery_id, data.message_id);
      if (!turn) return keep();
      begin(turn, data.message_id);
      if (type === 'message.delta') replyOf(turn, data.message_id).text.add(data.index, data.text);
      else noteActivity(turn, data.activity);
      push(turn);
    } else if (type === 'message.completed') {
      if (data.delivery.recipient_profile !== head) return;
      abandoned.delete(data.delivery.id);
      const turn = turnOf(data.delivery.id, data.message.id);
      if (!turn) return keep();
      complete(turn, data.message, data.delivery.id);
    }
  }

  const replyOf = (turn, messageId) => turn.replies.find((item) => item.messageId === messageId);
  const turnOf = (deliveryId, messageId) => turns.find((turn) => turn.deliveries.has(deliveryId) || replyOf(turn, messageId));

  function noteActivity(turn, { id, kind, state }) {
    turn.activities = turn.activities.filter((item) => item.id !== id);
    if (state === 'running') turn.activities.push({ id, kind });
  }

  /** 취소한 전달이 시작됐다. 뒤따라온 끝 소식이 있으면(다시 받은 이벤트) 멈출 것이 없다. */
  function stopAbandoned(deliveryId) {
    queueMicrotask(() => {
      if (abandoned.delete(deliveryId) && !closed) interrupt();
    });
  }

  /** 답이 시작됐다. 끼워 넣은 말이 따로 답을 받기 시작하면 같은 턴의 다음 글로 잇는다. */
  function begin(turn, messageId) {
    if (replyOf(turn, messageId)) return;
    turn.replies.push({ messageId, text: createReplyText() });
    turn.outcome = null;
    turn.state = 'running';
    push(turn);
  }

  function complete(turn, message, deliveryId) {
    begin(turn, message.id);
    replyOf(turn, message.id).text.complete(message.text);
    turn.deliveries.delete(deliveryId);
    turn.deliveries.delete(message.delivery_id);
    if (turn.replies.at(-1).messageId === message.id) {
      turn.activities = [];
      turn.outcome = OUTCOME[message.state] || 'done';
    }
    push(turn);
    settle(turn);
  }

  /** 남은 전달이 없으면 턴을 닫는다. 끼워 넣은 전달만 남았으면 따로 답이 시작되는지 잠깐 본다. */
  async function settle(turn) {
    const canClose = () => !closed && turn.holds === 0 && turn.outcome !== null && turns.includes(turn);
    if (!canClose()) return;
    if (!turn.deliveries.size) return finish(turn, turn.outcome);
    if ([...turn.deliveries.values()].includes(false)) return;
    const count = turn.replies.length;
    await sleep(STEER_GRACE_MS);
    if (canClose() && turn.replies.length === count) finish(turn, turn.outcome);
  }

  function finish(turn, state) {
    turn.state = state;
    turns = turns.filter((item) => item !== turn);
    push(turn);
    onWork();
  }

  // ---- 놓친 이벤트 ----

  /** 이벤트가 끊겼다 이어졌다. 진행 중인 턴을 최근 글과 맞춘다. */
  async function recover() {
    if (sending) missedWhileSending = true;
    for (let attempt = 0; attempt < RECOVER_ATTEMPTS; attempt += 1) {
      if (attempt > 0) await sleep(RECOVER_MS);
      if (closed) return;
      for (const turn of turns) for (const reply of turn.replies) reply.text.willFetch();
      const { ok, value } = await session.request(() => api.messages(topicId, { limit: RECENT_MESSAGES }));
      if (closed) return;
      if (ok) return apply(value.items.filter((item) => item.author_kind === 'agent' && item.author_profile === head));
    }
  }

  function apply(messages) {
    for (const message of messages) {
      const turn = turnOf(message.delivery_id, message.id);
      if (!turn) continue;
      if (message.state === 'streaming') {
        begin(turn, message.id);
        replyOf(turn, message.id).text.fetched(message.text);
        push(turn);
      } else {
        complete(turn, message, message.delivery_id);
      }
    }
    running.clear();
    isReplying = messages.some((item) => item.state === 'streaming');
    onWork();
  }

  // ---- 엔진으로 보내기 ----

  function push(turn) {
    if (closed) return;
    outbox.add(turn);
    flushTimer ??= timers.set(flush, FLUSH_MS);
  }

  function flush() {
    timers.clear(flushTimer);
    flushTimer = null;
    const ready = outbox;
    outbox = new Set();
    for (const turn of ready) {
      const update = {
        type: 'turn', id: turn.id, state: turn.state,
        text: turn.replies.map((item) => item.text.text()).filter(Boolean).join('\n\n'),
        activity: turn.state === 'running' ? turn.activities.at(-1)?.kind : undefined,
      };
      const last = turn.lastSent;
      if (last && last.state === update.state && last.text === update.text && last.activity === update.activity) continue;
      turn.lastSent = update;
      post(update);
    }
  }

  return {
    topicId,
    isWorking,
    handle,
    recover,
    /** @param {{prompt: string, context: string, route: 'fast'|'deep', action: 'new'|'replace'|'append'}} request @returns {Promise<{turnId: string}|{error: string}>} */
    async delegate({ prompt, context, route: way, action }) {
      const text = prompt.trim();
      return text ? inOrder(() => submit(text, voiceOf(way, context), action)) : refused('empty');
    },
    cancel: (turnId) => inOrder(async () => {
      if (!closed) await stop(turns.filter((turn) => turn.id === turnId));
    }),
    /** 통화가 끝났다. 진행 중인 답은 멈추지 않고(글로 남는다) 엔진에는 더 알리지 않는다. */
    close() {
      closed = true;
      timers.clear(flushTimer);
      flushTimer = null;
      outbox.clear();
    },
  };
}
