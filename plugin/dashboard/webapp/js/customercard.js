// 고객 채널 카드(계약 5절 CustomerCard)의 판정. DOM과 store를 모른다. 규칙은 맥 CustomerCardLayout.swift와 같다.
// 카드는 고객 채널이 쓴 그대로 오므로 어떤 모양이 와도 던지지 않고, 아는 것만 남긴다.

const ROLES = ['caption', 'body', 'heading'];
const TONES = ['accent', 'warning', 'good', 'bad'];
const FOLD_LINES = 10;     // 추정 줄 수가 이보다 많으면 접는다
const LINE_CHARS = 28;     // 한 줄에 들어간다고 보는 글자 수
const REPLY_LABELS = ['보낼 답장', '보낸 답장'];
const REASON = '근거:';
/** 카드 칸으로 나누면서 사라지는 문자: 공백, 제어 문자, 보이지 않는 표시. */
const LOST = /[\p{White_Space}\u0000-\u001f\u200b\u2060\ufeff\u202a-\u202e\u2066-\u2069]/gu;

const listOf = (value) => (Array.isArray(value) ? value : []);
const comparable = (text) => text.replace(LOST, '');

/** 모르는 항목은 null, 모르는 role과 tone도 null이다. */
function itemOf(value) {
  const { kind, role, text, tone } = value ?? {};
  if (kind === 'divider') return { kind };
  if (typeof text !== 'string') return null;
  const known = TONES.includes(tone) ? tone : null;
  if (kind === 'badge') return { kind, text, tone: known };
  return kind === 'text' ? { kind, role: ROLES.includes(role) ? role : null, text, tone: known } : null;
}

/** 카드마다의 구획 [{layout, items}]. */
const blocksOf = (card) => listOf(card?.cards).filter((block) => block?.type === 'composed')
  .map((block) => listOf(block.sections).map((section) => ({
    layout: typeof section?.layout === 'string' ? section.layout : null, items: listOf(section?.items).map(itemOf),
  })));

/**
 * 위에서 아래로 그릴 구획. 그릴 것이 없으면 null이고, 그때는 card.markdown을 글로 보인다.
 * @returns {{title: string|null, next: string[], sections: {isRow: boolean, items: object[]}[]}|null}
 */
export function layoutOf(card) {
  let sections = [];
  for (const block of blocksOf(card)) {
    const drawable = block.map(({ layout, items }) => ({
      isRow: layout === 'row', items: items.filter(Boolean).map((item) => (item.kind === 'text' ? { ...item, role: item.role ?? 'body' } : item)),
    })).filter(({ items }) => items.length);
    const gap = sections.length && drawable.length ? [{ isRow: false, items: [{ kind: 'divider' }] }] : [];
    sections = [...sections, ...gap, ...drawable];
  }
  if (!sections.length) return null;
  const written = sections.flatMap(({ items }) => items).filter(({ text }) => text);
  const first = written.find(({ role }) => role === 'heading') ?? written.find(({ kind }) => kind === 'text') ?? written[0];
  const next = listOf(card.next).filter((label) => typeof label === 'string' && label.trim());
  return { title: first?.text ?? null, next: [...new Set(next)], sections };
}

/** 화면 낭독기가 읽을 한 줄: `고객 카드, 제목, 다음 항목 세 개까지`. 그릴 수 없으면 빈 글자다. */
export function summaryOf(card) {
  const layout = layoutOf(card);
  if (!layout) return '';
  const texts = layout.sections.flatMap(({ items }) => items).map(({ text }) => text).filter(Boolean);
  const titleAt = texts.indexOf(layout.title);
  const rest = texts.filter((_, index) => index !== titleAt).slice(0, 3);
  return ['고객 카드', shortened(layout.title ?? '', 40), ...rest.map((text) => shortened(text, 30))].filter(Boolean).join(', ');
}

