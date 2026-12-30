// 주제의 ⋯ 창(편명, 상태 글자판, 대화 복사, 금고, 고정·이름 바꾸기·보관·삭제)과 거기서 여는 창. 문구는 맥 ChatBoardingPass와 같다.
import { LIMITS, STATUS_TONE, errorText } from '../contract.js';
import { copyConversation, watchCopy } from '../copytext.js';
import { h, icon, setText } from '../dom.js';

/** 맥 FlapCell: 글자가 바뀐 칸만 .08초씩 넘어갔다가 내려앉는다. */
const FLIP_MS = 160;
const FLIP = [
  { offset: 0, transform: 'perspective(16px) rotateX(0deg)', easing: 'ease-in' },
  { offset: .5, transform: 'perspective(16px) rotateX(90deg)' },
  { offset: .5, transform: 'perspective(16px) rotateX(-90deg)', easing: 'ease-out' },
  { offset: 1, transform: 'perspective(16px) rotateX(0deg)' },
];

/** 창의 인자는 모두 `{topicId, from?}`다. from은 창이 닫힌 뒤 초점이 돌아갈 요소다. */
export const sheets = {
  topicmenu: { title: '주제 관리', kind: 'popover', mount: mountMenu },
  rename: { title: '주제 제목 바꾸기', kind: 'sheet', mount: mountRename },
  shield: { title: '금고 및 잠금 요청', kind: 'popover', mount: mountShield },
};

/** 복사는 한 번에 하나다. 창을 다시 열어도 진행 중인지 알 수 있게 여기서 기억한다. */
let isCopying = false;
watchCopy(({ result }) => { isCopying = result === null; });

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
  const rest = topic.secret
    ? 'Hermes에 있는 대화 기록까지 지웁니다. Hermes가 꺼져 있으면 다시 연결될 때 지웁니다. AI 모델 회사에 남는 기록은 지울 수 없습니다.'
    : 'Hermes·Paseo 원본과 작업 폴더는 그대로 남습니다.';
  const agreed = await ui.confirm({
    title: '이 주제를 삭제할까요?',
    body: `${nameLine(topic)}\n\n이 주제의 HEJO 대화와 첨부 파일, 연결된 AI 개발실 작업 기록을 영구 삭제합니다. 삭제 후에는 복구할 수 없습니다.`
      + `\n\n${rest}\n\n고정한 아티팩트는 남아요.`,
    action: '삭제',
    danger: true,
  });
  if (agreed) report(ui, await session.deleteTopic(topic.id));
}

function report(ui, { ok, error }) {
  if (!ok && error) ui.toast(errorText(error), { tone: 'error' });
}

/** 상태를 한 글자씩 넘기는 글자판. 처음 그릴 때는 넘어가지 않는다. */
function createTiles(window) {
  const stillness = window.matchMedia('(prefers-reduced-motion: reduce)');
  const node = h('span', { class: 'chathead-tiles', testid: 'chathead-status', role: 'img' });
  return {
    node,
    show(status) {
      if (node.getAttribute('aria-label') === status) return;
      node.setAttribute('aria-label', status);
      node.dataset.tone = STATUS_TONE[status] ?? 'idle';
      [...status].forEach((letter, index) => {
        const cell = node.children[index];
        if (!cell) return node.append(h('span', { class: 'chathead-cell' }, letter));
        if (cell.textContent === letter) return;
        cell.textContent = letter;
        if (!stillness.matches) cell.animate(FLIP, FLIP_MS);
      });
      while (node.childElementCount > status.length) node.lastElementChild.remove();
    },
  };
}

