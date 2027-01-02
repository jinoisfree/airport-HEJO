// 대화 목록과 스크롤. 한 줄의 모양은 chatrow.js가 맡고, 여기서는 줄을 맞추고 보는 자리를 지킨다.
// 자리는 배치가 끝난 뒤(ResizeObserver) place() 한곳에서만 고친다. 그리는 동안에는 높이와 위치를 읽지 않는다.
import { errorText } from '../contract.js';
import { buttonState } from '../customercard.js';
import { h, icon } from '../dom.js';
import { isReply, isSilent } from '../store.js';
import { artifactDetail } from './artifact.js';
import { createRow, nameOf, openTopicOf } from './chatrow.js';

const LEAVE_PX = 8;       // 맥의 맨 아래 판정. 이보다 위로 올리면 따라가지 않는다
const ARRIVE_PX = 40;     // 답이 늘어나는 동안에는 손가락으로 끝에 딱 닿기 어렵다
const PRELOAD_PX = 720;   // 맨 위에 닿기 전에 이전 글을 미리 읽는다. 머리 뒤로 비워 둔 위 여백을 지나는 거리까지 더한 값이다
const FIRST_ROWS = 12;    // 주제를 열 때 바로 그리는 줄. 나머지는 프레임마다 STEP_ROWS씩 붙여 화면이 멈추지 않게 한다
const STEP_ROWS = 6;
const SETTLE_MS = 120;    // 이만큼 스크롤이 없으면 관성이 끝난 것으로 본다
const ENTER = { duration: 300, easing: 'ease-out' };
const PUSH_PX = 160;
const ANNOUNCE_CHARS = 300;
const NONE = Object.freeze([]);

/** 문구는 맥 LightTerminalView와 같다. 설정을 여는 버튼은 갈 곳이 없어 안내 글로 바꿨다. */
const CONNECT = {
  loading: { glyph: spinner, text: '관제실에 연결하는 중…' },
  offline: { glyph: () => icon('network-off'), text: '서버 연결을 확인해 주세요.', action: '다시 연결' },
  missing: { glyph: () => icon('airplane'), text: '관제실에서 헤드를 지정해 주세요.', hint: '헤드는 맥 앱 설정에서 정할 수 있어요.', action: '다시 읽기' },
  error: { glyph: () => icon('airplane'), text: '관제실 정보를 읽지 못했어요.', action: '다시 읽기' },
};

