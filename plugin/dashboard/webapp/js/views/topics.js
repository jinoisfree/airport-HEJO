// 주제 선택·진행 중·확인 필요 창. 줄의 모양, 문구, 안내의 차례는 맥 LightTopicList와 같다.
import { errorText } from '../contract.js';
import { topicSummary } from '../counts.js';
import { h, icon } from '../dom.js';
import { answerTopic } from '../store.js';

const TITLE = { topics: '주제 선택', running: '진행 중', waiting: '확인 필요' };
const EMPTY = { topics: '주제가 없어요.', running: '진행 중인 주제가 없어요.', waiting: '확인이 필요한 주제가 없어요.' };
/** 이 가지의 참조가 바뀔 때만 다시 그린다. */
const WATCHED = ['topics', 'pending', 'pendingInfo', 'cardTopicIds', 'cardProjects', 'unread', 'topicId', 'projectId', 'projects', 'head', 'stream'];

const list = (kind) => ({ title: TITLE[kind], kind: 'sheet', mount: (body, _arg, deps) => mountList(body, kind, deps) });

export const sheets = { topics: list('topics'), running: list('running'), waiting: list('waiting') };

function mountList(body, kind, { store, session, ui }) {
  const rows = new Map();   // 주제 id → 줄. 검색으로 빠진 줄도 두었다가 다시 쓴다
  let term = '';
  let drawn = null;         // 마지막으로 그린 상태
  let count = 0;            // 검색 전의 줄 수. 창 높이를 정한다
  let noteKey = null;
  let target = null;        // 검색 중 Return으로 열 첫 줄

  const search = kind === 'topics' && h('input', {
    class: 'topics-search', testid: 'topic-search', type: 'search', placeholder: '주제 제목 또는 편명 검색', 'aria-label': '주제 제목 또는 편명 검색',
    autocomplete: 'off', autocapitalize: 'none', autocorrect: 'off', spellcheck: 'false', enterkeyhint: 'go',
    on: { input: applySearch, keydown: submitSearch },
  });
  const here = h('div', { class: 'topics-rows' });
  const note = h('div', { class: 'topics-note', role: 'status' });
  const others = h('div', { class: 'topics-rows' });
  const elsewhere = h('section', { class: 'topics-elsewhere', 'aria-label': '다른 프로젝트', hidden: true }, h('h3', {}, '다른 프로젝트'), others);
  const root = h('div', { class: 'topics', data: { kind } }, search && h('div', { class: 'topics-find' }, search), here, note, elsewhere);
  body.append(root);

  /** 입력칸의 값은 읽기만 한다. 다시 쓰면 조합 중인 한글이 끊긴다. */
  function applySearch() {
    const next = normalize(search.value);
    if (next === term) return;
    term = next;
    body.scrollTop = 0;
    draw(store.get());
  }

  function submitSearch(event) {
    // 사파리는 조합을 끝내는 Return을 isComposing 없이 229로 보낸다.
    if (event.key !== 'Enter' || event.isComposing || event.keyCode === 229) return;
    if (target) target.click();
    else search.blur();
  }

  function clearSearch() {
    search.blur(); // 조합 중이던 글자를 먼저 끝내야 지운 칸에 다시 들어오지 않는다.
    search.value = '';
    search.focus();
    applySearch();
  }

  function choose(topicId) {
    if (kind === 'waiting') session.selectTopic(topicId, { focusPending: true });
    else session.selectTopic(topicId);
    ui.close();
  }

  function createRow(topicId) {
    const dot = h('span', { class: 'topics-dot', 'aria-hidden': 'true' });
    const title = h('span', { class: 'topics-title' });
    const detail = h('span', { class: 'topics-detail' });
    const node = h('button', { class: 'topics-row press-row', type: 'button', testid: kind === 'waiting' ? 'pending-topic' : 'topic-item', data: { topicId }, on: { click: () => choose(topicId) } },
      dot, h('span', { class: 'topics-text' }, title, detail));
    let label = null;
    let check = null;
    return {
      node,
      update(entry, state) {
        const isUnread = Boolean(state.unread[topicId]);
        const isOpen = state.topicId === topicId;
        const next = [entry.title, ...entry.details, isUnread && '읽지 않은 답'].filter(Boolean).join(', ');
        if (next !== label) {
          label = next;
          title.textContent = entry.title;
          detail.textContent = entry.details.join(' · ');
          dot.classList.toggle('topics-dot-unread', isUnread);
          node.setAttribute('aria-label', label);
        }
        if (isOpen === Boolean(check)) return;
        if (isOpen) {
          check = icon('check');
          node.append(check);
          node.setAttribute('aria-current', 'true');
        } else {
          check.remove();
          check = null;
          node.removeAttribute('aria-current');
        }
      },
    };
  }

  /** 줄을 주제 id로 재사용한다. 누르는 도중 상태가 바뀌어도 버튼이 그대로여서 누름과 초점이 남는다. */
  function place(container, entries, state) {
    const nodes = entries.map((entry) => {
      if (!rows.has(entry.id)) rows.set(entry.id, createRow(entry.id));
      const row = rows.get(entry.id);
      row.update(entry, state);
      return row.node;
    });
    const shown = new Set(nodes);
    for (const node of [...container.children]) if (!shown.has(node)) node.remove();
    let next = container.firstChild;
    for (const node of nodes) {
      if (node === next) next = next.nextSibling;
      else container.insertBefore(node, next);
    }
    return nodes;
  }

  function draw(state) {
    drawn = state;
    const hadFocus = body.contains(document.activeElement);
    const summary = topicSummary(state);
    const asked = kind === 'waiting' ? askedOutside(state, summary) : { here: [], others: [] };
    const found = term ? summary.topics.filter((topic) => normalize(topic.title).includes(term) || normalize(topic.flight_code).includes(term)) : summary[kind];

    if (summary.topics.length !== count) {
      count = summary.topics.length;
      root.style.setProperty('--topics-count', String(count));
    }
    const nodes = place(here, [...found.map(topicEntry), ...asked.here], state);
    if (kind === 'waiting') {
      place(others, asked.others, state);
      elsewhere.hidden = asked.others.length === 0;
    }

    const first = term ? nodes[0] ?? null : null;
    if (first !== target) {
      target?.removeAttribute('data-target');
      first?.setAttribute('data-target', '');
      target = first;
    }
    drawNote(noteFor(state, summary, nodes.length + asked.others.length === 0));
    // 초점이 있던 줄이나 버튼이 사라졌으면 창에 둔다. 그래야 Esc와 Tab이 계속 이 창에서 움직인다.
    if (hadFocus && !body.contains(document.activeElement)) body.closest('[role="dialog"]')?.focus({ preventScroll: true });
  }

  /** 줄 아래의 안내. 맥처럼 위에서부터 처음 맞는 하나만 보인다. */
  function noteFor(state, summary, isEmpty) {
    const { error, loading, after, complete } = state.topics;
    const isLost = state.stream === 'reconnecting' || state.stream === 'stopped';
    const isUnloaded = !complete && after === null;   // 아직 한 번도 읽지 못했다
    if (error) return { text: '주제 목록을 읽지 못했어요.', reason: errorText(error), action: 'reload' };
    if (loading) return { text: '주제 확인 중', isBusy: true };
    if (state.projectId === null && state.stream === 'live' && state.head.state !== 'loading' && !state.projects.length) {
      return { text: '프로젝트가 없어요. 맥 앱에서 먼저 만들어 주세요.' };
    }
    if (isUnloaded && !isLost) return { text: '주제 확인 중', isBusy: true };
    if (kind === 'waiting' && state.pendingInfo.truncated) return { text: '대기 목록의 일부만 받았어요. 맥 앱에서 확인해 주세요.' };
    if (!complete && !isUnloaded) return { text: '불러온 주제만 표시해요.', action: 'more' };
    if (isUnloaded || summary[`${kind}Count`] === null) return { text: '최신 상태를 확인할 수 없어요.', action: 'reload' };
    if (!isEmpty) return null;
    if (term && summary.topics.length) return { text: '검색 결과가 없어요.', action: 'clear', isEmpty };
    return { text: EMPTY[kind], action: kind === 'topics' ? 'create' : null, isEmpty };
  }

  function drawNote(next) {
    const key = JSON.stringify(next);
    if (key === noteKey) return;
    noteKey = key;
    note.hidden = !next;
    note.replaceChildren(...(next ? [
      h('p', { testid: next.isEmpty ? 'topics-empty' : null }, next.isBusy && h('span', { class: 'topics-spin', 'aria-hidden': 'true' }), next.text),
      next.reason && h('p', { class: 'topics-reason' }, next.reason),
      next.action && ACTIONS[next.action](),
    ].filter(Boolean) : []));
  }

  const ACTIONS = {
    reload: () => h('button', { class: 'btn press', type: 'button', testid: 'topic-reload', on: { click: () => session.reload() } }, '다시 읽기'),
    more: () => h('button', { class: 'btn press', type: 'button', testid: 'topic-more', on: { click: () => session.loadMoreTopics() } }, '더 보기'),
    clear: () => h('button', { class: 'btn press', type: 'button', on: { click: clearSearch } }, '검색어 지우기'),
    create: () => h('button', { class: 'btn press', type: 'button', testid: 'topics-new', on: { click: () => ui.open('newtopic', { projectId: store.get().projectId }) } }, '새 주제'),
  };

  draw(store.get());
  return store.subscribe((state) => { if (WATCHED.some((key) => state[key] !== drawn[key])) draw(state); });
}

