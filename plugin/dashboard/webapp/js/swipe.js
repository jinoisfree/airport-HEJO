// 서랍을 여닫는 가로 밀기. 손가락을 읽어 얼마나 열렸는지만 알리고 화면은 바꾸지 않는다.
// 밀 수 있는 자리에는 `touch-action: pan-y pinch-zoom`이 있어야 한다. 없으면 브라우저가 가로 움직임을 가져가고 pointercancel을 보낸다.

const SLOP_PX = 10;
const GRIP_PX = SLOP_PX + 1; // 이만큼 움직인 자리를 0으로 잰다
const SIDEWAYS = 1.5;
const HOLD_MS = 500;
const SPEED_MS = 80;
const FLICK_PX_PER_MS = 0.3;
const TURN = 0.4;
const CLICK_MS = 400; // 손을 뗀 뒤 click이 늦게 오는 만큼
const WAY = { left: 1, right: -1 }; // 서랍이 열릴 때 손가락이 가는 쪽
const NO_SWIPE = 'input, textarea, [contenteditable], [data-swipe="off"]';

/**
 * 누른 뒤 (dx, dy)만큼 움직였다. 'drop'이면 이 손가락은 뗄 때까지 보지 않는다. ms는 누른 뒤 지난 시간이다.
 * opened는 열려 있는 서랍의 쪽이거나 false다. 닫혔으면 양쪽으로, 열렸으면 그 서랍이 들어가는 쪽으로만 시작한다.
 */
export function judgeStart({ dx, dy, ms, opened }) {
  const ahead = opened ? -dx * WAY[opened] : Math.abs(dx);
  const across = Math.abs(dy);
  if (ms > HOLD_MS || ahead < -SLOP_PX) return 'drop';
  if (across > SLOP_PX && across >= ahead) return 'drop';
  return ahead > SLOP_PX && ahead > across * SIDEWAYS ? 'start' : 'wait';
}

/** 끌기로 보는 거리를 지나 열리는 쪽으로 moved만큼 움직였을 때 열린 정도(0~1) */
export function progressAt({ isOpen, moved, width }) {
  return Math.min(1, Math.max(0, (isOpen ? 1 : 0) + moved / width));
}

/** 마지막 80ms의 가로 속도(px/ms). 80ms 전의 자리는 앞뒤 두 점 사이로 어림한다. points는 {x, time}의 시간순이다. */
export function speedOf(points) {
  const last = points[points.length - 1];
  const since = last.time - SPEED_MS;
  const index = points.findIndex((point) => point.time > since);
  let { x, time } = points[index];
  if (index > 0) {
    const before = points[index - 1];
    x = before.x + (x - before.x) * (since - before.time) / (time - before.time);
    time = since;
  }
  return last.time > time ? (last.x - x) / (last.time - time) : 0;
}

/** 놓았을 때 열릴지. isOpen은 끌기 전의 상태이고 speed는 열리는 쪽이 양수다. */
export function judgeEnd({ isOpen, progress, speed }) {
  if (Math.abs(speed) > FLICK_PX_PER_MS) return speed > 0;
  const isTurned = (isOpen ? 1 - progress : progress) > TURN;
  return isTurned !== isOpen;
}

const canScrollSideways = (node, window) => node.scrollWidth > node.clientWidth
  && /^(auto|scroll)$/.test(window.getComputedStyle(node).overflowX);

/** 누른 자리에서 밀 수 있으면 그것을 담은 root, 아니면 null */
export function rootOf(target, roots, window) {
  for (let node = target; node; node = node.parentElement) {
    if (node.matches(NO_SWIPE) || canScrollSideways(node, window)) return null;
    if (roots.includes(node)) return node;
  }
  return null;
}

/**
 * @typedef {'left'|'right'} Side 서랍이 나오는 쪽
 * @param {{room: HTMLElement, panel: HTMLElement, shade: HTMLElement, window: Window, opened: () => Side|false, canOpen: (side: Side) => boolean, isBlocked: () => boolean,
 *   onDrag: (progress: number, side: Side) => void, onEnd: (open: boolean, side: Side) => void}} options
 *   닫혔으면 room에서 오른쪽으로 밀어 왼쪽 서랍을, 왼쪽으로 밀어 오른쪽 서랍을 연다. 열렸으면 panel과 shade에서 반대로 밀어 닫는다.
 *   onDrag는 끄는 동안 프레임마다 한 번 부른다. 아주 빨리 튕기면 onDrag 없이 onEnd만 올 수 있다.
 *   onEnd는 끌기마다 한 번 부른다. 취소면 끌기 전 상태를 준다. off 뒤에는 둘 다 부르지 않는다.
 * @returns {() => void}
 */