export function mountChat(root, deps) {
  const { store, session, ui, now, macPreview } = deps;
  const failureText = h('p', {});
  const failureRetry = h('button', { class: 'chat-retry press tap', type: 'button', testid: 'chat-reload', on: { click: retry } }, '재시도');
  const failure = h('div', { class: 'chat-failure', role: 'alert', hidden: true }, icon('warning'), failureText, failureRetry);
  const older = h('button', { class: 'chat-older press tap', type: 'button', testid: 'older', hidden: true, on: { click: () => loadOlder(false) } });
  const list = h('div', { class: 'chat-list' });
  const body = h('div', { class: 'chat-body' }, older, list);
  const scroller = h('div', { class: 'chat-scroll' }, body);
  const screen = h('div', { class: 'chat-screen' });
  const latestText = h('span', {});
  const latest = h('button', { class: 'chat-latest press tap', type: 'button', testid: 'chat-latest', hidden: true, on: { click: toLatest } }, icon('arrow-down'), latestText);
  const live = h('p', { class: 'sr-only chat-live', role: 'status', 'aria-live': 'polite' });
  const card = root.parentElement;
  root.replaceChildren(h('div', { class: 'chat' }, failure, h('div', { class: 'chat-stage' }, scroller, screen, latest)), live);

  const calm = window.matchMedia('(prefers-reduced-motion: reduce)');
  /** 주제 id → 읽던 줄 {id, seq, offset}. 맨 아래에 있던 주제는 없다. 메모리에만 둔다. */
  const places = new Map();

  let topicId = null;
  let entries = new Map();   // 메시지 id → {row, message}
  let shown = [];            // 그린 줄. 화면 순서와 같다
  const days = new Map();    // 날짜 줄의 글자 → 노드. 글이 아니라서 shown과 entries에 넣지 않는다
  let low = null;            // 그린 범위의 첫 순번과 마지막 순번. 끝까지 그렸으면 high는 Infinity
  let high = Infinity;
  let drawn = NONE;          // 마지막으로 그린 chat.items
  let buttons = null;        // 마지막 글인 고객 카드의 버튼 상태
  let hasMoreAbove = false;  // 받아 두었지만 아직 붙이지 않은 앞의 글이 있다
  let fillFrame = 0;
  let loaded = false;        // 이 주제의 첫 페이지를 그렸는가
  let lastSeq = -1;
  let stick = true;          // 맨 아래를 따라가는가
  let anchor = null;         // 따라가지 않을 때 지키는 줄 {id, seq, deliveryId, offset}
  let lastTop = 0;           // 마지막으로 알거나 정한 스크롤 자리
  let hasArrival = false;    // 끝에 새 줄이 붙었다. 다음 자리 맞추기에서 위의 글을 밀어 올린다
  let unseen = false;
  let touching = false;
  let sliding = null;                      // 새 줄만큼 목록을 밀어 올리는 움직임
  let settling = null;       // 관성이 끝나기를 기다리는 타이머
  let isFocusing = false;
  let olderRequest = null;   // 진행 중인 이전 글 요청(주제가 바뀌면 버린다)
  let autoCursor = null;     // 자동으로 이미 불러 본 위치. 실패해도 같은 요청을 되풀이하지 않는다
  let olderFailed = false;
  let retrying = false;
  let reply = null;          // 끝난 마지막 답의 줄. 보이면 본 것으로 표시한다
  let isReplyVisible = false;
  let preview = null;         // 미니 모니터를 붙인 답
  let pressedChip = null;
  let opener = null;         // 결과물을 연 칩. 보기를 닫으면 초점을 돌려준다
  let screenKey = '';
  let olderKey = '';
  let head = 0;              // 머리가 가린 높이. 끼어든 내 글을 그 바로 아래에 둔다
  let dock = -1;             // 대화 위에 떠 있는 것들의 높이
  let sight = null;
  const rowsChanged = watch();
  const stateChanged = watch();

  function render() {
    const state = store.get();
    const isNewTopic = state.topicId !== topicId;
    const topic = openTopicOf(state, session);
    if (!stateChanged(state.topicId, state.chat, state.projects, state.projectId, state.photos, state.ratings, state.settingAnswers, state.smsAnswers, state.choiceAnswers, state.deliveries, state.sends, state.sentSeq, topic,
      state.focusPending, state.head, state.stream, state.topics, state.artifact, state.unread, state.sheet, state.drawer, state.confirm, state.expired,
      state.phase, state.user, state.epoch, state.secureScreen, retrying)
      && !fillFrame && !hasMoreAbove) return;
    cancelAnimationFrame(fillFrame);
    fillFrame = 0;
    returnFocus(state.artifact);
    if (isNewTopic) reset(state.topicId);
    // '확인 필요'에서 열면 카드는 목록 밖에 있으므로 맨 아래로만 내린다. 첫 카드로 옮기는 일은 approvals.js가 한다.
    const isFocused = topicId !== null && state.focusPending === topicId;
    if (isFocused && !isFocusing) { pin(); placeLater(); }
    isFocusing = isFocused;

    // 주제를 막 바꾼 순간에는 chat이 아직 이전 주제의 것일 수 있다.
    const chat = topicId !== null && state.chat.topicId === topicId ? state.chat : null;
    const items = chat ? chat.items : NONE;
    buttons = buttonsOf(state, topic, items.at(-1), buttons);
    const isCustomer = topic?.origin?.kind === 'customer';
    const isInstagram = isCustomer && topic.origin.source === 'instagram';
    const isSecret = Boolean(topic?.secret);
    if (rowsChanged(topicId, items, state.projects, state.projectId, state.photos, state.ratings, state.settingAnswers, state.smsAnswers, state.choiceAnswers, state.deliveries, state.stream, chat?.latestUnconfirmed, chat?.deliveryQueue, buttons, isCustomer, isInstagram, isSecret)
      || hasMoreAbove || high !== Infinity) renderRows(items, state, chat, { isCustomer, isInstagram, isSecret });
    watchPreview(state, topic);
    renderOlder(chat);
    renderFailure(chat ? chat.error : null);
    renderScreen(screenOf(state, chat));
    // 숨은 답만 있는 첫 페이지는 높이가 바뀌지 않아 place()가 불리지 않을 수 있다.
    if (!shown.length && chat?.before) loadOlder(true);
    showLatest();
    markSeen();
  }

  function reset(next) {
    topicId = next;
    for (const { row } of entries.values()) row.destroy();
    entries = new Map();
    days.clear();
    list.replaceChildren();
    live.textContent = '';
    shown = []; low = null; high = Infinity; hasMoreAbove = false; loaded = false; lastSeq = -1;
    hasArrival = false; unseen = false; olderRequest = null; autoCursor = null; olderFailed = false;
    anchor = places.get(next) || null;
    session.setReading(next, anchor?.seq);
    stick = anchor === null;
    placeLater();
  }

  // ── 줄 ──

  function renderRows(items, state, chat, { isCustomer, isInstagram, isSecret }) {
    const visible = items.filter((message) => !isSilent(message));
    const queue = state.stream === 'live' && Array.isArray(chat?.deliveryQueue) ? deliveriesByMessage(chat.deliveryQueue) : null;
    const range = extend(visible);
    const kept = new Set(range.map((message) => message.id));
    for (const [id, { row }] of entries) {
      if (kept.has(id)) continue;
      row.destroy();
      row.node.remove();
      entries.delete(id);
    }
    // 불러온 글 전체가 아니라 그린 글로 정한다. 아직 붙이지 않은 앞의 글 때문에 줄이 먼저 빠지면 보던 자리가 밀린다.
    const today = new Date(now());
    const labels = new Map([...dayStarts(range)].map(([id, date]) => [id, dayLabel(date, today)]));
    const used = new Set(labels.values());
    for (const [label, node] of days) if (!used.has(label)) { node.remove(); days.delete(label); }

    const lastId = items.at(-1)?.id;
    const latestId = visible.findLast(isReply)?.id;
    const solo = soloOf(state);
    const drawnSeq = range.findLast(({ id }) => entries.has(id))?.seq ?? -1; // 이미 그려 둔 줄 가운데 마지막 순번
    let cursor = list.firstChild;
    /** 차례가 이미 맞으면 다시 끼우지 않는다. */
    const seat = (node) => {
      if (node === cursor) cursor = cursor.nextSibling;
      else list.insertBefore(node, cursor);
    };
    shown = range.map((message) => {
      // 분리 뒤 기존 id는 새 답이 쓴다. 읽던 순번과 전달이 같은 앞 답에 자리를 넘긴다.
      if (message.reply_part && anchor?.deliveryId && anchor.seq === message.seq
          && anchor.deliveryId === message.delivery_id && anchor.id !== message.id) hold(message, anchor.offset);
      let entry = entries.get(message.id);
      const before = entry?.message;
      if (!entry) { entry = { row: createRow(message, deps), message: null }; entries.set(message.id, entry); }
      const { row } = entry;
      const hadText = row.pieces.length > 0;
      entry.message = message;
      row.update(message, contextOf(message, state, {
        isCustomer, isInstagram, isSecret, buttons: message.id === lastId ? buttons : null,
        isSolo: solo !== null && message.author_profile === solo, isLatest: message.id === latestId,
      }, queue));
      if (labels.has(message.id)) seat(dayNode(labels.get(message.id)));
      seat(row.node);
      if (loaded && before !== message) arrive(entry, before, { hadText, isLast: message.id === lastId, isInserted: message.seq < drawnSeq, state });
      return entry;
    });

    if (items.length) { loaded = true; lastSeq = Math.max(lastSeq, items.at(-1).seq); }
    else if (chat && !chat.loading) loaded = true;
    // 아래를 다 그리기 전에는 마지막 답이 어느 것인지 모른다.
    watchReply(high === Infinity ? shown.findLast(({ message }) => isReply(message))?.row.node ?? null : null);
    drawn = items;
  }

  function dayNode(label) {
    if (!days.has(label)) days.set(label, h('div', { class: 'chat-day', role: 'separator', 'aria-label': label }, label));
    return days.get(label);
  }

  /** 그릴 범위. 보는 자리부터 그리고 나머지는 프레임마다 나눠 붙인다. */
  function extend(visible) {
    const count = visible.length;
    // 움직이는 중에 앞을 늘리고 자리를 고치면 사파리가 관성을 끊는다. 멈춘 뒤에 붙인다.
    const isMoving = touching || settling !== null;
    let start = count;
    let end = count;
    if (low === null) {
      if (!stick) end = nearest(visible, anchor.seq) + FIRST_ROWS;
      start = stick ? count - FIRST_ROWS : end - FIRST_ROWS - STEP_ROWS;
    } else {
      const first = visible.findIndex(({ seq }) => seq >= low);
      if (first >= 0) start = first;
      if (!isMoving) start -= STEP_ROWS;
      // 아래에 붙는 글은 보는 자리를 밀지 않는다.
      end = visible.findLastIndex(({ seq }) => seq <= high) + 1 + STEP_ROWS;
    }
    start = Math.max(0, start);
    end = Math.min(count, end);
    hasMoreAbove = start > 0;
    low = visible[start]?.seq ?? null;
    high = end === count ? Infinity : visible[end - 1].seq;
    if (high !== Infinity || (hasMoreAbove && !isMoving)) renderNext();
    return visible.slice(start, end);
  }

  function renderNext() {
    fillFrame ||= requestAnimationFrame(render);
  }

  /** 끝에 새로 붙었거나 바뀐 글: 따라갈지 정하고, 나타나는 움직임을 걸고, 화면 낭독기에 알린다. */
  function arrive({ row, message }, before, { hadText, isLast, isInserted, state }) {
    const isMine = message.author_kind === 'user';
    const isNew = !before && message.seq > lastSeq;
    // 쓰는 중인 답 앞에 끼어든 내 글은 맨 아래로 가면 답에 밀려 보이지 않는다. 그 글을 화면 위쪽에 둔다.
    // 손가락이 닿아 있는 동안에는 자리를 옮기지 않으므로 맞추지 않는다.
    const isHeld = isNew && isMine && !message.route && isInserted && !touching;
    if (isHeld) hold(message, head);
    else if (isNew && isMine && !message.route) pin();
    if (isNew) hasArrival = true;
    if ((isNew || (before && isLast)) && !stick) unseen = true;
    if (isNew || (before && !hadText && row.pieces.length > 0)) enter(row.node, isMine, isHeld);
    if (!isMine && message.state === 'completed' && (message.text || row.pieces.length) && (isNew || before?.state === 'streaming')) {
      const said = row.pieces.map(({ text, chip }) => (chip ? `${chip.title}, ${artifactDetail(chip)}` : text)).join('\n')
        || (message.choice_cards ? '고르기 카드' : message.sms_cards ? '문자 확인 카드' : '');
      live.textContent = `${nameOf(message.author_profile, state)}: ${said.slice(0, ANNOUNCE_CHARS)}`;
    }
  }

  /** 맥 BubbleEntrance와 같은 값. 내 글은 줄 전체가, 직원 글은 말풍선만 움직인다. 자리를 맞출 줄(isHeld)은 위아래로 움직이면 자리가 어긋나게 읽힌다. */
  function enter(node, isMine, isHeld) {
    if (calm.matches) return;
    const from = isHeld ? 'scaleX(1.12)' : isMine ? 'translateY(16px) scaleX(1.12)' : 'translateY(10px)';
    const target = isMine ? node : node.querySelector('[data-testid="message-text"]');
    target?.animate([{ transform: from, transformOrigin: '100% 100%', opacity: 0 }, { transform: 'none', transformOrigin: '100% 100%', opacity: 1 }], ENTER);
  }

  function renderOlder(chat) {
    older.hidden = shown.length === 0 || !(chat?.before || hasMoreAbove);
    const isLoading = Boolean(chat?.loadingOlder) || hasMoreAbove;
    const key = isLoading ? 'loading' : 'ready';
    if (key === olderKey) return;
    olderKey = key;
    older.disabled = isLoading;
    older.replaceChildren(...(isLoading ? [spinner(), '불러오는 중…'] : ['이전 글 보기']));
  }

  // ── 상태 화면 ──

  function renderFailure(error) {
    failure.hidden = !error;
    failureRetry.disabled = retrying;
    if (!error) { olderFailed = false; return; }
    const text = `대화를 불러오지 못했어요 · ${errorText(error)}`;
    if (failureText.textContent !== text) failureText.textContent = text;
  }

  /** 줄이 없을 때 그 자리에 보일 것. */
  function screenOf(state, chat) {
    if (topicId !== null) {
      if (shown.length) return '';
      if (!chat || chat.loading) return 'reading';
      if (chat.error) return '';
      return chat.before ? 'reading' : 'none';
    }
    const { projectId, head, stream, topics } = state;
    const isHead = projectId === null || projectId === head.projectId;
    if (retrying) return isHead ? 'loading' : 'reading';
    if (projectId !== null && !topics.loading && !topics.error) return 'topic';
    if (stream === 'reconnecting') return 'offline';
    if (projectId !== null && topics.error) return isHead ? 'error' : 'topics';
    if (projectId === null && (head.state === 'missing' || head.state === 'error')) return head.state;
    return isHead ? 'loading' : 'reading';
  }

  function renderScreen(key) {
    if (key === screenKey) return;
    screenKey = key;
    if (key === '') screen.replaceChildren();
    else if (key === 'reading') screen.replaceChildren(h('p', { class: 'chat-reading', role: 'status' }, spinner(), '대화를 불러오는 중…'));
    else if (key === 'none') screen.replaceChildren(h('p', { class: 'chat-none', testid: 'chat-empty' }, '아직 대화가 없어요. 아래에서 첫 메시지를 보내 보세요.'));
    else if (key === 'topic') {
      screen.replaceChildren(h('div', { class: 'chat-card', testid: 'chat-empty' }, icon('airplane'),
        h('p', { class: 'chat-dim' }, '주제를 고르거나 새 주제를 만드세요'),
        h('button', { class: 'btn press', type: 'button', on: { click: () => ui.openDrawer() } }, '주제 고르기')));
    } else {
      const isTopics = key === 'topics';
      const state = isTopics ? 'error' : key;
      const { glyph, text, hint, action } = CONNECT[state];
      screen.replaceChildren(h('div', { class: 'chat-card', testid: 'chat-connect', data: { state }, role: state === 'loading' ? 'status' : 'alert' }, glyph(),
        h('p', {}, isTopics ? `주제를 불러오지 못했어요 · ${errorText(store.get().topics.error)}` : text), hint && h('p', { class: 'chat-dim' }, hint),
        action && h('button', { class: 'btn press', type: 'button', testid: 'chat-connect-retry', on: { click: retry } }, action)));
    }
  }

  async function retry() {
    if (retrying) return;
    retrying = true;
    render();
    try {
      await (olderFailed ? loadOlder(false) : session.reload());
    } finally {
      retrying = false;
      render();
    }
  }

  // ── 자리 ──

  /** 배치가 끝난 뒤에 불리므로 여기서 위치를 읽어도 배치를 다시 계산하지 않는다. */
  function place() {
    const before = lastTop;
    lastTop = scroller.scrollTop;
    const bottom = scroller.scrollHeight - scroller.clientHeight;
    const node = stick ? null : anchorNode();
    const top = node ? topIn(node) - (entries.has(anchor.id) ? anchor.offset : 0) : lastTop;
    // 끼어든 내 글 뒤의 답이 짧거나 화면이 커져 맨 아래까지 함께 보이면 평소처럼 따라간다.
    // 아래를 다 그리기 전이나 읽던 글을 아직 받지 못한 동안의 맨 아래는 임시 자리라 보지 않는다.
    if (node && high === Infinity && entries.has(anchor.id) && top >= bottom) { pin(); showLatest(); }
    if (!stick) moveTo(top);
    else if (!touching) {
      // 손가락이 닿아 있는 동안에는 끌어내리지 않는다(답이 이어질 때 위로 올릴 수 있게).
      moveTo(bottom);
      if (hasArrival) push(lastTop - before);
      unseen = false;
    }
    if (!touching) hasArrival = false;
    autoOlder();
  }

  function moveTo(top) {
    if (Math.abs(top - lastTop) < 0.5) return;
    scroller.scrollTop = top;
    lastTop = scroller.scrollTop;
  }

  /** 다시 지켜보기 시작하면 크기가 그대로여도 이번 배치 뒤에 한 번 불린다. */
  function placeLater() {
    resize.unobserve(body);
    resize.observe(body, { box: 'border-box' });
  }

  /**
   * 대화를 가린 높이를 잰다. 카드·통화 줄·입력창이 가린 만큼 아래를 비우면 본문의 크기가 바뀌어 같은 프레임에 place()가 자리를 맞춘다.
   * 머리의 높이는 chat.css의 scroll-margin-top이 정하고, 화면 크기가 바뀔 때만 달라진다.
   */
  function measureCover() {
    const above = parseFloat(getComputedStyle(scroller).scrollMarginTop) || 0;
    const below = dockHeight();
    if (above === head && below === dock) return;
    head = above;
    dock = below;
    card.style.setProperty('--dock', `${dock}px`);
    sight?.disconnect();
    sight = new IntersectionObserver(onSight, { root: scroller, rootMargin: `-${head}px 0px -${dock}px 0px` });
    if (reply) sight.observe(reply);
    if (preview) sight.observe(macPreview.slot);
  }

  /** 새 줄만큼 내려간 거리를 되돌려 그린 뒤 제자리로 밀어 올린다. */
  function push(distance) {
    if (distance <= 0 || calm.matches) return;
    sliding = list.animate([{ transform: `translateY(${Math.min(distance, PUSH_PX)}px)` }, { transform: 'none' }], ENTER);
  }

  /** 스크롤 내용 안에서의 위치. 밀어 올리는 움직임이 걸려 있어도 제자리로 읽힌다. */
  const topIn = (node) => list.offsetTop + node.getBoundingClientRect().top - list.getBoundingClientRect().top;

  function anchorNode() {
    if (!anchor || !shown.length) return null;
    return (entries.get(anchor.id) || shown[nearest(shown.map(({ message }) => message), anchor.seq)]).row.node;
  }

  /** 머리 아래로 보이는 첫 줄을 기억한다. 반씩 좁혀 찾아 긴 목록에서도 몇 줄만 읽는다. */
  function remember() {
    let from = 0;
    let to = shown.length - 1;
    while (from < to) {
      const middle = (from + to) >> 1;
      const { node } = shown[middle].row;
      if (topIn(node) + node.offsetHeight > lastTop + head) to = middle; else from = middle + 1;
    }
    const entry = shown[from];
    if (entry) hold(entry.message, topIn(entry.row.node) - lastTop);
  }

  /** 맨 아래를 따라가지 않고 이 글을 화면 위에서 offset만큼 내려온 자리에 둔다. */
  function hold({ id, seq, delivery_id: deliveryId }, offset) {
    stick = false;
    anchor = { id, seq, deliveryId, offset };
    places.set(topicId, anchor);
    session.setReading(topicId, seq);
  }

  function pin() {
    stick = true;
    anchor = null;
    places.delete(topicId);
    session.setReading(topicId, null);
  }

  /** 브라우저는 scroll을 프레임마다 한 번, 배치가 끝난 상태에서 부른다. */
  function onScroll() {
    const top = scroller.scrollTop;
    if (Math.abs(top - lastTop) < 1) return; // place()가 옮긴 자리. 사파리는 소수점 아래를 다르게 돌려주기도 한다
    const isUp = top < lastTop;
    lastTop = top;
    const distance = scroller.scrollHeight - scroller.clientHeight - top;
    if (distance <= (isUp ? LEAVE_PX : ARRIVE_PX)) { pin(); unseen = false; } else if (isUp) stick = false;
    if (!stick) remember();
    clearTimeout(settling);
    settling = setTimeout(settle, SETTLE_MS);
    showLatest();
    autoOlder();
  }

  function settle() {
    clearTimeout(settling);
    settling = null;
    if (hasMoreAbove && !touching) renderNext();
  }

  function onTouch(event) {
    touching = event.targetTouches.length > 0;
    // 누른 글이 다시 그려져 빠지면 손을 뗀 소식이 목록까지 올라오지 않는다. 누른 그 노드에서 듣는다.
    const listen = touching ? 'addEventListener' : 'removeEventListener';
    for (const name of ['touchend', 'touchcancel']) event.target[listen](name, onTouch, { passive: true });
    // 미끄러지는 중에 누르면 멈춘다. 그대로 두면 누른 버튼이 손가락 밑에서 빠져나가 누름이 사라진다.
    if (touching && sliding?.playState === 'running') sliding.pause();
    else if (!touching && sliding?.playState === 'paused') sliding.play();
    if (touching) return;
    // 닿아 있는 동안 늘어난 만큼은 다음 배치 뒤에 따라간다. 그 앞에 마지막 스크롤 소식이 먼저 온다.
    if (stick) placeLater();
    if (hasMoreAbove && settling === null) renderNext();
  }

  function onPress({ target }) {
    pressedChip = target.closest('[data-testid="artifact-chip"]');
    // 펼친 카드는 따라가지 않는다. 끝으로 내리면 읽던 줄이 화면 밖으로 나간다.
    if (!stick || !target.closest('[data-testid="card-fold"]')) return;
    remember();
    showLatest();
  }

  function toLatest() {
    pin();
    place();
    showLatest();
  }

  function showLatest() {
    latest.hidden = stick || !shown.length;
    const text = unseen ? '새 글' : '최신 메시지로 이동';
    if (latestText.textContent !== text) latestText.textContent = text;
  }

  // ── 이전 글 ──

  function autoOlder() {
    // 방금 읽은 글을 붙이기 전의 자리로 그 앞쪽까지 읽지 않는다.
    if (shown.length && !hasMoreAbove && lastTop <= PRELOAD_PX && drawn === store.get().chat.items) loadOlder(true);
  }

  function loadOlder(auto) {
    const { chat } = store.get();
    if (topicId === null || chat.topicId !== topicId || !chat.before || !chat.items.length) return undefined;
    if (chat.loading || chat.loadingOlder || olderRequest) return undefined;
    if (auto && (chat.error || autoCursor === chat.before)) return undefined;
    autoCursor = chat.before;
    const request = {};
    olderRequest = request;
    const done = () => {
      if (olderRequest !== request) return;
      olderRequest = null;
      olderFailed = Boolean(store.get().chat.error);
      placeLater(); // 읽은 글이 모두 숨은 글이면 높이가 그대로라 저절로 이어지지 않는다
    };
    return Promise.resolve(session.loadOlder()).then(done, done);
  }

  // ── 본 것으로 표시 ──

  function watchReply(node) {
    if (node === reply) return;
    if (reply) sight?.unobserve(reply);
    reply = node;
    isReplyVisible = false;
    if (reply) sight?.observe(reply);
  }

  function watchPreview(state, topic) {
    const { phase, user, expired, stream, sheet, drawer, confirm, artifact, secureScreen, head } = state;
    const project = state.projects.find((item) => item.id === state.projectId);
    const allowed = phase === 'ready' && user && !expired && stream === 'live'
      && !sheet && !drawer && !confirm && !artifact && !secureScreen
      && head.state === 'ready' && head.profile && project && project.kind !== 'finance' && !project.customer_channel
      && !state.chat.error && topic?.id === topicId && topic.project_id === project.id
      && !topic.secret && !topic.archived && topic.origin === null;
    const entry = allowed ? shown.findLast(({ message: m }) => m.topic_id === topicId && m.author_kind === 'agent'
      && m.author_profile === head.profile && m.state === 'streaming' && m.delivery_id) : null;
    const id = entry?.message.delivery_id ?? null;
    if (preview?.row === entry?.row && (!entry || (preview.id === id && preview.epoch === state.epoch))) {
      if (entry) macPreview.activities(entry.message.activities);
      return;
    }
    preview = entry ? { id, row: entry.row, epoch: state.epoch } : null;
    sight?.unobserve(macPreview.slot);
    macPreview.setTarget(entry?.message);
    macPreview.slot.remove();
    if (entry) {
      const row = entry.row.node;
      row.insertBefore(macPreview.slot, row.querySelector('.chatrow-foot'));
      sight?.observe(macPreview.slot);
    }
  }

  /** 맥처럼 끝난 답이 실제로 보일 때만이다. 다른 창에 덮였거나 앱이 뒤에 있으면 아니다. */
  function markSeen() {
    const { unread, sheet, drawer, confirm, artifact, expired } = store.get();
    if (!isReplyVisible || !unread[topicId] || sheet || drawer || confirm || artifact || expired || document.visibilityState !== 'visible') return;
    session.markSeen(topicId);
  }

  function onSight(changes) {
    for (const { target, isIntersecting } of changes) {
      if (target === reply) isReplyVisible = isIntersecting;
      if (preview && target === macPreview.slot) macPreview.seen(isIntersecting);
    }
    markSeen();
  }

  function returnFocus(artifact) {
    if (artifact) { opener ??= pressedChip; return; }
    if (opener?.isConnected) opener.focus({ preventScroll: true });
    opener = null;
  }

  // 만든 순서대로 불린다. 가린 높이를 먼저 알아야 새 글만큼 밀어 올리는 거리가 맞는다.
  const coverResize = new ResizeObserver(measureCover);
  const resize = new ResizeObserver(place);
  for (const node of document.getElementById('dock').children) coverResize.observe(node);
  coverResize.observe(scroller);
  resize.observe(scroller);
  resize.observe(body, { box: 'border-box' });
  scroller.addEventListener('scroll', onScroll, { passive: true });
  scroller.addEventListener('touchstart', onTouch, { passive: true });
  list.addEventListener('click', onPress);
  document.addEventListener('visibilitychange', markSeen);
  const offForget = session.onForget(() => places.clear());

  render();
  const unsubscribe = store.subscribe(render);
  return () => {
    unsubscribe();
    offForget();
    resize.disconnect();
    coverResize.disconnect();
    sight?.disconnect();
    macPreview.destroy();
    document.removeEventListener('visibilitychange', markSeen);
    cancelAnimationFrame(fillFrame);
    clearTimeout(settling);
    olderRequest = {};
    for (const { row } of entries.values()) row.destroy();
    root.replaceChildren();
  };
}

