// 아래 창·작은 창·전체 화면 창(한 번에 하나)과 확인 창. 내용은 각 화면 모듈의 `sheets`가 그린다.
import { append, h, icon } from '../dom.js';

const CLOSE_MS = 220;
const DRAG_CLOSE_PX = 96;
const FLICK_PX_PER_MS = 0.5;
const POPOVER_WIDTH = 320;
const EDGE = 12;
const FOCUSABLE = 'button:not(:disabled), input:not(:disabled), textarea:not(:disabled), select:not(:disabled), a[href], [tabindex="0"]';

/**
 * @typedef {{title?: string | ((arg: any, deps: object) => string), kind: 'sheet'|'popover'|'full', head?: boolean,
 *   mount: (body: HTMLElement, arg: any, deps: object) => (() => void) | void, canClose?: (deps: object, arg: any) => boolean, onBlocked?: (deps: object, arg: any) => void}} SheetSpec
 *   canClose가 거짓일 때 사용자가 닫으려 하면 onBlocked를 부른다. 없으면 처리 중이라고 알린다.
 *   head가 false면 머리(제목, 닫기)를 그리지 않는다. 그때는 mount가 닫는 버튼을 스스로 둔다.
 *   mount가 돌려준 함수는 듣기와 타이머만 끊는다. DOM은 닫히는 움직임이 끝난 뒤 여기서 치운다.
 * @param {HTMLElement} root #sheet
 * @param {object} deps
 * @param {Object<string, SheetSpec>} sheets
 *   여는 쪽이 arg.from에 요소를 주면 누른 버튼 대신 그것을 연 버튼으로 본다(길게 누르기는 click이 없다)
 * @param {{confirmRoot: HTMLElement, app: HTMLElement, room: HTMLElement, drawer: HTMLElement}} places
 */
