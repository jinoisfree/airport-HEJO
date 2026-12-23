// 지금 프로젝트의 주제 합계. 헤더의 개수와 views/topics.js의 세 목록이 함께 쓴다. 규칙은 맥 LightTopicSummary와 같다.
// 다 읽지 못한 목록에서도 읽은 줄은 보이지만 개수는 확정하지 않는다. 거짓 0은 허락 요청을 놓치게 한다.
import { waitingCount } from './store.js';

/**
 * @typedef {import('./contract.js').State} State
 * @typedef {import('./contract.js').Topic} Topic
 *
 * @typedef {object} TopicSummary
 * @property {Topic[]} topics    지금 프로젝트의 보관되지 않은 주제. 순서는 state.topics.items 그대로(편명이 큰 것부터)
 * @property {Topic[]} running   그중 답을 쓰는 중인 것(BOARDING). 순서는 topics와 같다
 * @property {Topic[]} waiting   그중 내 답을 기다리는 것. 허락·질문(오래된 것부터) 다음에 카드 대기이며 한 주제는 한 번만 나온다.
 *   아직 읽지 못한 주제는 줄이 없으므로 빠지고, 그때 waitingCount는 null이다
 * @property {number|null} runningCount   null이면 아직 확정하지 못했다(화면은 "미확인")
 * @property {number|null} waitingCount   위와 같다
 * @property {number} elsewhere  다른 프로젝트에서 내 답을 기다리는 주제의 수. 열린 대화에서 답할 수 있는 것(맡긴 주제)은 빼며,
 *   이 기준은 store.js의 waitingCount와 같다. 목록이 아니라 개수다
 * @property {{topicId: string, projectId: string|null}[]} cardsElsewhere  elsewhere 가운데 카드 대기만 있는 주제. 순서는 cardTopicIds와 같다.
 *   허락·질문도 있는 주제는 state.pending에서 이미 보이므로 뺀다. 프로젝트를 모르면(null) 지금 목록을 끝까지 읽은 뒤에만 나온다
 */

/** @param {State} state @returns {TopicSummary} */
export function topicSummary({ projectId, topicId, topics: page, pending, pendingInfo, cardTopicIds, cardProjects, stream }) {
  const byId = new Map(page.items.filter((topic) => topic.project_id === projectId && !topic.archived).map((topic) => [topic.id, topic]));
  const topics = [...byId.values()];
  const running = topics.filter((topic) => topic.status === 'BOARDING');

  const asked = new Set(pending.filter((item) => item.project_id === projectId).map((item) => item.topic_id));
  const others = projectId === null ? [] : pending.filter((item) => item.project_id !== projectId);
  const cards = [...new Set(cardTopicIds)].filter((id) => !pending.some((item) => item.topic_id === id))
    .map((id) => ({ topicId: id, projectId: byId.has(id) ? projectId : cardProjects[id] ?? null }));
  const cardsElsewhere = projectId === null ? []
    : cards.filter((card) => (card.projectId === null ? page.complete : card.projectId !== projectId));

  const targets = [...asked, ...cards.filter((card) => card.projectId === projectId).map((card) => card.topicId)];
  const waiting = targets.map((id) => byId.get(id)).filter(Boolean);
  const isCurrent = projectId !== null && page.complete && !page.loading && !page.error && stream === 'live';
  const isPendingKnown = pendingInfo.loaded && !pendingInfo.truncated && targets.length === waiting.length;
  return {
    topics, running, waiting,
    runningCount: isCurrent ? running.length : null,
    waitingCount: isCurrent && isPendingKnown ? waiting.length : null,
    elsewhere: waitingCount({ topicId, pending: others, cardTopicIds: cardsElsewhere.map((card) => card.topicId) }).elsewhere,
    cardsElsewhere,
  };
}
