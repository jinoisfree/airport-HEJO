// 대화 카드 머리: 편명, 상태 글자판, 방패, 대화 복사, 주제 관리. 모양과 문구는 맥 ChatBoardingPass의 라이트 모드와 같다.
import { LIMITS, STATUS_TONE, errorText } from '../contract.js';
import { copyConversation, copyNotice, watchCopy } from '../copytext.js';
import { h, icon } from '../dom.js';
import { dockHeight } from './chat.js';

const BRANCHES = ['topicId', 'projectId', 'topics', 'head'];
const NOTICE_MS = { info: 2000, error: 6000 };
const NOTICE_FADE_MS = 200;
const NOTICE_GAP = 10;

/** 맥 FlapCell: 글자가 바뀐 칸만 .08초씩 넘어갔다가 내려앉는다. */
const FLIP_MS = 160;
const FLIP = [
  { offset: 0, transform: 'perspective(16px) rotateX(0deg)', easing: 'ease-in' },
  { offset: .5, transform: 'perspective(16px) rotateX(90deg)' },
  { offset: .5, transform: 'perspective(16px) rotateX(-90deg)', easing: 'ease-out' },
  { offset: 1, transform: 'perspective(16px) rotateX(0deg)' },
];

/** 마지막으로 보인 열린 주제. 다른 기기에서 보관했거나 알림으로 보관된 주제를 열어 목록에 없어도 머리와 메뉴에는 남긴다. */
let opened = null;

const listed = (state, id) => state.topics.items.find((item) => item.id === id) ?? null;
const topicOf = (state, id) => listed(state, id) ?? (opened?.id === id ? opened : null);

export function mountChatHead(root, deps) {
  const { store, session, ui, window } = deps;
  const stillness = window.matchMedia('(prefers-reduced-motion: reduce)');
  const copyIcon = icon('copy');
  const waitIcon = icon('hourglass');
  let last = null;
  let timer = null;

  const openWith = (name) => () => ui.open(name, { topicId: store.get().topicId });
  const code = h('span', { class: 'chathead-code', testid: 'chathead-code' });
  const tiles = h('span', { class: 'chathead-tiles', testid: 'chathead-status', role: 'img' });
  const shield = h('button', { class: 'chathead-button chathead-shield press tap', type: 'button', testid: 'chathead-shield', 'aria-label': '금고 및 잠금 요청', 'aria-haspopup': 'dialog', on: { click: openWith('shield') } },
    icon('shield-lock'));
  const copy = h('button', { class: 'chathead-button chathead-copy press tap', type: 'button', testid: 'chathead-copy', 'aria-label': '대화 복사', on: { click: () => copyConversation(deps, store.get().topicId) } },
    copyIcon);
  const menu = h('button', { class: 'chathead-button chathead-menu press tap', type: 'button', testid: 'chathead-menu', 'aria-label': '주제 관리', 'aria-haspopup': 'dialog', on: { click: openWith('topicmenu') } },
    icon('more'));
  const row = h('div', { class: 'chathead-row' }, code, tiles, h('span', { class: 'chathead-space' }), shield, copy, menu);
  const live = h('div', { role: 'status' });
  const head = h('div', { class: 'chathead' }, row, live);

  function showStatus(status) {
    if (tiles.getAttribute('aria-label') === status) return;
    tiles.setAttribute('aria-label', status);
    tiles.dataset.tone = STATUS_TONE[status] ?? 'idle';
    [...status].forEach((letter, index) => {
      const cell = tiles.children[index];
      if (!cell) return tiles.append(h('span', { class: 'chathead-cell' }, letter));
      if (cell.textContent === letter) return;
      cell.textContent = letter;
      if (!stillness.matches) cell.animate(FLIP, FLIP_MS);
    });
    while (tiles.childElementCount > status.length) tiles.lastElementChild.remove();
  }

  function clearNotice() {
    clearTimeout(timer);
    live.replaceChildren();
  }

  /** 맥처럼 대화 목록의 아래쪽에, 입력창 위에 띄운다. 목록(#chat)은 이 머리 바로 아래에서 시작한다. */
  function showNotice(text, tone) {
    clearNotice();
    const node = h('p', { class: 'chathead-notice', testid: 'chathead-notice', data: { tone } }, text);
    live.append(node);
    const space = document.getElementById('chat').offsetHeight - dockHeight() - node.offsetHeight - NOTICE_GAP;
    node.style.setProperty('transform', `translateY(${Math.max(0, space)}px)`);
    timer = setTimeout(() => {
      node.dataset.leaving = '';
      timer = setTimeout(clearNotice, NOTICE_FADE_MS);
    }, NOTICE_MS[tone]);
  }

  function onCopy({ topicId, result }) {
    copy.disabled = result === null;
    copy.replaceChildren(result === null ? waitIcon : copyIcon);
    if (result === null) return clearNotice();
    const text = copyNotice(result);
    // 다른 주제로 옮긴 뒤에는 실패만 알린다. 클립보드에 이전 것이 남아 있기 때문이다.
    if (text && (!result.ok || topicId === store.get().topicId)) showNotice(text, result.ok ? 'info' : 'error');
  }

  function render() {
    const state = store.get();
    const isWaiting = state.topicId !== null && !opened; // 목록에 없는 주제는 읽힌 뒤에 알게 된다
    if (last && !isWaiting && BRANCHES.every((key) => state[key] === last[key])) return;
    if (last && last.topicId !== state.topicId) clearNotice();
    last = state;
    opened = topicOf(state, state.topicId) ?? session.currentTopic();
    head.hidden = state.topicId === null;
    // 주제를 읽기 전에도 자리는 남겨 대화가 밀리지 않게 한다.
    row.hidden = opened === null;
    if (!opened) return;
    if (code.textContent !== opened.flight_code) code.textContent = opened.flight_code;
    showStatus(opened.status);
    shield.hidden = state.projectId !== state.head.projectId;
  }

  root.replaceChildren(head);
  render();
  const offs = [store.subscribe(render), watchCopy(onCopy)];
  return () => {
    for (const off of offs) off();
    clearNotice();
    opened = null;
    root.replaceChildren();
  };
}

