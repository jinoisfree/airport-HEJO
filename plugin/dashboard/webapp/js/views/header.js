// 대화 위에 뜨는 머리: 관제실 창과 제목 전체를 덮는 단추(서랍), 제목과 새 글의 점, 그 아래의 상태, 확인 N, 통화와 ⋯의 알약.
import { copyNotice, watchCopy } from '../copytext.js';
import { h, icon, setText } from '../dom.js';
import { waitingTopicIds } from '../store.js';

const BRANCHES = ['phase', 'expired', 'stream', 'head', 'projects', 'projectId', 'topicId', 'pending', 'cardTopicIds', 'unread', 'drawer'];

const STREAM = {
  connecting: ['연결 중', 'idle'],
  live: null,
  reconnecting: ['재연결 중', 'waiting'],
  stopped: ['실시간 끊김', 'waiting'],
};
const HEAD = { loading: '헤드 확인 중', missing: '헤드 미지정', error: '조회 실패' };
/** 관제실이 일하는 동작 */
const WORKING = ['work', 'glasses'];
/** 다른 프로젝트의 상태. 말은 관제실의 상태 글과 맥 CenterView를 따른다. 여기에 없으면 쉬는 중이다 */
const STATUS = {
  BOARDING: ['작업 중', 'working'], HOLDING: ['허락 대기', 'waiting'], PAGING: ['질문 대기', 'waiting'], DELAYED: ['오류', 'error'],
};
const RESTING = ['쉬는 중', 'idle'];

/** 연결에 문제가 있을 때의 글과 색. 로그인과 접속 문제가 실시간 연결보다 앞선다. 문제가 없으면 null이다. */
function connectionOf({ phase, expired, stream }) {
  if (phase === 'boot') return ['연결 중', 'idle'];
  if (phase === 'login' || expired) return ['로그인 필요', 'waiting'];
  if (phase === 'blocked') return ['연결 실패', 'waiting'];
  return STREAM[stream];
}

/** 제목 아래의 글: 연결 문제, 헤드의 대화면 관제실의 상태, 다른 프로젝트면 그 이름과 상태 순이다. @returns {{place: string, text: string, tone: string}} */
function statusOf(state, topic, office) {
  const line = ([text, tone], place = '') => ({ place, text, tone });
  const connection = connectionOf(state);
  if (connection) return line(connection);
  const { head, projects, projectId } = state;
  const project = projects.find((item) => item.id === projectId);
  if (projectId !== null && projectId !== head.projectId && project?.kind !== 'head') {
    if (!project) return line(['프로젝트 확인 중', 'idle']);
    return line(STATUS[topic?.status ?? project.status] ?? RESTING, project.name);
  }
  if (HEAD[head.state]) return line([HEAD[head.state], 'idle']);
  return line([office.text, WORKING.includes(office.motion) ? 'working' : 'idle']);
}

/**
 * @param {{bar: HTMLElement, tools: HTMLElement, call: HTMLElement}} places #headbar, #headtools와, 알약에 넣을 #callbutton(voice.js가 채운다)
 * @param {{office: {onStatus: Function}}} parts views/office.js가 돌려준 것
 */
