// 주제 묶음(계약 6절 **주제 묶음**): 묶음과 프로젝트의 주제 전부를 읽고, 찾고, 옮기고, 편집한다. 소속의 원본은 서버이고 여기는 메모리의 사본이다.
// state.grouping은 이 모듈만 쓴다. 대화 이벤트를 줄에 반영하는 규칙은 store.js에 있다.
import { LIMITS, TIMING } from './contract.js';
import { isActive, mergeGroupRows } from './store.js';

/** 미분류를 고른 탭의 값. 묶음의 id와 겹치지 않는다. */
export const UNGROUPED = 'ungrouped';
export const UNGROUPED_NAME = '미분류';
const RESERVED = Object.freeze(['전체', UNGROUPED_NAME, '고정', '지금 볼 것']);

/** 찾기와 이름 비교에 쓰는 글: NFC, 소문자, 공백 없음. */
export const nameKey = (text) => text.normalize('NFC').toLowerCase().replace(/\s/g, '');

const keys = new WeakMap();
/** 줄이 바뀌면 새 객체이므로 한 줄은 한 번만 정리한다. 찾는 말에는 줄바꿈이 없어 두 값을 이어도 섞이지 않는다. */
function topicKey(topic) {
  let key = keys.get(topic);
  if (key === undefined) keys.set(topic, key = `${nameKey(topic.title || '제목 없음')}\n${nameKey(topic.flight_code ?? '')}`);
  return key;
}

const tabOf = (topic) => (topic.group_id === undefined ? null : topic.group_id ?? UNGROUPED);

/**
 * 고른 묶음과 찾는 말에 모두 맞는 주제, 그 개수, 필터까지 거쳐 보일 줄.
 * @param {object[]} rows @param {{group: string|null, q: string, filter: 'all'|'active'|'done'}} view @param {object[]} groups
 */
export function pickTopics(rows, { group, q, filter }, groups) {
  const key = nameKey(q);
  // 이름이 맞는 묶음의 주제는 제목이 맞지 않아도 나온다.
  const named = new Set(key ? [...groups, { id: UNGROUPED, name: UNGROUPED_NAME }].filter(({ name }) => nameKey(name).includes(key)).map(({ id }) => id) : []);
  const matched = rows.filter((topic) => (group === null || tabOf(topic) === group) && (!key || named.has(tabOf(topic)) || topicKey(topic).includes(key)));
  const active = matched.filter(isActive);
  const shown = filter === 'all' ? matched : filter === 'active' ? active : matched.filter((topic) => !isActive(topic));
  return { shown, counts: { all: matched.length, active: active.length, done: matched.length - active.length } };
}

/** 탭: 묶음 순서대로, 마지막은 미분류. 개수는 다 읽었으면 가진 줄에서 세고 아니면 서버가 센 것이다. 보관한 주제는 빠진다. */
export function tabsOf({ groups, ungrouped, rows, complete }) {
  const counts = new Map();
  if (complete) for (const topic of rows) counts.set(tabOf(topic), (counts.get(tabOf(topic)) ?? 0) + 1);
  return [...groups, { id: UNGROUPED, name: UNGROUPED_NAME, color_key: null, count: ungrouped }]
    .map(({ id, name, color_key: color, count }) => ({ id, name, color, count: complete ? counts.get(id) ?? 0 : count }));
}

/**
 * 한 줄에 온전히 들어가는 탭의 자리. 첫 탭(전체)과 고른 탭의 자리를 먼저 비워 두고, 하나가 넘치면 그 뒤도 모두 메뉴로 보낸다.
 * @param {number[]} widths @param {number} selected 고른 탭의 번호(0은 전체) @returns {Set<number>}
 */
export function fitTabs(widths, gap, room, selected) {
  const kept = new Set([0]);
  let free = room - (widths[0] ?? 0);
  if (selected > 0 && widths[selected] + gap <= free) {
    kept.add(selected);
    free -= widths[selected] + gap;
  }
  for (let i = 1; i < widths.length; i += 1) {
    if (i === selected) continue;
    if (widths[i] + gap > free) break;
    kept.add(i);
    free -= widths[i] + gap;
  }
  return kept;
}

/** 묶음 이름의 잘못. 없으면 빈 글이다. 서버도 같은 규칙으로 거절한다. */
export function nameProblem(value, groups, ownId = null) {
  const name = value.normalize('NFC').trim();
  if (!name) return '이름을 입력하세요.';
  if ([...name].length > LIMITS.groupNameChars) return `${LIMITS.groupNameChars}자까지 쓸 수 있어요.`;
  if (RESERVED.some((word) => nameKey(word) === nameKey(name))) return '묶음 이름으로 쓸 수 없는 말이에요.';
  return groups.some((group) => group.id !== ownId && nameKey(group.name) === nameKey(name)) ? '같은 이름의 묶음이 있어요.' : '';
}

