// 말풍선 한 줄. 모양과 문구는 맥 MessageRow와 같다. 글이 써지는 동안 프레임마다 불리므로 바뀐 칸만 다시 그린다.
import { chatPieces } from '../artifacts.js';
import { LIMITS, errorText } from '../contract.js';
import { buttonState, layoutOf, sendIdOf, summaryOf } from '../customercard.js';
import { avatarColor, h, icon, setText, shortTime } from '../dom.js';
import { markdownUpdater } from '../markdown.js';
import { bubbleEnds, isCardOnly } from '../store.js';
import { artifactChip } from './artifact.js';
import { createCard } from './card.js';
import { createSettingChanges } from './settingchanges.js';
import { createSmsCards } from './smscards.js';
import { createChoiceCards } from './choicecards.js';

const COPIED_MS = 1500;
const AVATAR_PX = 66;                 // 지름 22px을 3배 화면에 그리는 크기
const PHOTO_BOX = { width: 220, height: 160 };
const PHOTO_SMALL = { width: 136, height: 102 }; // 여러 장이면 한 줄에 둘. chatrow.css와 같은 값이다
const PAST_STEPS = 3;
const SKILL_NAME_CHARS = 40;
const FLIP_MS = 640;                  // 번호판이 뒤집히는 시간. 이 뒤에 비행기가 뜬다
const DEPART_MS = 1500;
const DRAG_PX = 10;                   // 이보다 움직였다 떼면 누른 것이 아니라 민 것이다
/** 말풍선 안에서 스스로 할 일이 있는 것. 여기를 누르면 도구를 여닫지 않는다. */
const CONTROLS = 'a, button, input, textarea, select, label, summary, img, canvas, .md-chip, .artifact-chip';
const SCROLLERS = '.md-table, .md-code pre';   // 넘치면 옆으로 넘어가는 칸
const STAMP_RING = 'CLEARED · HEJO TERMINAL · GATE ';
const UNDO_TEXT = '이미 바꾼 것을 먼저 목록으로 보여 주고, 확인 뒤 되돌려 줘';

const ACTIONS = new Map([
  ['skills_list', '스킬 목록 확인'], ['web_search', '웹 검색'], ['web_extract', '웹페이지 읽기'], ['read_file', '파일 읽기'],
  ['write_file', '파일 쓰기'], ['patch', '파일 수정'], ['search_files', '파일 검색'], ['terminal', '명령 실행'],
  ['execute_code', '코드 실행'], ['delegate_task', '작업 위임'],
]);
/**
 * 주소나 코드로 보는 모양(맥 ActivityText.rawBrowserPatterns와 같은 순서). 한국어 설명 속 괄호·따옴표는 걸리지 않게 영문에 붙은 것만 본다.
 * 공백은 이미 한 칸으로 정리돼 있어 빈칸 하나로 견준다. 맥의 \d는 모든 글자의 숫자라 \p{Nd}로 쓴다.
 */
