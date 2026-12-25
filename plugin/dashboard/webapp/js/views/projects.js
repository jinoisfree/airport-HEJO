// 프로젝트 창: 맥 라이트 모드의 헤드 정보(이름, Hermes 연결, 실시간 상태)에 프로젝트 목록·알림·로그아웃을 더한다.
import { STATUS_TONE, errorText } from '../contract.js';
import { topicSummary } from '../counts.js';
import { h, icon } from '../dom.js';
import { answerTopic } from '../store.js';

const BRANCHES = ['stream', 'head', 'projects', 'projectId', 'topics', 'pending', 'pendingInfo', 'cardTopicIds', 'cardProjects', 'push', 'user'];

/** 맥 ConnectionStatusText와 LightHeader의 문구: [Hermes 연결, 실시간 갱신] */
const STREAM = {
  connecting: ['Hermes 연결됨', '연결 중'],
  live: ['Hermes 연결됨', '연결됨'],
  reconnecting: ['Hermes 연결됨 · 실시간 다시 연결 중', '재연결 중'],
  stopped: ['실시간 끊김', '실시간 끊김'],
};

export const sheets = {
  project: { title: '프로젝트', kind: 'sheet', mount: mountProjects },
};

function mountProjects(body, _arg, { store, session, ui }) {
  const rows = new Map();
  let last = null;

  const name = h('p', { class: 'projects-head-name' });
  const hermes = h('p');
  const stream = h('p', { testid: 'project-stream', role: 'status' });
  const problem = h('p', { class: 'projects-problem' });
  const reconnect = h('button', { class: 'btn press', type: 'button', testid: 'project-reconnect', on: { click: onReconnect } }, icon('retry'), '다시 연결');
  const list = h('div', { class: 'projects-list', role: 'group', 'aria-label': '프로젝트' });
  const empty = h('p', { class: 'projects-empty' }, '프로젝트가 없어요. 맥 앱에서 먼저 만들어 주세요.');
  const push = h('span', { class: 'projects-value' });
  const user = h('span', { class: 'projects-user', testid: 'project-user' });
  const logout = h('button', { class: 'btn press', type: 'button', testid: 'logout', on: { click: onLogout } }, '로그아웃');

  function onReconnect() {
    session.wake();
    // 이미 연결을 시도하는 중이면 상태가 그대로라 누른 것이 보이지 않는다.
    ui.toast('다시 연결하고 있어요.');
  }

  /** 알림 등록을 푸는 동안(최대 3초) 창이 남으므로 두 번 누르지 못하게 한다. 끝나면 로그인 화면으로 바뀐다. */
  function onLogout() {
    logout.disabled = true;
    logout.textContent = '로그아웃 중…';
    session.logout();
  }

  function createRow(id) {
    const label = h('span', { class: 'projects-name' });
    const badge = h('span', { class: 'projects-badge' }, '헤드 기본');
    const waiting = h('span', { class: 'projects-waiting' });
    const running = h('span', { class: 'projects-running' });
    const check = h('span', { class: 'projects-check' }, icon('check'));
    const select = () => {
      session.selectProject(id);
      ui.close();
    };
    const node = h('button', { class: 'projects-row press-row', type: 'button', testid: 'project-item', data: { projectId: id }, on: { click: select } },
      h('span', { class: 'projects-main' }, h('span', { class: 'projects-line' }, label, badge), h('span', { class: 'projects-marks' }, waiting, running)), check);
    return {
      node,
      update(project, state, summary) {
        const isCurrent = id === state.projectId;
        const marks = marksOf(project, state, summary);
        setText(label, project.name);
        setText(waiting, marks.waiting);
        setText(running, marks.running);
        badge.hidden = id !== state.head.projectId;
        check.hidden = !isCurrent;
        if (isCurrent) node.setAttribute('aria-current', 'true');
        else node.removeAttribute('aria-current');
      },
    };
  }

  function renderList(state) {
    const summary = topicSummary(state);
    const nodes = state.projects.map((project) => {
      if (!rows.has(project.id)) rows.set(project.id, createRow(project.id));
      const row = rows.get(project.id);
      row.update(project, state, summary);
      return row.node;
    });
    // 누르는 도중 상태가 바뀌어도 줄을 다시 넣지 않아야 누름과 초점이 남는다.
    if (nodes.length !== list.childElementCount || nodes.some((node, index) => node !== list.children[index])) list.replaceChildren(...nodes);
    list.hidden = nodes.length === 0;
    empty.hidden = !list.hidden;
  }

  function render() {
    const state = store.get();
    if (last && BRANCHES.every((key) => last[key] === state[key])) return;
    last = state;
    const [connection, live] = STREAM[state.stream];
    setText(name, headName(state));
    setText(hermes, connection);
    setText(stream, `실시간 갱신 · ${live}`);
    setText(problem, headProblem(state.head));
    reconnect.hidden = state.stream !== 'reconnecting' && state.stream !== 'stopped';
    renderList(state);
    setText(push, pushWord(state.push));
    setText(user, state.user ? state.user.display_name || state.user.user_id : '');
  }

  body.append(
    h('section', { class: 'projects-head', 'aria-label': '헤드 정보 및 연결 상태' }, h('div', { class: 'projects-info' }, name, hermes, stream, problem), reconnect),
    list, empty,
    h('div', { class: 'projects-foot' },
      h('button', { class: 'projects-row press-row', type: 'button', testid: 'project-notify', on: { click: () => ui.open('notify') } },
        icon('bell'), h('span', { class: 'projects-main' }, '알림'), push, icon('chevron-right')),
      h('div', { class: 'projects-account' }, icon('user'), user, logout)));
  render();
  // 읽지 못한 헤드는 창을 열 때 다시 읽는다.
  if (last.head.state === 'error') session.refreshHead();
  return store.subscribe(render);
}

