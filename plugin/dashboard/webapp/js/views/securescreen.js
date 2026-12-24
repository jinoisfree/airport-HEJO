// 브라우저 조작 창(맥 BrowserHelpPreview). 그림은 canvas에만 그린다. 보내는 차례와 실패의 판단은 securescreen.js가 한다.
import { h, icon } from '../dom.js';
import { placeOf, pointIn } from '../securescreen.js';

const DRAG_PX = 10;
const SCROLL_MAX = 800;
const ARM_MS = 400;                  // 화면을 누르던 손가락이 갑자기 나타난 승인 버튼을 누르지 않게 한다
const CANVAS_PIXELS = 4096 * 4096;   // 아이폰 사파리는 이보다 큰 canvas를 비워 둔다
const PRIVACY = '조작 중에는 AI 작업이 기다립니다. AI가 화면을 볼 수 있습니다. HEJO는 입력값과 인증 화면을 대화에 저장하지 않습니다.';

const STATUS = {
  connecting: '연결 중', waiting: '연결 중', preview: '입력 준비 중', confirm: '주소 확인 필요', live: '사용자 조작 중', ended: '연결 끊김',
};

const KEYS = [
  ['Escape', 'Esc', 'Esc'], ['ArrowUp', '↑', '위쪽 화살표'], ['Tab', 'Tab', 'Tab'], ['Delete', 'Del', '뒤 글자 지우기'],
  ['Backspace', null, '앞 글자 지우기'], ['ArrowLeft', '←', '왼쪽 화살표'], ['ArrowDown', '↓', '아래쪽 화살표'],
  ['ArrowRight', '→', '오른쪽 화살표'], ['Enter', 'Enter', 'Enter'],
];

const labelOf = ({ id }, { store }) => store.get().secure.items.find((item) => item.id === id)?.label || '브라우저 조작';

