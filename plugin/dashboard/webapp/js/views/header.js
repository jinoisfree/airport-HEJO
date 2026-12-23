// 위 막대의 제목과 헤더 오른쪽 칸: 이름·연결, 진행 중·확인 필요, 주제·새 주제. 모양과 문구는 맥 LightHeader와 같다.
import { topicSummary } from '../counts.js';
import { h, icon } from '../dom.js';

const BRANCHES = ['phase', 'expired', 'stream', 'head', 'projects', 'projectId', 'topicId', 'topics', 'pending', 'pendingInfo', 'cardTopicIds', 'cardProjects'];

const STREAM = {
  connecting: ['연결 중', 'tone-idle'],
  live: ['연결됨', 'tone-running'],
  reconnecting: ['재연결 중', 'tone-waiting'],
  stopped: ['실시간 끊김', 'tone-waiting'],
};

/** 연결 글과 점 색. 로그인과 접속 문제가 실시간 연결보다 앞선다. */
function connectionOf({ phase, expired, stream }) {
  if (phase === 'boot') return ['연결 중', 'tone-idle'];
  if (phase === 'login' || expired) return ['로그인 필요', 'tone-waiting'];
  if (phase === 'blocked') return ['연결 실패', 'tone-waiting'];
  return STREAM[stream];
}

/** 이름 칸의 글. 헤드 프로젝트에서는 맥과 같고, 맥 라이트 모드에 없는 다른 프로젝트에서는 그 이름이다. */
function identityOf({ phase, expired, head, projects, projectId }) {
  const project = projects.find((item) => item.id === projectId);
  if (projectId !== null && projectId !== head.projectId && project?.kind !== 'head') {
    return { name: project ? project.name : '프로젝트 확인 중', isHead: false };
  }
  let name = '관제실';
  if (phase === 'ready' && !expired) {
    if (head.state === 'loading') name = '헤드 확인 중';
    else if (head.state === 'missing') name = '헤드 미지정';
    else if (head.state === 'error') name = '조회 실패';
    else if (project && project.id === head.projectId) {
      name = project.members.find((member) => member.profile === head.profile)?.display_name || head.profile;
    }
  }
  return { name, isHead: true };
}

/** @param {{bar: HTMLElement, column: HTMLElement}} places #title과 #headcol */
export function mountHeader({ bar, column }, { store, ui }) {
  let last = null;      // 마지막으로 그린 상태
  let opened = null;    // 열린 주제. 다른 기기에서 보관해 목록에서 빠져도 제목을 보인다

  const name = h('span', { class: 'header-name' });
  const dot = h('span', { 'aria-hidden': 'true' });
  const label = h('span');
  const link = h('span', { class: 'header-link', testid: 'stream-state' }, dot, label);
  const identity = h('button', { class: 'box press-row tap header-line', type: 'button', testid: 'header-identity', 'aria-haspopup': 'dialog', on: { click: () => ui.open('project') } },
    name, link);

  const runningValue = h('span');
  const running = h('button', { class: 'box press-row header-count', type: 'button', testid: 'header-running', 'aria-haspopup': 'dialog', on: { click: () => ui.open('running') } },
    h('span', {}, '진행 중'), runningValue);
  const waitingValue = h('span');
  const elsewhereDot = h('span', { class: 'header-elsewhere', testid: 'header-elsewhere', 'aria-hidden': 'true', hidden: true });
  const waiting = h('button', { class: 'box press-row header-count', type: 'button', testid: 'header-waiting', 'aria-haspopup': 'dialog', on: { click: () => ui.open('waiting') } },
    h('span', {}, '확인 필요'), waitingValue, elsewhereDot);

  const title = h('span', { class: 'header-topic', testid: 'topic-title' });
  const topic = h('button', { class: 'box press-row tap header-line', type: 'button', testid: 'topic-open', 'aria-haspopup': 'dialog', on: { click: () => ui.open('topics') } },
    title, icon('chevron-down'));
  const create = h('button', {
    class: 'box press-row tap header-new', type: 'button', testid: 'header-new', 'aria-label': '새 주제', 'aria-haspopup': 'dialog',
    on: { click: () => ui.open('newtopic', { projectId: store.get().projectId }) },
  }, icon('plus'));

  function renderIdentity(state) {
    const { name: text, isHead } = identityOf(state);
    const [connection, tone] = connectionOf(state);
    setText(name, text);
    setText(label, connection);
    dot.className = `header-dot ${tone}`;
    link.dataset.state = state.stream;
    identity.setAttribute('aria-label', `${isHead ? '헤드' : '프로젝트'} 정보 및 연결 상태, ${text}, ${connection}`);
  }

  function renderCount(node, value, count, tone) {
    setText(value, count === null ? '미확인' : String(count));
    value.className = count === null ? 'header-unknown' : `header-value ${tone}`;
    node.setAttribute('aria-label', `${node.firstChild.textContent} 주제, ${value.textContent}`);
  }

  function renderCounts(state) {
    const { runningCount, waitingCount, elsewhere } = topicSummary(state);
    renderCount(running, runningValue, runningCount, 'tone-running');
    renderCount(waiting, waitingValue, waitingCount, 'tone-waiting');
    waiting.classList.toggle('header-alert', waitingCount > 0);
    elsewhereDot.hidden = elsewhere === 0;
    if (elsewhere) waiting.setAttribute('aria-label', `${waiting.getAttribute('aria-label')}, 다른 프로젝트에 ${elsewhere}`);
  }

  function renderTopic(state) {
    const found = state.topics.items.find((item) => item.id === state.topicId);
    if (found) opened = found;
    else if (opened?.id !== state.topicId) opened = null;
    const text = opened ? opened.title || '제목 없음' : '주제 선택';
    setText(title, text);
    topic.setAttribute('aria-label', `주제 선택 및 검색, ${text}`);
  }

  function render() {
    const state = store.get();
    if (last && BRANCHES.every((key) => state[key] === last[key])) return;
    last = state;
    renderIdentity(state);
    renderCounts(state);
    renderTopic(state);
    const isReady = state.phase === 'ready' && state.projectId !== null;
    for (const button of [running, waiting, topic, create]) button.disabled = !isReady;
  }

  bar.replaceChildren(h('h1', { class: 'header-title', testid: 'header-title' }, 'HEJO', h('span', {}, '.'), ' 터미널'));
  column.replaceChildren(h('div', { class: 'header-rows' },
    identity, h('div', { class: 'header-pair' }, running, waiting), h('div', { class: 'header-pair' }, topic, create)));
  render();
  const unsubscribe = store.subscribe(render);
  return () => {
    unsubscribe();
    bar.replaceChildren();
    column.replaceChildren();
  };
}

function setText(node, text) {
  if (node.textContent !== text) node.textContent = text;
}
