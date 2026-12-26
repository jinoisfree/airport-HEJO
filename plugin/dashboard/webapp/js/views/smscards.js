// 헤드의 답 아래에 붙는 문자 확인 카드. 문구는 smscards.js, 보내기와 결과는 session이 맡는다.
import { errorText } from '../contract.js';
import { h } from '../dom.js';
import { smsView } from '../smscards.js';
import { keyed } from './settingchanges.js';

const NONE = Object.freeze([]);

/** @returns {{node: HTMLElement, update: (message: object, answers: object) => void}} answers는 state.smsAnswers */
export function createSmsCards({ session, ui }) {
  const node = h('div', { class: 'sms', hidden: true });
  const draw = keyed(node, (card) => createCard(card, async (action) => {
    const { error } = await session.answerSmsCard(message, card.id, action);
    if (error) ui.toast(errorText(error), { tone: 'error' });
  }));
  let message = null;

  return {
    node,
    update(next, answers) {
      message = next;
      // 쓰는 중인 답에는 카드가 더 붙거나 새 카드로 바뀔 수 있다. 다 쓴 뒤에 한 번에 보인다.
      const cards = next.state === 'streaming' ? NONE : next.sms_cards ?? NONE;
      node.hidden = !cards.length;
      draw(cards, answers);
    },
  };
}

function createCard(card, onAnswer) {
  const { handle, canAnswer } = smsView(card);
  const status = h('p', { class: 'sms-state', role: 'status', testid: 'sms-state' });
  const send = h('button', { class: 'approval-btn approval-primary press tap', type: 'button', testid: 'sms-send', on: { click: () => onAnswer('send') } }, '보내기');
  const deny = h('button', { class: 'approval-btn approval-danger press tap', type: 'button', testid: 'sms-deny', on: { click: () => onAnswer('deny') } }, '취소');
  const node = h('section', { class: 'sms-card', role: 'group', 'aria-label': '문자 확인 카드', testid: 'sms-card', data: { cardId: card.id, state: card.state } },
    h('div', { class: 'approval-head' }, h('p', { class: 'approval-label' }, 'CLEARANCE REQUEST · 문자')),
    h('p', { class: 'sms-to' }, h('span', { class: 'sms-name' }, card.name), handle && h('span', { class: 'sms-handle' }, handle)),
    h('p', { class: 'sms-text' }, card.text), card.note && h('p', { class: 'sms-note' }, card.note), status,
    canAnswer && h('div', { class: 'approval-row' }, send, deny));
  return {
    node,
    update(answer) {
      const isBusy = Boolean(answer);
      status.textContent = smsView(card, answer).status;
      send.disabled = isBusy;
      deny.disabled = isBusy;
      node.setAttribute('aria-busy', String(isBusy));
    },
  };
}
