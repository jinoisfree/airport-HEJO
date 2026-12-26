// 헤드가 보낼 문자의 확인 카드(계약 5절 SmsCard)의 판정. DOM과 store를 모른다.

const STATE_TEXT = Object.freeze({
  sending: '보내는 중', sent: '보냄', denied: '취소함', expired: '시간이 지나 취소됨', stale: '새 카드로 바뀜', failed: '보내지 못함',
  unconfirmed: '보냈는지 확인하지 못함. 메시지 앱에서 확인해 주세요',
});

/** 앞으로 상태가 바뀔 카드가 있는 가장 앞 글의 순번. 없으면 Infinity. */
export function openSmsSeq(items) {
  return items.find((message) => message.sms_cards?.some(({ state }) => state === 'waiting' || state === 'sending'))?.seq ?? Infinity;
}

/**
 * 카드에 보일 글. 기다리는 카드에는 상태 글 대신 단추가 있고, 모르는 상태는 둘 다 없다.
 * @param {'send'|'deny'|undefined} answer 이 화면에서 눌러 결과를 기다리는 단추. 취소는 '보내는 중'으로 읽히지 않게 글을 바꾸지 않는다
 * @returns {{handle: string|null, status: string, canAnswer: boolean}} 이름이 번호와 같으면 handle이 null이다
 */
export function smsView({ name, handle, state }, answer) {
  const shown = answer === 'send' ? 'sending' : state;
  return {
    handle: handle === name ? null : handle,
    status: Object.hasOwn(STATE_TEXT, shown) ? STATE_TEXT[shown] : '',
    canAnswer: state === 'waiting',
  };
}
