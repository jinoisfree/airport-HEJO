// 헤드에게 말로 지시한 푸시를 이 기기의 Face ID로 확인한다(계약 1.13절 11번, 6절 말로 한 푸시).
// 보낸 글, 그때의 승인 기록, 등록 값은 화면 메모리에만 있다. 로그아웃하거나 페이지를 닫으면 사라지고 그 뒤의 요청은 다루지 않는다.
import { LIMITS, errorText } from './contract.js';
import { createKey, isPasskeyAddress, keysAt, signPush } from './passkey.js';

/** 확인 창을 띄우기 전에 받은 번호를 누른 뒤에도 쓰는 시간. 번호는 60초짜리라 Face ID를 받고 보낼 시간을 남긴다. */
const FRESH_MS = 20000;

const NOT_SIGNED = '푸시하지 않았어요. 하려면 헤드에게 다시 말해 주세요.';
const NO_KEY = '이 아이폰은 아직 푸시를 허용하지 않았어요. 대화 목록 아래의 계정에서 ‘이 아이폰에서 푸시 허용’을 누른 뒤 헤드에게 다시 말해 주세요.';
const SENT = '푸시를 요청했어요. 결과는 헤드 대화에 나와요.';
const UNKNOWN = '푸시 결과를 아직 몰라요. 다시 보내지 않았으니 헤드 대화의 안내를 확인해 주세요.';
/** 서버가 푸시하지 않았다고 답한 까닭. 코드가 없으면 종류로 찾는다. */
const REFUSED = Object.freeze({
  forbidden: '서버가 이 아이폰의 확인을 받아들이지 않아 푸시하지 않았어요. 헤드에게 다시 말해 주세요.',
  conflict: '그 사이 내용이 바뀌었거나 이미 처리돼 푸시하지 않았어요. 헤드 대화를 확인해 주세요.',
  studio_unavailable: 'AI 개발실에 연결하지 못해 푸시하지 않았어요. 잠시 뒤 헤드에게 다시 말해 주세요.',
});
const MAKING = Object.freeze({
  InvalidStateError: '이 아이폰은 이미 허용돼 있어요.',
  NotAllowedError: 'Face ID 확인을 마치지 않아 열쇠를 만들지 않았어요.',
});

function refusal(error) {
  const known = REFUSED[error.code] ?? REFUSED[error.kind];
  return known ?? (['network', 'server'].includes(error.kind) ? UNKNOWN : errorText(error));
}

/** 확인 창에 보일 내용. 제목의 줄바꿈이 아래 줄처럼 보이지 않게 한 줄로 편다. */
const question = ({ flight, title, commit, branch }) => ({
  title: '이 개발을 푸시할까요?',
  body: [
    [flight, title.replace(/\s+/g, ' ')].filter(Boolean).join(' · '),
    `커밋 ${commit.slice(0, 7)} · 브랜치 ${branch}`,
    '', '푸시만 합니다. 릴리스는 하지 않습니다.',
  ].join('\n'),
  action: '푸시',
});

