// 대화 화면. 메시지 줄은 id로 재사용하고, 바뀐 메시지의 바뀐 부분만 다시 그린다.
import { chatPieces } from '../artifacts.js';
import { LIMITS, errorText } from '../contract.js';
import { h, shortTime } from '../dom.js';
import { renderMarkdown } from '../markdown.js';
import { artifactChip, artifactDetail } from './artifact.js';

const NEAR_BOTTOM = 80;
const NEAR_TOP = 60;
const ANNOUNCE_CHARS = 300;
const SILENT_REPLIES = ['[silent]', 'silent', 'no_reply', 'no reply'];

export function mountChat(root, { store, session }) {
  const banner = h('div', { class: 'chat-banner' });
  const older = h('button', { class: 'btn chat-older', type: 'button', testid: 'older', on: { click: () => loadOlder(false) } });
  const list = h('div', { class: 'chat-list' });
  const body = h('div', { class: 'chat-body' }, older, list);
  const scroller = h('div', { class: 'chat-scroll' }, body);
  const empty = h('div', { class: 'chat-empty' });
  const latest = h('button', { class: 'btn chat-latest', type: 'button', testid: 'chat-latest', on: { click: toLatest } });
  const live = h('p', { class: 'sr-only chat-live', role: 'status', 'aria-live': 'polite' });
  root.replaceChildren(h('div', { class: 'chat' }, banner, h('div', { class: 'chat-stage' }, scroller, empty, latest)), live);

  /** 메시지 id → 줄 */
  let rows = new Map();
  let topicId = null;
  let loaded = false;        // 이 주제의 첫 페이지를 그렸는가
  let lastSeq = -1;
  let stick = true;          // 맨 아래를 따라가는가
  let unseen = false;
  let lastTop = 0;
  let touching = false;
  let olderRequest = null;   // 진행 중인 이전 글 요청(주제가 바뀌면 버린다)
  let autoCursor = null;     // 자동으로 이미 불러 본 위치. 실패해도 같은 요청을 되풀이하지 않는다
  let emptyKey = null;
  let bannerKey = null;
  let opener = null;         // 결과물을 연 칩. 보기를 닫으면 초점을 돌려준다

  function openArtifact(chip, button) {
    opener = button;
    session.openArtifact(chip);
  }

  function render() {
    const state = store.get();
    if (opener && !state.artifact) {
      opener.focus({ preventScroll: true });
      opener = null;
    }
    // 스크롤 알림보다 그리기가 먼저 올 수 있어 움직인 자리를 먼저 읽는다.
    if (state.topicId !== topicId) reset(state.topicId); else readPosition();
    // 주제를 막 바꾼 순간에는 chat이 아직 이전 주제의 것일 수 있다.
    const chat = topicId !== null && state.chat.topicId === topicId ? state.chat : null;
    const items = chat ? chat.items : [];
    const anchor = stick ? null : findAnchor();

    const grown = renderRows(items, state);
    older.hidden = !chat?.before || items.length === 0;
    older.disabled = Boolean(chat?.loadingOlder);
    older.textContent = chat?.loadingOlder ? '불러오는 중…' : '이전 글 보기';
    renderEmpty(state, chat);
    renderBanner(chat && items.length > 0 ? chat.error : null);

    if (stick) follow();
    else {
      if (anchor) scroller.scrollTop += anchor.node.getBoundingClientRect().top - anchor.top;
      if (grown) unseen = true;
    }
    lastTop = scroller.scrollTop;
    showLatest();
    autoOlder();
  }

  function reset(next) {
    topicId = next;
    rows = new Map();
    list.replaceChildren();
    live.textContent = '';
    loaded = false; lastSeq = -1; stick = true; unseen = false; olderRequest = null; autoCursor = null;
  }

  /** 줄을 맞춘다. 끝에 새 글이 붙었거나 마지막 글이 바뀌었으면 true. */
  function renderRows(items, state) {
    const visible = items.filter((message) => !isSilent(message));
    const seen = new Set(visible.map((message) => message.id));
    for (const [id, row] of rows) if (!seen.has(id)) { row.node.remove(); rows.delete(id); }

    const lastId = items.at(-1)?.id;
    let grown = false;
    let cursor = list.firstChild;
    for (const message of visible) {
      let row = rows.get(message.id);
      const before = row?.message;
      if (!row) { row = createRow(message, openArtifact); rows.set(message.id, row); }
      const changed = before !== message;
      row.update(message, { projects: state.projects, projectId: state.projectId, isLast: message.id === lastId });
      if (row.node === cursor) cursor = cursor.nextSibling;
      else list.insertBefore(row.node, cursor);

      if (loaded && changed) {
        const isNew = !before && message.seq > lastSeq;
        if (isNew && message.author_kind === 'user' && !message.route) stick = true;
        if (isNew || (before && message.id === lastId)) grown = true;
        if (message.author_kind === 'agent' && message.state === 'completed' && message.text && (isNew || before?.state === 'streaming')) {
          const said = row.pieces.map(({ text, chip }) => (chip ? `${chip.title}, ${artifactDetail(chip)}` : text)).join('\n');
          live.textContent = `${nameOf(message.author_profile, state)}: ${said.slice(0, ANNOUNCE_CHARS)}`;
        }
      }
    }
    if (items.length) { loaded = true; lastSeq = Math.max(lastSeq, items.at(-1).seq); }
    else if (state.chat.topicId === topicId && !state.chat.loading) loaded = true;
    return grown;
  }

  function renderEmpty(state, chat) {
    let key = '';
    if (topicId === null) key = state.projectId === null ? 'project' : 'topic';
    else if (list.firstChild) key = '';
    else if (!chat || chat.loading) key = 'loading';
    else if (chat.error) key = `error:${errorText(chat.error)}`;
    else key = 'none';
    if (key === emptyKey) return;
    emptyKey = key;
    empty.hidden = key === '';
    empty.replaceChildren();
    if (key === 'project' || key === 'topic') {
      empty.append(h('p', {}, key === 'project' ? '프로젝트와 주제를 고르면 대화가 보여요.' : '주제를 고르면 대화가 보여요.'),
        h('button', { class: 'btn', type: 'button', on: { click: () => session.openList() } }, '주제 고르기'));
    } else if (key === 'loading') empty.append(h('p', { role: 'status' }, '대화를 불러오는 중…'));
    else if (key === 'none') empty.append(h('p', {}, '아직 글이 없어요. 아래에서 첫 글을 보내 보세요.'));
    else if (key) empty.append(h('p', { class: 'error-text', role: 'alert' }, errorText(chat.error)), reloadButton());
  }

  function renderBanner(error) {
    const key = error ? errorText(error) : '';
    if (key === bannerKey) return;
    bannerKey = key;
    banner.hidden = !key;
    banner.replaceChildren(...(key ? [h('p', { class: 'error-text', role: 'alert' }, key), reloadButton()] : []));
  }

  function reloadButton() {
    return h('button', { class: 'btn', type: 'button', testid: 'chat-reload', on: { click: () => session.reload() } }, '다시 읽기');
  }

  // ── 스크롤 ──

  const distance = () => scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop;

  /** 손가락이 닿아 있는 동안에는 끌어내리지 않는다(글 조각이 이어질 때 위로 올릴 수 있게). */
  function follow() {
    if (touching) return;
    scroller.scrollTop = scroller.scrollHeight;
    lastTop = scroller.scrollTop;
    unseen = false;
  }

  function toLatest() {
    stick = true;
    follow();
    showLatest();
  }

  function showLatest() {
    latest.hidden = stick || !list.firstChild;
    latest.textContent = unseen ? '새 글 ↓' : '맨 아래로 ↓';
  }

  /** 보이는 첫 줄. 사파리에는 overflow-anchor가 없어 앞에 글이 붙으면 직접 되돌린다. */
  function findAnchor() {
    const top = scroller.getBoundingClientRect().top;
    for (const node of list.children) {
      const rect = node.getBoundingClientRect();
      if (rect.bottom > top) return { node, top: rect.top };
    }
    return null;
  }

  /** 키보드나 글 조각으로 높이만 바뀐 때는 따라가기를 풀지 않는다. 위로 움직였을 때만 푼다. */
  function readPosition() {
    const top = scroller.scrollTop;
    if (distance() <= NEAR_BOTTOM) { stick = true; unseen = false; } else if (top < lastTop) stick = false;
    lastTop = top;
  }

  function onScroll() {
    readPosition();
    showLatest();
    autoOlder();
  }

  function onTouch(event) {
    touching = event.touches.length > 0;
    if (!touching && stick) follow();
  }

  function autoOlder() { if (scroller.scrollTop <= NEAR_TOP) loadOlder(true); }

  function loadOlder(auto) {
    const { chat } = store.get();
    if (topicId === null || chat.topicId !== topicId || !chat.before || !chat.items.length) return;
    if (chat.loading || chat.loadingOlder || olderRequest) return;
    if (auto && (chat.error || autoCursor === chat.before)) return;
    autoCursor = chat.before;
    const request = {};
    olderRequest = request;
    const done = () => {
      if (olderRequest !== request) return;
      olderRequest = null;
      autoOlder();
    };
    Promise.resolve(session.loadOlder()).then(done, done);
  }

  scroller.addEventListener('scroll', onScroll, { passive: true });
  for (const name of ['touchstart', 'touchend', 'touchcancel']) scroller.addEventListener(name, onTouch, { passive: true });
  const resize = new ResizeObserver(() => { if (stick) follow(); });
  resize.observe(scroller);
  resize.observe(body);

  render();
  const unsubscribe = store.subscribe(render);
  return () => {
    unsubscribe();
    resize.disconnect();
    olderRequest = {};
    root.replaceChildren();
  };
}