const RAW_BROWSER_PATTERNS = [
  /:\/\/|^\/|^[a-z][a-z0-9+.-]*:[^ ]/,                            // 스킴·경로·이름과 포트
  /\.[A-Za-z]{2,}[/?]|\.\p{Nd}+(:\p{Nd}|\/[A-Za-z0-9])/u,         // 주소 뒤의 경로, 숫자 주소와 포트
  /^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$/,                            // 점으로 이은 이름
  /[;{}=`]|[a-z_$][([]|[A-Za-z]_[A-Za-z]/,                        // 문장 끝·대입·호출·첨자·snake_case
  /^["'][^"']*["']$|(^| )[#.@][A-Za-z]|[A-Za-z]#[A-Za-z]/,        // 따옴표로 감싼 값, 선택자(#id, .class, @e5)
];
const STATE_LABEL = { running: '진행', done: '완료', failed: '실패' };
const GATE_LABEL = { running: '실행 중', done: '완료', failed: '실패' };
const MONTHS = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];

/**
 * @param {import('../contract.js').Message} first
 * @returns {{node: HTMLElement, pieces: object[], update: (message: object, context: object) => void, destroy: () => void}}
 *   pieces는 지금 그린 본문의 조각이다(목록이 화면 낭독기에 알릴 때 읽는다).
 */
export function createRow(first, deps) {
  const isMine = first.author_kind === 'user';
  const node = h('article', { class: `chatrow ${isMine ? 'chatrow-mine' : 'chatrow-agent'}`, testid: 'message', data: { messageId: first.id } });
  let shown = null;
  let given = {};
  const card = isMine ? null : createCard({ onPress: (label) => pressCard(shown, label, deps), onReply: (text) => deps.ui.open('cardreply', { text }) });
  const body = createBody(deps, card?.body);
  const view = (isMine ? mountMine : mountAgent)(node, body, deps, first.author_profile, card);

  function update(message, context) {
    if (shown === message && Object.keys(context).every((key) => context[key] === given[key])) return;
    if (shown !== message || context.isCustomer !== given.isCustomer) {
      node.dataset.state = message.state;
      body.update(message, context.isCustomer);
    }
    shown = message;
    given = context;
    view.update(message, context);
  }
  return { node, get pieces() { return body.pieces; }, update, destroy() { body.destroy(); view.destroy(); } };
}

/** 열린 주제. 목록에 아직 없거나('확인 필요'에서 연 주제) 보관됐으면 session이 따로 가진 것을 본다. 모르면 null. */
export const openTopicOf = ({ topics, topicId }, session) => topics.items.find(({ id }) => id === topicId) ?? session.currentTopic();

/** 카드의 버튼 글자를 그대로 보낸다. 다시 그리기 전에 상태가 바뀌었을 수 있어 누른 순간에 다시 판정한다. */
function pressCard(message, label, { store, session, outbox }) {
  const state = store.get();
  if (!buttonState(state, openTopicOf(state, session), message).enabled) return;
  outbox.send(message.topic_id, { text: label, to: [], mode: 'queue', id: sendIdOf(message, label) });
}

// ── 본문 ──

/** `card`는 고객 카드의 노드(내 글에는 없다). 그릴 수 있는 카드면 글 대신 보인다. */
function createBody({ store, session, window }, card) {
  const node = h('div', { class: 'chatrow-text', testid: 'message-text', on: { click: openFlight } });
  let pieces = [];
  const sources = new Map();
  let views = [];    // 말풍선별 조각마다 {node, key 또는 update}
  let hasCard = false;
  let isWatched = false;

  /** 편명을 누르면 불러온 주제 가운데 그 편명을 연다. 없으면 맥처럼 아무 일도 없다. */
  function openFlight(event) {
    const code = event.target.closest('.md-chip')?.textContent;
    const topic = code && store.get().topics.items.find((item) => item.flight_code === code);
    if (topic) session.selectTopic(topic.id);
  }

  /** 표시도 뗀다. 남아 있으면 이어 그릴 때 다른 노드로 보고 통째로 바꿔, 고른 글자와 옆으로 민 자리가 풀린다. */
  function unwatch() {
    if (!isWatched) return;
    wideWatcherOf(window).unobserve(node);
    for (const box of node.querySelectorAll(SCROLLERS)) delete box.dataset.wide;
    isWatched = false;
  }

  /** 다시 지켜보기 시작하면 크기가 그대로여도 다음 배치 뒤에 한 번 불린다. 높이가 같은 채 길어진 코드 줄도 놓치지 않는다. */
  function watch() {
    if (!node.querySelector(SCROLLERS)) return;
    wideWatcherOf(window).observe(node);
    isWatched = true;
  }

  function draw(message, isCustomer) {
    sources.clear();
    hasCard = Boolean(card && layoutOf(message.card));
    if (hasCard) {
      pieces = [{ text: summaryOf(message.card) }];
      views = [];
      node.hidden = false;
      if (node.firstChild !== card) node.replaceChildren(card);
      return;
    }
    card?.remove();
    pieces = piecesOf(message);
    const bubbles = isCustomer ? null : byBubble(message, pieces);
    const groups = bubbles ? bubbles.map((bubble) => bubble.pieces) : [pieces];
    const isLong = groups.reduce((n, group) => group.reduce((total, { text = '' }) => total + text.length, n), 0) >= LIMITS.renderPlainChars;
    const split = groups.length > 1;
    if (split) {
      // 첫 말은 쓰던 글자 노드 그대로 감싸고, 뒤에 새 말풍선만 더한다.
      if (views.length === 1) node.append(h('div', { class: 'chatrow-text chatrow-bubble' }, [...node.childNodes]));
      while (node.childNodes.length < groups.length) node.append(h('div', { class: 'chatrow-text chatrow-bubble' }));
      while (node.childNodes.length > groups.length) node.lastChild.remove();
      bubbles.forEach(({ source }, index) => sources.set(node.childNodes[index], source));
    } else {
      if (bubbles) sources.set(node, bubbles[0].source);
      if (views.length > 1) {
        node.replaceChildren();
        views = [];
      }
    }
    views = groups.map((group, index) => drawPieces(split ? node.childNodes[index] : node, group, views[index], message, isLong));
    node.hidden = !groups[0].length;
  }

  function drawPieces(parent, group, previous, message, isLong) {
    const next = group.map(({ text, chip }, index) => {
      const old = previous?.[index];
      const key = chip && JSON.stringify(chip);
      if (old && (chip ? old.key === key : old.update)) { old.update?.(text, isLong); return old; }
      const view = chip ? { node: artifactChip(chip, (item) => session.openArtifact(item)), key } : textView(message);
      if (chip?.id) view.node.dataset.artifactId = chip.id;
      view.update?.(text, isLong);
      if (old) old.node.replaceWith(view.node); else parent.append(view.node);
      return view;
    });
    while (parent.childNodes.length > next.length) parent.lastChild.remove();
    return next;
  }
  return {
    node, get pieces() { return pieces; }, get hasCard() { return hasCard; }, get split() { return views.length > 1; },
    get hasSources() { return sources.size > 0; },
    sourceOf(bubble) { return sources.get(bubble); },
    update(message, isCustomer) { unwatch(); draw(message, isCustomer); watch(); }, destroy: unwatch,
  };
}

/** 경계는 모두 첫 결과물보다 앞에 있다. 칩과 그 뒤의 본문은 마지막 말풍선에 함께 남긴다. */
function byBubble(message, pieces) {
  if (message.card || message.author_kind !== 'agent' || !message.delivery_id || isCardOnly(message)) return null;
  const saved = message.preludes;
  if (Array.isArray(saved) && saved.length) {
    const groups = [];
    let start = 0;
    for (const part of saved) {
      if (part?.index !== groups.length || typeof part.text !== 'string' || !part.text.trim()
        || typeof part.in_text !== 'boolean') return null;
      if (part.in_text) {
        if (!message.text.startsWith(part.text, start)) return null;
        start += part.text.length;
      }
      groups.push({ source: part.text, pieces: [{ text: part.text }] });
    }
    const report = message.text.slice(start);
    if (report.trim()) groups.push({ source: report, pieces: start ? piecesOf({ ...message, text: report }) : pieces });
    return groups;
  }
  // 앞말을 보내지 않는 옛 서버는 열린 대화에서 본 경계만 쓴다.
  const ends = message[bubbleEnds];
  const first = pieces[0]?.text;
  if (!ends || !first) return null;
  const offset = message.text.indexOf(first); // 결과물 앞 조각에서 빠진 첫 줄바꿈만큼 보정한다
  const groups = [];
  let start = 0;
  for (const position of ends) {
    const end = position - offset;
    const text = first.slice(start, end);
    if (text.trim()) groups.push({ source: text, pieces: [{ text }] });
    start = end;
  }
  const last = pieces.slice(1);
  const tail = first.slice(start);
  if (tail.trim()) last.unshift({ text: tail });
  if (last.length) groups.push({ source: message.text.slice(offset + start), pieces: last });
  return groups.length > 1 ? groups : null;
}

/** window → 본문의 크기를 지켜보는 것. 모든 줄이 하나를 함께 쓴다. */
const wideWatchers = new WeakMap();

function wideWatcherOf(window) {
  if (!wideWatchers.has(window)) wideWatchers.set(window, new window.ResizeObserver(markWide));
  return wideWatchers.get(window);
}

/** 정말 옆으로 넘치는 칸만 표시한다. 나머지 위의 가로 움직임은 서랍 밀기가 쓴다(chatrow.css). 배치가 끝난 뒤에 불리므로 재어도 다시 배치하지 않는다. */
function markWide(entries) {
  const boxes = entries.flatMap(({ target }) => [...target.querySelectorAll(SCROLLERS)]);
  const wide = boxes.map((box) => box.scrollWidth > box.clientWidth);
  boxes.forEach((box, index) => { if (wide[index]) box.dataset.wide = ''; else delete box.dataset.wide; });
}

function textView(message) {
  // 내 말풍선은 밝은 화면에서도 바탕이 어둡다.
  const node = h('div', { class: message.author_kind === 'user' ? 'md md-on-dark' : 'md' });
  return { node, update: markdownUpdater(node) };
}

/** 본문의 조각. 내 글은 결과물 모양이 있어도 글로 둔다. 그릴 수 없는 카드는 어떤 모양일지 몰라 글자인지 본다. */
function piecesOf(message) {
  const text = message.text || message.card?.markdown;
  if (!text || typeof text !== 'string' || isCardOnly(message)) return [];
  return message.author_kind === 'user' ? [{ text }] : chatPieces(text, message.artifacts, message.state === 'streaming');
}

// ── 내 글 ──

function mountMine(node, body, deps) {
  const { session } = deps;
  const files = createFiles(deps, () => '보낸 사진');
  const route = h('div', { class: 'chatrow-route', role: 'group' });
  const receipt = h('p', { class: 'chatrow-receipt' });
  node.append(route, h('div', { class: 'chatrow-frame chatrow-bubble' }, h('span', { class: 'sr-only' }, '내가 쓴 글'), body.node, files.node), receipt);
  let wasRead = null;

  const drawRoute = slot(route, (origin, isAuthored) => {
    route.hidden = !origin;
    if (!origin) return null;
    const caption = isAuthored ? '관제탑이 대신 쓴 지시' : '관제탑이 연결한 글';
    route.setAttribute('aria-label', caption);
    return [h('span', { class: 'chatrow-tower' }, '↘ TWR'), h('span', { class: 'chatrow-caption' }, caption),
      h('button', { class: 'chatrow-origin press tap', type: 'button', testid: 'message-delegation', data: { topicId: origin }, on: { click: () => session.selectTopic(origin) } }, '원래 대화 보기')];
  });
  const drawReceipt = slot(receipt, (isVoice, sent, isRead) => {
    const text = sent ? ' · 읽음' : '읽음';
    const isNew = wasRead === false && isRead;
    wasRead = isRead;
    return [
      isVoice && h('span', { class: 'chatrow-voice', testid: 'message-voice', role: 'img', 'aria-label': '음성으로 보냄' }, icon('waveform'), '음성'),
      h('span', { class: 'chatrow-delivery' }, sent,
        // 아직 읽지 않았어도 자리를 비워 둔다. 나중에 나타나도 줄이 움직이지 않는다.
        isRead === null ? null : isRead ? h('span', { class: isNew ? 'chatrow-read chatrow-read-new' : 'chatrow-read', testid: 'message-read' }, text)
          : h('span', { class: 'chatrow-unread', 'aria-hidden': 'true' }, text)),
    ];
  });

  return {
    update(message, context) {
      drawRoute(message.route?.origin_topic_id ?? null, message.route?.authored === 'head');
      files.update(message);
      const sent = [shortTime(message.created_at, new Date(message.created_at)), receiverText(message, context)].filter(Boolean).join(' · ');
      drawReceipt(Boolean(message.voice), sent, context.isCustomer ? isRead(context.deliveries) : null);
    },
    destroy: files.destroy,
  };
}

/** 이번에 보낸 글이 아니면 전달을 모른다. 그런 지난 글은 읽은 것으로 본다(맥 ReadReceipt). */
function isRead(deliveries) {
  return !deliveries?.length || deliveries.some(({ state, reply_message_id: reply }) => state === 'running' || state === 'done' || Boolean(reply));
}

/** 직원이 한 명뿐이면 누구에게 갔는지 적지 않는다. */
function receiverText({ recipients }, context) {
  const members = context.projects.find((project) => project.id === context.projectId)?.members || [];
  if (members.length === 1 || !recipients?.length) return '';
  return `${recipients.map((profile) => nameOf(profile, context)).join(', ')}에게${context.isCustomer ? ' 전달됨' : ''}`;
}

// ── 직원 글 ──

function mountAgent(node, body, deps, profile, card) {
  const { session, ui, outbox, window, timers } = deps;
  // 부탁한 결과 사진과 검색 결과 사진은 이름으로 구별한다(맥 MessageAttachmentsView).
  const files = createFiles(deps, (name) => (name === '결과 화면.jpg' ? '결과 화면' : '검색 결과 화면'));
  const flight = createFlight(deps);
  const avatar = createAvatar(deps, profile || '');
  const name = h('span', { class: 'chatrow-name' });
  const head = h('div', {}, avatar.node, name);
  const time = h('time', { class: 'chatrow-time' });
  const deep = h('span', { class: 'chatrow-deep', testid: 'message-deep', role: 'img', 'aria-label': '고급 모델 답' }, icon('sparkles'), '고급');
  const rates = {
    good: tool({ testid: 'rate-good', 'aria-label': '답 평가 좋았다' }, icon('good'), () => rate('good')),
    neutral: tool({ testid: 'rate-neutral', 'aria-label': '답 평가 보통이다' }, icon('neutral'), () => rate('neutral')),
    bad: tool({ testid: 'rate-bad', 'aria-label': '답 평가 별로다' }, icon('bad'), () => rate('bad')),
  };
  const rating = h('span', { class: 'chatrow-rating' }, Object.values(rates));
  const copy = tool({ testid: 'message-copy', 'aria-label': '답 복사' }, icon('copy'), copyText);
  const rateError = h('p', { class: 'chatrow-error', testid: 'rate-error', role: 'alert', hidden: true }, '평가를 저장하지 못했어요.');
  const tools = h('span', { class: 'chatrow-tools' }, rating, copy);
  // 지난 답에서만 시각을 감싼다. 말풍선을 누를 수 없는 화면 낭독기와 키보드가 도구를 꺼내는 길이다.
  const toggle = h('button', { class: 'chatrow-when press tap', type: 'button', on: { click: () => fold(!isOpen) } });
  const toggleHint = h('span', { class: 'sr-only' });
  const tail = h('div', { class: 'chatrow-tail' }, time, deep, tools);
  const state = h('div', { class: 'chatrow-slot' });
  const stamp = h('div', { class: 'chatrow-slot' });
  const frame = h('div', { class: 'chatrow-frame', on: { pointerdown: beginPress, click: pressBubble } }, body.node, state, stamp);
  const links = h('div', { class: 'chatrow-links' });
  const settings = createSettingChanges(deps);
  const sms = createSmsCards(deps);
  const choices = createChoiceCards(deps);
  const recovery = h('div', { class: 'chatrow-recovery' });
  node.append(head, frame, card.actions, files.node, links, settings.node, sms.node, choices.node, h('div', { class: 'chatrow-foot' }, flight.node, recovery), tail, rateError);

  let message = null;
  let context = null;
  let isOpen = false;   // 지난 답의 도구를 꺼냈다
  let selectedBubble = null;
  let press = null;     // 손가락을 댄 자리와 그때 글자를 고르고 있었는지
  let copiedTimer = null;
  let retrying = false;
  let retried = null;   // 다시 시도를 요청한 전달
  let isUndone = false;

  const isSelecting = () => window.getSelection()?.isCollapsed === false;
  const isPast = () => time.parentNode === toggle;

  function beginPress({ clientX, clientY }) {
    press = { x: clientX, y: clientY, isSelecting: isSelecting() };
  }

  /** 고른 글자를 푸는 누름은 떼는 순간에는 이미 풀려 있어 댄 순간의 것도 본다. */
  function pressBubble({ target, clientX, clientY }) {
    const from = press;
    press = null;
    if (target.closest(CONTROLS) || from?.isSelecting || isSelecting()) return;
    if (from && Math.hypot(clientX - from.x, clientY - from.y) > DRAG_PX) return;
    const bubble = body.split ? target.closest('.chatrow-bubble') : body.hasSources ? body.node : null;
    const open = isPast() && (!isOpen || bubble !== selectedBubble);
    fold(open, bubble);
  }

  function fold(open, bubble = null) {
    selectedBubble = !open && isPast() ? null : bubble;
    copy.hidden = !copySource();
    isOpen = open;
    toggle.setAttribute('aria-expanded', String(open));
    tools.hidden = isPast() && !open;
  }

  function rate(choice) {
    if (!context.rating?.saving) session.rate(message.id, ratingOf(message, context) === choice ? null : choice);
  }

  function copySource() {
    const text = body.sourceOf(selectedBubble) ?? message.text;
    return text.trim() && !isCardOnly(message) ? text : null;
  }

  /** 클립보드 쓰기는 누름 안에서 바로 시작해야 사파리가 받아들인다. */
  async function copyText() {
    const text = copySource();
    if (!text) return;
    try {
      await window.navigator.clipboard.writeText(text);
    } catch {
      ui.toast('복사하지 못했어요. 글자를 길게 눌러 복사해 주세요.', { tone: 'error' });
      return;
    }
    timers.clear(copiedTimer);
    copy.classList.add('chatrow-copied');
    copy.replaceChildren(icon('check'));
    copiedTimer = timers.set(() => {
      copy.classList.remove('chatrow-copied');
      copy.replaceChildren(icon('copy'));
    }, COPIED_MS);
  }

  async function retry() {
    if (retrying) return;
    const id = message.delivery_id;
    retrying = true;
    const { ok, error } = await session.retryDelivery(id);
    retrying = false;
    if (ok) retried = id;
    else if (error) ui.toast(errorText(error), { tone: 'error' });
    renderRecovery();
  }

  function undo() {
    if (isUndone) return;
    isUndone = true;
    outbox.send(message.topic_id, { text: UNDO_TEXT, to: [message.author_profile], mode: 'queue' });
    renderRecovery();
  }

  const drawState = slot(state, (line, kind) => line && h('p', { class: `chatrow-state chatrow-state-${kind}`, testid: 'message-state', data: { state: kind } }, line));
  const drawStamp = slot(stamp, (gate, at) => gate && stampNode(gate, at));
  const drawLinks = slot(links, (items) => items.map(({ topicId, isReport, text }) => h('button', {
    class: 'chatrow-link press tap', type: 'button', testid: 'message-delegation', data: { topicId }, on: { click: () => session.selectTopic(topicId) },
  }, isReport ? icon('search') : icon('reply'), h('span', {}, text))));
  const drawRecovery = slot(recovery, (retryState, undoState) => [
    retryState && h('button', { class: 'chatrow-again press tap', type: 'button', testid: 'message-retry', disabled: retryState === 'done', on: { click: retry } },
      icon('retry'), retryState === 'done' ? '다시 시도 요청함' : '다시 시도'),
    undoState && h('button', { class: 'chatrow-again press tap', type: 'button', testid: 'message-undo', disabled: undoState === 'done', on: { click: undo } },
      icon('undo'), undoState === 'done' ? '되돌리기 요청함' : '되돌리기 요청'),
  ]);

  function renderRecovery() {
    if (message.choice_reply) return drawRecovery(false, false);
    if (!context.retryable) retried = null; // 다시 쓰기 시작했다. 또 실패하면 다시 누를 수 있다
    drawRecovery(context.retryable && (retried === message.delivery_id ? 'done' : 'ready'), message.state === 'cancelled' && (isUndone ? 'done' : 'ready'));
  }

  function renderHead() {
    const displayName = nameOf(message.author_profile, context);
    const isSolo = Boolean(context.isSolo);
    // 혼자 있는 직원의 답은 이름을 화면 낭독기에만 남긴다.
    head.className = isSolo ? 'sr-only' : 'chatrow-head';
    avatar.node.hidden = isSolo;
    avatar.update(displayName, isSolo ? null : context.photo ?? null);
    setText(name, displayName);
  }

  /** 시각은 늘 보인다. 도구는 마지막 답에는 늘, 지난 답에는 꺼냈을 때만 보인다. */
  function renderTail() {
    // 맥처럼 시각만 보인다. 날짜는 기계가 읽는 값에 있다.
    setText(time, shortTime(message.created_at, new Date(message.created_at)));
    time.setAttribute('datetime', message.created_at);
    deep.hidden = message.voice?.route !== 'deep';
    rating.hidden = message.state === 'streaming' || context.isSecret || Boolean(message.reply_part);
    setText(toggleHint, context.isSecret ? ' 답 복사' : ' 답 평가와 복사');
    const value = ratingOf(message, context);
    for (const [choice, button] of Object.entries(rates)) {
      button.disabled = Boolean(context.rating?.saving);
      button.setAttribute('aria-pressed', String(value === choice));
    }
    rateError.hidden = rating.hidden || !context.rating?.error;
    const canFold = !context.isLatest && (!rating.hidden || body.hasSources || !!copySource());
    if (canFold !== isPast()) {
      if (canFold) { time.replaceWith(toggle); toggle.replaceChildren(time, toggleHint); } else toggle.replaceWith(time);
    }
    fold(canFold && isOpen, selectedBubble);
  }

  return {
    update(nextMessage, nextContext) {
      message = nextMessage;
      context = nextContext;
      renderHead();
      renderTail();
      const line = stateLine(message);
      // 안내 줄은 마지막 말풍선에 붙인다. 하나만 있으면 글과 안내를 함께 감싸는 쪽에 바탕을 칠한다.
      const stateParent = line && body.split ? body.node.lastChild : frame;
      if (state.parentNode !== stateParent) {
        if (stateParent === frame) frame.append(state, stamp);
        else stateParent.append(state);
      }
      frame.classList.toggle('chatrow-bubble', line !== '' && !body.hasCard && !body.split);
      body.node.classList.toggle('chatrow-bubble', line === '' && !body.hasCard && !body.split);
      frame.hidden = body.node.hidden && line === '';
      node.classList.toggle('chatrow-cleared', Boolean(message.cleared) && !frame.hidden);
      drawState(line, message.state);
      drawStamp(message.cleared ? gateOf(context) : null, message.completed_at || message.created_at);
      card.update({ card: message.card, buttons: context.buttons, isInstagram: context.isInstagram });
      files.update(message);
      drawLinks((message.delegations || []).map((item) => ({ topicId: item.topic_id, isReport: item.role === 'report', text: delegationText(item, context) })));
      settings.update(message, context.settingAnswers ?? {});
      sms.update(message, context.smsAnswers ?? {});
      choices.update(message, context.choiceAnswers ?? {});
      flight.update(message);
      renderRecovery();
    },
    destroy() {
      timers.clear(copiedTimer);
      files.destroy();
      flight.destroy();
    },
  };
}

function tool(props, picture, onClick) {
  return h('button', { class: 'chatrow-tool press tap', type: 'button', ...props, on: { click: onClick } }, picture);
}

/** 저장 중이거나 방금 저장한 값이 메시지의 값보다 새것이다. */
const ratingOf = (message, { rating }) => (rating ? rating.value : message.rating) ?? null;

/** 써지는 동안의 상태는 활주로가 보인다. */
function stateLine({ state, error }) {
  if (state === 'failed') return ['답하지 못했어요', error?.message].filter(Boolean).join(' · ');
  return state === 'cancelled' ? '중단됨' : '';
}

function delegationText({ role, profile, flight_code: code, title }, context) {
  return `${role === 'report' ? '자세히 보기' : '넘긴 작업'} · ${nameOf(profile, context)}의 ${[code, title?.trim()].filter(Boolean).join(' ')}`;
}

export function nameOf(profile, { projects, projectId }) {
  const current = projects.find((project) => project.id === projectId);
  for (const project of [current, ...projects]) {
    const member = project?.members?.find((item) => item.profile === profile);
    if (member) return member.display_name || profile;
  }
  return profile || '직원';
}

// ── 직원 사진 ──

/** api → 직원별 {version, picture}. 한 번 읽은 사진을 모든 줄이 함께 쓴다. */
const shelves = new WeakMap();

function photoOf(deps, profile, version) {
  let shelf = shelves.get(deps.api);
  if (!shelf) {
    shelf = new Map();
    shelves.set(deps.api, shelf);
    deps.session.onForget(() => shelf.clear());
  }
  const held = shelf.get(profile);
  if (held?.version === version) return held.picture;
  const entry = { version, picture: readPhoto(deps, profile, version) };
  shelf.set(profile, entry);
  // 읽지 못한 것은 남기지 않는다. 다음에 그 직원의 줄이 생길 때 다시 읽는다.
  entry.picture.then((picture) => { if (!picture && shelf.get(profile) === entry) shelf.delete(profile); });
  return entry.picture;
}

/** @returns {Promise<HTMLCanvasElement|null>} */
async function readPhoto({ api, session, window }, profile, version) {
  const { ok, stale, value } = await session.request(() => api.avatar(profile, version));
  if (!ok || stale) return null;
  try {
    const bitmap = await window.createImageBitmap(value);
    const canvas = h('canvas', { width: AVATAR_PX, height: AVATAR_PX });
    drawCover(canvas, bitmap);
    bitmap.close();
    return canvas;
  } catch {
    return null;
  }
}

function createAvatar(deps, profile) {
  const letter = h('span', {});
  const node = h('span', { class: 'chatrow-avatar', testid: 'message-avatar', data: { color: avatarColor(profile) }, 'aria-hidden': 'true' }, letter);
  let shown = null;   // 보이거나 읽는 중인 사진의 판

  return {
    node,
    update(name, version) {
      setText(letter, [...name.trim()][0]?.toUpperCase() ?? '?');
      if (shown === version) return;
      shown = version;
      if (!version) { node.replaceChildren(letter); return; }
      photoOf(deps, profile, version).then((picture) => {
        if (shown !== version) return;
        if (!picture) { node.replaceChildren(letter); return; }
        const canvas = h('canvas', { width: AVATAR_PX, height: AVATAR_PX });
        canvas.getContext('2d').drawImage(picture, 0, 0);
        node.replaceChildren(canvas);
      });
    },
  };
}

/** 그림의 가운데를 잘라 칸을 채운다. */
function drawCover(canvas, picture) {
  const scale = Math.max(canvas.width / picture.width, canvas.height / picture.height);
  const width = canvas.width / scale;
  const height = canvas.height / scale;
  const pen = canvas.getContext('2d');
  pen.imageSmoothingQuality = 'high';
  pen.drawImage(picture, (picture.width - width) / 2, (picture.height - height) / 2, width, height, 0, 0, canvas.width, canvas.height);
}

// ── 첨부 ──

function createFiles(deps, photoLabel) {
  const node = h('div', { class: 'chatrow-files' });
  let watchers = [];
  const destroy = () => { for (const watcher of watchers) watcher.disconnect(); watchers = []; };
  const draw = slot(node, (attachments, topicId) => {
    destroy();
    node.hidden = !attachments.length;
    const photos = attachments.filter(({ kind }) => kind === 'image');
    const box = photos.length > 1 ? PHOTO_SMALL : PHOTO_BOX;
    return [
      ...attachments.map((attachment) => {
        if (attachment.kind !== 'image') return fileChip(attachment);
        const { button, watcher } = photoChip(attachment, topicId, box, photoLabel(attachment.name), deps);
        watchers.push(watcher);
        return button;
      }),
      photos.length < attachments.length && h('p', { class: 'chatrow-note' }, '파일 이름만 확인할 수 있어요'),
    ];
  });
  return { node, update: (message) => draw(message.attachments || [], message.topic_id), destroy };
}

/** 이름이 길면 가운데를 줄인다. 확장자는 남긴다. */
function fileChip({ id, name }) {
  const chars = [...name];
  const dot = chars.lastIndexOf('.');
  const cut = dot > 0 && chars.length - dot <= 8 ? Math.max(0, dot - 3) : chars.length;
  return h('div', { class: 'chatrow-file', testid: 'attachment-chip', data: { attachmentId: id }, role: 'img', 'aria-label': `첨부 파일 ${name}` },
    icon('file'), h('span', { class: 'chatrow-file-name' }, h('span', {}, chars.slice(0, cut).join('')), h('span', {}, chars.slice(cut).join(''))));
}

/** 사진은 보일 때 읽는다. 칸의 크기를 미리 정해 두어 그림이 와도 대화가 밀리지 않는다. */
function photoChip(attachment, topicId, box, label, { attach, ui, window }) {
  const button = h('button', {
    class: `chatrow-photo press${box === PHOTO_SMALL ? ' chatrow-photo-small' : ''}`, type: 'button', testid: 'attachment-chip', data: { attachmentId: attachment.id },
    'aria-label': `${label} ${attachment.name}`, on: { click: () => ui.open('photo', { topicId, attachment }) },
  }, icon('photo'), h('span', {}, attachment.name));

  async function load() {
    try {
      const picture = await attach.image(topicId, attachment);
      const density = Math.min(3, window.devicePixelRatio || 1);
      const canvas = h('canvas', { width: Math.round(box.width * density), height: Math.round(box.height * density) });
      drawCover(canvas, picture);
      button.replaceChildren(canvas);
    } catch {
      button.replaceChildren(icon('warning'), h('span', {}, '사진을 불러오지 못했어요'));
    }
  }
  const watcher = new window.IntersectionObserver((entries) => {
    if (!entries.some(({ isIntersecting }) => isIntersecting)) return;
    watcher.disconnect();
    load();
  });
  watcher.observe(button);
  return { button, watcher };
}

// ── CLEARED 도장 ──

/** 관제실은 TWR, 나머지는 목록에서의 자리(맥 gateLabel). */
function gateOf({ projects, projectId }) {
  const others = projects.filter(({ kind }) => kind !== 'head');
  const index = others.findIndex(({ id }) => id === projectId);
  return projects.some(({ id, kind }) => id === projectId && kind === 'head') ? 'TWR' : `G${Math.max(0, index) + 1}`;
}

/** 글자는 CSS가 data-char로 그린다. 대화를 골라 복사할 때 도장의 글자가 섞이지 않는다. */
function stampNode(gate, at) {
  const ring = [...`${STAMP_RING}${gate} ·`];
  const date = new Date(at);
  const day = `${date.getDate()} ${MONTHS[date.getMonth()]} · ${shortTime(at, date)}`;
  const part = (kind, char) => h('i', { class: `chatrow-stamp-${kind}`, data: { char } });
  return h('div', { class: 'chatrow-stamp', testid: 'message-cleared', role: 'img', 'aria-label': 'CLEARED 도장' },
    ring.map((char, index) => {
      const node = part('ring', char);
      node.style.setProperty('--turn', `${(360 / ring.length) * (index + 0.5)}deg`);
      return node;
    }), part('plane', ''), part('word', 'CLEARED'), part('date', day), part('done', '허락함'));
}

// ── 하는 일 ──

/** 써지는 동안은 단계와 활주로, 끝나면 비행기가 뜬 뒤 '도구 N개 사용' 한 줄(맥 FlightProgressView). */
function createFlight(deps) {
  const { window, timers } = deps;
  const node = h('div', { class: 'chatrow-flight' });
  const usage = createUsage();
  let work = null;
  let timer = null;

  function land(message) {
    work?.destroy();
    work = null;
    timers.clear(timer);
    timer = null;
    const next = usage.update(message);
    if (node.firstChild !== next) node.replaceChildren(...(next ? [next] : []));
  }

  return {
    node,
    update(message) {
      if (message.state === 'streaming') {
        timers.clear(timer);
        timer = null;
        if (!work) { work = createWork(deps); node.replaceChildren(work.node); }
        work.update(message);
      } else if (!work || message.state !== 'completed' || window.matchMedia('(prefers-reduced-motion: reduce)').matches) land(message);
      else {
        work.update(message);
        if (timer !== null) return;
        work.finish('작업 완료');
        timer = timers.set(() => {
          work.depart('DEPARTED');
          timer = timers.set(() => land(message), DEPART_MS);
        }, FLIP_MS);
      }
    },
    destroy() {
      timers.clear(timer);
      work?.destroy();
    },
  };
}

function createWork({ now, timers }) {
  const earlier = h('p', { class: 'chatrow-earlier', hidden: true });
  const list = h('div', { class: 'chatrow-steps' }, earlier);
  const status = h('span', { class: 'chatrow-status', testid: 'message-state', data: { state: 'streaming' } });
  const taxi = h('span', { class: 'chatrow-taxi' }, h('span', { class: 'chatrow-plane' },
    h('i', { class: 'chatrow-trail' }), h('i', { class: 'chatrow-trail' }), h('i', { class: 'chatrow-body' }), h('i', { class: 'chatrow-beacon' })));
  const clock = h('span', { class: 'chatrow-clock' });
  const fold = h('button', { class: 'chatrow-fold press tap', type: 'button', on: { click: () => { isOpen = !isOpen; render(); } } });
  const line = h('div', { class: 'chatrow-line' }, status, h('span', { class: 'chatrow-runway', 'aria-hidden': 'true' }, h('i', { class: 'chatrow-track' }), taxi), clock, fold);
  const node = h('div', { class: 'chatrow-work', testid: 'message-activity' }, list, line);
  const appeared = now();
  const steps = new Map();   // 활동 id → 단계
  let message = null;
  let isOpen = true;
  let ending = '';           // 끝난 뒤의 상태 글
  let timer = timers.set(tick, 50);

  /** 1초마다 다음 1초 뒤의 자리로 보낸다. 그 사이는 CSS가 잇는다. 끝을 알 수 없어 갈수록 천천히 간다. */
  function tick() {
    const seconds = (now() - appeared) / 1000 + 1;
    taxi.style.setProperty('transform', `translateX(${((seconds / (seconds + 12)) * 100).toFixed(2)}%)`);
    renderClock();
    timer = timers.set(tick, 1000);
  }

  function renderClock() {
    const seconds = Math.floor((now() - Date.parse(message.created_at)) / 1000);
    setText(clock, Number.isNaN(seconds) ? '' : elapsedText(Math.max(0, seconds)));
  }

  function render() {
    const { visible, hidden, active, text } = stepsOf(message);
    const isCut = Boolean(message.activities_truncated);
    list.hidden = !isOpen || !visible.length;
    earlier.hidden = !hidden && !isCut;
    setText(earlier, isCut ? '오래된 활동은 생략됐어요' : `이전 ${hidden}단계`);
    drawSteps(visible);
    line.classList.toggle('chatrow-line-idle', !visible.length && !ending);
    setText(status, ending || (!isOpen && active ? stepText(active) : text));
    fold.hidden = !visible.length;
    if (fold.dataset.open !== String(isOpen)) {
      fold.dataset.open = String(isOpen);
      fold.setAttribute('aria-expanded', String(isOpen));
      fold.setAttribute('aria-label', isOpen ? '단계 접기' : '단계 펼치기');
      fold.replaceChildren(isOpen ? icon('chevron-up') : icon('chevron-down'));
    }
  }

  function drawSteps(visible) {
    const kept = new Set(visible.map(({ activity }) => activity.id));
    for (const [id, step] of steps) if (!kept.has(id)) { step.node.remove(); steps.delete(id); }
    for (const { activity, number } of visible) {
      let step = steps.get(activity.id);
      if (!step) { step = createStep(number); steps.set(activity.id, step); list.append(step.node); }
      step.update(activity);
    }
  }

  return {
    node,
    update(next) {
      message = next;
      status.dataset.state = message.state;
      render();
      renderClock();
    },
    finish(text) {
      timers.clear(timer);
      ending = text;
      render();
    },
    depart(text) {
      ending = text;
      node.classList.add('chatrow-departed');
      render();
    },
    destroy: () => timers.clear(timer),
  };
}

/** 보일 단계: 진행 중인 것과 끝난 것 가운데 최근 3개. 생각은 단계가 아니다. */
function stepsOf({ activities = [], text }) {
  const rows = activities.filter(({ kind }) => kind !== 'thinking').map((activity, index) => ({ activity, number: index + 1 }));
  const finished = rows.filter(({ activity }) => activity.state !== 'running');
  const recent = new Set(finished.slice(-PAST_STEPS));
  const visible = rows.filter((row) => row.activity.state === 'running' || recent.has(row));
  const active = rows.findLast(({ activity }) => activity.state === 'running')?.activity ?? null;
  const thinking = activities.findLast(({ kind, state }) => kind === 'thinking' && state === 'running');
  let status = '작업 중';
  if (!active && (!visible.length || thinking)) {
    status = thinking ? thinking.label || '생각 중' : text ? '답변을 작성하고 있습니다' : '답변을 준비하고 있습니다';
  }
  return { visible, hidden: finished.length - recent.size, active, text: status };
}

function createStep(number) {
  const front = h('span', { class: 'chatrow-gate-face' });
  const back = h('span', { class: 'chatrow-gate-face chatrow-gate-back' }, 'OK');
  const gate = h('span', { class: 'chatrow-gate', role: 'img' }, h('i', { class: 'chatrow-gate-light' }), h('span', { class: 'chatrow-gate-card' }, front, back));
  const text = h('span', { class: 'chatrow-step-text' });
  const tail = h('span', { class: 'chatrow-step-tail' });
  const node = h('div', { class: 'chatrow-step' }, gate, text, tail);
  return {
    node,
    update(activity) {
      node.dataset.state = activity.state;
      gate.setAttribute('aria-label', `${number}단계 ${GATE_LABEL[activity.state]}`);
      setText(front, activity.state === 'failed' ? '✕' : String(number).padStart(2, '0'));
      setText(text, stepText(activity));
      setText(tail, [activity.state === 'failed' && STATE_LABEL.failed, durationText(activity)].filter(Boolean).join(' · '));
    },
  };
}

/** 끝난 답 아래의 '도구 2개 · 스킬 1개 사용'. 누르면 한 일이 펼쳐진다. */
function createUsage() {
  const node = h('div', { class: 'chatrow-usage', testid: 'message-activity' });
  let isOpen = false;
  let message = null;
  const draw = slot(node, (summary, activities, isCut, open) => [
    h('button', { class: 'chatrow-usage-toggle press tap', type: 'button', 'aria-expanded': String(open), on: { click: toggle } },
      open ? icon('chevron-down') : icon('chevron-right'), `${summary} 사용`),
    open && h('div', { class: 'chatrow-usage-list' }, activities.map(usageLine), isCut && h('p', { class: 'chatrow-note' }, '오래된 활동은 생략됐어요')),
  ]);

  function render() {
    const { activities = [] } = message;
    const count = (wanted) => activities.filter(({ kind }) => kind === wanted).length;
    const tools = count('tool');
    const skills = count('skill');
    const summary = [tools && `도구 ${tools}개`, skills && `스킬 ${skills}개`].filter(Boolean).join(' · ');
    if (!summary) return null;
    draw(summary, activities, Boolean(message.activities_truncated), isOpen);
    return node;
  }

  function toggle() {
    isOpen = !isOpen;
    render();
    node.firstChild.focus({ preventScroll: true });
  }
  /** 도구나 스킬을 쓰지 않았으면 그릴 것이 없다(null). */
  return { update(next) { message = next; return render(); } };
}

function usageLine(activity) {
  const { kind, name, label, state } = activity;
  const isThinking = kind === 'thinking';
  const browser = browserStep(activity);
  const context = browser ? browser.summary : activity.context;
  return h('div', { class: 'chatrow-used', data: { state } },
    isThinking ? icon('brain') : kind === 'skill' ? icon('file') : icon('sliders'),
    h('div', { class: 'chatrow-used-text' }, h('p', {}, browser?.action || label || (isThinking ? '생각 중' : name)),
      !isThinking && context && h('p', { class: 'chatrow-used-context' }, context)),
    h('span', { class: 'chatrow-used-state' }, [STATE_LABEL[state], durationText(activity)].filter(Boolean).join(' · ')));
}

/** 단계의 글(맥 FlightStep). */
function stepText(activity) {
  const { name, kind, state, context } = activity;
  const isSkillRead = name === 'skill_view' || name === 'skill_manage';
  const browser = browserStep(activity);
  const action = isSkillRead ? (name === 'skill_view' ? '스킬 읽기' : '스킬 관리')
    : browser?.action || ACTIONS.get(name) || (kind === 'skill' ? '스킬 확인' : '도구 사용');
  const summary = isSkillRead ? skillText(context) : browser ? browser.summary : context;
  const title = state === 'running' ? `${action} 중` : action;
  return summary ? `${title} · ${summary}` : title;
}

/** 브라우저 도구의 동작 이름과 보일 설명(맥 ActivityText.browserStep). 다른 도구면 null. */
function browserStep({ kind, name, context }) {
  if (kind !== 'tool' || !name.startsWith('browser_')) return null;
  if (name === 'browser_vault') return { action: '저장된 로그인·카드 입력', summary: null };
  // browser_type의 context는 설명이 아니라 화면에 입력한 글이다.
  return { action: '브라우저 조작', summary: name === 'browser_type' ? null : browserSummary(context) };
}

/** 사람이 읽을 설명만 고른다. 첫 줄 주석은 표시를 떼고, 코드 원문이나 주소로 보이면 null(맥 ActivityText.browserSummary). */
function browserSummary(context) {
  const text = (context ?? '').split(/\p{White_Space}+/u).filter(Boolean).join(' ').replace(/^(#+|\/\/)( |$)/, '');
  return !text || RAW_BROWSER_PATTERNS.some((pattern) => pattern.test(text)) ? null : text;
}

/** `<스킬 이름> → <파일 경로>`에서 이름은 40자까지만. */
function skillText(context) {
  const [skill, ...path] = (context || '').split(' → ').map((part) => part.trim().replace(/\s+/g, ' '));
  const letters = [...skill];
  const name = letters.length > SKILL_NAME_CHARS ? `${letters.slice(0, SKILL_NAME_CHARS - 1).join('')}…` : skill;
  return [name, path.join(' → ')].filter(Boolean).join(' · ');
}

function durationText({ started_at: start, ended_at: end }) {
  const seconds = Math.round((Date.parse(end) - Date.parse(start)) / 1000);
  if (Number.isNaN(seconds)) return '';
  return seconds <= 0 ? '1초 미만' : elapsedText(seconds);
}

function elapsedText(seconds) {
  const rest = seconds % 60;
  if (seconds < 60) return `${seconds}초`;
  return rest === 0 ? `${Math.floor(seconds / 60)}분` : `${Math.floor(seconds / 60)}분 ${rest}초`;
}

// ── 그리기 도우미 ──

/** 넘긴 값이 지난번과 같으면 그대로 두는 칸. */
function slot(node, build) {
  let shown;
  return (...values) => {
    const key = JSON.stringify(values);
    if (key === shown) return;
    shown = key;
    node.replaceChildren(...[build(...values)].flat(Infinity).filter(Boolean));
  };
}