/** 카드·통화 줄·입력창이 대화의 아래쪽을 가린 높이. 셋은 #dock의 바닥에 붙어 쌓이고, 비어 있는 것은 높이가 0이다. */
export function dockHeight() {
  const dock = document.getElementById('dock');
  return Math.round(dock.getBoundingClientRect().bottom - dock.firstElementChild.getBoundingClientRect().top);
}

function spinner() {
  return h('span', { class: 'chat-spinner', 'aria-hidden': 'true' });
}

/** 넘긴 값 가운데 하나라도 지난번과 다르면 참인 함수를 만든다. */
function watch() {
  let last = NONE;
  return (...values) => {
    const isChanged = last === NONE || values.some((value, index) => value !== last[index]);
    last = values;
    return isChanged;
  };
}

/** 순번이 가장 가까운 글의 자리. 읽던 글이 지워졌거나 아직 읽지 않은 쪽에 있을 때 쓴다. */
function nearest(messages, seq) {
  let best = 0;
  messages.forEach((message, index) => { if (Math.abs(message.seq - seq) < Math.abs(messages[best].seq - seq)) best = index; });
  return best;
}

/**
 * 글 id → 그 글부터 시작하는 날짜(이 기기의 0시). 끼어든 글 뒤의 답은 앞 날짜를 가지므로 바로 앞 글이 아니라 지금까지의 가장 늦은 날짜와 견준다.
 * 시각을 읽을 수 없는 글은 건너뛴다.
 */
