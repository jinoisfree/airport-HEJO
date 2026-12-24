// 관제실 칸. 헤드가 일하는 장면과 상태 글을 보인다. 모양과 규칙은 맥 ControlRoomBox의 라이트 모드와 같다.
import { h } from '../dom.js';
import { statusText } from '../office/motion.js';
import { createOfficePlayer } from '../office/player.js';

const BASE = new URL('../../office/', import.meta.url).href;
const SETUP_TEXT = '헤드를 지정하세요';
const BRANCHES = ['phase', 'expired', 'pending', 'secure', 'projects', 'projectId', 'head', 'topics', 'topicId', 'chat', 'sheet', 'confirm', 'artifact'];

const isConnected = ({ phase, expired }) => phase === 'ready' && !expired;

/** 맥 PetSignals와 같다. 연결되지 않았으면 모두 꺼진다. @param {import('../contract.js').State} state */
export function officeSignals(state) {
  const { pending, secure, projects, head, topics, topicId, chat } = state;
  if (!isConnected(state)) return { asked: false, awaitingReply: false, working: false };
  const topic = topics.items.find((item) => item.id === topicId);
  return {
    asked: pending.length > 0 || secure.items.length > 0,
    awaitingReply: chat.items.some((message) => message.state === 'streaming')
      || (chat.items.at(-1)?.author_kind === 'user' && topic?.status === 'BOARDING'),
    // 맥의 프로젝트 목록에는 헤드의 프로젝트가 없다. 그 일은 열린 주제의 답 대기로만 드러난다.
    working: projects.some((project) => project.status === 'BOARDING' && project.id !== head.projectId),
  };
}

/** @param {HTMLElement} root #office */
export function mountOffice(root, { store, now, window }) {
  const { document } = window;
  const canvas = h('canvas', { class: 'office-canvas', testid: 'office-canvas' });
  const status = h('span', {}, statusText.look);
  const setup = h('p', { class: 'office-setup', testid: 'office-setup', hidden: true }, SETUP_TEXT);
  const box = h('div', { class: 'office', role: 'img', testid: 'office', data: { motion: 'look', index: 0 } },
    canvas,
    h('p', { class: 'office-tower', testid: 'office-tower' }, h('span', { class: 'office-code' }, 'TWR'), status),
    setup);
  root.append(box);

  const label = () => {
    box.setAttribute('aria-label', `관제실, ${status.textContent}${setup.hidden ? '' : `. ${SETUP_TEXT}`}`);
  };
  const player = createOfficePlayer({
    canvas, base: BASE, now: () => window.performance.now(), date: now, random: Math.random, seed: Math.floor(Math.random() * 100000),
    onFrame({ motion, index }) {
      box.dataset.index = index;
      if (motion === box.dataset.motion) return;
      box.dataset.motion = motion;
      status.textContent = statusText[motion];
      label();
    },
  });

  let last = null;
  let isStarted = false;

  /** 첫 화면(헤드·주제·대화)을 다 읽은 뒤에 그림을 받기 시작한다. */
  const isFirstScreenRead = ({ head, topics, chat }) => head.state !== 'loading' && !topics.loading && !chat.loading;

  function activate(state) {
    isStarted ||= isConnected(state) && isFirstScreenRead(state);
    player.setActive(isStarted && isConnected(state) && document.visibilityState === 'visible'
      && state.sheet === null && state.confirm === null && state.artifact === null);
  }

  function render(state = store.get()) {
    if (last && BRANCHES.every((name) => state[name] === last[name])) return;
    last = state;
    const { head, projectId } = state;
    player.setSignals(officeSignals(state));
    box.classList.toggle('office-off', !isConnected(state) || head.state !== 'ready');
    box.classList.toggle('office-chosen', projectId !== null && projectId === head.projectId);
    const isSetupHidden = !isConnected(state) || head.state !== 'missing';
    if (setup.hidden !== isSetupHidden) {
      setup.hidden = isSetupHidden;
      label();
    }
    activate(state);
  }

  // 맥의 마우스 자리를 손가락이 대신한다. 스크롤이 시작되면 사파리가 pointercancel을 보낸다.
  const follow = (event) => { if (event.isPrimary) player.setPointer({ x: event.clientX, y: event.clientY }); };
  const release = (event) => { if (event.isPrimary) player.setPointer(null); };
  const refresh = () => activate(store.get());
  const room = root.closest('#room');
  const listeners = [
    [room, 'pointerdown', follow], [room, 'pointermove', follow], [room, 'pointerup', release], [room, 'pointercancel', release],
    [document, 'visibilitychange', refresh],
  ];
  for (const [target, type, fn] of listeners) target.addEventListener(type, fn, { passive: true });

  label();
  render();
  const off = store.subscribe(render);
  return () => {
    off();
    for (const [target, type, fn] of listeners) target.removeEventListener(type, fn);
    player.destroy();
  };
}
