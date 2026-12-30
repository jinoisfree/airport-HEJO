// 설정·고객 카드와 독립적인 단일 선택. 서버가 준 선택지 중 하나만 보낸다.
const NONE = Object.freeze([]);
const text = (value) => typeof value === 'string' && value.trim().length > 0;

export function choiceCards(message) {
  if (message?.author_kind !== 'agent' || message.state !== 'completed' || !Array.isArray(message.choice_cards)) return NONE;
  return message.choice_cards.filter((card) => text(card?.id) && text(card.question));
}

/** 모르는 상태나 불완전한 목록은 읽기만 한다. 기한은 서버 시각으로 판정한다. */
export function optionsFor({ state, selected_id: selected, options }) {
  if (state !== 'waiting' || selected != null || !Array.isArray(options) || !options.length || options.length > 5) return NONE;
  if (options.length === 1 && options[0]?.id !== 'close') return NONE;
  const ids = new Set();
  const labels = new Set();
  for (const option of options) {
    if (!text(option?.id) || !/^[a-z][a-z0-9_]{0,31}$/.test(option.id) || !text(option.label)
        || ids.has(option.id) || labels.has(option.label)) return NONE;
    ids.add(option.id);
    labels.add(option.label);
  }
  return options;
}

export function openChoiceSeq(items) {
  return items.find((item) => choiceCards(item).some(({ state }) => state === 'waiting'))?.seq ?? Infinity;
}