/** 옛 서버에는 묶음 경로가 없다. 없는 프로젝트(code가 있다)나 통신·인증 오류와 구분한다. */
const isUnknownPath = (error) => error?.kind === 'not_found' && !error.code;
const shownError = (error) => (error.kind === 'unauthorized' ? null : error);

export function createGroups({ api, store, session, timers, newId }) {
  let runs = 0;               // 읽기의 세대. 프로젝트를 바꾸거나 다시 읽으면 앞의 응답을 버린다
  let isMissing = false;      // 이 서버에는 묶음이 없다. 다시 이어지면 새로 알아본다
  let stale = new Set();      // 묶음이 바뀐 뒤 아직 다시 읽지 않은 프로젝트. 가진 주제 목록의 소속은 옛것이다
  let moved = new Map();      // 주제 id → {revision, groupId}. 옮기기 전에 떠난 이벤트가 소속을 되돌리지 못하게 한다
  let requests = new Map();   // 프로젝트 id → 결과를 모르는 분류 요청의 id
  let due = null;             // 모으는 중인 묶음 변경
  let dueRevision = 0;

  const current = (projectId) => { const { grouping } = store.get(); return grouping?.projectId === projectId ? grouping : null; };
  const patch = (values) => store.update((state) => ({ ...state, grouping: { ...state.grouping, ...values } }));
  const isFinance = (projectId) => store.get().projects.find((item) => item.id === projectId)?.kind === 'finance';
  const isWatched = ({ drawer, sheet }) => Boolean(drawer || sheet);

  /** 프로젝트의 묶음과 주제 전부를 읽는다. 이미 보이던 것은 새 값이 올 때까지 둔다. */
  function open(projectId) {
    const run = ++runs;
    timers.clear(due);
    due = null;
    const supported = isMissing || isFinance(projectId) ? false : current(projectId)?.supported || null;
    if (current(projectId)) patch({ supported, error: null });
    else store.update((state) => ({ ...state, grouping: {
      projectId, supported, revision: 0, groups: [], ungrouped: 0, eligible: 0, job: null, rows: [], after: null, complete: false, loading: false, error: null,
    } }));
    return Promise.all([supported === false ? null : readGroups(run, projectId), readRows(run, projectId)]);
  }

  async function readGroups(run, projectId) {
    const result = await session.request(() => api.topicGroups(projectId));
    if (result.stale || run !== runs) return;
    if (result.ok) take(result.value);
    else if (isUnknownPath(result.error)) {
      isMissing = true;
      patch({ supported: false });
    } else patch({ error: shownError(result.error) });
  }

  /** 늦게 온 옛 응답은 버린다. */
  function take({ revision, groups, ungrouped_count: ungrouped, eligible_count: eligible, job = null }) {
    if (revision < store.get().grouping.revision) return;
    patch({ supported: true, revision, groups, ungrouped, eligible, job });
  }

  const living = (items) => items.filter((topic) => !topic.archived && !session.isDeleted(topic.id));

  async function readRows(run, projectId) {
    const { topics, projectId: opened } = store.get();
    if (opened === projectId && topics.complete && !stale.has(projectId)) {
      store.update((state) => mergeGroupRows(state, topics.items, [], { replace: true, after: null, complete: true, loading: false }));
      return;
    }
    const { complete, after } = current(projectId);
    patch({ loading: true });
    // 다 읽어 둔 목록은 끝까지 새로 읽은 뒤 한 번에 바꾼다. 처음이면 읽는 대로 보이고, 실패했으면 그 쪽부터 잇는다.
    let next = complete ? null : after;
    const pages = [];
    const readPage = async () => {
      const page = await api.topics(projectId, { limit: LIMITS.found, after: next });
      pages.push(...page.items);
      next = page.page.after;
    };
    if (complete) {
      const result = await session.request(async () => { do await readPage(); while (next !== null && run === runs); });
      if (result.stale || run !== runs) return;
      if (!result.ok) return patch({ loading: false, error: shownError(result.error) });
      stale.delete(projectId);
      store.update((state) => mergeGroupRows(state, living(pages), result.events, { replace: true, after: null, loading: false }));
      return;
    }
    do {
      pages.length = 0;
      const result = await session.request(readPage);
      if (result.stale || run !== runs) return;
      if (result.error?.kind === 'expired' && next !== null) { next = null; continue; } // 표식이 오래됐다. 처음부터 읽는다
      if (!result.ok) return patch({ loading: false, error: shownError(result.error) });
      if (next === null) stale.delete(projectId);
      store.update((state) => mergeGroupRows(state, living(pages), result.events, { after: next, complete: next === null, loading: next !== null }));
    } while (next !== null || !current(projectId).complete);
  }

  /** 묶음을 바꾼다. 화면이 본 판이 최신일 때만 바뀌고, 그 사이 바뀌었으면 다시 읽어 사용자가 새 내용을 보고 다시 누르게 한다. */
  async function change(projectId, body) {
    const known = current(projectId);
    if (!known?.supported) return { ok: false, error: { kind: 'conflict', code: 'revision_conflict' } };
    const result = await session.request(() => api.changeTopicGroups(projectId, { revision: known.revision, ...body }));
    if (result.stale) return { ok: false, error: null };
    if (!result.ok) {
      if (current(projectId) && (result.error.code === 'revision_conflict' || result.error.kind !== 'invalid')) await open(projectId);
      return { ok: false, error: result.error };
    }
    const { revision } = result.value;
    if (current(projectId)) take(result.value);
    if (body.op === 'move') {
      const isSeen = result.events.some((event) => event.type === 'topic_groups.updated' && event.data.project_id === projectId && event.data.revision >= revision);
      for (const id of body.topic_ids) {
        if (!isSeen) moved.set(id, { revision, groupId: body.group_id });
        session.changeTopic(id, { group_id: body.group_id });
      }
    }
    return { ok: true, error: null };
  }

  /** 지난 주제 분류를 시작한다. 결과를 모르면 같은 요청 번호로 다시 보내 두 번 돌지 않게 한다. */
  async function classify(projectId) {
    const known = current(projectId);
    if (!known?.supported) return { ok: false, error: { kind: 'conflict', code: 'revision_conflict' } };
    if (!requests.has(projectId)) requests.set(projectId, newId());
    const result = await session.request(() => api.classifyTopics(projectId, { revision: known.revision, request_id: requests.get(projectId) }));
    if (result.stale) return { ok: false, error: null };
    if (result.ok || !['network', 'server', 'unauthorized'].includes(result.error.kind)) requests.delete(projectId);
    if (result.ok && current(projectId)) patch({ job: result.value.job });
    if (current(projectId)) await open(projectId);
    return { ok: result.ok, error: result.error };
  }

  function onEvent({ type, data }) {
    if (type === 'topic.updated') {
      const move = moved.get(data.topic.id);
      if (move && data.topic.group_id !== undefined && data.topic.group_id !== move.groupId) session.changeTopic(data.topic.id, { group_id: move.groupId });
    }
    if (type !== 'topic_groups.updated') return;
    const { project_id: projectId, revision } = data;
    for (const [id, move] of moved) if (move.revision <= revision) moved.delete(id);
    const known = current(projectId);
    if (known && revision <= known.revision) return;
    stale.add(projectId);
    if (!known || !isWatched(store.get())) return;
    dueRevision = revision;
    due ??= timers.set(() => {
      due = null;
      // 기다리는 사이 이 화면이 바꾼 것의 응답이 왔으면 이미 최신이다.
      const { grouping } = store.get();
      if (grouping?.projectId === projectId && dueRevision > grouping.revision) open(projectId);
      else if (grouping?.projectId === projectId) stale.delete(projectId);
    }, TIMING.groupsMs);
  }

  session.onEvent(onEvent);
  // 끊겼던 동안의 변경을 놓쳤을 수 있다. 서버가 새 판으로 바뀌었을 수도 있다.
  session.onLive(() => {
    isMissing = false;
    moved = new Map();
    const { grouping } = store.get();
    if (!grouping) return;
    patch({ revision: 0 }); // 서버가 자료를 되돌렸으면 판도 작아진다
    if (isWatched(store.get())) open(grouping.projectId);
  });
  session.onForget(() => {
    runs += 1;
    timers.clear(due);
    due = null;
    isMissing = false;
    stale = new Set();
    moved = new Map();
    requests = new Map();
  });

  return {
    open, change, classify,
    move: (projectId, topicIds, groupId) => change(projectId, { op: 'move', topic_ids: topicIds, group_id: groupId }),
    create: (projectId, name) => change(projectId, { op: 'create', name }),
    rename: (projectId, groupId, name) => change(projectId, { op: 'rename', group_id: groupId, name }),
    reorder: (projectId, groupIds) => change(projectId, { op: 'reorder', group_ids: groupIds }),
  };
}
