// 직원이 올린 단일 선택. 질문·요약·선택지는 링크나 마크다운으로 풀지 않는다.
import { choiceCards, optionsFor } from '../choicecards.js';
import { errorText } from '../contract.js';
import { h, shortTime } from '../dom.js';
import { keyed } from './settingchanges.js';

export function createChoiceCards({ session, ui }) {
  const node = h('div', { class: 'choice-cards', hidden: true });
  let message;
  const draw = keyed(node, (card) => createCard(card, async (id) => {
    const { error } = await session.answerChoiceCard(message, card.id, id);
    if (error) ui.toast(errorText(error), { tone: 'error' });
  }));
  return {
    node,
    update(next, answers) {
      message = next;
      const cards = choiceCards(message);
      node.hidden = !cards.length;
      draw(cards, answers);
    },
  };
}

function stateText(card, canAnswer, answer) {
  if (card.state === 'answered') {
    const selected = Array.isArray(card.options) && card.options.find((option) => option?.id === card.selected_id);
    return ['선택함', selected?.label, shortTime(card.resolved_at)].filter(Boolean).join(' · ');
  }
  if (card.state === 'expired') return '기한이 지났거나 연결이 바뀌어 닫혔어요';
  if (card.state === 'stale') return '새 카드로 바뀌었어요';
  if (!canAnswer) return '선택할 수 없는 카드예요';
  if (answer === 'sending') return '선택을 보내는 중';
  if (answer === 'checking') return '선택 결과를 확인해야 해요. 대화를 다시 불러오세요.';
  const until = shortTime(card.expires_at);
  return until ? `${until}까지 선택` : '하나를 선택하세요';
}

function createCard(card, onAnswer) {
  const status = h('p', { class: 'choice-state', role: 'status', testid: 'choice-state' });
  const buttons = optionsFor(card).map(({ id, label }) => h('button', {
    class: 'approval-btn press', type: 'button', testid: 'choice-option', data: { optionId: id }, on: { click: () => onAnswer(id) },
  }, label));
  const summary = [card.summary, shortTime(card.created_at)].filter(Boolean).join(' · ');
  const node = h('section', {
    class: 'choice-card', role: 'group', 'aria-label': card.question, testid: 'choice-card', data: { cardId: card.id, state: card.state },
  }, h('p', { class: 'card-heading' }, card.question), summary && h('p', { class: 'choice-summary' }, summary), status, buttons);
  return {
    node,
    update(answer) {
      status.textContent = stateText(card, buttons.length > 0, answer);
      for (const button of buttons) button.disabled = Boolean(answer);
      node.setAttribute('aria-busy', String(answer === 'sending'));
    },
  };
}