function headName({ head, projects }) {
  if (head.state === 'missing') return '헤드 미지정';
  if (head.state === 'error') return '조회 실패';
  if (!head.profile) return '헤드 확인 중';
  const members = projects.find((project) => project.id === head.projectId)?.members ?? [];
  return members.find((member) => member.profile === head.profile)?.display_name || head.profile;
}

function headProblem({ state }) {
  if (state === 'missing') return errorText({ code: 'head_not_assigned' });
  return state === 'error' ? '헤드를 확인하지 못했어요. 이 창을 다시 열면 다시 읽어요.' : '';
}

/**
 * 프로젝트 하나의 '확인 필요'와 '진행 중'. 개수를 모르면(null) 하나 이상인 것이 확실할 때 이름만 보인다.
 * 다른 프로젝트의 주제 목록은 읽지 않으므로 진행 중은 서버의 요약 상태로만 안다.
 */
export function marksOf(project, state, summary) {
  if (state.stream !== 'live') return { waiting: '', running: '' };
  const isCurrent = project.id === state.projectId;
  // 허락·질문과 카드가 함께 기다리는 주제는 한 번만 센다. 프로젝트를 모르는 카드는 세지 않는다.
  const asked = new Set([
    ...state.pending.map(answerTopic).filter((item) => item.projectId === project.id).map((item) => item.topicId),
    ...state.cardTopicIds.filter((topicId) => state.cardProjects[topicId] === project.id),
  ]).size;
  const tone = STATUS_TONE[project.status];
  const elsewhere = asked && !state.pendingInfo.truncated ? asked : null;
  // 서버의 요약 상태는 직원 주제의 것이라, 다른 프로젝트에서 답할 대기만 있어도 waiting이다. 대기를 다 알면 쓰지 않는다.
  const isKnown = state.pendingInfo.loaded && !state.pendingInfo.truncated && state.cardTopicIds.every((topicId) => state.cardProjects[topicId]);
  return {
    waiting: markText('확인 필요', isCurrent ? summary.waitingCount : elsewhere, asked > 0 || (tone === 'waiting' && !isKnown)),
    running: markText('진행 중', isCurrent ? summary.runningCount : null, tone === 'running'),
  };
}

function markText(label, count, isAny) {
  if (count === null) return isAny ? label : '';
  return count > 0 ? `${label} ${count}` : '';
}

function pushWord({ supported, installed, available, permission, enabled }) {
  if (available === false || (installed && !supported)) return '사용 불가';
  if (enabled) return '켜짐';
  return permission === 'denied' ? '거부됨' : '꺼짐';
}

function setText(node, text) {
  if (node.textContent !== text) node.textContent = text;
}