function dayStarts(messages) {
  const starts = new Map();
  let latest = -Infinity;
  for (const { id, created_at: at } of messages) {
    const date = new Date(at || NaN);
    date.setHours(0, 0, 0, 0);
    if (date > latest) { starts.set(id, date); latest = date; }
  }
  return starts;
}

/** '12월 26일 토요일'. 올해가 아니면 앞에 해를 붙인다. */
function dayLabel(date, now) {
  const day = `${date.getMonth() + 1}월 ${date.getDate()}일 ${'일월화수목금토'[date.getDay()]}요일`;
  return date.getFullYear() === now.getFullYear() ? day : `${date.getFullYear()}년 ${day}`;
}

/** 마지막 글이 버튼 있는 고객 카드면 그 버튼 상태, 아니면 null. 값이 그대로면 `before`를 돌려주어 줄을 다시 그리지 않는다. */
function buttonsOf(state, topic, message, before) {
  const next = message && buttonState(state, topic, message);
  if (!next?.visible) return null;
  return JSON.stringify(next) === JSON.stringify(before) ? before : next;
}

/** 지금 프로젝트의 멤버가 한 명이면 그 직원, 아니면 null. */
function soloOf({ projects, projectId }) {
  const members = projects.find(({ id }) => id === projectId)?.members ?? NONE;
  return members.length === 1 ? members[0].profile : null;
}