const topicEntry = (topic) => ({ id: topic.id, title: topic.title || '제목 없음', details: [topic.flight_code, topic.status] });

/** 읽은 주제 목록에 없는 대기. 이 프로젝트의 것은 위 목록에 잇고, 다른 프로젝트의 것은 프로젝트 이름으로 보인다. */
function askedOutside(state, summary) {
  const listed = new Set(summary.waiting.map((topic) => topic.id));
  const away = new Map(summary.cardsElsewhere.map((card) => [card.topicId, card.projectId]));
  const topics = new Map();   // 답할 주제 id → 허락·질문. 카드 대기만 있으면 비어 있다
  for (const item of state.pending) {
    const { topicId } = answerTopic(item);
    if (!listed.has(topicId)) topics.set(topicId, [...(topics.get(topicId) || []), item]);
  }
  for (const id of state.cardTopicIds) if (!listed.has(id) && !topics.has(id)) topics.set(id, []);
  // 직원과 편명은 대기가 생긴 주제의 것이다. 답할 주제의 프로젝트에는 그 직원이 없을 수 있다.
  const nameOf = (item) => state.projects.find((project) => project.id === item.project_id)
    ?.members.find((member) => member.profile === item.profile)?.display_name || item.profile;
  const result = { here: [], others: [] };
  for (const [id, items] of topics) {
    const projectId = items.length ? answerTopic(items[0]).projectId : away.get(id);
    const isAway = items.length ? projectId !== state.projectId : away.has(id);
    const project = state.projects.find((item) => item.id === projectId);
    const code = items.length ? [unique(items.map((item) => item.flight_code))] : [];
    const asks = items.length ? [
      unique(items.map(nameOf)),
      unique(items.map((item) => (item.kind === 'question' ? '질문' : '허락 요청'))),
    ] : ['답할 것이 있어요'];
    if (isAway) result.others.push({ id, title: project?.name || '다른 프로젝트', details: [...code, ...asks] });
    else result.here.push({ id, title: asks.join(' · '), details: code });
  }
  return result;
}

const unique = (names) => [...new Set(names)].join(', ');

/** 맥에서 온 제목은 한글 자모가 풀려 있을 수 있어 모아서 비교한다. */
const normalize = (text) => String(text || '').normalize('NFC').trim().toLowerCase();
