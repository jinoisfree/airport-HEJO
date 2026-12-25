// 고객 채널 카드와 버튼 줄, 인스타그램 답장 미리보기 창. 모양과 문구는 맥 CustomerCardViews·InstagramReplyPreview와 같다.
import { instagramReplyText, layoutOf, needsFolding, summaryOf } from '../customercard.js';
import { h, icon } from '../dom.js';

/**
 * @param {{onPress: (label: string) => void, onReply: (text: string) => void}} actions 카드 버튼과 'DM 미리보기'를 누르면 부른다
 * @returns {{body: HTMLElement, actions: HTMLElement, update: (view: {card: object|null, buttons: {visible: boolean, enabled: boolean, labels: string[]}|null, isInstagram: boolean}) => void}}
 *   그릴 수 없는 카드면 body를 감춘다. 그때 글을 대신 보이는 것은 부르는 쪽이다.
 */
export function createCard({ onPress, onReply }) {
  const content = h('div', { class: 'card-content' });
  const fold = h('button', { class: 'card-fold press tap', type: 'button', testid: 'card-fold', on: { click: () => { isOpen = !isOpen; drawFold(); } } });
  const reply = h('button', {
    class: 'card-reply press tap', type: 'button', testid: 'card-reply', 'aria-label': '인스타그램 DM 답장 미리보기', on: { click: () => onReply(replyText) },
  }, icon('mobile'), 'DM 미리보기');
  const body = h('div', { class: 'card-box', role: 'group', hidden: true }, content, fold, reply);
  const actions = h('div', { class: 'card-actions', hidden: true });
  let shown = null;        // 마지막으로 받은 카드
  let drawnSections = '';
  let drawnLabels = '';
  let isLong = false;
  let isOpen = false;      // 카드가 다시 와도 펼친 채로 둔다
  let replyText = null;

  function drawFold() {
    fold.hidden = !isLong;
    content.classList.toggle('card-folded', isLong && !isOpen);
    fold.setAttribute('aria-expanded', String(isOpen));
    fold.setAttribute('aria-label', isOpen ? '고객 카드 접기' : '고객 카드 더 보기');
    fold.replaceChildren(isOpen ? '접기' : '더 보기', isOpen ? icon('chevron-up') : icon('chevron-down'));
  }

  function drawCard(card) {
    const layout = layoutOf(card);
    body.hidden = !layout;
    replyText = layout && instagramReplyText(card);
    const sections = JSON.stringify(layout?.sections ?? []);
    if (sections === drawnSections) return;
    drawnSections = sections;
    body.setAttribute('aria-label', summaryOf(card));
    content.replaceChildren(...(layout?.sections ?? []).map(sectionNode));
    isLong = needsFolding(card);
    drawFold();
  }

  function drawButtons({ visible, enabled, labels }) {
    actions.hidden = !visible;
    const next = JSON.stringify(labels);
    if (next !== drawnLabels) {
      drawnLabels = next;
      actions.replaceChildren(...labels.map((label) => h('button', {
        class: 'card-next press tap', type: 'button', testid: 'card-next', 'aria-label': `고객 카드 버튼 ${label}`, on: { click: () => onPress(label) },
      }, label)));
    }
    for (const button of actions.childNodes) button.disabled = !enabled;
  }

  return {
    body, actions,
    update({ card, buttons, isInstagram }) {
      if (card !== shown) drawCard(card);
      shown = card;
      reply.hidden = !isInstagram || replyText === null;
      drawButtons(buttons ?? { visible: false, enabled: false, labels: [] });
    },
  };
}

function sectionNode({ isRow, items }) {
  return h('div', { class: isRow ? 'card-row' : 'card-column' }, items.map(({ kind, role, text, tone }) => {
    if (kind === 'divider') return h('div', { class: 'card-divider' });
    const look = kind === 'badge' ? 'card-badge' : `card-${role}`;
    return h('div', { class: tone ? `${look} card-tone-${tone}` : look }, text);
  }));
}

// ── 답장 미리보기 창 ──

export const sheets = {
  cardreply: { title: '인스타그램 DM 미리보기', kind: 'sheet', mount: mountReply },
};

function mountReply(body, { text }, { ui, window }) {
  /** 클립보드 쓰기는 누름 안에서 바로 시작해야 사파리가 받아들인다. */
  async function copy() {
    try {
      await window.navigator.clipboard.writeText(text);
    } catch {
      ui.toast('복사하지 못했어요. 글자를 길게 눌러 복사해 주세요.', { tone: 'error' });
      return;
    }
    ui.toast('답장을 복사했어요');
  }
  body.append(
    h('div', { class: 'card-sheet-scroll' }, h('div', { class: 'card-sheet-text', testid: 'card-reply-text' }, text)),
    h('p', { class: 'card-sheet-note' }, '기기와 글자 크기에 따라 실제 줄바꿈은 달라질 수 있어요.'),
    h('button', { class: 'btn press', type: 'button', testid: 'card-reply-copy', on: { click: copy } }, '답장 복사'));
}
