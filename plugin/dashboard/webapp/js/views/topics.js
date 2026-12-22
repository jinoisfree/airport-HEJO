// 위 막대(열린 주제·연결 상태·내 답 필요 수)와 전체 화면 주제 목록.
import { STATUS_TONE, errorText } from '../contract.js';
import { h } from '../dom.js';

const STREAM = {
  connecting: ['연결 중', 'idle'],
  live: ['연결됨', 'running'],
  reconnecting: ['재연결 중', 'waiting'],
  stopped: ['실시간 끊김', 'waiting'],
};

export function mountTopics(root, { store, session }) {
  let query = '';
  let last = null;          // 마지막으로 그린 상태
  let current = null;       // 열린 주제. 목록에서 다른 프로젝트를 보는 동안에도 제목을 보이려고 기억한다

  // 위 막대
  const titleCode = h('span', { class: 'topics-code' });
  const titleName = h('span', { class: 'topics-name' });
  const openButton = h('button', { class: 'topics-open', type: 'button', testid: 'topic-open', 'aria-haspopup': 'dialog', on: { click: () => session.openList() } },
    h('span', { class: 'topics-title', testid: 'topic-title' }, titleCode, ' ', titleName),
    h('span', { class: 'topics-chevron', 'aria-hidden': 'true' }));
  const streamDot = h('span', { class: 'topics-dot', 'aria-hidden': 'true' });
  const streamText = h('span');
  const stream = h('span', { class: 'topics-stream', testid: 'stream-state', role: 'status' }, streamDot, streamText);
  const waitingValue = h('span', { class: 'topics-count-value' });
  const waiting = h('button', { class: 'topics-count', type: 'button', testid: 'pending-count', on: { click: () => session.openList() } },
    h('span', {}, '내 답 필요'), waitingValue);
  const bar = h('header', { class: 'topics-bar' }, openButton, stream, waiting);

  // 목록
  const close = h('button', { class: 'btn btn-icon topics-close', type: 'button', testid: 'list-close', 'aria-label': '목록 닫기', on: { click: () => session.closeList() } });
  const projects = h('div', { class: 'topics-projects', role: 'group', 'aria-label': '프로젝트' });
  const search = h('input', {
    class: 'topics-search', testid: 'topic-search', type: 'search', placeholder: '주제 제목 또는 편명 검색', 'aria-label': '주제 제목 또는 편명 검색',
    autocomplete: 'off', autocapitalize: 'none', autocorrect: 'off', spellcheck: 'false', enterkeyhint: 'search',
    on: {
      input: () => { query = search.value; scroller.scrollTop = 0; renderList(store.get()); },
      keydown: (event) => { if (event.key === 'Enter' && !event.isComposing) search.blur(); },
    },
  });
  const pendingRows = h('div', { class: 'topics-rows' });
  const cardNote = h('p', { class: 'topics-note dim-text' });
  const pendingSection = h('section', { class: 'topics-pending', 'aria-label': '내 답 필요' }, h('h2', {}, '내 답 필요'), pendingRows, cardNote);
  const topicRows = h('div', { class: 'topics-rows', role: 'group', 'aria-label': '주제' });
  const message = h('p', { class: 'topics-message', role: 'status' });
  const clear = h('button', { class: 'btn', type: 'button', on: { click: () => { setQuery(''); renderList(store.get()); search.focus(); } } }, '검색어 지우기');
  const reread = h('button', { class: 'btn', type: 'button', testid: 'topic-reload', on: { click: rereadTopics } }, '다시 읽기');
  const more = h('button', { class: 'btn topics-more', type: 'button', testid: 'topic-more', on: { click: () => session.loadMoreTopics() } });
  const scroller = h('div', { class: 'topics-scroll' }, pendingSection, topicRows, message, clear, reread, more);
  const user = h('span', { class: 'topics-user dim-text' });
  const layer = h('section', {
    class: 'topics-layer', role: 'dialog', 'aria-modal': 'true', 'aria-label': '주제 목록', tabindex: '-1', hidden: true,
    on: { keydown: (event) => { if (event.key === 'Escape' && !event.isComposing && store.get().topicId) session.closeList(); } },
  },
  h('div', { class: 'topics-head' }, h('h1', {}, '주제'), close),
  projects,
  h('div', { class: 'topics-find' }, search),
  scroller,
  h('footer', { class: 'topics-foot' }, user,
    h('button', { class: 'btn', type: 'button', testid: 'logout', on: { click: () => session.logout() } }, '로그아웃')));

  const syncProjects = keyedRows(projects, createProjectChip);
  const syncPending = keyedRows(pendingRows, createPendingRow);
  const syncTopics = keyedRows(topicRows, createTopicRow);

  function setQuery(value) {
    query = value;
    search.value = value;
  }

  function rereadTopics() {
    const { projectId } = store.get();
    if (projectId) session.selectProject(projectId);
    else session.reload();
  }

  function createProjectChip(id) {
    const name = h('span', { class: 'topics-chip-name' });
    const mark = h('span', { class: 'topics-dot tone-waiting', 'aria-hidden': 'true' });
    const node = h('button', { class: 'topics-chip', type: 'button', testid: 'project-item', data: { projectId: id }, on: { click: () => session.selectProject(id) } }, name, mark);
    return {
      node,
      update(project, state) {
        const label = projectName(project, state);
        const needsReply = state.pending.some((item) => item.project_id === id);
        setText(name, label);
        mark.hidden = !needsReply;
        node.setAttribute('aria-label', needsReply ? `${label}, 내 답 필요` : label);
        node.setAttribute('aria-pressed', String(state.projectId === id));
      },
    };
  }

  function createPendingRow(topicId) {
    const code = h('span', { class: 'topics-code' });
    const who = h('span', { class: 'topics-row-title' });
    const detail = h('span', { class: 'topics-row-meta' });
    const node = h('button', { class: 'topics-row topics-row-waiting', type: 'button', testid: 'pending-topic', data: { topicId }, on: { click: () => session.selectTopic(topicId) } },
      h('span', { class: 'topics-dot tone-waiting', 'aria-hidden': 'true' }),
      h('span', { class: 'topics-row-main' }, who, h('span', { class: 'topics-row-line' }, code, detail)));
    return {
      node,
      update({ items }, state) {
        const project = state.projects.find((item) => item.id === items[0].project_id);
        const names = [...new Set(items.map((item) => memberName(project, item.profile)))].join(', ');
        const kinds = [...new Set(items.map((item) => (item.kind === 'question' ? '질문' : '허락 요청')))].join('·');
        const place = project ? projectName(project, state) : '';
        setText(code, items[0].flight_code);
        setText(who, `${names} · ${kinds}`);
        setText(detail, place);
        node.setAttribute('aria-label', [items[0].flight_code, names, kinds, place].filter(Boolean).join(', '));
      },
    };
  }

  function createTopicRow(topicId) {
    const dot = h('span', { class: 'topics-dot', 'aria-hidden': 'true' });
    const title = h('span', { class: 'topics-row-title' });
    const code = h('span', { class: 'topics-code' });
    const status = h('span', { class: 'topics-status' });
    const badge = h('span', { class: 'topics-badge' }, '내 답 필요');
    const node = h('button', { class: 'topics-row', type: 'button', testid: 'topic-item', data: { topicId }, on: { click: () => session.selectTopic(topicId) } },
      dot, h('span', { class: 'topics-row-main' }, title, h('span', { class: 'topics-row-line' }, code, status)), badge);
    return {
      node,
      update(topic, state) {
        const tone = `tone-${STATUS_TONE[topic.status] || 'idle'}`;
        const needsReply = topic.pending_count > 0 || state.cardTopicIds.includes(topicId)
          || state.pending.some((item) => item.topic_id === topicId);
        dot.className = `topics-dot ${tone}`;
        status.className = `topics-status ${tone}`;
        setText(title, topic.title || '제목 없음');
        setText(code, topic.flight_code);
        setText(status, topic.status);
        badge.hidden = !needsReply;
        if (state.topicId === topicId) node.setAttribute('aria-current', 'true');
        else node.removeAttribute('aria-current');
        node.setAttribute('aria-label', [topic.title || '제목 없음', topic.flight_code, topic.status, needsReply && '내 답 필요'].filter(Boolean).join(', '));
      },
    };
  }

  function renderBar(state) {
    const found = state.topics.items.find((topic) => topic.id === state.topicId);
    if (found) current = found;
    else if (current && current.id !== state.topicId) current = null;
    // 대기에서 바로 연 주제는 목록에 아직 없을 수 있다.
    const code = current ? current.flight_code : state.pending.find((item) => item.topic_id === state.topicId)?.flight_code || '';
    const name = current ? current.title || '제목 없음' : state.topicId ? (code ? '' : '열린 주제') : '주제 선택';
    setText(titleCode, code);
    setText(titleName, name);
    openButton.setAttribute('aria-label', `주제 선택 및 검색, ${[code, name].filter(Boolean).join(' ')}`);

    const [label, tone] = STREAM[state.stream] || STREAM.stopped;
    stream.dataset.state = state.stream;
    streamDot.className = `topics-dot tone-${tone}`;
    setText(streamText, label);

    const ids = new Set([...state.pending.map((item) => item.topic_id), ...state.cardTopicIds]);
    // 위임된 대기는 맡긴 주제(origin)에서도 답할 수 있으므로 지금 화면의 대기로 본다.
    const here = new Set(state.pending.filter((item) => item.origin?.topic_id === state.topicId).map((item) => item.topic_id));
    const elsewhere = [...ids].some((id) => id !== state.topicId && !here.has(id));
    waiting.hidden = ids.size === 0;
    waiting.classList.toggle('topics-count-elsewhere', elsewhere);
    setText(waitingValue, String(ids.size));
    waiting.setAttribute('aria-label', `내 답 필요 ${ids.size}${elsewhere ? ', 다른 주제에 있어요' : ''}`);
  }

  function renderList(state) {
    const scrollTop = scroller.scrollTop;
    const { items, after, loading, error } = state.topics;
    close.hidden = !state.topicId;
    setText(user, state.user ? state.user.display_name || state.user.user_id : '');
    syncProjects(state.projects.map((project) => [project.id, project]), state);
    projects.hidden = state.projects.length === 0;

    const term = normalize(query);
    const byTopic = new Map();
    for (const item of state.pending) {
      if (!byTopic.has(item.topic_id)) byTopic.set(item.topic_id, { items: [] });
      byTopic.get(item.topic_id).items.push(item);
    }
    syncPending([...byTopic], state);
    const cards = new Set(state.cardTopicIds.filter((id) => !byTopic.has(id))).size;
    setText(cardNote, cards ? `고객 카드 대기 ${cards}건은 맥 앱에서 답해 주세요.` : '');
    cardNote.hidden = !cards;
    pendingSection.hidden = Boolean(term) || (byTopic.size === 0 && !cards);

    const topics = items.filter((topic) => !topic.archived);
    const shown = term ? topics.filter((topic) => normalize(topic.title).includes(term) || normalize(topic.flight_code).includes(term)) : topics;
    syncTopics(shown.map((topic) => [topic.id, topic]), state);

    // 프로젝트는 스트림이 이어진 뒤에 읽는다. 그 전의 빈 목록은 "없음"이 아니다.
    const waitingFirst = !error && topics.length === 0 && (loading || (!state.projects.length && state.stream !== 'live'));
    let text = '';
    if (error) text = `주제 목록을 읽지 못했어요. ${errorText(error)}`;
    else if (waitingFirst) text = '주제 확인 중…';
    else if (!state.projects.length) text = '프로젝트가 없어요. 맥 앱에서 먼저 만들어 주세요.';
    else if (!topics.length) text = '주제가 없어요.';
    else if (term && !shown.length) text = '검색 결과가 없어요.';
    if (term && topics.length && after && !error) text = `${text} 불러온 주제에서만 찾았어요.`.trim();
    setText(message, text);
    message.hidden = !text;
    message.classList.toggle('error-text', Boolean(error));
    clear.hidden = !(term && topics.length && !shown.length);
    reread.hidden = !error;
    reread.disabled = loading;
    more.hidden = !after;
    more.disabled = loading;
    setText(more, loading ? '불러오는 중…' : '더 보기');

    if (scroller.scrollTop !== scrollTop) scroller.scrollTop = scrollTop;
  }

  function revealProject(state) {
    const chip = [...projects.children].find((node) => node.dataset.projectId === state.projectId);
    if (chip) projects.scrollLeft = chip.offsetLeft - (projects.clientWidth - chip.offsetWidth) / 2;
  }

  function render() {
    const state = store.get();
    if (state === last) return;
    const before = last;
    last = state;
    if (before && before.epoch !== state.epoch) {
      current = null;
      setQuery('');
    }
    renderBar(state);

    const wasOpen = Boolean(before?.listOpen);
    if (wasOpen && !state.listOpen) setQuery('');
    renderList(state);
    if (state.listOpen !== wasOpen) {
      const hadFocus = layer.contains(document.activeElement);
      layer.hidden = !state.listOpen;
      bar.inert = state.listOpen;
      openButton.setAttribute('aria-expanded', String(state.listOpen));
      if (state.listOpen) layer.focus({ preventScroll: true });
      else if (hadFocus) openButton.focus({ preventScroll: true });
    }
    if (state.listOpen && (!wasOpen || before.projectId !== state.projectId || !before.projects.length)) {
      scroller.scrollTop = 0;
      revealProject(state);
    }
  }

  openButton.setAttribute('aria-expanded', 'false');
  root.replaceChildren(bar, layer);
  render();
  const unsubscribe = store.subscribe(render);
  return () => {
    unsubscribe();
    root.replaceChildren();
  };
}

/** 줄을 key로 재사용한다. 누르는 도중 상태가 바뀌어도 버튼이 그대로여서 누름과 초점이 사라지지 않는다. */
function keyedRows(container, create) {
  const rows = new Map();
  return (entries, state) => {
    const keys = new Set(entries.map(([key]) => key));
    for (const [key, row] of rows) {
      if (keys.has(key)) continue;
      row.node.remove();
      rows.delete(key);
    }
    let next = container.firstChild;
    for (const [key, item] of entries) {
      let row = rows.get(key);
      if (!row) rows.set(key, row = create(key));
      row.update(item, state);
      if (row.node === next) next = next.nextSibling;
      else container.insertBefore(row.node, next);
    }
  };
}

function setText(node, text) {
  if (node.textContent !== text) node.textContent = text;
}

/** 맥에서 온 제목은 한글 자모가 풀려 있을 수 있어 모아서 비교한다. */
function normalize(text) {
  return String(text || '').normalize('NFC').trim().toLowerCase();
}

function projectName(project, state) {
  return project.id === state.headProjectId ? '헤드' : project.name;
}

function memberName(project, profile) {
  return project?.members.find((member) => member.profile === profile)?.display_name || profile;
}