/** 맥 앱처럼 "답할 것 없음" 표시만 있는 직원 답은 보이지 않는다. 실패한 답은 숨기지 않는다. */
function isSilent(message) {
  return message.author_kind === 'agent' && !message.card && message.state !== 'failed' && message.text.length <= 64
    && SILENT_REPLIES.includes(message.text.trim().toLowerCase());
}

function nameOf(profile, { projects, projectId }) {
  const current = projects.find((project) => project.id === projectId);
  for (const project of [current, ...projects]) {
    const member = project?.members?.find((item) => item.profile === profile);
    if (member) return member.display_name || profile;
  }
  return profile || '직원';
}

/** 본문의 조각. 내 글은 결과물 모양이 있어도 글로 둔다. */
function piecesOf(message) {
  const text = message.text || message.card?.markdown || '';
  if (!text) return [];
  return message.author_kind === 'user' ? [{ text }] : chatPieces(text, message.artifacts, message.state === 'streaming');
}

function createRow(first, openArtifact) {
  const mine = first.author_kind === 'user';
  const node = h('article', { class: `chat-row ${mine ? 'chat-row-user' : 'chat-row-agent'}`, testid: 'message', data: { messageId: first.id } });
  const slots = {};
  for (const name of ['head', 'text', 'extra', 'state']) {
    slots[name] = { node: h('div', { class: `chat-slot chat-slot-${name}` }), key: null };
    node.append(slots[name].node);
  }
  /** key가 같으면 그대로 둔다. 진행 표시의 움직임과 선택한 글자가 글 조각마다 끊기지 않는다. */
  const fill = (name, key, build) => {
    const slot = slots[name];
    const next = JSON.stringify(key);
    if (slot.key === next) return;
    slot.key = next;
    slot.node.replaceChildren(...[build()].flat().filter(Boolean));
  };
  const row = { node, message: null, pieces: [], update };
  let projects = null;
  let wasLast = null;

  function update(message, context) {
    if (row.message === message && projects === context.projects && wasLast === context.isLast) return;
    if (row.message !== message) row.pieces = piecesOf(message);
    row.message = message;
    projects = context.projects;
    wasLast = context.isLast;
    node.dataset.state = message.state;

    const time = shortTime(message.created_at);
    if (mine) {
      const byHead = message.route?.authored === 'head';
      const receivers = receiverText(message, context);
      fill('head', [byHead], () => (byHead ? h('span', { class: 'chat-badge chat-badge-head' }, '헤드가 쓴 글') : h('span', { class: 'sr-only' }, '내가 쓴 글')));
      fill('extra', [message.attachments, time, receivers], () => [
        ...attachmentLines(message), h('p', { class: 'chat-meta' }, [receivers, time].filter(Boolean).join(' · '))]);
    } else {
      const name = nameOf(message.author_profile, context);
      const handOff = context.isLast && Boolean(message.card?.next?.length);
      const delegations = (message.delegations || []).map((item) => (
        `→ ${nameOf(item.profile, context)} · ${[item.flight_code, item.title].filter(Boolean).join(' ')}`));
      fill('head', [name, time, message.cleared], () => [
        h('span', { class: 'chat-name' }, name), h('time', { class: 'chat-meta', datetime: message.created_at }, time),
        message.cleared && h('span', { class: 'chat-badge chat-badge-cleared', title: '허락한 일' }, 'CLEARED')]);
      fill('extra', [message.attachments, handOff, delegations], () => [
        ...attachmentLines(message),
        ...delegations.map((line) => h('p', { class: 'chat-delegation' }, line)),
        handOff && h('p', { class: 'chat-card-guide' }, '승인·거절은 맥 앱에서 해 주세요')]);
    }

    // 조각으로 견주므로 만드는 중인 결과물의 안쪽 글이 늘어나는 동안에는 다시 그리지 않는다.
    fill('text', row.pieces, () => {
      if (!row.pieces.length) return null;
      const isLong = row.pieces.reduce((total, { text = '' }) => total + text.length, 0) >= LIMITS.renderPlainChars;
      return h('div', { class: `chat-bubble md${mine ? ' md-on-dark' : ''}`, testid: 'message-text' },
        row.pieces.map(({ text, chip }) => (chip ? artifactChip(chip, openArtifact) : renderMarkdown(text, isLong))));
    });

    const line = stateLine(message);
    fill('state', [message.state, line], () => line && h('p', {
      class: `chat-state chat-state-${message.state}`, testid: 'message-state', data: { state: message.state },
    }, message.state === 'streaming' && h('span', { class: 'chat-progress', 'aria-hidden': 'true' }, h('i'), h('i'), h('i')), h('span', {}, line)));
  }
  return row;
}

function stateLine(message) {
  if (message.state === 'streaming') return message.activities?.at(-1)?.label || '답을 쓰고 있어요';
  if (message.state === 'failed') return ['답하지 못했어요', message.error?.message].filter(Boolean).join(' · ');
  return message.state === 'cancelled' ? '중단했어요' : '';
}

function attachmentLines(message) {
  return (message.attachments || []).map((item) => h('p', { class: 'chat-attachment' }, `첨부 · ${item.name}`));
}

/** 직원이 한 명뿐이면 누구에게 갔는지 적지 않는다. */
function receiverText(message, context) {
  const members = context.projects.find((project) => project.id === context.projectId)?.members || [];
  if (members.length === 1 || !message.recipients?.length) return '';
  return `${message.recipients.map((profile) => nameOf(profile, context)).join(', ')}에게`;
}