/** 줄이 쓰는 값. 바뀐 줄만 다시 그리도록 상태의 참조나 참·거짓만 넘긴다. */
function contextOf(message, { projects, projectId, photos, ratings, settingAnswers, smsAnswers, choiceAnswers, deliveries, stream, chat }, more, queue) {
  const { id, delivery_id: deliveryId } = message;
  const recorded = deliveries[id] ?? NONE;
  const active = queue?.get(id) ?? NONE;
  let deliveryStatus = '';
  if (message.author_kind === 'user' && !more.isCustomer && (recorded.length || active.length)) {
    const displayed = queue === null ? recorded : active.concat(recorded.filter((entry) =>
      !active.some(({ id }) => id === entry.id) && (entry.state === 'failed' || isAttachedToLiveReply(entry, chat.items))));
    const isLive = stream === 'live' && !chat.latestUnconfirmed && chat.deliveryQueue !== null;
    deliveryStatus = deliveryStatusText(displayed, { projects, projectId }, isLive);
  }
  return {
    ...more, projects, projectId,
    photo: photos[message.author_profile] ?? null,
    rating: ratings[id] ?? null,
    settingAnswers: message.setting_changes ? settingAnswers : null,
    smsAnswers: message.sms_cards ? smsAnswers : null,
    choiceAnswers: message.choice_cards ? choiceAnswers : null,
    deliveries: recorded,
    deliveryStatus,
    retryable: message.author_kind === 'agent' && message.state === 'failed' && Boolean(deliveryId) && !message.follow_up,
  };
}

