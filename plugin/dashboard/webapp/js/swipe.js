// 서랍과 입력창의 가로 밀기. 입력창은 data-swipe="off"로 서랍 판정에서 제외한다.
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

export const composerSwipeLimit = (width) => Math.max(56, Math.min(76, Math.round(width * 0.2)));

/** 쓰고 있는 글이 든 칸이다. 그 위의 손가락은 커서와 글자 고르기의 것이다. composer.css의 touch-action도 같은 조건을 쓴다. */
const isWriting = (field) => field === document.activeElement && field.value !== '';

/**
 * 입력창은 양쪽 모두 같은 거리에서 전환한다. 보내기에서 출발한 끌기는 누름도 취소한다.
 */
export function bindComposerSwipe(card, { phone, read, previewSide, flip, releaseHold }) {
  const motion = matchMedia('(prefers-reduced-motion: reduce)');
  let finger = null;
  let preview = null;
  let animations = [];
  let swallow = false;

  const carets = () => [...card.querySelectorAll('textarea:not(.composer-preview textarea)')].map((field) => `${field.selectionStart},${field.selectionEnd}`).join();

  // 밀기 시작 때만 두 면의 크기와 움직일 요소를 구한다.
  function layers() {
    const current = card.querySelector('.composer-face:not([hidden])');
    const next = previewSide();
    next.hidden = false;
    next.inert = true;
    next.setAttribute('aria-hidden', 'true');
    next.classList.add('composer-preview');
    for (const el of next.querySelectorAll('[data-testid]')) el.removeAttribute('data-testid');
    next.removeAttribute('data-testid');
    card.append(next);
    const height = current.offsetHeight;
    const delta = height - next.offsetHeight;
    const tracks = [];
    const track = (node, frame) => tracks.push({ node, frame });
    const vertical = (y) => 'translateY(' + y + 'px)';
    let glassWindow;
    if (delta) {
      glassWindow = document.createElement('div');
      glassWindow.className = 'composer-glass-window';
      const glass = document.createElement('div');
      glass.className = 'composer-glass';
      glass.style.height = Math.max(height, height - delta) + 'px';
      glassWindow.append(glass);
      card.append(glassWindow);
      track(glass, (p) => ({ transform: vertical(delta * p - Math.min(0, delta)) }));
      // dockHeight는 dock과 첫 자식의 상대 거리다. 둘을 함께 옮기고 입력창만 바닥에 고정한다.
      track(card.closest('#dock'), (p) => ({ transform: vertical(delta * p) }));
      track(card, (p) => ({ transform: vertical(-delta * p) }));
      const latest = document.querySelector('.chat-latest:not([hidden])');
      if (latest) track(latest, (p) => ({ transform: vertical(delta * p) }));
    }
    const inputs = [current, next].map((face) => face.querySelector('textarea'));
    const hints = inputs.every((el) => !el.value && el.placeholder.length <= 12);
    for (const [i, face] of [current, next].entries()) {
      const alpha = (p) => i ? p : 1 - p;
      const fade = (p) => ({ opacity: alpha(p) });
      // 오른쪽 글은 칸을 가로질러 오고, 왼쪽 글은 뒤따르는 글과 간격을 두고 사라진다.
      track(inputs[i], (p, direction) => {
        const leftward = direction < 0;
        const q = leftward ? p : 1 - p;
        // 가운데에서 첫 글자가 잘리지 않도록 왼쪽 글의 이동은 뒤 절반에 집중한다.
        const onLeft = leftward ? i === 0 : i === 1;
        const offset = onLeft ? -2 * q - 130 * Math.max(0, 2 * q - 1) ** 1.5 : 248 * (1 - q);
        const x = hints ? offset : direction * 20 * (p - i);
        return { opacity: hints ? alpha(p) : Math.max(0, 2 * alpha(p) - 1), transform: 'translateX(' + x + 'px)' };
      });
      for (const el of face.querySelectorAll('.composer-send, .composer-stop, .newtopic-secret:not(.composer-recipients *), .composer-notice, .newtopic-line, .attach-strip')) {
        track(el, fade);
      }
      for (const el of face.querySelectorAll('.composer-settings, .composer-default')) {
        track(el, (p, direction) => ({ ...fade(p), transform: vertical(direction * 20 * (p - i)) }));
      }
      for (const el of face.querySelectorAll('.composer-chat-people, .composer-recipients')) {
        track(el, (p) => ({ ...fade(p), transform: vertical(delta * (p - i)) }));
      }
    }
    return { next, glassWindow, tracks };
  }

  function clear() {
    for (const animation of animations) animation.cancel();
    animations = [];
    if (!preview) return;
    for (const { node } of preview.tracks) {
      node.style.removeProperty('transform');
      node.style.removeProperty('opacity');
    }
    preview.glassWindow?.remove();
    preview.next.remove();
    card.classList.remove('composer-turning');
    preview = null;
  }

  function paint(progress, direction, timing) {
    card.classList.toggle('composer-turning', progress > 0 && progress < 1);
    for (const { node, frame } of preview.tracks) {
      if (!timing) Object.assign(node.style, frame(progress, direction));
      else {
        const frames = Array.from({ length: 13 }, (_, i) => frame(progress * (1 - i / 12), direction));
        animations.push(node.animate(frames, timing));
      }
    }
  }

  function finish(g, turn, speed) {
    clear();
    if (turn) flip(); // 같은 pointerup 안에서 초점을 넘겨 화면 키보드를 유지한다.
    const remaining = turn ? 1 - g.progress : g.progress;
    if (!remaining || motion.matches || g.locked || !g.progress || !phone.matches || g.blocked) return;
    const distance = remaining * (g.limit - SLOP_PX);
    const duration = 135 + 100 * remaining;
    // 베지어 시작 기울기(y1/x1)를 손을 뗄 때의 속도에 맞춘다.
    const slope = (turn ? speed : -speed) * duration / Math.max(1, distance);
    const y = Math.max(-0.18, Math.min(1, slope * 0.22));
    const timing = { duration, easing: 'cubic-bezier(.22,' + y + ',.32,1)', fill: 'both' };
    preview = layers();
    paint(remaining, turn ? -g.direction : g.direction, timing);
    const first = animations[0];
    first.finished.then(() => {
      if (first === animations[0]) clear();
    }, () => {}); // 다음 손가락이 앞 움직임을 취소할 수 있다.
  }

  function selected() {
    const field = document.activeElement;
    return window.getSelection()?.isCollapsed === false ||
      (card.contains(field) && field.matches('textarea') && field.selectionStart !== field.selectionEnd);
  }

  function end(event) {
    const g = finger;
    if (!g || (event?.pointerId !== undefined && g.id !== event.pointerId)) return;
    finger = null;
    if (card.hasPointerCapture(g.id)) card.releasePointerCapture(g.id);
    const dx = event?.clientX - g.x;
    const dy = Math.abs(event?.clientY - g.y);
    // 빠른 밀기에서 중간 이동 이벤트가 생략돼도 보내기 클릭으로 해석하지 않는다.
    if (event?.type === 'pointerup' && Math.max(Math.abs(dx), dy) > SLOP_PX) {
      swallow = true;
      releaseHold();
    }
    if (!g.drag) return;
    const now = read();
    const up = event?.type === 'pointerup';
    if (up) g.points.push({ x: event.clientX, time: event.timeStamp });
    const speed = up ? speedOf(g.points) * Math.sign(dx) : 0;
    const far = Math.abs(dx) >= g.limit || (Math.abs(dx) >= 32 && speed > FLICK_PX_PER_MS);
    const turn = up && !g.blocked && !g.locked && !now.locked && !now.blocked &&
      now.key === g.key && !selected() && carets() === g.carets && far && Math.abs(dx) > dy * SIDEWAYS;
    if (now.key !== g.key || now.blocked || now.locked) clear();
    else finish(g, turn, speed);
  }

  function down(event) {
    swallow = false;
    if (finger) {
      end();
      // 새 첫 손가락이면 앞의 것은 이미 없다. iOS 27은 글자 동작이 가져간 손가락의 끝을 알리지 않는다.
      if (!event.isPrimary) {
        swallow = true;
        return;
      }
    }
    if (!phone.matches || !event.isPrimary || event.button !== 0 || !card.contains(event.target) ||
        (event.target.matches('textarea') && isWriting(event.target)) || event.target.closest('input, select, [contenteditable], .attach-strip, .menu, .composer-plus-list, .composer-picker')) return;
    const state = read();
    const { pointerId: id, clientX: x, clientY: y, timeStamp: time } = event;
    const blocked = state.blocked || selected() || Math.min(x, innerWidth - x) < 24 ||
      Boolean(event.target.closest('.composer-actions, .composer-send, .btn'));
    finger = { id, x, y, time, key: state.key, locked: state.locked, blocked, carets: carets(),
      limit: composerSwipeLimit(card.offsetWidth), drag: false, progress: 0, points: [{ x, time }] };
  }

  function move(event) {
    const g = finger;
    if (event.pointerId !== g?.id) return;
    const dx = event.clientX - g.x;
    const dy = Math.abs(event.clientY - g.y);
    if (!g.drag && Math.max(Math.abs(dx), dy) <= SLOP_PX) return;
    releaseHold();
    swallow = true;
    const now = read();
    if (g.blocked || now.blocked || now.key !== g.key || selected() || carets() !== g.carets ||
        (!g.drag && (event.timeStamp - g.time >= 400 || Math.abs(dx) <= dy * SIDEWAYS))) {
      g.blocked = true;
      return;
    }
    if (!g.drag) {
      g.drag = true;
      clear();
      try {
        card.setPointerCapture(g.id);
      } catch {
        // 손을 이미 뗐다면 window에서 마지막 소식을 받는다.
      }
    }
    if (event.cancelable) event.preventDefault();
    g.locked ||= now.locked;
    g.points.push({ x: event.clientX, time: event.timeStamp });
    if (motion.matches || g.locked) return;
    preview ??= layers();
    g.progress = Math.min(1, Math.max(0, (Math.abs(dx) - SLOP_PX) / (g.limit - SLOP_PX)));
    g.direction = Math.sign(dx);
    paint(g.progress, g.direction);
  }

  // 실제 다음 누름은 pointerdown에서 풀린다. 키보드와 화면 읽기의 click은 항상 통과한다.
  function click(event) {
    if (!swallow || !event.detail || !card.contains(event.target)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    swallow = false;
  }

  const lost = (event) => { if (event.target === card) end(event); };
  const cancel = () => { end(); clear(); };
  const events = [['pointerdown', down], ['pointermove', move], ['pointerup', end], ['pointercancel', end],
    ['lostpointercapture', lost], ['blur', cancel], ['click', click]];
  for (const [type, fn] of events) window.addEventListener(type, fn, true);
  document.addEventListener('visibilitychange', cancel);
  motion.addEventListener('change', cancel);
  phone.addEventListener('change', cancel);
  return {
    cancel,
    destroy() {
      cancel();
      for (const [type, fn] of events) window.removeEventListener(type, fn, true);
      document.removeEventListener('visibilitychange', cancel);
      motion.removeEventListener('change', cancel);
      phone.removeEventListener('change', cancel);
    },
  };
}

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