// ---- 주제 관리 ----

export const sheets = {
  topicmenu: { title: '주제 관리', kind: 'popover', mount: mountMenu },
  rename: { title: '주제 제목 바꾸기', kind: 'sheet', mount: mountRename },
  shield: { title: '금고 및 잠금 요청', kind: 'popover', mount: mountShield },
};

const nameLine = (topic) => `${topic.flight_code} · ${topic.title}`;

async function archive({ session, ui }, topic) {
  const agreed = await ui.confirm({
    title: '이 주제를 보관할까요?',
    body: `${nameLine(topic)}\n\n목록에서 빠지고 대화는 지우지 않아요. 맥 앱 설정의 ‘보관한 주제’에서 복원할 수 있어요.`,
    action: '보관',
  });
  if (agreed) report(ui, await session.archiveTopic(topic.id));
}

async function remove({ session, ui }, topic) {
  const agreed = await ui.confirm({
    title: '이 주제를 삭제할까요?',
    body: `${nameLine(topic)}\n\n이 주제의 HEJO 대화와 첨부 파일, 연결된 AI 개발실 작업 기록을 영구 삭제합니다. 삭제 후에는 복구할 수 없습니다.`
      + '\n\nHermes·Paseo 원본과 작업 폴더는 그대로 남습니다.\n\n고정한 아티팩트는 남아요.',
    action: '삭제',
    danger: true,
  });
  if (agreed) report(ui, await session.deleteTopic(topic.id));
}

function report(ui, { ok, error }) {
  if (!ok && error) ui.toast(errorText(error), { tone: 'error' });
}

function mountMenu(body, { topicId }, deps) {
  const { store, ui } = deps;
  /** 맥 메뉴처럼 창을 먼저 닫고 묻는다. */
  const ask = (action) => () => {
    const topic = topicOf(store.get(), topicId);
    ui.close();
    if (topic) action(deps, topic);
  };
  const rename = h('button', { class: 'chathead-item press-row', type: 'button', testid: 'topicmenu-rename', on: { click: () => ui.open('rename', { topicId }) } },
    icon('pencil'), '제목 바꾸기…');
  const keep = h('button', { class: 'chathead-item press-row', type: 'button', testid: 'topicmenu-archive', on: { click: ask(archive) } },
    icon('archive'), '주제 보관');
  const erase = h('button', { class: 'chathead-item chathead-erase press-row', type: 'button', testid: 'topicmenu-delete', on: { click: ask(remove) } },
    icon('trash'), '주제 삭제…');
  /** 보관된 주제는 삭제만 할 수 있다. 목록에는 보관하지 않은 주제만 있다. */
  const render = () => {
    const isArchived = listed(store.get(), topicId) === null;
    rename.disabled = isArchived;
    keep.disabled = isArchived;
  };
  render();
  body.append(rename, keep, erase);
  return store.subscribe(render);
}

function mountRename(body, { topicId }, { store, session, ui }) {
  let busy = false;
  let isClosed = false;

  const input = h('input', {
    class: 'chathead-input', type: 'text', testid: 'rename-input', 'aria-label': '주제 제목', placeholder: '주제 제목', autocomplete: 'off', enterkeyhint: 'done',
    value: topicOf(store.get(), topicId)?.title ?? '', on: { input: update },
  });
  const count = h('p', { class: 'chathead-count' });
  const failure = h('p', { class: 'chathead-failure error-text', testid: 'rename-error', role: 'alert', hidden: true });
  const save = h('button', { class: 'btn btn-primary press', type: 'submit', testid: 'rename-save' }, '바꾸기');

  function update() {
    const length = [...input.value.trim()].length;
    count.textContent = `${length} / ${LIMITS.topicTitleChars}`;
    count.classList.toggle('error-text', length > LIMITS.topicTitleChars);
    save.disabled = busy || length === 0 || length > LIMITS.topicTitleChars;
    input.readOnly = busy; // 잠그면(disabled) 초점이 빠져 키보드가 닫힌다.
  }

  async function onSubmit(event) {
    event.preventDefault();
    if (save.disabled) return;
    busy = true;
    failure.hidden = true;
    update();
    const { ok, error } = await session.renameTopic(topicId, input.value.trim());
    busy = false;
    if (isClosed) return report(ui, { ok, error });
    if (ok) return ui.close();
    update();
    failure.textContent = errorText(error);
    failure.hidden = !error;
  }

  update();
  body.append(h('form', { class: 'chathead-rename', method: 'post', on: { submit: onSubmit } }, input, count, failure, save));
  input.focus({ preventScroll: true });
  input.select();
  return () => { isClosed = true; };
}

function mountShield(body) {
  body.append(h('div', { class: 'chathead-guide', testid: 'shield-guide' },
    h('p', {}, '금고와 직원의 승인 요청은 맥 앱에서만 열 수 있어요. 맥 앱의 대화 위쪽에서 같은 방패를 눌러 주세요.'),
    h('p', {}, '비밀번호와 카드 정보는 채팅에 쓰지 말고 금고의 보호된 입력란에만 입력하세요.')));
}