export function mountSheet(root, deps, sheets, { confirmRoot, app, room, drawer }) {
  const { store, ui } = deps;
  let shown = null;     // {state, spec, node, panel, cleanup}
  let asked = null;     // {id, node}
  let opener = null;    // 창을 연 버튼. 대화 화면이나 서랍 안에 있다
  let pressed = null;   // 마지막으로 누른 버튼. 사파리는 누른 버튼에 초점을 주지 않는다
  let beforeConfirm = null;

  const canClose = () => !shown || (shown.spec.canClose?.(deps, shown.state.arg) ?? true);
  ui.setGuard(canClose);

  function requestClose() {
    if (canClose()) ui.close();
    else if (shown.spec.onBlocked) shown.spec.onBlocked(deps, shown.state.arg);
    else ui.toast('아직 처리 중이에요. 끝나면 닫을 수 있어요.');
  }

  const remember = (event) => { pressed = event.target.closest?.('button, textarea') ?? null; };
  const grounds = [room, drawer];
  for (const ground of grounds) ground.addEventListener('click', remember, true);
  // 작은 창의 자리는 열 때 정한다. 돌리면 화면 밖에 남으므로 닫는다.
  const turned = () => { if (shown?.spec.kind === 'popover') ui.close(); };
  window.addEventListener('orientationchange', turned);

  function currentOpener() {
    const active = grounds.some((ground) => ground.contains(document.activeElement)) ? document.activeElement : null;
    return pressed?.isConnected ? pressed : active;
  }

  function returnFocus() {
    let target = opener;
    opener = null;
    // 다시 그려져 사라진 버튼이면 같은 이름의 버튼으로 돌아간다.
    if (target && !target.isConnected && target.dataset.testid) target = app.querySelector(`[data-testid="${target.dataset.testid}"]`);
    if (target?.isConnected) target.focus({ preventScroll: true });
  }

  function open(state) {
    const spec = sheets[state.name];
    if (!spec) throw new Error(`sheet: ${state.name} 창이 없다`);
    const title = typeof spec.title === 'function' ? spec.title(state.arg, deps) : spec.title;
    const body = h('div', { class: 'sheet-body' });
    const head = spec.head === false ? null : h('div', { class: 'sheet-head' },
      spec.kind === 'sheet' && h('span', { class: 'sheet-grip', testid: 'sheet-grip', 'aria-hidden': 'true' }),
      h('h2', { class: 'sheet-title' }, title),
      h('button', { class: 'sheet-close press tap', type: 'button', testid: 'sheet-close', 'aria-label': '닫기', on: { click: requestClose } }, icon('close')));
    const panel = h('section', {
      class: 'sheet-panel', testid: 'sheet', data: { name: state.name, kind: spec.kind }, role: 'dialog', 'aria-modal': 'true',
      'aria-label': title || null, tabindex: '-1',
    }, head, body);
    const shade = h('div', { class: 'sheet-shade', on: { click: requestClose } });
    const node = h('div', { class: 'sheet-layer', data: { kind: spec.kind }, on: { keydown } }, shade, panel);
    if (spec.kind === 'popover') place(panel);
    if (head && spec.kind === 'sheet') bindDrag(head, panel, shade);
    root.append(node);
    shown = { state, spec, node, panel, cleanup: null };
    shown.cleanup = spec.mount(body, state.arg, deps) || null;
    if (!panel.contains(document.activeElement)) panel.focus({ preventScroll: true });
  }

  function dismiss(animated) {
    const { node, panel, cleanup } = shown;
    shown = null;
    cleanup?.();
    if (!animated) return node.remove();
    node.inert = true;
    node.dataset.closing = '';
    panel.style.removeProperty('transform');
    setTimeout(() => node.remove(), CLOSE_MS);
  }

  /** 작은 창은 연 버튼 옆에 둔다. 버튼을 모르면 아래쪽에 둔다. */
  function place(panel) {
    const box = app.getBoundingClientRect();
    const { paddingLeft, paddingRight } = getComputedStyle(room); // 노치 옆 여백
    const least = EDGE + parseFloat(paddingLeft);
    const most = box.width - EDGE - parseFloat(paddingRight);
    const width = Math.min(POPOVER_WIDTH, most - least);
    panel.style.setProperty('width', `${width}px`);
    const anchor = opener?.isConnected ? opener.getBoundingClientRect() : null;
    const left = anchor ? Math.max(least, Math.min(anchor.left - box.left, most - width)) : (box.width - width) / 2;
    panel.style.setProperty('left', `${left}px`);
    if (anchor?.height && anchor.top + anchor.height / 2 < box.top + box.height / 2) {
      const top = anchor.bottom - box.top + 8;
      panel.style.setProperty('top', `${top}px`);
      panel.style.setProperty('max-height', `calc(100% - ${top}px - ${EDGE}px - var(--safe-bottom))`);
    } else {
      const bottom = anchor?.height ? box.bottom - anchor.top + 8 : EDGE;
      panel.style.setProperty('bottom', anchor?.height ? `${bottom}px` : `calc(${EDGE}px + var(--safe-bottom))`);
      panel.style.setProperty('max-height', `calc(100% - ${bottom}px - ${EDGE}px - var(--safe-top))`);
    }
  }

  /** 머리를 잡고 끌면 손가락을 따라 내려가고, 놓으면 닫히거나 돌아온다. */
  function bindDrag(head, panel, shade) {
    let drag = null;
    const move = (event) => {
      if (event.pointerId !== drag?.id) return;
      const y = Math.max(0, event.clientY - drag.startY);
      const elapsed = event.timeStamp - drag.time;
      if (elapsed > 0) drag.speed = (y - drag.y) / elapsed;
      Object.assign(drag, { y, time: event.timeStamp });
      panel.style.setProperty('transform', `translateY(${y}px)`);
      shade.style.setProperty('opacity', String(Math.max(0, 1 - y / panel.offsetHeight)));
    };
    const end = (event) => {
      if (event.pointerId !== drag?.id) return;
      const { y, speed, time } = drag;
      drag = null;
      delete panel.dataset.dragging;
      const isFlick = speed > FLICK_PX_PER_MS && event.timeStamp - time < 80;
      const isClosing = y > DRAG_CLOSE_PX || (isFlick && y > 8);
      if (event.type === 'pointerup' && isClosing && canClose()) return ui.close();
      panel.style.removeProperty('transform');
      shade.style.removeProperty('opacity');
      if (event.type === 'pointerup' && isClosing) requestClose();
    };
    head.addEventListener('pointerdown', (event) => {
      if (drag || event.button !== 0 || event.target.closest('button')) return;
      drag = { id: event.pointerId, startY: event.clientY, y: 0, time: event.timeStamp, speed: 0 };
      panel.dataset.dragging = '';
      panel.style.setProperty('animation', 'none'); // 되돌리면 들어오는 움직임이 처음부터 다시 돈다
      head.setPointerCapture(event.pointerId);
    });
    head.addEventListener('pointermove', move);
    head.addEventListener('pointerup', end);
    head.addEventListener('pointercancel', end);
  }

  function keydown(event) {
    if (event.isComposing || event.defaultPrevented) return;
    if (event.key === 'Escape') {
      event.preventDefault();
      if (asked) ui.answer(false);
      else requestClose();
    } else if (event.key === 'Tab') trap(event);
  }

  function trap(event) {
    const items = [...event.currentTarget.querySelectorAll(FOCUSABLE)].filter((item) => item.getClientRects().length > 0);
    if (!items.length) return event.preventDefault();
    const last = items[items.length - 1];
    const active = document.activeElement;
    const isOutside = !items.includes(active);
    if (event.shiftKey ? active === items[0] || isOutside : active === last) {
      event.preventDefault();
      (event.shiftKey ? last : items[0]).focus();
    }
  }

  function openConfirm({ id, title, body, action, danger }) {
    beforeConfirm = document.activeElement;
    const cancel = h('button', { class: 'btn', type: 'button', testid: 'confirm-cancel', on: { click: () => ui.answer(false) } }, '취소');
    const node = h('div', { class: 'confirm-layer', on: { keydown } },
      h('div', { class: 'sheet-shade', on: { click: () => ui.answer(false) } }),
      append(h('section', { class: 'confirm-panel', testid: 'confirm', role: 'alertdialog', 'aria-modal': 'true', 'aria-labelledby': 'confirm-title', 'aria-describedby': body ? 'confirm-body' : null }), [
        h('h2', { id: 'confirm-title' }, title),
        body && h('p', { id: 'confirm-body' }, body),
        h('div', { class: 'confirm-actions' }, cancel,
          h('button', { class: `btn ${danger ? 'btn-danger' : 'btn-primary'}`, type: 'button', testid: 'confirm-ok', on: { click: () => ui.answer(true) } }, action)),
      ]));
    confirmRoot.replaceChildren(node);
    asked = { id, node };
    cancel.focus({ preventScroll: true });
  }

  function closeConfirm() {
    asked.node.remove();
    asked = null;
    if (beforeConfirm?.isConnected) beforeConfirm.focus({ preventScroll: true });
    beforeConfirm = null;
  }

  function render() {
    const { sheet, confirm, phase } = store.get();
    if (shown?.state !== (sheet ?? undefined)) {
      const wasShown = shown !== null;
      if (sheet && !wasShown) opener = sheet.arg?.from ?? currentOpener();
      if (wasShown) dismiss(!sheet && phase === 'ready');
      if (sheet) open(sheet);
      else if (wasShown && phase === 'ready') returnFocus();
      pressed = null;
    }
    if (asked?.id !== confirm?.id) {
      if (asked) closeConfirm();
      if (confirm) openConfirm(confirm);
    }
  }

  render();
  const offs = [ui.onChange(render), store.subscribe(render)];
  return () => {
    for (const off of offs) off();
    for (const ground of grounds) ground.removeEventListener('click', remember, true);
    window.removeEventListener('orientationchange', turned);
    if (shown) dismiss(false);
    if (asked) closeConfirm();
    root.replaceChildren();
  };
}
