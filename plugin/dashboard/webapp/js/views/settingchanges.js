// 헤드의 답 아래에 붙는 바뀐 설정 줄과 확인 카드. 묶기와 문구는 settingchanges.js, 보내기와 결과는 session이 맡는다.
import { errorText } from '../contract.js';
import { h, icon } from '../dom.js';
import { groupChanges, lineOf, nameOfChange, planOf, valuesOfChange } from '../settingchanges.js';

const NONE = Object.freeze([]);

/** @returns {{node: HTMLElement, update: (message: object, answers: object) => void}} answers는 state.settingAnswers */
export function createSettingChanges({ store, session, ui }) {
  const lines = h('div', { class: 'change-list' });
  const cards = h('div', { class: 'change-list' });
  const node = h('div', { class: 'change', hidden: true }, lines, cards);
  const drawLines = keyed(lines, (change) => createLine(change, () => tell(session.undoSetting(message, change.id))));
  const drawCards = keyed(cards, (card) => createCard(card, {
    onSkip: (id, isSkipped) => session.skipSetting(card.id, id, isSkipped),
    onDeny: () => tell(session.answerSettingCard(message, card.id, { action: 'deny' })),
    // 체크는 누른 순간의 것이어야 한다. 다시 그리기는 한 프레임 늦다.
    onApply: () => tell(session.answerSettingCard(message, card.id, {
      action: 'apply', only: planOf(card.rows, store.get().settingAnswers[card.id]?.skipped ?? NONE).only,
    })),
  }));
  let message = null;

  async function tell(sending) {
    const { error } = await sending;
    if (error) ui.toast(errorText(error), { tone: 'error' });
  }

  return {
    node,
    update(next, answers) {
      message = next;
      // 쓰는 중인 답에는 줄이 더 붙을 수 있다. 다 쓴 뒤에 한 번에 보인다.
      const groups = groupChanges(next.state === 'streaming' ? NONE : next.setting_changes ?? NONE);
      node.hidden = !groups.lines.length && !groups.cards.length;
      drawLines(groups.lines, answers);
      drawCards(groups.cards, answers);
    },
  };
}

/** 내용이 그대로인 칸은 노드를 그대로 두고 답하는 상태만 바꾼다. 다시 만들면 누르던 체크의 초점이 끊긴다. */
export function keyed(container, create) {
  let views = new Map();
  return (items, answers) => {
    const next = new Map(items.map((item) => {
      const key = JSON.stringify(item);
      return [item.id, views.get(item.id)?.key === key ? views.get(item.id) : { key, ...create(item) }];
    }));
    const isSame = next.size === views.size && [...next].every(([id, view]) => views.get(id) === view);
    views = next;
    if (!isSame) container.replaceChildren(...[...next.values()].map(({ node }) => node));
    for (const [id, { update }] of next) update(answers[id]);
  };
}

function createLine(change, onUndo) {
  const { note, canUndo } = lineOf(change);
  const name = nameOfChange(change);
  const state = h('span', { class: 'change-state', testid: 'change-state' });
  const undo = canUndo && h('button', {
    class: 'chatrow-again press tap', type: 'button', testid: 'change-undo', 'aria-label': `${name} 되돌리기`, on: { click: onUndo },
  }, icon('undo'), '되돌리기');
  const node = h('div', { class: undo ? 'change-line change-line-undo' : 'change-line', testid: 'change-line', data: { changeId: change.id, state: change.state } },
    h('span', { class: 'change-name' }, name), h('span', { class: 'change-values' }, valuesOfChange(change)), state, undo,
    note && h('p', { class: 'change-note' }, note));
  return {
    node,
    update(answer) {
      state.textContent = lineOf(change, answer).text;
      if (undo) undo.disabled = Boolean(answer?.sending);
    },
  };
}

function createCard({ id, rows }, { onSkip, onDeny, onApply }) {
  const progress = h('p', { class: 'approval-note', role: 'status' });
  const picks = rows.map((row) => {
    const box = h('input', {
      class: 'change-check', type: 'checkbox', testid: 'change-check', data: { changeId: row.id }, on: { change: () => onSkip(row.id, !box.checked) },
    });
    const node = h('label', { class: 'change-pick' }, box, h('span', { class: 'change-text' },
      h('span', { class: 'change-name' }, nameOfChange(row)), h('span', { class: 'change-values' }, valuesOfChange(row)),
      row.note && h('span', { class: 'change-note' }, row.note), row.mac_only && h('span', { class: 'change-mac' }, '맥 앱에서 눌러 주세요')));
    return { row, box, node };
  });
  const apply = h('button', { class: 'approval-btn approval-primary press tap', type: 'button', testid: 'change-apply', on: { click: onApply } });
  const deny = h('button', { class: 'approval-btn approval-danger press tap', type: 'button', testid: 'change-deny', on: { click: onDeny } }, '취소');
  const node = h('section', { class: 'change-card', role: 'group', 'aria-label': '설정 확인 카드', testid: 'change-card', data: { cardId: id } },
    h('div', { class: 'approval-head' }, h('p', { class: 'approval-label' }, 'CLEARANCE REQUEST · 설정'), progress),
    h('p', { class: 'approval-title' }, '이 설정을 바꿀까요?'), picks.map((pick) => pick.node), h('div', { class: 'approval-row' }, apply, deny));
  return {
    node,
    update(answer) {
      const skipped = answer?.skipped ?? NONE;
      const isSending = Boolean(answer?.sending);
      const { label, canApply } = planOf(rows, skipped);
      for (const { row, box } of picks) {
        box.checked = !row.mac_only && !skipped.includes(row.id);
        box.disabled = isSending || Boolean(row.mac_only);
      }
      apply.hidden = label === null;
      apply.textContent = label ?? '';
      apply.disabled = isSending || !canApply;
      deny.disabled = isSending;
      progress.textContent = isSending ? '보내는 중…' : '';
      node.setAttribute('aria-busy', String(isSending));
    },
  };
}