export function bindSwipe({ room, panel, shade, window, opened, canOpen, isBlocked, onDrag, onEnd }) {
  let finger = null; // {id, root, opened, x, y, time, points, drag: {side, x, width, progress} | null}
  let frame = null;
  let isEating = false;
  let eatTimer = null;

  function stopEating() {
    window.clearTimeout(eatTimer);
    isEating = false;
  }

  function add(event) {
    const { points } = finger;
    points.push({ x: event.clientX, time: event.timeStamp });
    while (points[1].time <= event.timeStamp - SPEED_MS) points.shift();
  }

  function begin(event) {
    const width = panel.offsetWidth;
    const way = Math.sign(event.clientX - finger.x);
    const side = finger.opened || (way > 0 ? 'left' : 'right');
    if (!width || window.getSelection()?.isCollapsed === false || (!finger.opened && !canOpen(side))) {
      finger = null;
      return;
    }
    // 누른 자리부터 잰다. 화면이 바빠 첫 움직임이 몰려 와도 서랍이 손가락보다 뒤처지지 않는다.
    finger.drag = { side, x: finger.x + way * GRIP_PX, width, progress: 0 };
    follow(event);
    isEating = true;
    try {
      finger.root.setPointerCapture(finger.id);
    } catch {
      // 이미 끝난 손가락이다. 끝났다는 소식은 window에서 받는다.
    }
  }

  function follow(event) {
    const { drag } = finger;
    drag.progress = progressAt({ isOpen: Boolean(finger.opened), moved: (event.clientX - drag.x) * WAY[drag.side], width: drag.width });
  }

  function draw() {
    frame = null;
    onDrag(finger.drag.progress, finger.drag.side);
  }

  function finish(open) {
    const drag = finger?.drag;
    finger = null;
    if (!drag) return;
    if (frame !== null) window.cancelAnimationFrame(frame);
    frame = null;
    eatTimer = window.setTimeout(stopEating, CLICK_MS);
    onEnd(open, drag.side);
  }

  const cancel = () => finish(Boolean(finger?.opened));

  function down(event) {
    cancel();
    stopEating();
    if (!event.isPrimary || event.button !== 0 || !['touch', 'pen'].includes(event.pointerType) || isBlocked()) return;
    const side = opened();
    const root = rootOf(event.target, side ? [panel, shade] : [room], window);
    if (!root) return;
    const { pointerId: id, clientX: x, clientY: y, timeStamp: time } = event;
    finger = { id, root, opened: side, x, y, time, points: [{ x, time }], drag: null };
  }

  function move(event) {
    if (event.pointerId !== finger?.id) return;
    if (isBlocked()) return cancel();
    add(event);
    if (finger.drag) follow(event);
    else {
      const verdict = judgeStart({ dx: event.clientX - finger.x, dy: event.clientY - finger.y, ms: event.timeStamp - finger.time, opened: finger.opened });
      if (verdict === 'drop') finger = null;
      else if (verdict === 'start') begin(event);
    }
    if (finger?.drag && frame === null) frame = window.requestAnimationFrame(draw);
  }

  function up(event) {
    if (event.pointerId !== finger?.id) return;
    if (!finger.drag || isBlocked()) return cancel();
    add(event);
    follow(event);
    const { side, progress } = finger.drag;
    finish(judgeEnd({ isOpen: Boolean(finger.opened), progress, speed: speedOf(finger.points) * WAY[side] }));
  }

  function lost(event) {
    if (event.pointerId === finger?.id) cancel();
  }

  // 자판과 코드가 만든 click은 detail이 0이다.
  function click(event) {
    if (!isEating || event.detail === 0) return;
    stopEating();
    event.preventDefault();
    event.stopImmediatePropagation();
  }

  // 누른 글이 다시 그려져 빠져도 소식을 놓치지 않게 window에서 듣는다.
  const listeners = [['pointerdown', down], ['pointermove', move], ['pointerup', up], ['pointercancel', lost], ['click', click]];
  for (const [type, fn] of listeners) window.addEventListener(type, fn, { capture: true });

  return () => {
    for (const [type, fn] of listeners) window.removeEventListener(type, fn, { capture: true });
    if (frame !== null) window.cancelAnimationFrame(frame);
    frame = null;
    finger = null;
    stopEating();
  };
}
