// 보내기 대기줄. 같은 글이 두 번 가지 않게 client_message_id를 끝까지 같은 값으로 쓴다(계약 6절 멱등).
import { RETRYABLE_KINDS, TIMING } from './contract.js';

const EXPIRED_SEND = Object.freeze({ kind: 'expired', code: 'expired_send' });

/** 카드 버튼으로 보낸 글(isOnce)은 다시 보내지 않는다. 그 사이 새 카드가 왔으면 보지 않은 답장을 승인하게 된다. */
export const canRetry = (item) => item.state === 'failed' && !item.isOnce && RETRYABLE_KINDS.includes(item.error?.kind);
/** 다시 보내지 않는 글인데 이미 대화에 와 있다. 더 할 일이 없다. */
const isArrived = (item) => item.isOnce && item.maybeDelivered && item.state === 'failed';

/** `onSent(대기 글, 서버의 글 id)`는 서버가 받았다고 답한 글마다 부른다. */
export function createOutbox({ api, store, session, onUnauthorized, onSent, newId, now }) {
  const running = new Map(); // 주제 id → 지금 보내고 있는 세션 세대. 주제마다 한 번에 하나만 보낸다.
  const autoRetried = new Set();
  let liveCount = 0;

  const isOld = (item) => now() - item.createdAt >= TIMING.resendWindowMs;
  const setSends = (change) => store.update((state) => ({ ...state, sends: change(state.sends) }));
  const patch = (matches, values) =>
    setSends((sends) => sends.map((item) => (matches(item) ? { ...item, ...values } : item)));

  /** 대기 글을 치운다. 서버가 받은 글이면 그 seq도 한 번에 적는다. 나누면 그 사이에 카드 버튼이 다시 켜진다. */
  function remove(id, topicId, seq) {
    autoRetried.delete(id);
    store.update((state) => ({
      ...state,
      sends: state.sends.filter((item) => item.id !== id),
      sentSeq: Number.isFinite(seq)
        ? { ...state.sentSeq, [topicId]: Math.max(state.sentSeq[topicId] ?? 0, seq) } : state.sentSeq,
    }));
  }

  function clearArrived() {
    for (const { id } of store.get().sends.filter(isArrived)) remove(id);
  }

  /** 한 주제의 'sending' 글을 보낸 순서대로 하나씩 보낸다. */
  async function drain(topicId) {
    const { epoch } = store.get();
    if (running.get(topicId) === epoch) return;
    running.set(topicId, epoch);
    try {
      while (store.get().epoch === epoch) {
        const item = store.get().sends.find((entry) => entry.topicId === topicId && (entry.state === 'sending' || canRetry(entry)));
        if (!item) return;
        if (isOld(item)) {
          patch((entry) => entry.id === item.id, { state: 'failed', error: EXPIRED_SEND });
          continue;
        }
        // 앞 글의 접수 여부가 모호하면 사용자가 그 글을 다시 보내거나 지울 때까지 뒤 글을 기다린다.
        if (item.state === 'failed') return;
        const liveBefore = liveCount;
        let result;
        try {
          result = await api.send(topicId, {
            text: item.text, to: item.to, clientMessageId: item.id, attachments: item.attachments.map((file) => file.id), mode: item.mode,
            ...(item.customerCardId != null && { customerCardId: item.customerCardId }),
          });
        } catch (failure) {
          if (store.get().epoch !== epoch) return;
          const error = failure?.kind ? { kind: failure.kind, code: failure.code ?? null } : { kind: 'network', code: null };
          if (!RETRYABLE_KINDS.includes(error.kind)) {
            patch((entry) => entry.id === item.id, { state: 'failed', error });
            continue;
          }
          // 기다리는 사이 연결이 이미 돌아왔으면 다음 onLive가 오지 않을 수 있어 지금 자동 재시도를 쓴다.
          if (!item.isOnce && error.kind !== 'unauthorized' && liveCount !== liveBefore && !autoRetried.has(item.id)) {
            autoRetried.add(item.id);
            continue;
          }
          // 뒤에 기다리던 글을 먼저 보내면 순서가 뒤집히므로 함께 멈춘다.
          patch((entry) => entry.topicId === topicId && entry.state === 'sending', { state: 'failed', error });
          clearArrived();
          if (error.kind === 'unauthorized') onUnauthorized();
          return;
        }
        // 보낸 글은 스트림이 대화에 넣는다. 여기서 합치면 최신 페이지와의 빈틈을 알 수 없다.
        if (store.get().epoch !== epoch) return;
        remove(item.id, topicId, result?.message?.seq);
        onSent(item, result.message.id);
        session.noteDeliveries(result.deliveries);
      }
    } finally {
      if (running.get(topicId) === epoch) running.delete(topicId);
    }
  }

  return {
    /**
     * `attachments`는 이미 올린 첨부. `mode`가 'steer'면 쓰고 있는 답에 끼워 넣고, 'queue'면 그 답 뒤에 간다.
     * `offers`는 입력칸에서 보낼 때 화면에 있던 푸시 승인 기록이다. 다시 보내도 처음 보낼 때의 것이다.
     * `id`는 다시 눌러도 같은 글이어야 할 때(카드 버튼)만 준다. 같은 id가 대기줄에 남아 있으면 아무것도 하지 않는다.
     * 그런 글은 실패해도 다시 보내지 않는다. 지우고, 카드가 아직 마지막 글일 때 버튼을 다시 누른다.
     */
    send(topicId, { text, to, attachments = [], mode = 'queue', offers = [], id = null, customerCardId }) {
      if (id !== null && store.get().sends.some((entry) => entry.id === id)) return;
      const item = {
        id: id ?? newId(), topicId, text, to: [...(to || [])], attachments: [...attachments], mode, offers, isOnce: id !== null,
        state: 'sending', maybeDelivered: false, error: null, createdAt: now(),
        ...(customerCardId != null && { customerCardId }),
      };
      setSends((sends) => [...sends, item]);
      drain(topicId);
    },

    retry(id) {
      const item = store.get().sends.find((entry) => entry.id === id);
      if (!item || !canRetry(item)) return;
      patch((entry) => entry.id === id, { state: 'sending', error: null });
      drain(item.topicId);
    },

    /** 화면에서만 치운다. 이미 서버에 닿은 글을 취소하지 않는다. */
    discard(id) {
      const item = store.get().sends.find((item) => item.id === id && item.state === 'failed');
      if (!item) return;
      remove(id);
      drain(item.topicId);
    },

    onLive() {
      liveCount += 1;
      clearArrived();
      const waiting = store.get().sends.filter((item) => canRetry(item) && !autoRetried.has(item.id));
      if (!waiting.length) return;
      for (const item of waiting) autoRetried.add(item.id);
      patch((entry) => waiting.includes(entry), { state: 'sending', error: null });
      for (const topicId of new Set(waiting.map((item) => item.topicId))) drain(topicId);
    },
  };
}
