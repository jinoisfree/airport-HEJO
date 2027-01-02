// 프로젝트의 진행 중, 확인 필요, 새 글. 서랍의 프로젝트 줄(views/drawer.js)과 '확인 필요' 창(views/topics.js)이 함께 쓴다. 규칙은 맥 LightTopicSummary와 같다.
// 다 읽지 못한 목록에서도 읽은 줄은 보이지만 개수는 확정하지 않는다. 거짓 0은 허락 요청을 놓치게 한다.
import { STATUS_TONE } from './contract.js';
import { answerTopic } from './store.js';

/**
 * @typedef {import('./contract.js').State} State
 * @typedef {import('./contract.js').Topic} Topic
 *
 * @typedef {object} TopicSummary
 * @property {Topic[]} waiting   지금 프로젝트의 보관되지 않은 주제 가운데 내 답을 기다리는 것. 허락·질문(오래된 것부터) 다음에 카드 대기이며
 *   한 주제는 한 번만 나온다. 아직 읽지 못한 주제는 줄이 없으므로 빠지고, 그때 waitingCount는 null이다
 * @property {number|null} runningCount   답을 쓰는 중(BOARDING)인 주제의 수. null이면 아직 확정하지 못했다
 * @property {number|null} waitingCount   waiting의 수. null이면 아직 확정하지 못했다
 * @property {{topicId: string, projectId: string|null}[]} cardsElsewhere  다른 프로젝트에서 카드 대기만 있는 주제. 순서는 cardTopicIds와 같다.
 *   허락·질문도 있는 주제는 state.pending에서 이미 보이므로 뺀다. 프로젝트를 모르면(null) 지금 목록을 끝까지 읽은 뒤에만 나온다
 */

/** 지금 프로젝트의 합계. @param {State} state @returns {TopicSummary} */
export function topicSummary({ projectId, topics: page, pending, pendingInfo, cardTopicIds, cardProjects, stream }) {
  const byId = new Map(page.items.filter((topic) => topic.project_id === projectId && !topic.archived).map((topic) => [topic.id, topic]));

  // 허락·질문의 주제와 프로젝트는 어디서나 답할 주제(store.js의 answerTopic)다.
  const answers = pending.map(answerTopic);
  const asked = new Set(answers.filter((item) => item.projectId === projectId).map((item) => item.topicId));
  const cards = [...new Set(cardTopicIds)].filter((id) => !answers.some((item) => item.topicId === id))
    .map((id) => ({ topicId: id, projectId: byId.has(id) ? projectId : cardProjects[id] ?? null }));
  const cardsElsewhere = projectId === null ? []
    : cards.filter((card) => (card.projectId === null ? page.complete : card.projectId !== projectId));

  const targets = [...asked, ...cards.filter((card) => card.projectId === projectId).map((card) => card.topicId)];
  const waiting = targets.map((id) => byId.get(id)).filter(Boolean);
  const isCurrent = projectId !== null && page.complete && !page.loading && !page.error && stream === 'live';
  const isPendingKnown = pendingInfo.loaded && !pendingInfo.truncated && targets.length === waiting.length;
  const topics = [...byId.values()];
  const isStatusKnown = topics.every((topic) => Object.hasOwn(STATUS_TONE, topic.status));
  return {
    waiting,
    runningCount: isCurrent && isStatusKnown ? topics.filter((topic) => topic.status === 'BOARDING').length : null,
    waitingCount: isCurrent && isPendingKnown ? waiting.length : null,
    cardsElsewhere,
  };
}

/**
 * 프로젝트 하나의 '확인 필요'와 '진행 중', 새 글. 개수를 모르면(null) 하나 이상인 것이 확실할 때 이름만 보인다.
 * 다른 프로젝트의 주제 목록은 읽지 않으므로 진행 중은 서버의 요약 상태로만 안다.
 * 새 글이 있는지(isNew)는 연결이 끊겨도 이미 아는 대로 남긴다.
 * @returns {{waiting: string, running: string, isNew: boolean}}
 */
export function marksOf(project, state, summary) {
  const isNew = Object.values(state.unread).some(({ projectId }) => projectId === project.id);
  if (state.stream !== 'live') return { waiting: '', running: '', isNew };
  const isCurrent = project.id === state.projectId;
  // 허락·질문과 카드가 함께 기다리는 주제는 한 번만 센다. 프로젝트를 모르는 카드는 세지 않는다.
  const asked = new Set([
    ...state.pending.map(answerTopic).filter((item) => item.projectId === project.id).map((item) => item.topicId),
    ...state.cardTopicIds.filter((topicId) => state.cardProjects[topicId] === project.id),
  ]).size;
  const tone = STATUS_TONE[project.status];
  // 서버의 요약 상태는 직원 주제의 것이라, 다른 프로젝트에서 답할 대기만 있어도 waiting이다. 대기를 다 알면 쓰지 않는다.
  const isKnown = state.pendingInfo.loaded && !state.pendingInfo.truncated && state.cardTopicIds.every((topicId) => state.cardProjects[topicId]);
  const elsewhere = isKnown ? asked : null;
  return {
    waiting: markText('확인 필요', isCurrent ? summary.waitingCount : elsewhere, asked > 0 || (tone === 'waiting' && !isKnown)),
    running: markText('진행 중', isCurrent ? summary.runningCount : null, tone === 'running'),
    isNew,
  };
}

function markText(label, count, isAny) {
  if (count === null) return isAny ? label : '';
  return count > 0 ? `${label} ${count}` : '';
}
