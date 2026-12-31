// 서랍. 왼쪽은 검색과 최근 대화, 프로젝트, 연결·알림·계정이고 오른쪽은 지금 프로젝트의 주제다. 새 주제 ＋는 두 쪽 모두 목록 위에 뜬다. 한 번에 한쪽만 나오므로 같은 판을 쓴다.
// 프로젝트 안에서는 묶음 탭, 찾기, 필터, 여러 개 고르기가 목록 위에 있다. 묶음과 주제 전부는 groups.js가 읽는다.
// 밀기의 판정은 swipe.js, 열렸는지는 state.drawer, 목록의 내용은 state.recents와 state.found가 갖는다. 여기서는 그리고 움직인다.
import { STATUS_TONE, errorText } from '../contract.js';
import { marksOf, topicSummary } from '../counts.js';
import { h, icon, setText } from '../dom.js';
import { UNGROUPED, UNGROUPED_NAME, fitTabs, pickTopics, tabsOf } from '../groups.js';
import { byPriority, hasOpenWork, rankOf, waitingTopicIds } from '../store.js';
import { bindSwipe } from '../swipe.js';

const FIRST_ROWS = 4;
const FIND_MS = 250;
const QUERY_CHARS = 80;
const HOLD_MS = 500;
const HOLD_SLOP_PX = 10;
const CLOSE_MS = 300; // drawer.css의 여닫는 시간(0.26초)보다 조금 길다
const FOCUSABLE = 'button:not(:disabled), input:not(:disabled)';

/** 이 가지의 참조가 바뀔 때만 다시 그린다. */
const BRANCHES = ['recents', 'found', 'projects', 'projectId', 'topicId', 'unread', 'topics', 'pending', 'pendingInfo', 'cardTopicIds', 'cardProjects', 'stream', 'head', 'push', 'user', 'grouping'];

const STREAM = { connecting: '연결 중', live: '연결됨', reconnecting: '재연결 중', stopped: '실시간 끊김' };

const FILTERS = Object.freeze([['all', 'ALL'], ['active', 'ACTIVE'], ['done', 'DONE']]);
const TAB_GAP = 4; // drawer.css의 .drawer-tabs와 같다
const PIN_MAX = 3;

const isLost = ({ stream }) => stream === 'reconnecting' || stream === 'stopped';

/** 마지막 글의 때. 날짜는 이 기기의 시간대로 센다. 서버보다 시계가 늦어 미래로 보이면 '방금'이다. */
export function whenText(value, now = new Date()) {
  const date = new Date(value);
  if (!value || Number.isNaN(date.getTime())) return '';
  const minutes = Math.floor((now - date) / 60000);
  if (minutes < 1) return '방금';
  if (minutes < 60) return `${minutes}분 전`;
  if (date.toDateString() === now.toDateString()) return `${Math.floor(minutes / 60)}시간 전`;
  const yesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
  if (date.toDateString() === yesterday.toDateString()) return '어제';
  const [year, month, day] = [date.getFullYear(), date.getMonth() + 1, date.getDate()];
  return year === now.getFullYear() ? `${month}월 ${day}일` : `${year}. ${month}. ${day}.`;
}

/** 계약 8절의 표시 순서. 원래 상태와 목록의 개수는 그대로 둔다. */
function rowStatus(topic, asked) {
  if (topic.archived) return topic.status;
  if (asked.has(topic.id) || topic.dev_link?.attention != null) return 'PAGING';
  if (STATUS_TONE[topic.status] === 'waiting') return topic.status;
  if (topic.dev_link?.status === 'delayed' || topic.waiting_on?.some((item) => item.state === 'failed')) return 'DELAYED';
  return hasOpenWork(topic) ? 'BOARDING' : topic.status;
}

/** 프로젝트 안에서는 글자와 블록에 같은 상태를 쓴다. 최근 대화와 전체 검색은 확인·진행 배지만 보인다. */
export function badgeOf(topic, asked, board = false, unread = false) {
  const status = rowStatus(topic, asked);
  const tone = !board && status === 'DELAYED' && topic.status === 'BOARDING' ? 'running' : STATUS_TONE[status];
  if (tone === 'waiting') return { kind: 'paging', tone, text: '확인 필요' };
  if (tone === 'running') return { kind: 'boarding', tone, text: '진행 중' };
  if (!board) return null;
  if (tone === 'error') return { kind: 'error', text: status };
  if (status === 'DEPARTED' && unread && !topic.archived) return { kind: 'arrived', text: 'ARRIVED' };
  return { kind: 'departed', text: status };
}

/** 같은 줄을 보고 있을 때 끝난 경우에만 불을 끈다. 새 줄과 목록 밖에서 끝난 줄은 꺼진 채로 그린다. */
export function updateBlocks(slot, kind, watching) {
  let mark = slot.firstChild;
  if (!kind) {
    if (mark) slot.replaceChildren();
    return;
  }
  if (!mark) {
    mark = h('span', { class: 'dev-blocks', 'aria-hidden': 'true' },
      ...[1, 2, 3, 4].map((n) => h('span', { class: `block-${n}` })));
    const clear = (event) => {
      if (event.animationName === 'dev-off' && event.target.classList.contains('block-1')) mark.classList.remove('switch-off');
    };
    mark.addEventListener('animationend', clear);
    mark.addEventListener('animationcancel', clear);
    slot.append(mark);
  }
  if (mark.dataset.kind === kind) return;
  let finish = false;
  if (mark.dataset.kind && kind === 'departed' && watching && !document.hidden && mark.isConnected
      && !window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
    const viewport = mark.closest('.drawer-scroll')?.getBoundingClientRect();
    const box = mark.getBoundingClientRect();
    finish = viewport && box.height > 0 && box.bottom > viewport.top && box.top < viewport.bottom;
  }
  mark.classList.toggle('switch-off', Boolean(finish));
  mark.dataset.kind = kind;
}

function headProblem({ state }) {
  if (state === 'missing') return errorText({ code: 'head_not_assigned' });
  return state === 'error' ? '헤드를 확인하지 못했어요. 이 창을 다시 열면 다시 읽어요.' : '';
}

function pushWord({ supported, installed, available, permission, enabled }) {
  if (available === false || (installed && !supported)) return '사용 불가';
  if (enabled) return '켜짐';
  return permission === 'denied' ? '거부됨' : '꺼짐';
}

/** 이미 있는 줄은 빼지 않고 순서만 맞춘다. 누르는 도중 다시 넣으면 누름과 초점이 사라진다. */
function place(box, nodes) {
  const shown = new Set(nodes);
  for (const node of [...box.childNodes]) if (!shown.has(node)) node.remove();
  let next = box.firstChild;
  for (const node of nodes) {
    if (node === next) next = next.nextSibling;
    else box.insertBefore(node, next);
  }
}

/** 목록 아래의 안내: 읽는 중, 실패와 이유, 비어 있음. */
function createNote(onReload) {
  const node = h('div', { class: 'drawer-note', role: 'status', hidden: true });
  let key = 'null';
  return {
    node,
    draw(next) {
      const nextKey = JSON.stringify(next);
      if (nextKey === key) return;
      key = nextKey;
      node.hidden = !next;
      node.replaceChildren(...(next ? [
        h('p', { testid: next.isEmpty ? 'drawer-empty' : null }, next.text),
        next.reason && h('p', { class: 'drawer-reason' }, next.reason),
        next.canReload && h('button', { class: 'btn press', type: 'button', testid: 'drawer-reload', on: { click: onReload } }, icon('retry'), '다시 읽기'),
        next.action && h('button', { class: 'btn press', type: 'button', testid: 'drawer-note-action', on: { click: next.run } }, next.action),
      ].filter(Boolean) : []));
    },
  };
}