function shortened(text, limit) {
  const letters = [...text.replaceAll('\n', ' ').trim()];
  return letters.length > limit ? `${letters.slice(0, limit - 1).join('')}…` : letters.join('');
}

export function needsFolding(card) {
  const total = (layoutOf(card)?.sections ?? []).reduce((sum, { isRow, items }) => {
    const lines = items.map(linesOf);
    return sum + (isRow ? lines.reduce((most, count) => Math.max(most, count), 0) : lines.reduce((all, count) => all + count, 0));
  }, 0);
  return total > FOLD_LINES;
}

function linesOf({ kind, text }) {
  if (kind !== 'text') return 1;
  return text.split('\n').reduce((sum, line) => sum + Math.max(1, Math.ceil([...line].length / LINE_CHARS)), 0);
}

/**
 * 고객에게 갈(또는 간) 답장의 원문. 카드 칸은 공백과 줄바꿈을 잃으므로 대조에만 쓰고 원문은 markdown에서 가져온다.
 * 조금이라도 맞지 않으면 null이다. 인스타그램 주제인지는 부르는 쪽이 본다.
 */
export function instagramReplyText(card) {
  let label = null;
  let body = '';
  let reason = '';
  for (const block of blocksOf(card)) {
    let isCollecting = false;
    for (const { layout, items } of block) {
      if (layout !== null) isCollecting = false;
      for (const item of items) {
        if (item?.role === 'caption' && REPLY_LABELS.includes(item.text)) {
          if (label !== null || layout !== null) return null;
          label = item.text;
          isCollecting = true;
        } else if (isCollecting) {
          if (item?.role === 'body' && !reason) body += item.text;
          else if (item?.role === 'caption' && (reason || item.text.startsWith(REASON))) reason += item.text;
          else isCollecting = false;
        }
      }
    }
  }
  const expected = comparable(body);
  if (label === null || !expected || typeof card.markdown !== 'string') return null;

  let source = card.markdown;
  if (reason) {
    const end = source.lastIndexOf(`\n\n${REASON}`);
    if (end < 0 || comparable(source.slice(end)) !== comparable(reason)) return null;
    source = source.slice(0, end);
  }
  // 고객 글에도 같은 표지가 있을 수 있다. 뒤에서부터 보면 남은 글이 길어지기만 하므로 맞는 자리는 많아야 하나다.
  const marker = `${label}\n`;
  let at = source.length;
  while (at > 0) {
    at = source.lastIndexOf(marker, at - 1);
    if (at < 0) return null;
    const reply = source.slice(at + marker.length);
    const found = comparable(reply);
    if (found === expected) return at === 0 || source.slice(0, at).endsWith('\n\n') ? reply : null;
    if (found.length > expected.length) return null;
  }
  return null;
}

/**
 * 카드 아래 버튼의 보임과 켜짐. 그릴 때와 누르는 순간 모두 이 함수로 판정한다.
 * @param {import('./contract.js').State} state
 * @param {object|null} topic 그 글의 주제. 아직 모르면 null이고 버튼은 꺼진다
 */
export function buttonState(state, topic, message) {
  const { chat, sends, sentSeq, stream } = state;
  const topicId = message.topic_id;
  const labels = (chat.items.at(-1)?.id === message.id && layoutOf(message.card)?.next) || [];
  const enabled = labels.length > 0 && topic?.id === topicId && !topic.archived && stream === 'live'
    && !chat.loading && !chat.latestUnconfirmed && !chat.error
    && !sends.some((item) => item.topicId === topicId) && (sentSeq[topicId] ?? 0) <= message.seq;
  return { visible: labels.length > 0, enabled, labels };
}

/** 카드와 버튼으로 정해지는 전송 번호. 지우고 다시 눌러도 같아서 서버에 한 번만 저장된다(계약 6절 멱등). */
export function sendIdOf(message, label) {
  return `card-${message.id}-${layoutOf(message.card).next.indexOf(label)}`;
}