/** 끼워 넣은 전달은 원래 실행 중인 답을 공유하므로 일반 대기열에 없다. */
function isAttachedToLiveReply({ id, reply_message_id: replyId, recipient_profile: profile, state }, messages) {
  return Boolean(replyId) && (state === 'running' || state === 'queued') && messages.some((message) =>
    message.id === replyId && message.author_kind === 'agent' && message.author_profile === profile
      && message.state === 'streaming' && !message.reply_part && message.delivery_id && message.delivery_id !== id);
}

/** 서버 접수 순서에서 같은 세션의 대기만 센다. 답하는 중인 행이나 다른 세션은 차례에 넣지 않는다. */
function deliveriesByMessage(queue) {
  const byMessage = new Map();
  const next = new Map();
  for (const delivery of queue) {
    const { message_id: id, topic_session_id: session, state } = delivery;
    const list = byMessage.get(id) ?? [];
    let position = null;
    if (state === 'queued') {
      position = (next.get(session) ?? 0) + 1;
      next.set(session, position);
    }
    list.push({ ...delivery, position });
    byMessage.set(id, list);
  }
  return byMessage;
}

/** 공개 전달 상태만 표시한다. 메시지 순번은 처리 순위의 근거가 아니다. */
function deliveryStatusText(deliveries, context, isLive) {
  // 줄은 좁으면 뒤가 잘린다. 실패 안내가 가려지지 않게 앞에 놓는다.
  const failedFirst = [...deliveries].sort((a, b) => (b.state === 'failed') - (a.state === 'failed'));
  return failedFirst.flatMap(({ recipient_profile: profile, state, position }) => {
    let status;
    if (state === 'queued' || state === 'running') {
      if (!isLive) status = '전달 상태 확인 중';
      else if (state === 'running') status = '답하는 중';
      else status = position ? `대기 ${position}번째` : '대기 중';
    } else if (state === 'failed') {
      status = '전달하지 못했어요';
    } else {
      return [];
    }
    return [`${nameOf(profile, context)} · ${status}`];
  }).join(' / ');
}