function mount(body, arg, deps) {
  const { store, ui, screen } = deps;
  const { id } = arg;
  let shown;                // 마지막으로 그린 상태
  let size = null;          // 보이는 그림의 크기
  let drag = null;          // 화면을 끄는 손가락
  let isShifted = false;    // 끈 만큼 그림을 옮겨 두고 새 화면을 기다린다
  let hasDragged = false;   // 끌기를 끝낸 손가락의 click은 누름이 아니다
  let isFinishing = false;
  let isArmed = false;
  let armTimer = null;
  let isComposing = false;
  let hasLeftover = false;  // 조합 중에 보냈다. 늦게 확정된 글자가 다음 글에 들어오면 버린다

  const statusText = h('span');
  const origin = h('span', { class: 'securescreen-origin', testid: 'screen-origin' });
  const canvas = h('canvas', { class: 'securescreen-canvas', testid: 'screen-canvas', role: 'img', 'aria-label': '조작할 브라우저 화면', hidden: true });
  const loading = h('div', { class: 'securescreen-message', role: 'status' }, h('span', { class: 'securescreen-spinner' }), '작업 중인 탭을 확인하고 있습니다');
  const confirmOrigin = h('strong', { class: 'securescreen-address' });
  const approveButton = h('button', { class: 'btn btn-primary press', type: 'button', testid: 'screen-approve', on: { click: () => screen.approve() } }, '이 주소에서 계속');
  const confirm = h('div', { class: 'securescreen-message', role: 'alert' }, h('p', {}, '사이트 주소가 바뀌었습니다. 주소를 확인하세요.'), confirmOrigin, approveButton);
  const ended = h('p', { class: 'securescreen-message' }, '화면 조작을 멈췄습니다.');
  const error = h('p', { class: 'securescreen-error', testid: 'screen-error', role: 'alert', hidden: true });
  const stage = h('div', { class: 'securescreen-stage' }, canvas, loading, confirm, ended, h('div', { class: 'securescreen-busy' }), error);

  const field = h('input', {
    class: 'securescreen-text', testid: 'screen-text', type: 'text', maxlength: 64, placeholder: '입력칸을 누른 뒤 글자 보내기', 'aria-label': '화면에 보낼 글자',
    autocomplete: 'one-time-code', autocapitalize: 'off', autocorrect: 'off', spellcheck: 'false', enterkeyhint: 'send',
  });
  const sendButton = h('button', { class: 'btn btn-primary press', type: 'submit', testid: 'screen-send' }, '보내기');
  const form = h('form', { class: 'securescreen-form' }, field, sendButton);
  const keys = KEYS.map(([key, label, name]) => h('button', {
    class: 'securescreen-key press', type: 'button', testid: 'screen-key', data: { key }, 'aria-label': name, on: { click: () => screen.key(key) },
  }, label ?? icon('backspace')));
  const hint = h('p', { class: 'securescreen-hint' }, '직접 처리한 뒤 권한을 넘겨주세요.');
  const doneButton = h('button', { class: 'securescreen-done press tap', type: 'button', testid: 'screen-done', on: { click: finish } }, icon('arrow-right'), 'AI에게 권한 넘기기');

  const root = h('div', { class: 'securescreen', testid: 'screen-view', data: { state: 'connecting' } },
    h('div', { class: 'securescreen-head' }, icon('airplane'), h('h2', { class: 'securescreen-label' }, labelOf(arg, deps)),
      h('span', { class: 'securescreen-status', role: 'status' }, statusText),
      h('button', { class: 'securescreen-close press tap', type: 'button', testid: 'screen-close', 'aria-label': '작게 보기', on: { click: () => ui.close() } }, icon('collapse'))),
    h('div', { class: 'securescreen-site' }, icon('globe'), origin, h('span', { class: 'securescreen-wait' }, 'AI 대기 중')),
    stage, form,
    h('div', { class: 'securescreen-keys', role: 'group', 'aria-label': '화면에 보낼 키' }, keys),
    h('div', { class: 'securescreen-actions' }, hint, doneButton),
    h('p', { class: 'securescreen-note' }, PRIVACY));

  // ---- 그림 ----

  function draw(image) {
    size = image && { width: image.width, height: image.height };
    const scale = image ? Math.min(1, Math.sqrt(CANVAS_PIXELS / (image.width * image.height))) : 0;
    const width = image ? Math.floor(image.width * scale) : 0;
    const height = image ? Math.floor(image.height * scale) : 0;
    // 크기를 다시 정하면 그림이 지워진다. 같은 크기면 덮어 그려 깜박이지 않게 한다.
    if (canvas.width !== width || canvas.height !== height) Object.assign(canvas, { width, height });
    canvas.hidden = !image;
    if (image) canvas.getContext('2d').drawImage(image.bitmap, 0, 0, width, height);
    if (isShifted && (!drag || drag.isBlind)) shift(0);
  }

  function shift(px) {
    isShifted = px !== 0;
    if (isShifted) canvas.style.setProperty('transform', `translateY(${px}px)`);
    else canvas.style.removeProperty('transform');
  }

  /** 끈 것이 반영됐거나 보내지 않았으면 제자리로 돌린다. */
  function settle() {
    if (isShifted && !drag && !store.get().secureScreen?.sending) shift(0);
  }

  function mark(x, y) {
    const dot = h('span', { class: 'securescreen-dot', on: { animationend: () => dot.remove() } });
    dot.style.setProperty('left', `${x}px`);
    dot.style.setProperty('top', `${y}px`);
    stage.append(dot);
  }

  // ---- 손가락 ----

  const isLive = () => store.get().secureScreen?.state === 'live' && size !== null;

  canvas.addEventListener('pointerdown', (event) => {
    hasDragged = false;
    if (drag) { // 두 번째 손가락은 확대다. 확대는 사파리가 한다.
      drag = null;
      hasDragged = true;
      return shift(0);
    }
    if (event.button !== 0 || !isLive()) return undefined;
    const box = canvas.getBoundingClientRect();
    drag = {
      id: event.pointerId, x: event.clientX, y: event.clientY, isMoved: false, dy: 0,
      point: pointIn({ x: event.clientX - box.left, y: event.clientY - box.top }, size, box),
      scale: size.width / placeOf(size, box).width, // 보이는 1px이 서버 화면의 몇 픽셀인가
      isBlind: isShifted,                           // 앞의 끌기가 아직 반영되지 않았다. 보내기만 한다
    };
    return canvas.setPointerCapture(event.pointerId);
  });
  canvas.addEventListener('pointermove', (event) => {
    if (event.pointerId !== drag?.id) return;
    const dy = event.clientY - drag.y;
    if (!drag.isMoved && Math.hypot(event.clientX - drag.x, dy) < DRAG_PX) return;
    drag.isMoved = true;
    const limit = SCROLL_MAX / drag.scale;
    drag.dy = Math.max(-limit, Math.min(limit, dy));
    if (!drag.isBlind) shift(drag.dy);
  });
  canvas.addEventListener('pointerup', (event) => {
    if (event.pointerId !== drag?.id) return;
    const { point, scale, dy, isMoved } = drag;
    drag = null;
    hasDragged = isMoved;
    // 손가락을 위로 올리면 화면은 아래로 내려간다.
    if (isMoved && point) screen.scroll(point.x, point.y, -dy * scale);
    settle();
  });
  canvas.addEventListener('pointercancel', (event) => {
    if (event.pointerId !== drag?.id) return;
    drag = null;
    settle();
  });
  canvas.addEventListener('click', (event) => {
    if (hasDragged || !isLive()) {
      hasDragged = false;
      return;
    }
    const box = canvas.getBoundingClientRect();
    const point = pointIn({ x: event.clientX - box.left, y: event.clientY - box.top }, size, box);
    if (point && screen.tap(point.x, point.y)) mark(event.clientX - box.left, event.clientY - box.top);
  });

  // ---- 글자 ----

  /** 입력칸의 글자를 꺼내고 바로 비운다. 조합 중이면 먼저 확정한다. */
  function take() {
    if (isComposing) {
      field.blur();
      field.focus({ preventScroll: true });
      isComposing = false;
      hasLeftover = true;
    }
    const { value } = field;
    field.value = '';
    return value;
  }

  form.addEventListener('submit', (event) => {
    event.preventDefault();
    if (isLive() && field.value) screen.text(take());
    renderSend();
  });
  field.addEventListener('compositionstart', () => { isComposing = true; hasLeftover = false; });
  field.addEventListener('compositionend', () => { isComposing = false; });
  field.addEventListener('input', (event) => {
    if (hasLeftover && /composition/i.test(event.inputType || '')) field.value = '';
    hasLeftover = false;
    renderSend();
  });
  // 버튼을 눌러도 초점이 입력칸에 남아 키보드가 닫히지 않는다.
  for (const button of [sendButton, ...keys]) button.addEventListener('mousedown', (event) => event.preventDefault());

  async function finish() {
    isFinishing = true;
    render();
    const { ok } = await screen.done(id);
    isFinishing = false;
    if (!ok) return render();
    const { sheet } = store.get();
    if (sheet?.name === 'securescreen' && sheet.arg.id === id) ui.close();
    return ui.toast('AI에게 권한을 넘겼습니다. 같은 탭에서 결과를 확인합니다.');
  }

  // ---- 그리기 ----

  function renderSend() {
    sendButton.disabled = !isLive() || isFinishing || !field.value;
  }

  function arm(isConfirm) {
    clearTimeout(armTimer);
    isArmed = false;
    if (isConfirm) armTimer = setTimeout(() => { isArmed = true; render(); }, ARM_MS);
  }

  function render() {
    const view = store.get().secureScreen;
    if (view?.id !== id) return;
    const { state } = view;
    const isConfirm = state === 'confirm';
    if (state !== shown?.state || view.origin !== shown?.origin) arm(isConfirm);
    if (view !== shown) {
      root.dataset.state = state;
      root.toggleAttribute('data-sending', view.sending);
      statusText.textContent = state === 'connecting' && view.error ? '화면 확인 중' : STATUS[state];
      origin.textContent = view.origin ?? '브라우저';
      confirmOrigin.textContent = isConfirm ? view.origin : '';
      confirm.hidden = !isConfirm;
      loading.hidden = isConfirm || state === 'ended' || size !== null;
      ended.hidden = state !== 'ended';
      error.hidden = !view.error;
      if (error.textContent !== (view.error ?? '')) error.textContent = view.error ?? '';
      settle();
      shown = view;
    }
    const isLocked = state !== 'live' || isFinishing;
    for (const key of keys) key.disabled = isLocked;
    doneButton.disabled = isLocked;
    approveButton.disabled = !isArmed || view.sending;
    renderSend();
  }

  body.append(root);
  const offs = [screen.onFrame(draw), store.subscribe(render)];
  screen.open(id);
  render();

  return () => {
    clearTimeout(armTimer);
    for (const off of offs) off();
    draw(null);
    field.value = '';
    const view = store.get().secureScreen;
    const isLeft = view?.id === id && view.state !== 'ended';
    screen.close();
    if (isLeft) ui.toast('15초 안에 다시 열지 않으면 이 화면 요청이 끝납니다.');
  };
}

/** @type {Object<string, import('./sheet.js').SheetSpec>} */
export const sheets = {
  securescreen: { title: labelOf, kind: 'full', head: false, mount },
};