function mountMenu(body, arg, deps) {
  const { topicId } = arg;
  const { store, session, ui, window } = deps;
  const code = h('span', { class: 'chathead-code', testid: 'chathead-code' });
  const tiles = createTiles(window);
  const info = h('div', { class: 'chathead-info' }, code, tiles.node);

  const item = (name, text, click, props) => h('button', { class: 'chathead-item press-row', type: 'button', on: { click }, ...props }, icon(name), text);
  /** 맥 메뉴처럼 창을 먼저 닫고 묻는다. */
  const ask = (action) => () => {
    const topic = session.topicOf(topicId);
    ui.close();
    if (topic) action(deps, topic);
  };
  const copy = item('copy', '대화 복사', () => {
    copyConversation(deps, topicId); // 결과는 header.js가 알린다.
    ui.close();
  }, { testid: 'chathead-copy' });
  const hub = item('more', '개발실', () => {
    ui.close();
    deps.devHub.open();
  }, { class: 'chathead-item press-row hub-entry' });
  const shield = item('shield-lock', '금고 및 잠금 요청', () => ui.open('shield', arg), { testid: 'chathead-shield' });
  // 다른 기기의 변경이 그려지기 직전에 눌러도 화면에서 고른 동작을 보낸다.
  let shouldPin;
  const pinLabel = h('span');
  const pin = item('pin', pinLabel, ask(async () => {
    report(ui, await session.pinTopic(topicId, shouldPin));
  }), { testid: 'topicmenu-pin' });
  const moveLabel = h('span');
  const move = item('folder', moveLabel, () => {
    const topic = session.topicOf(topicId);
    if (topic) ui.open('movetopics', { projectId: topic.project_id, topicIds: [topicId] });
  }, { testid: 'topicmenu-move' });
  const several = item('check', '여러 개 고르기', () => arg.choose(), { testid: 'topicmenu-choose' });
  const rename = item('pencil', '제목 바꾸기…', () => ui.open('rename', arg), { testid: 'topicmenu-rename' });
  const keep = item('archive', '주제 보관', ask(archive), { testid: 'topicmenu-archive' });
  const erase = item('trash', '주제 삭제…', ask(remove), { testid: 'topicmenu-delete', class: 'chathead-item chathead-erase press-row' });

  function render() {
    const state = store.get();
    const topic = session.topicOf(topicId);
    const isOpen = topicId === state.topicId;
    copy.hidden = !isOpen;
    copy.disabled = isCopying;
    hub.hidden = !isOpen || !deps.devHub?.available(state);
    shield.hidden = !isOpen || state.projectId !== state.head.projectId;
    // 보관된 주제는 삭제만 할 수 있다. 창이 열린 사이 사라진 주제는 아무것도 할 수 없다.
    rename.disabled = !topic || topic.archived;
    pin.disabled = rename.disabled;
    shouldPin = topic?.pin_order == null;
    setText(pinLabel, shouldPin ? '고정' : '고정 해제');
    keep.disabled = rename.disabled;
    // 묶음이 없는 주제(시크릿·고객·금융, 옛 서버)에는 옮기기가 없다.
    const { grouping } = state;
    move.hidden = topic?.group_id === undefined || (grouping?.projectId === topic.project_id && grouping.supported === false);
    move.disabled = rename.disabled;
    const belong = grouping?.projectId === topic?.project_id ? grouping?.groups.find(({ id }) => id === topic?.group_id)?.name : null;
    setText(moveLabel, belong ? `묶음 옮기기 · ${belong}` : '묶음 옮기기');
    several.hidden = !arg.choose;
    erase.disabled = !topic;
    info.hidden = !topic && !code.textContent;
    if (!topic) return;
    setText(code, topic.flight_code);
    tiles.show(topic.status);
  }

  render();
  body.append(info, copy, shield, hub, pin, move, several, rename, keep, erase);
  const offs = [store.subscribe(render), watchCopy(render)];
  return () => { for (const off of offs) off(); };
}

function mountRename(body, { topicId }, { session, ui }) {
  let busy = false;
  let isClosed = false;

  const input = h('input', {
    class: 'chathead-input', type: 'text', testid: 'rename-input', 'aria-label': '주제 제목', placeholder: '주제 제목', autocomplete: 'off', enterkeyhint: 'done',
    value: session.topicOf(topicId)?.title ?? '', on: { input: update },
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
