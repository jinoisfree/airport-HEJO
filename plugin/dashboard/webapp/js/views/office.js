// 화면 맨 위의 관제실 그림. 헤드가 일하는 장면을 그리고 상태 글은 제목 줄에 알린다. 규칙은 맥 ControlRoomBox와 같다.
import { h } from '../dom.js';
import { statusText } from '../office/motion.js';
import { createOfficePlayer } from '../office/player.js';

const BASE = new URL('../../office/', import.meta.url).href;
const SETUP_TEXT = '헤드를 지정하세요';
const BRANCHES = ['phase', 'expired', 'pending', 'secure', 'projects', 'head', 'topics', 'topicId', 'chat', 'sheet', 'confirm', 'artifact'];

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

/**
 * @param {HTMLElement} root #office
 * @returns {{onStatus: (fn: (status: {text: string, motion: string}) => void) => () => void, destroy: () => void}}
 *   onStatus는 바로 한 번, 그 뒤 동작이 바뀔 때마다 부른다
 */
export function mountOffice(root, { store, now, window }) {
  const { document } = window;
  const listeners = new Set();
  let status = { text: statusText.look, motion: 'look' };

  const canvas = h('canvas', { class: 'office-canvas', testid: 'office-canvas' });
  const setup = h('p', { class: 'office-setup', testid: 'office-setup', hidden: true }, SETUP_TEXT);
  const box = h('div', { class: 'office office-off', role: 'img', testid: 'office', data: { motion: status.motion, index: 0 } }, canvas, setup);
  root.append(box);

  const label = () => box.setAttribute('aria-label', `관제실, ${status.text}${setup.hidden ? '' : `. ${SETUP_TEXT}`}`);

  const player = createOfficePlayer({
    canvas, base: BASE, now: () => window.performance.now(), date: now, random: Math.random, seed: Math.floor(Math.random() * 100000),
    onFrame({ motion, index }) {
      box.dataset.index = index;
      if (motion === status.motion) return;
      box.dataset.motion = motion;
      status = { motion, text: statusText[motion] };
      label();
      for (const fn of [...listeners]) fn(status);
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
    const { head } = state;
    player.setSignals(officeSignals(state));
    box.classList.toggle('office-off', !isConnected(state) || head.state !== 'ready');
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
  const bindings = [
    [room, 'pointerdown', follow], [room, 'pointermove', follow], [room, 'pointerup', release], [room, 'pointercancel', release],
    [document, 'visibilitychange', refresh],
  ];
  for (const [target, type, fn] of bindings) target.addEventListener(type, fn, { passive: true });

  label();
  render();
  const off = store.subscribe(render);
  return {
    onStatus(fn) {
      listeners.add(fn);
      fn(status);
      return () => { listeners.delete(fn); };
    },
    destroy() {
      off();
      for (const [target, type, fn] of bindings) target.removeEventListener(type, fn);
      player.destroy();
      listeners.clear();
    },
  };
}
