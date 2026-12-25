// 헤드가 바꾼 설정(계약 5절 SettingChange)의 판정. DOM과 store를 모른다.

const STATE_TEXT = Object.freeze({
  applied: '바꿈', sent: '맥 앱에 보냈어요', denied: '취소함', expired: '시간이 지나 취소됨', stale: '그 사이 값이 바뀌어 적용하지 않음',
  failed: '바꾸지 못함', unconfirmed: '결과를 확인하지 못함', undone: '되돌림',
});
const UNDO_SENT = '되돌리기를 맥 앱에 보냈어요';
/** 바뀐 것이 없는 상태. 카드에 적은 주의(지우면 되돌릴 수 없음 등)를 끝난 줄에 남기면 바꾼 것처럼 읽힌다. */
const UNTOUCHED = Object.freeze(['denied', 'expired', 'stale', 'undone']);

/** 맥 앱에 되돌리기를 보냈다. 맥이 알릴 때까지 서버는 applied로 준다(계약 6절). */
const isUndoSent = ({ area, state, can_undo: canUndo }, answer) => Boolean(answer?.undoSent) && area === 'app' && state === 'applied' && !canUndo;

/** 앞으로 상태가 바뀔 줄이 있는 가장 앞 글의 순번. 없으면 Infinity. @param {object} answers state.settingAnswers */
export function openSettingSeq(items, answers) {
  const isOpen = (change) => change.state === 'waiting' || change.state === 'sent' || isUndoSent(change, answers[change.id]);
  return items.find((message) => message.setting_changes?.some(isOpen))?.seq ?? Infinity;
}

/** 한 답의 변경을 끝난 줄과 기다리는 카드로 나눈다. 같은 card_id의 기다리는 줄이 카드 하나다. */
export function groupChanges(changes) {
  const lines = [];
  const cards = new Map();
  for (const change of changes) {
    const { state, card_id: cardId } = change;
    if (state === 'waiting' && cardId) cards.set(cardId, [...(cards.get(cardId) ?? []), change]);
    else lines.push(change);
  }
  return { lines, cards: [...cards].map(([id, rows]) => ({ id, rows })) };
}

export const nameOfChange = ({ label, target_label: target }) => (target ? `${label} (${target})` : label);
export const valuesOfChange = ({ before_label: before, after_label: after }) => [before, after].filter(Boolean).join(' → ');

/** 끝난 줄의 상태 글, 덧붙일 말, 되돌리기. 모르는 상태는 글도 단추도 없다. */
export function lineOf(change, answer) {
  const isKnown = Object.hasOwn(STATE_TEXT, change.state);
  return {
    text: isUndoSent(change, answer) ? UNDO_SENT : isKnown ? STATE_TEXT[change.state] : '',
    note: UNTOUCHED.includes(change.state) ? null : change.note ?? null,
    canUndo: isKnown && Boolean(change.can_undo),
  };
}

/**
 * 카드의 바꾸기 단추와 그때 보낼 `only`. 언제나 화면에 보인 줄만 적어, 그 사이 더해진 줄이 보지 않은 채 바뀌지 않게 한다.
 * 맥 앱에서만 하는 줄은 여기서 적용되지 않는다. 빼면 서버가 취소하므로 함께 적어 기다리게 둔다(계약 6절).
 * @param {string[]} skipped 체크를 끈 줄의 id
 * @returns {{label: string|null, canApply: boolean, only: string[]}} 여기서 바꿀 줄이 없으면 label이 null이다
 */
export function planOf(rows, skipped) {
  const mine = rows.filter((row) => !row.mac_only);
  const picked = mine.filter(({ id }) => !skipped.includes(id));
  let label = null;
  if (mine.length === 1) label = '바꾸기';
  else if (mine.length) label = picked.length === mine.length ? '모두 바꾸기' : '고른 것만 바꾸기';
  return { label, canApply: picked.length > 0, only: rows.filter((row) => row.mac_only || picked.includes(row)).map(({ id }) => id) };
}