export function createSigning({ api, store, session, ui, window, random, now }) {
  const sent = new Map(); // 글 id → 그 글로 서명할 수 있는 것 [{messageId, topicId, record}]. 먼저 보낸 글이 앞이다
  let isBusy = false;     // 요청 하나를 다루는 중이다
  let asked = null;       // 확인 창에 보이는 것

  const patch = (values) => store.update((state) => ({ ...state, signing: { ...state.signing, ...values } }));
  const fail = (text) => ui.toast(text, { tone: 'error' });

  /** 한 번짜리 번호를 받는다. 함께 온 기기 목록으로 이 주소의 열쇠도 새로 적는다. */
  async function issue() {
    const at = now();
    const result = await session.request(() => api.studioConsent());
    if (result.ok && !result.stale) patch({ keys: keysAt(result.value.devices, window.location.origin) });
    return { ...result, at };
  }

  // ---- 이 아이폰에서 푸시 허용 ----

  async function refresh() {
    if (!isPasskeyAddress(window.location)) return;
    patch({ error: null });
    const { ok, stale, error } = await issue();
    if (!ok && !stale) patch({ error: errorText(error) });
  }

  /** 사파리는 누른 그 순간에 시작한 것만 허락하므로 아무것도 기다리지 않고 Face ID를 부른다. */
  async function allow() {
    const { epoch, signing: { keys, making } } = store.get();
    if (making) return;
    patch({ making: true, error: null });
    const result = await createKey(window, { keys, random }).then(
      (value) => ({ value }), (error) => ({ error: MAKING[error.name] ?? '열쇠를 만들지 못했어요. 다시 눌러 주세요.' }));
    if (store.get().epoch === epoch) patch({ making: false, ...result });
  }

  // ---- 보낸 글 ----

  /** 입력칸에서 보낸 글. 보여 준 승인이 없던 글(새 대화의 첫 글도 그렇다)은 서명할 것이 없어 적지 않는다. */
  function remember({ topicId, offers }, messageId) {
    const records = offers.filter(({ kind }) => kind === 'push');
    if (!records.length || sent.has(messageId)) return;
    sent.set(messageId, records.map((record) => ({ messageId, topicId, record })));
    if (sent.size > LIMITS.signable) sent.delete(sent.keys().next().value);
  }

  // ---- 서명 요청 ----

  const isWaiting = ({ messageId, topicId, record }) => {
    const request = session.topicOf(topicId)?.sign_request;
    return request?.message_id === messageId && request.approval_id === record.approval_id;
  };

  /**
   * 상태가 바뀔 때마다 본다. 요청을 이벤트로 받았든 주제를 다시 읽어 알았든 길이 하나다. 다른 주제를 보고 있어도 묻는다.
   * 다른 확인 창이 떠 있으면 닫힌 뒤에 묻는다. 창이 손가락 밑에서 바뀌면 다른 것을 누르게 된다.
   */
  function check() {
    // 시간이 지났거나 다른 곳에서 끝난 요청이다. 까닭은 헤드 대화의 안내 글이 알린다.
    if (asked && !isWaiting(asked)) ui.answer(false);
    const { phase, expired, confirm } = store.get();
    if (isBusy || phase !== 'ready' || expired || confirm) return;
    const request = [...sent.values()].flat().find(isWaiting);
    if (!request) return;
    isBusy = true;
    handle(request).finally(() => {
      isBusy = false;
      check();
    });
  }

  async function handle(request) {
    const { messageId, record } = request;
    const { epoch } = store.get();
    const isOver = () => store.get().epoch !== epoch;
    // 번호는 창을 띄우기 전에 받는다. 열쇠가 있는지 먼저 알아야 하고, 누른 순간 기다림 없이 Face ID를 부를 수 있다.
    let number = await issue();
    if (number.stale || store.get().expired || store.get().confirm || !isWaiting(request)) return;
    sent.set(messageId, []); // 같은 요청은 한 번만 다룬다. 글은 남겨 늦게 온 응답이 다시 적지 않게 한다.
    if (!number.ok) return fail(errorText(number.error));
    if (!store.get().signing.keys.length) return fail(NO_KEY);

    asked = request;
    const isAllowed = await ui.confirm(question(record));
    asked = null;
    if (isOver() || !isWaiting(request)) return;
    // 답하기 전에 다른 확인 창이 대신 떴다(지워진 주제에 쓰던 글). 취소가 아니므로 그 창이 닫히면 다시 묻는다.
    if (!isAllowed && store.get().confirm) return void sent.set(messageId, [request]);
    if (!isAllowed) return ui.toast(NOT_SIGNED);
    if (now() - number.at > FRESH_MS) number = await issue();
    if (number.stale) return;
    if (!number.ok) return fail(errorText(number.error));

    let consent;
    try {
      consent = await signPush(window, { record, messageId, number: number.value });
    } catch {
      if (!isOver()) ui.toast(NOT_SIGNED);
      return;
    }
    if (isOver()) return;
    const { ok, stale, error } = await session.request(() => api.approvePush({ approval_id: record.approval_id, consent, message_id: messageId }));
    if (stale) return;
    if (ok) ui.toast(SENT);
    else fail(refusal(error));
  }

  store.subscribe(check);
  session.onForget(() => sent.clear());
  // 보내기의 응답을 잃어도 이벤트의 client_message_id로 자기 글을 안다. 본문이 같다는 것만으로는 다른 기기의 글일 수 있다.
  session.onEvent(({ type, data }) => {
    const send = type === 'message.created' && store.get().sends.find((item) => item.id === data.client_message_id);
    if (send) remember(send, data.message.id);
  });

  return { remember, refresh, allow };
}