export function mountHeader({ bar, tools, call }, { store, session, ui, window }, { office }) {
  let last = null;      // 마지막으로 그린 상태
  let opened = null;    // 열린 주제. 목록에서 잠깐 빠져도 제목을 남긴다
  let scene = null;     // 관제실의 {text, motion}

  const title = h('span', { class: 'header-title', testid: 'topic-title' });
  const dot = h('span', { class: 'header-dot', 'aria-hidden': 'true', hidden: true });
  const place = h('span', { class: 'header-place' });
  const text = h('span', { class: 'header-text' });
  const status = h('span', { class: 'header-status', testid: 'stream-state' }, place, text);
  const open = h('button', { class: 'header-open', type: 'button', testid: 'header-open', 'aria-haspopup': 'dialog', on: { click: () => ui.openDrawer() } },
    h('span', { class: 'header-line' }, h('span', { class: 'header-name' }, title, dot), status));

  const waiting = h('button', { class: 'header-waiting press tap', type: 'button', testid: 'header-waiting', on: { click: answer } });
  const menu = h('button', {
    class: 'header-button header-menu press tap', type: 'button', testid: 'chathead-menu', 'aria-label': '주제 관리', 'aria-haspopup': 'dialog',
    on: { click: () => ui.open('topicmenu', { topicId: store.get().topicId }) },
  }, icon('more'));

  function answer() {
    const ids = waitingTopicIds(store.get());
    if (ids.length === 1) session.selectTopic(ids[0], { focusPending: true });
    else if (ids.length > 1) ui.open('waiting');
  }

  function renderLine(state) {
    const name = opened ? opened.title || '제목 없음' : '주제 선택';
    const { place: where, text: words, tone } = statusOf(state, opened, scene);
    setText(title, name);
    setText(place, where && `${where} · `);
    place.hidden = !where;
    // 자리가 모자라면 프로젝트 이름과 상태의 끝이 줄고 '시크릿'은 남는다.
    setText(text, opened?.secret ? `시크릿 · ${words}` : words);
    status.dataset.tone = tone;
    status.dataset.state = state.stream;
    // 프로젝트를 모르는 글은 아직 서버에 묻는 중이다. 세지 않는 금융 대화일 수 있어 알 때까지 켜지 않는다.
    dot.hidden = !Object.entries(state.unread).some(([id, { projectId }]) => id !== state.topicId && projectId !== null);
    open.setAttribute('aria-label', `${name}, ${status.textContent}${dot.hidden ? '' : ', 다른 대화에 새 글'}. 대화 목록 열기`);
    open.setAttribute('aria-expanded', String(state.drawer === 'left'));
  }

  function renderWaiting(state) {
    const { length } = waitingTopicIds(state);
    waiting.hidden = length === 0;
    setText(waiting, `확인 ${length}`);
    waiting.setAttribute('aria-label', `확인 ${length}, 내 답을 기다리는 주제`);
    if (length > 1) waiting.setAttribute('aria-haspopup', 'dialog');
    else waiting.removeAttribute('aria-haspopup');
  }

  function render() {
    const state = store.get();
    const { topicId } = state;
    const topic = topicId === null ? null : session.topicOf(topicId) ?? (opened?.id === topicId ? opened : null);
    if (last && topic === opened && BRANCHES.every((key) => state[key] === last[key])) return;
    last = state;
    opened = topic;
    renderLine(state);
    renderWaiting(state);
    menu.hidden = topic === null;
  }

  /** 단추나 `/copy`로 시작한 대화 복사의 결과. 다른 주제로 옮긴 뒤에는 실패만 알린다. 클립보드에 이전 것이 남아 있기 때문이다. */
  function onCopy({ topicId, result }) {
    const notice = result && copyNotice(result);
    if (notice && (!result.ok || topicId === store.get().topicId)) ui.toast(notice, { tone: result.ok ? 'info' : 'error' });
  }

  bar.replaceChildren(h('h1', { class: 'sr-only' }, 'HEJO 터미널'), open);
  tools.replaceChildren(waiting, h('div', { class: 'header-pill' }, call, menu));
  // 제목과 상태는 단추들과 같은 줄에 있다. 통화와 확인 N에 따라 달라지는 폭만큼 비켜선다.
  const sizes = new window.ResizeObserver(() => bar.style.setProperty('--tools', `${tools.offsetWidth}px`));
  sizes.observe(tools);

  const offs = [
    office.onStatus((next) => {
      scene = next;
      if (last) renderLine(last);
    }),
    store.subscribe(render),
    watchCopy(onCopy),
  ];
  render();
  return () => {
    for (const off of offs) off();
    sizes.disconnect();
    bar.replaceChildren();
    tools.replaceChildren(call);
  };
}