/** 최근 대화의 안내. 줄이 있으면 읽는 중은 알리지 않는다. */
function recentsNote({ recents, projects, projectId, stream, head }) {
  const { items, loaded, loading, error } = recents;
  if (error) return { text: '최근 대화를 읽지 못했어요.', reason: errorText(error), canReload: true };
  if (projectId === null && stream === 'live' && head.state !== 'loading' && !projects.length) {
    return { text: '프로젝트가 없어요. 맥 앱에서 먼저 만들어 주세요.', isEmpty: true };
  }
  if (items.length) return null;
  if (loaded) return { text: '최근 대화가 없어요.', isEmpty: true };
  return !loading && isLost({ stream }) ? { text: '최신 상태를 확인할 수 없어요.', canReload: true } : { text: '불러오는 중' };
}

/** 검색 결과나 프로젝트 안 목록의 안내. count는 지금 보이는 줄 수다. */
function foundNote(found, { isSearch, side, count }) {
  if (!found || found.loading) return count ? null : { text: isSearch ? '찾는 중' : '불러오는 중' };
  const { items, error, truncated } = found;
  if (error) return { text: isSearch ? '검색하지 못했어요.' : '주제를 읽지 못했어요.', reason: errorText(error), canReload: true };
  if (!items.length) return { text: isSearch ? '검색 결과가 없어요.' : '주제가 없어요.', isEmpty: true };
  if (!truncated) return null;
  const advice = isSearch ? '검색어를 더 적어 보세요.' : side === 'right' ? '오래된 주제는 왼쪽 서랍에서 검색해 주세요.' : '오래된 주제는 검색으로 찾아 주세요.';
  if (count > items.length) return { text: `주제 ${count}개를 보여요. ${advice}` };
  return { text: `최근 ${items.length}개만 보여요. ${advice}` };
}

/**
 * @param {HTMLElement} root #drawer
 * @param {object} deps
 * @param {{room: HTMLElement}} parts 뒤의 대화 화면(#room)
 */
