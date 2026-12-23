// 보내기 대기줄. 같은 글이 두 번 가지 않게 client_message_id를 끝까지 같은 값으로 쓴다(계약 6절 멱등).
import { RETRYABLE_KINDS, TIMING } from './contract.js';

const EXPIRED_SEND = Object.freeze({ kind: 'expired', code: 'expired_send' });

const canRetry = (item) => item.state === 'failed' && RETRYABLE_KINDS.includes(item.error?.kind);

export function createOutbox({ api, store, session, onUnauthorized, newId, now }) {
  const running = new Map(); // 주제 id → 지금 보내고 있는 세션 세대. 주제마다 한 번에 하나만 보낸다.
  const autoRetried = new Set();
  let liveCount = 0;

  const isOld = (item) => now() - item.createdAt >= TIMING.resendWindowMs;
  const setSends = (change) => store.update((state) => ({ ...state, sends: change(state.sends) }));
  const patch = (matches, values) =>
    setSends((sends) => sends.map((item) => (matches(item) ? { ...item, ...values } : item)));

  function remove(id) {
    autoRetried.delete(id);
    setSends((sends) => sends.filter((item) => item.id !== id));
  }

  /** 한 주제의 'sending' 글을 보낸 순서대로 하나씩 보낸다. */
  async function drain(topicId) {
    const { epoch } = store.get();
    if (running.get(topicId) === epoch) return;
    running.set(topicId, epoch);
    try {
      while (store.get().epoch === epoch) {
        const item = store.get().sends.find((entry) => entry.topicId === topicId && entry.state === 'sending');
        if (!item) return;
        if (isOld(item)) {
          patch((entry) => entry.id === item.id, { state: 'failed', error: EXPIRED_SEND });
          continue;
        }
        const liveBefore = liveCount;
        let result;
        try {
          result = await api.send(topicId, {
            text: item.text, to: item.to, clientMessageId: item.id, attachments: item.attachments.map((file) => file.id), mode: item.mode,
          });
        } catch (failure) {
          if (store.get().epoch !== epoch) return;
          const error = failure?.kind ? { kind: failure.kind, code: failure.code ?? null } : { kind: 'network', code: null };
          if (!RETRYABLE_KINDS.includes(error.kind)) {
            patch((entry) => entry.id === item.id, { state: 'failed', error });
            continue;
          }
          // 기다리는 사이 연결이 이미 돌아왔으면 다음 onLive가 오지 않을 수 있어 지금 자동 재시도를 쓴다.
          if (error.kind !== 'unauthorized' && liveCount !== liveBefore && !autoRetried.has(item.id)) {
            autoRetried.add(item.id);
            continue;
          }
          // 뒤에 기다리던 글을 먼저 보내면 순서가 뒤집히므로 함께 멈춘다.
          patch((entry) => entry.topicId === topicId && entry.state === 'sending', { state: 'failed', error });
          if (error.kind === 'unauthorized') onUnauthorized();
          return;
        }
        // 보낸 글은 스트림이 대화에 넣는다. 여기서 합치면 최신 페이지와의 빈틈을 알 수 없다.
        if (store.get().epoch !== epoch) return;
        remove(item.id);
        session.noteDeliveries(result.deliveries);
      }
    } finally {
      if (running.get(topicId) === epoch) running.delete(topicId);
    }
  }

  return {
    /** `attachments`는 이미 올린 첨부. `mode`가 'steer'면 쓰고 있는 답에 끼워 넣고, 'queue'면 그 답 뒤에 간다. */
    send(topicId, { text, to, attachments = [], mode = 'queue' }) {
      const item = {
        id: newId(), topicId, text, to: [...(to || [])], attachments: [...attachments], mode,
        state: 'sending', maybeDelivered: false, error: null, createdAt: now(),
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
      if (store.get().sends.some((item) => item.id === id && item.state === 'failed')) remove(id);
    },

    onLive() {
      liveCount += 1;
      const waiting = store.get().sends.filter((item) => canRetry(item) && !autoRetried.has(item.id));
      if (!waiting.length) return;
      for (const item of waiting) autoRetried.add(item.id);
      patch((entry) => waiting.includes(entry), { state: 'sending', error: null });
      for (const topicId of new Set(waiting.map((item) => item.topicId))) drain(topicId);
    },
  };
}