export function mountDrawer(root, { store, session, groups, ui, timers, now, window, macPreview }, { room }) {
  const { document } = window;

  let drawn = null;        // 마지막으로 그린 상태
  let { epoch } = store.get();
  let opened = false;      // 마지막으로 맞춘 state.drawer
  let side = 'left';       // 보이는 쪽. 닫혀 있으면 왼쪽이다
  let isShown = false;     // 조금이라도 보이는가. 닫히는 움직임이 끝나야 거짓이 된다
  let closing = null;      // 닫히는 움직임을 기다리는 타이머
  let shift = null;        // 끄는 중이면 손가락의 값에 더할 양. 움직이던 서랍을 잡아도 그 자리에서 이어진다
  let pressed = null;      // 지금 처리 중인 누름의 버튼. 사파리는 누른 버튼에 초점을 주지 않는다
  let opener = null;

  let query = '';          // 찾고 있는 말. 비면 검색이 아니다
  let inProject = null;    // 서랍 안에서 들어간 프로젝트. 오른쪽 서랍은 늘 그 안이다
  let spot = null;         // 오른쪽 서랍을 닫을 때 보던 자리 {projectId, top}
  let isAll = false;       // '더 보기'를 눌렀다
  let homeTop = 0;         // 처음 화면의 스크롤 자리
  let typing = null;       // 검색 입력이 멈추기를 기다리는 타이머
  let making = null;       // 서랍에서 연 새 주제 창. {topicId: 그때 열려 있던 주제}
  let hold = null;         // 누르고 있는 줄 {x, y, timer}
  let released = null;     // pointerup에 이어 오는 click을 처리한 뒤에 목록을 갱신한다
  let isEating = false;    // 길게 눌러 창을 연 손가락이 떨어질 때의 click을 버린다

  // 프로젝트 안에서 고른 것. 프로젝트를 옮기거나 서랍을 닫으면 처음으로 돌아간다(오른쪽 서랍의 묶음만 spot이 기억한다).
  let group = null;        // 고른 탭. null은 전체다
  let filter = 'all';
  let seek = '';           // 이 프로젝트 안에서 찾는 말
  let isSeeking = false;
  let chosen = null;       // 여러 개 고르는 중이면 고른 주제의 id

  const isHome = () => !query && inProject === null;
  const isInside = () => !query && inProject !== null;
  const groupingOf = (state) => (state.grouping?.projectId === inProject ? state.grouping : null);

  // ---- 주제 줄 ----

  function choose(topicId, isAsked) {
    if (!store.get().drawer) return; // 닫히는 중에 잘못 누른 줄
    const opening = isAsked ? session.selectTopic(topicId, { focusPending: true }) : session.selectTopic(topicId);
    ui.closeDrawer();
    // 읽기 실패는 대화 화면이 알린다. 지워진 주제처럼 아예 열리지 않은 것만 알린다.
    Promise.resolve(opening).then((result) => {
      if (result && !result.ok && result.error && store.get().topicId !== topicId) ui.toast(errorText(result.error), { tone: 'error' });
    });
  }

  function dropHold() {
    if (!hold) return;
    timers.clear(hold.timer);
    if (hold.changed) {
      timers.clear(released);
      released = timers.set(draw, 0);
    }
    hold = null;
  }

  function openMenu(topicId, node, canChoose) {
    if (chosen) return dropHold();
    isEating = hold !== null;
    dropHold();
    if (store.get().drawer) ui.open('topicmenu', { topicId, from: node, ...(canChoose && isInside() && { choose: () => { ui.close(); startChoosing(topicId); } }) });
  }

  /** `isGrouped`면 프로젝트 안의 줄이다. 마우스를 올렸을 때의 도구, 고르기 표시가 더 있다. */
  function createTopicRow(topicId, isGrouped, isFlat) {
    const board = isGrouped && !isFlat;
    const check = h('span', { class: 'drawer-check', 'aria-hidden': 'true', hidden: true }, icon('check'));
    const flight = h('span', { class: 'drawer-flight' });
    const slot = board ? h('span', { class: 'dev-slot', 'aria-hidden': 'true' }) : null;
    const dot = h('span', { class: 'drawer-dot', 'aria-hidden': 'true' });
    const pin = h('span', { class: 'drawer-pin', hidden: true }, icon('pin'));
    const title = h('span', { class: 'drawer-name' });
    const secret = h('span', { class: 'drawer-secret', hidden: true });
    const front = h('span', { class: 'drawer-front' });
    const back = h('span', { class: 'drawer-back-text' });
    const badge = h('span', { class: 'drawer-badge' });
    let isAsked = false;
    const node = h('button', {
      class: 'drawer-row press-row', type: 'button', testid: 'topic-item', data: { topicId },
      on: {
        click: () => (isGrouped && chosen ? toggleChosen(topicId) : choose(topicId, isAsked)),
        pointerdown(event) {
          dropHold();
          if (!event.isPrimary || event.button !== 0) return;
          hold = { x: event.clientX, y: event.clientY, timer: timers.set(() => openMenu(topicId, node, isGrouped), HOLD_MS) };
        },
        pointermove(event) {
          if (hold && Math.hypot(event.clientX - hold.x, event.clientY - hold.y) > HOLD_SLOP_PX) dropHold();
        },
        pointerup: dropHold, pointercancel: dropHold, pointerleave: dropHold,
        contextmenu(event) {
          event.preventDefault();
          // 안드로이드는 길게 누르면 이것도 보낸다. 이미 연 창을 다시 열지 않는다.
          if (!isEating) openMenu(topicId, node, isGrouped);
        },
      },
    // 개발 표시가 없는 줄도 제목의 왼쪽을 맞춘다.
    }, check, dot, board ? h('span', { class: 'drawer-number' }, flight, pin) : null, slot,
    h('span', { class: 'drawer-text' }, h('span', { class: 'drawer-title' }, board ? null : pin, title, secret),
      board ? null : h('span', { class: 'drawer-detail' }, front, back)), badge);
    const pinTool = h('button', { class: 'drawer-rowtool press', type: 'button', testid: 'topic-pin', on: { click: () => setPins([topicId]) } }, icon('pin'));
    const moveTool = h('button', { class: 'drawer-rowtool press', type: 'button', testid: 'topic-move', title: '묶음 옮기기', 'aria-haspopup': 'dialog', on: { click: () => openMove([topicId]) } }, icon('folder'));
    const tools = h('div', { class: 'drawer-rowtools' }, pinTool, moveTool);
    const outer = isGrouped ? h('div', { class: 'drawer-item' }, node, tools) : node;

    return {
      isFlat,
      node: outer,
      button: node,
      update(topic, { state, asked, time, names }) {
        const name = topic.title || '제목 없음';
        const belong = isGrouped && topic.group_id !== undefined ? names?.get(topic.group_id ?? UNGROUPED) : null;
        const when = whenText(topic.last_message_at ?? topic.created_at, time);
        const project = state.projects.find((item) => item.id === topic.project_id)?.name;
        const details = (query || inProject === null ? [project, when] : [when, topic.flight_code]).filter(Boolean);
        const isUnread = Boolean(state.unread[topicId]);
        const isPinned = topic.pin_order != null;
        const display = badgeOf(topic, asked, board, isUnread);
        isAsked = display?.tone === 'waiting';
        pin.hidden = !isPinned;
        setText(title, name);
        setText(secret, topic.secret ? '시크릿' : '');
        secret.hidden = !topic.secret;
        setText(front, details[0] ?? '');
        setText(back, details.length > 1 ? ` · ${details[1]}` : '');
        if (board) {
          badge.dataset.kind = display.kind;
          updateBlocks(slot, topic.dev_link ? display.kind : null, Boolean(state.drawer));
        }
        setText(badge, display?.text ?? '');
        badge.hidden = !display;
        if (display?.tone) badge.dataset.tone = display.tone;
        else delete badge.dataset.tone;
        dot.classList.toggle('drawer-dot-on', isUnread || isAsked);
        if (isGrouped) {
          const isChosen = Boolean(chosen?.has(topicId));
          setText(flight, topic.flight_code);
          check.hidden = !chosen;
          check.classList.toggle('drawer-check-on', isChosen);
          node.disabled = Boolean(chosen) && topic.group_id === undefined;
          if (chosen) node.setAttribute('aria-pressed', String(isChosen));
          else node.removeAttribute('aria-pressed');
          const pinLabel = isPinned ? '고정 해제' : '주제 고정';
          for (const [tool, label] of [[pinTool, pinLabel], [moveTool, '묶음 옮기기']]) tool.setAttribute('aria-label', `${name}, ${label}`);
          pinTool.setAttribute('title', pinLabel);
          pinTool.classList.toggle('drawer-rowtool-on', isPinned);
          moveTool.hidden = !belong;
          tools.hidden = Boolean(query || chosen);
        }
        node.setAttribute('aria-label', [belong?.name, name, isPinned && '고정됨', topic.secret && '시크릿', ...details, board && topic.dev_link && '개발 토픽', display?.kind !== 'arrived' && display?.text, isUnread && '새 글'].filter(Boolean).join(', '));
        if (state.topicId === topicId) node.setAttribute('aria-current', 'true');
        else node.removeAttribute('aria-current');
      },
    };
  }

  /**
   * 다 읽은 순서를 지키되 고정이 바뀌거나 새 우선 주제가 들어오면 다시 놓는다. `canGrow`면(이어 읽는 쪽, 옮겨 온 주제) 그 밖의 새 줄을 있던 차례에 끼운다.
   * `isGrouped`면 '지금 볼 것', 고정, 나머지의 세 칸으로 나눈다. 순서를 정할 때의 칸을 지켜 일이 끝나도 줄이 뛰지 않는다.
   */
  function createTopics(name, isGrouped = false) {
    const parts = isGrouped ? ['drawer-now', 'drawer-pins', 'drawer-rest'].map((part) => h('div', { class: part })) : [];
    const heading = h('div', { class: 'drawer-now-title', role: 'heading', 'aria-level': '3' }, '지금 볼 것');
    const box = h('div', { class: 'drawer-rows', role: 'group', 'aria-label': name }, parts);
    const rows = new Map();
    let ranks = new Map();
    let ids = [];
    let fixedPins = null;
    let isStale = false;   // 누르는 동안 순서가 바뀔 일이 생겼다. 손을 떼면 다시 놓는다

    function insert(topic, known, unread) {
      const rank = rankOf(topic, unread);
      const compare = byPriority(unread);
      const at = ids.findIndex((id) => ranks.get(id) > rank || (ranks.get(id) === rank && compare(topic, known.get(id)) < 0));
      ids.splice(at < 0 ? ids.length : at, 0, topic.id);
      ranks.set(topic.id, rank);
    }

    return {
      box,
      renew() { fixedPins = null; },
      first: () => rows.get(ids[0])?.button ?? null,
      ids: () => ids,
      includes(id) { return (fixedPins !== null || hold !== null) && rows.has(id); },
      clear() {
        rows.clear();
        ids = [];
        fixedPins = null;
        for (const part of isGrouped ? parts : [box]) part.replaceChildren();
      },
      /** @returns {number} limit로 가리기 전의 줄 수 */
      draw(items, { isRead, isFlat = false, canGrow = false, limit = Infinity, pool = items }, context) {
        const known = new Map(items.map((topic) => [topic.id, topic]));
        const { unread } = context.state;
        const pins = items.filter((topic) => topic.pin_order != null).sort((a, b) => a.pin_order - b.pin_order).map((topic) => topic.id);
        const previous = new Set(ids);
        const added = items.filter((topic) => !previous.has(topic.id));
        const fixed = !isStale && fixedPins?.length === pins.length && pins.every((id, i) => id === fixedPins[i])
          && !added.some((topic) => rankOf(topic, unread) < 2);
        const kept = fixed || hold ? ids.filter((id) => known.has(id)) : [];
        const focused = box.contains(document.activeElement) ? document.activeElement : null;
        if (kept.length) {
          ids = kept;
          if (canGrow && !hold) for (const topic of added.sort(byPriority(unread))) insert(topic, known, unread);
          else if (canGrow && added.length) hold.changed = true;
        } else {
          ids = items.toSorted(byPriority(unread)).map((topic) => topic.id);
          ranks = new Map(items.map((topic) => [topic.id, rankOf(topic, unread)]));
        }
        isStale = hold !== null && !fixed;
        // 누르다가 응답을 받은 경우에는 임시 순서를 확정하지 않는다.
        if (!hold) fixedPins = isRead ? pins : null;
        else if (isStale) hold.changed = true;
        // 걸러져 안 보이는 줄도 `pool`에 있으면 버리지 않는다. 한 글자마다 200줄을 다시 만들지 않는다.
        const pooled = pool === items ? known : new Set(pool.map((topic) => topic.id));
        for (const id of [...rows.keys()]) if (!pooled.has(id)) rows.delete(id);
        const nodeOf = (id) => {
          if (rows.get(id)?.isFlat !== isFlat) rows.set(id, createTopicRow(id, isGrouped, isFlat));
          rows.get(id).update(known.get(id), context);
          return rows.get(id).node;
        };
        if (isGrouped) {
          parts.forEach((part, rank) => {
            const nodes = ids.filter((id) => (isFlat ? 2 : ranks.get(id)) === rank).map(nodeOf);
            part.hidden = !nodes.length;
            place(part, rank === 0 && nodes.length ? [heading, ...nodes] : nodes);
          });
        } else place(box, ids.slice(0, limit).map(nodeOf));
        if (focused && box.contains(focused) && focused !== document.activeElement) focused.focus({ preventScroll: true });
        return ids.length;
      },
    };
  }

  // ---- 처음 화면 ----

  const recent = createTopics('최근 대화');
  const recentNote = createNote(() => session.readRecents());
  const more = h('button', { class: 'drawer-more press-row', type: 'button', testid: 'drawer-more', on: { click: showAll } }, '더 보기');
  const projectRows = new Map();
  const projectList = h('div', { class: 'drawer-rows', role: 'group', 'aria-label': '프로젝트' });
  const projects = h('section', { class: 'drawer-projects' }, h('h2', { class: 'drawer-heading' }, '프로젝트'), projectList);
  const home = h('div', { class: 'drawer-home' }, h('h2', { class: 'drawer-heading' }, '최근 대화'), recent.box, recentNote.node, more, projects);

  function showAll() {
    const hadFocus = document.activeElement === more;
    isAll = true;
    recent.renew();
    draw();
    if (hadFocus) recent.box.childNodes[FIRST_ROWS]?.focus({ preventScroll: true });
  }

  function createProjectRow(id) {
    const label = h('span', { class: 'drawer-name' });
    const waiting = h('span', { class: 'drawer-waiting' });
    const running = h('span', { class: 'drawer-running' });
    const dot = h('span', { class: 'drawer-dot', 'aria-hidden': 'true' });
    const node = h('button', { class: 'drawer-row drawer-project press-row', type: 'button', testid: 'project-item', data: { projectId: id }, on: { click: () => enter(id) } },
      icon('folder'), h('span', { class: 'drawer-text' }, label, h('span', { class: 'drawer-marks' }, waiting, running)), dot, icon('chevron-right'));
    return {
      node,
      update(project, state, summary) {
        const marks = marksOf(project, state, summary);
        setText(label, project.name);
        setText(waiting, marks.waiting);
        setText(running, marks.running);
        dot.classList.toggle('drawer-dot-on', marks.isNew);
        node.setAttribute('aria-label', [project.name, marks.waiting, marks.running, marks.isNew && '새 글'].filter(Boolean).join(', '));
        if (id === state.projectId) node.setAttribute('aria-current', 'true');
        else node.removeAttribute('aria-current');
      },
    };
  }

  function drawProjects(state) {
    const summary = topicSummary(state);
    const known = new Set(state.projects.map((project) => project.id));
    for (const id of [...projectRows.keys()]) if (!known.has(id)) projectRows.delete(id);
    place(projectList, state.projects.map((project) => {
      if (!projectRows.has(project.id)) projectRows.set(project.id, createProjectRow(project.id));
      const row = projectRows.get(project.id);
      row.update(project, state, summary);
      return row.node;
    }));
    projects.hidden = !state.projects.length;
  }

  // ---- 검색과 프로젝트 안 ----

  const search = h('input', {
    class: 'drawer-search', testid: 'drawer-search', type: 'search', placeholder: '주제 검색', 'aria-label': '주제 검색', maxlength: QUERY_CHARS,
    autocomplete: 'off', autocapitalize: 'none', autocorrect: 'off', spellcheck: 'false', enterkeyhint: 'search',
    on: { input: typed, keydown: submit },
  });
  const erase = h('button', { class: 'drawer-erase tap', type: 'button', 'aria-label': '검색어 지우기', hidden: true, on: { click: eraseSearch } }, icon('close'));
  const create = h('button', { class: 'drawer-new press', type: 'button', testid: 'drawer-new', 'aria-haspopup': 'dialog', on: { click: make } }, icon('plus'));
  const back = h('button', { class: 'drawer-back press-row', type: 'button', testid: 'drawer-back', 'aria-label': '뒤로', on: { click: leave } }, icon('chevron-right'));
  const pathName = h('h2', { class: 'drawer-path-name' });
  const seekOpen = h('button', { class: 'drawer-seek press', type: 'button', testid: 'group-seek', 'aria-label': '이 프로젝트에서 찾기', on: { click: startSeeking } }, icon('search'));
  const seekInput = h('input', {
    class: 'drawer-search', testid: 'group-search', type: 'search', 'aria-label': '이 프로젝트에서 찾기', maxlength: QUERY_CHARS,
    autocomplete: 'off', autocapitalize: 'none', autocorrect: 'off', spellcheck: 'false', enterkeyhint: 'search',
    on: { input: () => view({ seek: seekInput.value }), keydown: onSeekKey },
  });
  const seekField = h('div', { class: 'drawer-field drawer-seekfield', hidden: true }, icon('search'), seekInput,
    h('button', { class: 'drawer-erase tap', type: 'button', testid: 'group-search-close', 'aria-label': '찾기 닫기', on: { click: stopSeeking } }, icon('close')));
  const path = h('div', { class: 'drawer-path' }, back, pathName, seekField, seekOpen);

  // 묶음 탭과 필터 줄. 들어가지 않는 탭은 통째로 메뉴에 넣는다.
  const tabNodes = new Map();
  const tabs = h('div', { class: 'drawer-tabs', role: 'group', 'aria-label': '주제 묶음' });
  const groupMenu = h('button', { class: 'drawer-seek press', type: 'button', testid: 'group-more', 'aria-haspopup': 'dialog', on: { click: openGroupMenu } }, icon('more'));
  const shelf = h('div', { class: 'drawer-shelf', testid: 'group-shelf' }, tabs, groupMenu);
  const chooser = h('button', { class: 'drawer-choose press', type: 'button', testid: 'group-choose', on: { click: () => (chosen ? stopChoosing() : startChoosing()) } });
  const filters = FILTERS.map(([id]) => h('button', { class: 'drawer-filter press', type: 'button', testid: 'group-filter', data: { filter: id }, on: { click: () => view({ filter: id }) } }));
  const sieve = h('div', { class: 'drawer-sieve' }, chooser, h('div', { class: 'drawer-filters', role: 'group', 'aria-label': '상태로 거르기' }, filters));
  const inside = h('div', { class: 'drawer-inside' }, shelf, sieve);
  let overflow = [];   // 메뉴로 보낸 탭
  let fitted = '';     // 마지막으로 잰 탭의 글과 폭

  const chosenCount = h('span', { class: 'drawer-chosen', role: 'status' });
  const bulkItem = (props, click, text) => h('button', { class: 'drawer-bulkitem press', type: 'button', on: { click }, ...props }, text);
  const chooseAll = bulkItem({ testid: 'bulk-all' }, toggleAll, '모두 선택');
  const pinMany = bulkItem({ testid: 'bulk-pin' }, () => setPins([...chosen]), '고정');
  const moveMany = bulkItem({ testid: 'bulk-move' }, () => openMove([...chosen]), '옮기기');
  const bulk = h('div', { class: 'drawer-bulk', role: 'group', 'aria-label': '고른 주제', hidden: true }, chosenCount, chooseAll, pinMany, moveMany, bulkItem({ testid: 'bulk-cancel' }, stopChoosing, '취소'));

  const found = createTopics('찾은 주제', true);
  const foundNotes = createNote(() => find());
  const results = h('div', {}, found.box, foundNotes.node);

  function find() {
    session.findTopics(query ? { q: query } : { projectId: inProject });
    if (isInside()) groups.open(inProject);
  }

  /** 프로젝트 안에서 보는 것을 바꾼다. 고르던 것은 버리고 처음부터 새 순서로 보인다. 열린 대화와 읽음은 건드리지 않는다. */
  function view(values) {
    ({ group, filter, seek } = { group, filter, seek, ...values });
    chosen = null;
    found.renew();
    draw();
    scroll.scrollTop = 0;
  }

  function startSeeking() {
    isSeeking = true;
    draw();
    seekInput.focus({ preventScroll: true });
  }

  function stopSeeking() {
    isSeeking = false;
    seekInput.value = '';
    view({ seek: '', filter: 'all' });
    seekOpen.focus({ preventScroll: true });
  }

  function onSeekKey(event) {
    if (event.key !== 'Enter' || event.isComposing || event.keyCode === 229) return;
    event.preventDefault();
    const first = seekInput.value.trim() ? found.first() : null;
    if (first) first.click();
    else seekInput.blur();
  }

  function clearSeek() {
    seekInput.value = '';
    view({ seek: '' });
    seekInput.focus({ preventScroll: true });
  }

  function pickGroup(id) { view({ group: id, seek: '', filter: 'all' }); seekInput.value = ''; }

  function openGroupMenu() {
    ui.open('topicgroups', { projectId: inProject, tabs: overflow, selected: group, pick: pickGroup });
  }

  // 여러 개 고르기

  function startChoosing(topicId = null) {
    chosen = new Set(topicId === null ? [] : [topicId]);
    draw();
  }

  function stopChoosing() {
    chosen = null;
    draw();
  }

  function toggleChosen(id) {
    if (!chosen.delete(id)) chosen.add(id);
    draw();
  }

  const choosable = () => {
    const known = new Map(insideRows(store.get()).map((topic) => [topic.id, topic]));
    return found.ids().filter((id) => known.get(id)?.group_id !== undefined);
  };

  function toggleAll() {
    const ids = choosable();
    chosen = new Set(chosen.size === ids.length ? [] : ids);
    draw();
  }

  /** 모두 고정돼 있으면 풀고, 아니면 고정하지 않은 것을 보이는 차례대로 고정한다. 한도를 넘으면 하나도 바꾸지 않는다. */
  async function setPins(ids) {
    const topics = insideRows(store.get());
    const isPinned = new Set(topics.filter((topic) => topic.pin_order != null).map((topic) => topic.id));
    const isPinning = !ids.every((id) => isPinned.has(id));
    const targets = isPinning ? found.ids().filter((id) => ids.includes(id) && !isPinned.has(id)) : ids;
    if (isPinning && isPinned.size + targets.length > PIN_MAX) return ui.toast(errorText({ code: 'topic_pin_limit' }), { tone: 'error' });
    for (const id of targets) {
      const { ok, error } = await session.pinTopic(id, isPinning);
      if (!ok) return error && ui.toast(errorText(error), { tone: 'error' });
    }
    if (chosen) stopChoosing();
  }

  function openMove(topicIds) {
    ui.open('movetopics', { projectId: inProject, topicIds, done: () => { if (chosen) stopChoosing(); } });
  }

  /** 지금 프로젝트의 줄. 다 읽었으면 그것이고, 읽는 중이면 먼저 온 것부터 보인다. */
  function insideRows(state) {
    const grouping = groupingOf(state);
    if (grouping?.complete) return grouping.rows;
    const rows = new Map((grouping?.rows ?? []).map((topic) => [topic.id, topic]));
    for (const topic of foundRows(state)) rows.set(topic.id, topic);
    return [...rows.values()];
  }

  /** 묶음 화면의 안내. 묶음을 아직 읽지 못했거나 쓸 수 없으면 전처럼 알린다. */
  function insideNote(state, count, { all }) {
    const grouping = groupingOf(state);
    const unread = grouping?.error ? { text: '주제를 모두 읽지 못했어요.', reason: errorText(grouping.error), canReload: true } : null;
    if (grouping && !grouping.complete && grouping.loading && (count || seek || group !== null)) return { text: '더 찾는 중' };
    if (count) return unread ?? (grouping?.complete ? null : foundNote(state.found, { isSearch: false, side, count }));
    if (unread) return unread;
    if (seek.trim() && !all) return { text: '일치하는 주제가 없어요', action: '검색 지우기', run: clearSeek, isEmpty: true };
    if (filter !== 'all') return { text: '이 필터에 맞는 주제가 없어요', action: '필터 해제', run: () => view({ filter: 'all' }), isEmpty: true };
    if (group !== null) return { text: '이 묶음에 주제가 없어요', isEmpty: true };
    return grouping?.complete ? { text: '주제가 없어요.', isEmpty: true } : foundNote(state.found, { isSearch: false, side, count });
  }

  function drawTabs(grouping) {
    const items = [{ id: null, name: '전체', color: null, count: null }, ...(grouping?.supported ? tabsOf(grouping) : [])];
    const known = new Set(items.map(({ id }) => id));
    for (const id of [...tabNodes.keys()]) if (!known.has(id)) tabNodes.delete(id);
    place(tabs, items.map(({ id, name, color, count }) => {
      if (!tabNodes.has(id)) {
        const label = h('span');
        const number = h('span', { class: 'drawer-tabcount' });
        const node = h('button', { class: 'drawer-tab', type: 'button', testid: 'group-tab', data: { group: id ?? 'all' }, on: { click: () => pickGroup(id) } },
          id !== null && h('span', { class: 'drawer-tint', 'aria-hidden': 'true' }), label, number);
        tabNodes.set(id, { node, label, number });
        if (id === null) observer.observe(node); // 글자 크기가 바뀌면 폭도 바뀐다
      }
      const { node, label, number } = tabNodes.get(id);
      setText(label, name);
      setText(number, count === null ? '' : String(count));
      if (id !== null) node.dataset.tint = color ?? 'none';
      node.setAttribute('aria-label', count === null ? name : `${name}, ${count}개`);
      node.setAttribute('aria-pressed', String(group === id));
      return node;
    }));
    groupMenu.hidden = !grouping?.supported;
    fit(items);
  }

  /** 탭이 바뀌었거나 폭과 글꼴이 바뀌었을 때만 다시 잰다. */
  function fit(items) {
    const nodes = items.map(({ id }) => tabNodes.get(id).node);
    const room = tabs.getBoundingClientRect().width;
    const key = JSON.stringify([items, group, room, nodes[0].offsetWidth]);
    if (!room || key === fitted) return;
    for (const node of nodes) node.hidden = false;
    const kept = fitTabs(nodes.map((node) => node.offsetWidth), TAB_GAP, room, items.findIndex(({ id }) => id === group));
    const focused = nodes.indexOf(document.activeElement);
    nodes.forEach((node, at) => { node.hidden = !kept.has(at); });
    if (focused >= 0 && !kept.has(focused)) groupMenu.focus({ preventScroll: true });
    overflow = items.filter((_, at) => !kept.has(at));
    fitted = JSON.stringify([items, group, room, nodes[0].offsetWidth]);
    groupMenu.setAttribute('aria-label', overflow.length ? `다른 묶음 ${overflow.length}개와 묶음 편집` : '묶음 편집');
  }

  function drawInside(state, counts) {
    const grouping = groupingOf(state);
    const canGroup = grouping?.supported !== false;
    inside.hidden = !isInside() || !canGroup;
    seekOpen.hidden = !isInside() || isSeeking;
    seekField.hidden = !isInside() || !isSeeking;
    seekInput.setAttribute('placeholder', group === null ? '주제 검색' : '묶음 안에서 검색');
    bulk.hidden = !isInside() || !chosen;
    if (inside.hidden) return;
    drawTabs(grouping);
    FILTERS.forEach(([id, name], at) => {
      setText(filters[at], `${name} ${counts[id]}`);
      filters[at].setAttribute('aria-pressed', String(filter === id));
    });
    chooser.hidden = !grouping?.supported;
    chooser.setAttribute('aria-label', chosen ? '고르기 취소' : '여러 개 고르기');
    chooser.setAttribute('aria-pressed', String(Boolean(chosen)));
    if (!chooser.firstChild || chooser.dataset.mode !== String(Boolean(chosen))) {
      chooser.dataset.mode = String(Boolean(chosen));
      chooser.replaceChildren(icon(chosen ? 'close' : 'check'));
    }
    if (!chosen) return;
    const all = choosable();
    const pinned = new Set(insideRows(state).filter((topic) => topic.pin_order != null).map((topic) => topic.id));
    setText(chosenCount, `${chosen.size}개 선택`);
    setText(chooseAll, chosen.size && chosen.size === all.length ? '선택 해제' : '모두 선택');
    setText(pinMany, chosen.size && [...chosen].every((id) => pinned.has(id)) ? '고정 해제' : '고정');
    pinMany.disabled = !chosen.size;
    moveMany.disabled = !chosen.size;
  }

  /** 프로젝트 안이나 검색 결과의 줄. 오른쪽 서랍은 다 읽기 전에도 이미 가진 주제를 보인다. */
  function foundRows({ found: list, projectId, topics, unread }) {
    if (isHome()) return [];
    const isWaiting = !list || (!list.items.length && (list.loading || list.error));
    if (side === 'right' && isWaiting && inProject === projectId) return topics.items;
    // 응답에서 빠진 우선 줄도 편명 페이지에 있으면 보인다. 일이나 읽기가 끝나도 서랍을 닫기 전에는 빼지 않는다.
    if (!query && inProject === projectId && list?.truncated) {
      const shown = new Set(list.items.map((item) => item.id));
      const extra = topics.items.filter((item) => !shown.has(item.id) && (item.pin_order != null || rankOf(item, unread) < 2 || found.includes(item.id)));
      return [...list.items, ...extra];
    }
    return list?.items ?? [];
  }

  /** 처음 화면·프로젝트 안·검색 사이를 옮긴다. 처음 화면은 떠날 때의 스크롤 자리로 돌아온다. */
  function moveTo(next) {
    if (isHome()) homeTop = scroll.scrollTop;
    if ('inProject' in next && next.inProject !== inProject) resetView();
    ({ query, inProject } = { query, inProject, ...next });
    chosen = null;
    found.renew();
    if (isHome()) session.clearFound();
    else find();
    draw();
    scroll.scrollTop = isHome() ? homeTop : 0;
  }

  function resetView() {
    ({ group, filter, seek, isSeeking, chosen } = { group: null, filter: 'all', seek: '', isSeeking: false, chosen: null });
    seekInput.value = '';
  }

  /** 입력칸의 값은 읽기만 한다. 다시 쓰면 조합 중인 한글이 끊긴다. */
  function applySearch() {
    timers.clear(typing);
    typing = null;
    const next = search.value.normalize('NFC').trim();
    if (next !== query) moveTo({ query: next });
  }

  function typed() {
    erase.hidden = !search.value;
    timers.clear(typing);
    typing = null;
    if (search.value.trim()) typing = timers.set(applySearch, FIND_MS);
    else applySearch();
  }

  function submit(event) {
    // 사파리는 조합을 끝내는 Return을 isComposing 없이 229로 보낸다.
    if (event.key !== 'Enter' || event.isComposing || event.keyCode === 229) return;
    event.preventDefault();
    applySearch();
    const first = query ? found.first() : null;
    if (first) first.click();
    else search.blur();
  }

  function eraseSearch() {
    search.blur(); // 조합 중이던 글자를 먼저 끝내야 지운 칸에 다시 들어오지 않는다.
    search.value = '';
    search.focus({ preventScroll: true });
    typed();
  }

  // 목록·알림·복원 모두 실제로 관제실 대화가 보일 때 한 단계만 쌓는다.
  // 방문 기록에는 사용자나 주제 정보를 넣지 않고 새로고침 때도 같은 단계를 쓴다.
  let returnToList = null;
  let visibleChat = null;
  function syncHistory(state) {
    const chat = !state.drawer && state.projectId && state.projectId === state.head.projectId ? state.topicId : null;
    if (visibleChat === chat) return;
    visibleChat = chat;
    if (!chat || !window.history) return;
    if (!window.history.state?.headChat) window.history.pushState({ headChat: true }, '');
    returnToList = state.epoch;
  }

  function enter(projectId) {
    const state = store.get();
    if (projectId === state.head.projectId && projectId !== state.projectId) {
      ui.closeDrawer();
      session.selectProject(projectId);
      return;
    }
    moveTo({ inProject: projectId });
    back.focus({ preventScroll: true });
  }

  function leave() {
    const from = inProject;
    moveTo({ inProject: null });
    projectRows.get(from)?.node.focus({ preventScroll: true });
  }

  /** ＋가 새 주제를 만들 프로젝트. 처음 화면이면 지금 대화의 것이다. */
  const target = (state) => inProject ?? state.projectId;

  function make() {
    const state = store.get();
    making = { topicId: state.topicId };
    ui.open('newtopic', { projectId: target(state) });
  }

  /** 새 주제가 만들어지면 창이 닫히면서 그 주제가 열린다. 취소하면 주제가 그대로다. */
  function watchMaking({ sheet, topicId }) {
    if (!making || sheet) return;
    const isMade = topicId !== making.topicId;
    making = null;
    if (isMade) ui.closeDrawer();
  }

  // ---- 아래 줄 ----

  const problem = h('p', { class: 'drawer-problem', hidden: true });
  const stream = h('span', { class: 'drawer-stream', testid: 'drawer-stream', role: 'status' });
  const reconnect = h('button', { class: 'drawer-reconnect press tap', type: 'button', testid: 'drawer-reconnect', on: { click: onReconnect } }, '다시 연결');
  const notify = h('button', { class: 'drawer-tool press', type: 'button', testid: 'drawer-notify', 'aria-haspopup': 'dialog', on: { click: () => ui.open('notify') } }, icon('bell'));
  const account = h('button', { class: 'drawer-tool press', type: 'button', testid: 'drawer-account', 'aria-label': '계정', on: { click: () => openAccount(person.hidden) } }, icon('user'));
  const user = h('span', { class: 'drawer-user', testid: 'drawer-user' });
  const logout = h('button', { class: 'btn press', type: 'button', testid: 'logout', on: { click: onLogout } }, '로그아웃');
  const passkey = h('button', { class: 'btn press drawer-passkey', type: 'button', testid: 'drawer-passkey', 'aria-haspopup': 'dialog', on: { click: () => ui.open('passkey') } }, '이 아이폰에서 푸시 허용');
  const screenNote = h('p', { class: 'mac-preview-note' }, '모든 기기에 적용돼요. 서버 맥의 다른 창과 알림도 보일 수 있어요.');
  const person = h('div', { class: 'drawer-person' }, user, logout, macPreview.setting, screenNote, passkey);

  function openAccount(isExpanded) {
    person.hidden = !isExpanded;
    account.setAttribute('aria-expanded', String(isExpanded));
    if (isExpanded) macPreview.loadSetting();
  }

  function onReconnect() {
    session.wake();
    // 이미 연결을 시도하는 중이면 상태가 그대로라 누른 것이 보이지 않는다.
    ui.toast('다시 연결하고 있어요.');
  }

  /** 두 번 누르지 못하게 한다. 로그인 화면으로 바뀌면 startOver가 되돌린다. */
  function onLogout() {
    logout.disabled = true;
    setText(logout, '로그아웃 중…');
    session.logout();
  }

  function drawFoot(state) {
    setText(stream, STREAM[state.stream]);
    stream.dataset.state = state.stream;
    reconnect.hidden = !isLost(state);
    const reason = headProblem(state.head);
    setText(problem, reason);
    problem.hidden = !reason;
    notify.setAttribute('aria-label', `알림, ${pushWord(state.push)}`);
    setText(user, state.user ? state.user.display_name || state.user.user_id : '');
  }

  // ---- 그리기 ----

  const field = h('label', { class: 'drawer-field' }, icon('search'), search, erase);
  const top = h('div', { class: 'drawer-top' }, field, path, inside);
  const scroll = h('div', { class: 'drawer-scroll' }, top, home, results);
  const foot = h('div', { class: 'drawer-foot' }, problem, person,
    h('div', { class: 'drawer-line' }, h('div', { class: 'drawer-link' }, stream, reconnect), notify, account));
  const shade = h('div', { class: 'drawer-shade', testid: 'drawer-shade', on: { click: () => ui.closeDrawer() } });
  const panel = h('section', { class: 'drawer-panel', testid: 'drawer', role: 'dialog', 'aria-modal': 'true', tabindex: '-1' },
    scroll, h('div', { class: 'drawer-seat' }, create), bulk, foot);
  const layer = h('div', { class: 'drawer' }, shade, panel);

  function draw() {
    const state = store.get();
    drawn = state;
    const hadFocus = panel.contains(document.activeElement);
    const context = { state, asked: new Set(waitingTopicIds(state)), time: new Date(now()) };
    const { recents, found: list } = state;

    // 닫혀 있는 동안에는 늘 새 순서로 그려 두어 끌기 시작한 순간에도 목록이 있다.
    if (!isShown) recent.renew();
    const count = recent.draw(recents.items, { isRead: recents.loaded, limit: isAll ? Infinity : FIRST_ROWS }, context);
    more.hidden = isAll || count <= FIRST_ROWS;
    recentNote.draw(recentsNote(state));
    drawProjects(state);

    home.hidden = !isHome();
    results.hidden = isHome();
    path.hidden = isHome();
    back.hidden = Boolean(query) || side === 'right';
    field.hidden = side === 'right';
    foot.hidden = side === 'right';
    const name = state.projects.find((project) => project.id === inProject)?.name ?? '';
    setText(pathName, query ? '검색 결과' : name);
    panel.setAttribute('aria-label', side === 'right' ? `${name} 주제` : '대화 목록');
    const grouping = groupingOf(state);
    const isRead = Boolean(list) && !list.loading && !list.error;
    if (isInside()) {
      if (group !== null && grouping?.supported && group !== UNGROUPED && !grouping.groups.some(({ id }) => id === group)) group = null;
      context.names = grouping?.supported ? new Map([...grouping.groups.map(({ id, name: text, color_key: color }) => [id, { name: text, color }]), [UNGROUPED, { name: UNGROUPED_NAME, color: null }]]) : null;
      const rows = insideRows(state);
      if (chosen) for (const id of chosen) if (!rows.some((topic) => topic.id === id)) chosen.delete(id);
      const { shown, counts } = pickTopics(rows, { group, q: seek, filter }, grouping?.supported ? grouping.groups : []);
      foundNotes.draw(insideNote(state, found.draw(shown, { isRead: isRead || Boolean(grouping?.complete), canGrow: Boolean(grouping), pool: rows }, context), counts));
      drawInside(state, counts);
    } else {
      const shown = found.draw(foundRows(state), { isRead, isFlat: true }, context);
      foundNotes.draw(isHome() ? null : foundNote(list, { isSearch: Boolean(query), side, count: shown }));
      drawInside(state, null);
    }
    panel.style.setProperty('--pin-top', `${top.offsetHeight || 0}px`); // 고정한 줄은 이 머리 바로 아래에 붙는다

    const project = state.projects.find((item) => item.id === target(state));
    create.setAttribute('aria-label', project ? `${project.name}에 새 주제` : '새 주제');
    create.hidden = Boolean(query || chosen); // 모든 프로젝트의 결과라 어디에 만들지 알 수 없다
    drawFoot(state);
    // 초점이 있던 줄이나 버튼이 사라졌으면 서랍에 둔다.
    if (hadFocus && !panel.contains(document.activeElement)) panel.focus({ preventScroll: true });
  }

  /** 검색과 프로젝트 화면을 비우고 처음 모습으로 돌린다. */
  function reset() {
    timers.clear(typing);
    typing = null;
    making = null;
    dropHold();
    query = '';
    inProject = null;
    resetView();
    isAll = false;
    homeTop = 0;
    search.value = '';
    erase.hidden = true;
    found.renew();
    openAccount(false);
    if (store.get().found) session.clearFound();
    draw();
    scroll.scrollTop = 0;
  }

  // ---- 여닫기 ----

  /** 판을 그쪽 바깥에 둔다. 움직임을 끄고 옮겨야 화면을 가로질러 날아가지 않는다. */
  function turn(next) {
    side = next;
    layer.dataset.dragging = '';
    layer.dataset.side = next;
    panel.getBoundingClientRect();
    delete layer.dataset.dragging;
  }

  function show(next) {
    timers.clear(closing);
    closing = null;
    if (isShown && side === next) return;
    if (isShown) hide(); // 다른 쪽이 아직 닫히는 중이다
    if (side !== next) turn(next);
    if (next === 'right') {
      inProject = store.get().projectId;
      if (spot?.projectId === inProject) group = spot.group;
    }
    draw(); // 때의 글까지 지금 값으로 바꾼 뒤에 보인다
    if (next === 'right') scroll.scrollTop = spot?.projectId === inProject ? spot.top : 0;
    isShown = true;
    layer.inert = false;
    layer.dataset.shown = '';
  }

  function hide() {
    timers.clear(closing);
    closing = null;
    isShown = false;
    layer.inert = true;
    delete layer.dataset.shown;
    if (side === 'right') {
      spot = { projectId: inProject, top: scroll.scrollTop, group };
      turn('left');
    }
    reset();
  }

  /** state.drawer가 말하는 자리로 보낸다. 끌던 자리에서 이어서 움직이는 것은 CSS가 한다. */
  function settle() {
    shift = null;
    if (opened) show(opened);
    delete layer.dataset.dragging;
    if (opened) layer.dataset.open = '';
    else delete layer.dataset.open;
    panel.style.removeProperty('transform');
    shade.style.removeProperty('opacity');
    if (!opened && isShown) closing ??= timers.set(hide, CLOSE_MS);
  }

  /** 지금 화면에 보이는 정도(0~1). 여닫히는 중이면 그 사이 값이다. */
  function shownPart() {
    const { left, width } = panel.getBoundingClientRect();
    const place = layer.getBoundingClientRect();
    const hidden = side === 'left' ? place.left - left : left + width - place.left - place.width;
    return width ? clamp(1 - hidden / width) : Number(Boolean(opened));
  }

  function onDrag(progress, next) {
    if (shift === null) {
      dropHold();
      if (!opened && room.contains(document.activeElement)) document.activeElement.blur(); // 키보드를 닫는다
      show(next);
      shift = shownPart() - Number(Boolean(opened));
      layer.dataset.dragging = '';
    }
    const part = clamp(progress + shift);
    panel.style.setProperty('transform', `translateX(${(side === 'left' ? part - 1 : 1 - part) * 100}%)`);
    shade.style.setProperty('opacity', String(part));
  }

  function onEnd(open, next) {
    if (open) ui.openDrawer(next);
    else ui.closeDrawer();
    settle(); // 상태가 그대로여도 끌던 자리에서 돌아가야 한다
  }

  function returnFocus() {
    const active = document.activeElement;
    if (active && active !== document.body && !panel.contains(active)) return;
    active?.blur?.(); // 검색칸의 키보드를 닫고, 초점 테두리가 다음 버튼으로 이어지지 않게 한다
    const button = opener?.isConnected ? opener : room.querySelector('[data-testid="header-open"]');
    opener = null;
    button?.focus({ preventScroll: true });
  }

  /** ui가 바뀐 직후와 store의 알림 때 부른다. */
  function sync() {
    const { drawer, head, stream } = store.get();
    if (drawer === opened) return;
    opened = drawer;
    settle();
    if (!opened) {
      dropHold();
      timers.clear(typing); // 닫히는 사이에 찾기 시작하지 않는다
      returnFocus();
      return;
    }
    opener = pressed;
    panel.focus({ preventScroll: true }); // 검색칸에 두면 키보드가 뜬다
    if (opened === 'right') {
      find();
      return;
    }
    if (head.state === 'error') session.refreshHead();
    // 다른 기기에서 읽은 것은 이벤트로 오지 않는다. 연결이 끊겼으면 다시 이어질 때 읽는다.
    if (stream === 'live') session.readRecents();
  }

  /** 로그아웃했거나 다른 사용자다. 움직임을 기다리지 않고 비운다. */
  function startOver(state) {
    epoch = state.epoch;
    recent.clear();
    found.clear();
    projectRows.clear();
    projectList.replaceChildren();
    logout.disabled = false;
    setText(logout, '로그아웃');
    if (!state.drawer) hide();
    spot = null;
  }

  function render() {
    const state = store.get();
    if (state.epoch !== epoch) {
      opened = state.drawer;
      settle();
      startOver(state);
    }
    syncHistory(state);
    sync();
    watchMaking(state);
    if (inProject !== null && !state.projects.some((project) => project.id === inProject)) {
      if (side === 'left') moveTo({ inProject: null });
      else ui.closeDrawer();
    }
    if (BRANCHES.some((key) => state[key] !== drawn[key])) draw();
  }

  // ---- 자판 ----

  /** 서랍 위에 창이 있으면 그 창이 처리한다. */
  function onKey(event) {
    const { drawer, sheet, confirm, artifact, expired } = store.get();
    if (!drawer || sheet || confirm || artifact || expired) return;
    if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return;
    if (event.target !== document.body && !panel.contains(event.target)) return;
    if (event.key === 'Tab') trap(event);
    if (event.key !== 'Escape') return;
    event.preventDefault();
    if (chosen) stopChoosing();
    else if (isInside() && isSeeking) stopSeeking();
    else if (search.value) eraseSearch();
    else if (side === 'left' && inProject !== null) leave();
    else ui.closeDrawer();
  }

  function trap(event) {
    const items = [...panel.querySelectorAll(FOCUSABLE)].filter((item) => item.getClientRects().length > 0);
    const active = document.activeElement;
    const edge = event.shiftKey ? items[0] : items.at(-1);
    if (active !== edge && items.includes(active)) return;
    event.preventDefault();
    (event.shiftKey ? items.at(-1) : items[0])?.focus();
  }

  /** 밀어도 움직이지 않는 때. 보안 화면에서는 여는 것만 막고, 이미 열린 서랍은 밀어서 닫을 수 있다. */
  const isBlocked = () => {
    const { phase, expired, sheet, confirm, artifact, drawer, secureScreen } = store.get();
    if (phase !== 'ready' || expired || sheet !== null || confirm !== null || artifact !== null) return true;
    return !drawer && secureScreen !== null;
  };

  const canOpen = (next) => next === 'left' || store.get().projectId !== null;

  const observer = new window.ResizeObserver(() => { if (isShown && isInside()) draw(); });
  observer.observe(shelf);
  layer.inert = true;
  root.replaceChildren(layer);
  openAccount(false);
  draw();
  syncHistory(store.get());

  const offs = [
    ui.onChange(sync), store.subscribe(render),
    bindSwipe({ room, panel, shade, window, opened: () => store.get().drawer, canOpen, isBlocked, onDrag, onEnd }),
  ];
  const listeners = [
    [room, 'click', (event) => { pressed = event.target.closest?.('button') ?? null; }, true],
    [room, 'click', () => { pressed = null; }, false],
    [window, 'popstate', () => {
      const state = store.get();
      if (returnToList === state.epoch && state.projectId && state.projectId === state.head.projectId) ui.openDrawer('right');
      returnToList = null;
    }, false],
    [document, 'keydown', onKey, false],
    [document, 'pointerdown', () => { isEating = false; }, true],
    // 창이 손가락 밑에 뜬 뒤의 누름과 기본 메뉴다. 자판과 코드가 만든 click은 detail이 0이다.
    [document, 'click', (event) => {
      if (!isEating || event.detail === 0) return;
      isEating = false;
      event.preventDefault();
      event.stopPropagation();
    }, true],
    [document, 'contextmenu', (event) => { if (isEating) event.preventDefault(); }, true],
  ];
  for (const [node, type, fn, isCapture] of listeners) node.addEventListener(type, fn, isCapture);

  return () => {
    for (const off of offs) off();
    observer.disconnect();
    for (const [node, type, fn, isCapture] of listeners) node.removeEventListener(type, fn, isCapture);
    dropHold();
    timers.clear(released);
    timers.clear(typing);
    timers.clear(closing);
    root.replaceChildren();
  };
}

const clamp = (value) => Math.min(1, Math.max(0, value));
