import assert from 'node:assert/strict';
import test from 'node:test';
import { bindSwipe, composerSwipeLimit, judgeEnd, judgeStart, progressAt, rootOf, speedOf } from '../../dashboard/webapp/js/swipe.js';

const WIDTH = 300;

test('입력창은 폭의 46%를 따라간다. 최대 170px', () => {
  assert.deepEqual([260, 296, 336, 366, 406].map((w) => Number(composerSwipeLimit(w).toFixed(2))), [119.6, 136.16, 154.56, 168.36, 170]);
});

/** 요소 대역. `matches`는 `태그`, `[이름]`, `[이름="값"]`을 쉼표로 이은 것만 안다. */
function node(tag, parentElement = null, { overflowX = 'visible', scrollWidth = 100, clientWidth = 100, ...attrs } = {}) {
  const matches = (selector) => selector.split(',').some((one) => {
    const [, name, value] = one.trim().match(/^\[([\w-]+)(?:="(.*)")?\]$/) ?? [];
    return name ? name in attrs && (value === undefined || attrs[name] === value) : one.trim() === tag;
  });
  return { tag, parentElement, overflowX, scrollWidth, clientWidth, matches };
}

/** open은 열려 있는 서랍의 쪽이거나 false다. */
function setup({ open = false } = {}) {
  const listeners = new Map();
  const frames = new Map();
  const timers = new Map();
  let count = 0;
  const book = (map, fn) => { map.set(count += 1, fn); return count; };
  const window = {
    selection: { isCollapsed: true },
    getSelection: () => window.selection,
    getComputedStyle: ({ overflowX }) => ({ overflowX }),
    requestAnimationFrame: (fn) => book(frames, fn),
    cancelAnimationFrame: (id) => frames.delete(id),
    setTimeout: (fn) => book(timers, fn),
    clearTimeout: (id) => timers.delete(id),
    addEventListener(type, fn, options) {
      assert.deepEqual(options, { capture: true });
      listeners.set(type, [...(listeners.get(type) ?? []), fn]);
    },
    removeEventListener(type, fn, options) {
      assert.deepEqual(options, { capture: true });
      listeners.set(type, listeners.get(type).filter((item) => item !== fn));
    },
  };
  const captured = [];
  const place = (name) => Object.assign(node(name), { setPointerCapture: (id) => captured.push([name, id]) });
  const [room, panel, shade] = ['room', 'panel', 'shade'].map(place);
  let widthReads = 0;
  let width = WIDTH;
  Object.defineProperty(panel, 'offsetWidth', { get: () => { widthReads += 1; return width; } });
  const state = { open, blocked: false, sides: ['left', 'right'] };
  const log = [];
  const sides = [];
  const off = bindSwipe({
    room, panel, shade, window,
    opened: () => state.open, canOpen: (side) => state.sides.includes(side), isBlocked: () => state.blocked,
    onDrag: (progress, side) => { log.push(Number(progress.toFixed(3))); sides.push(side); }, onEnd: (value, side) => { log.push(value ? '열림' : '닫힘'); sides.push(side); },
  });

  let at = { x: 100, y: 400, time: 0, target: room };
  const fire = (type, more = {}) => {
    const event = { pointerId: 1, pointerType: 'touch', isPrimary: true, button: 0, clientX: at.x, clientY: at.y, timeStamp: at.time, target: at.target, ...more };
    for (const fn of listeners.get(type) ?? []) fn(event);
  };
  const run = (map) => { const all = [...map.values()]; map.clear(); for (const fn of all) fn(); };
  const ui = {
    window, room, panel, shade, state, log, sides, captured, off, fire,
    size: (value) => { width = value; },
    widthReads: () => widthReads,
    count: () => [...listeners.values()].flat().length,
    pending: () => frames.size + timers.size,
    frame: () => run(frames),
    timeout: () => run(timers),
    down(target = room, more = {}) {
      at = { x: 100, y: 400, time: at.time + 1000, target };
      fire('pointerdown', more);
    },
    /** 지금 자리에서 (dx, dy)만큼 ms 동안 움직인다. */
    by(dx, dy = 0, ms = 16) {
      at = { ...at, x: at.x + dx, y: at.y + dy, time: at.time + ms };
      fire('pointermove');
    },
    up(ms = 0) { at = { ...at, time: at.time + ms }; fire('pointerup'); },
    /** 끌기를 시작한 뒤 멈췄다가 놓는다. 속도는 0이다. */
    slide(moved, target = room) {
      const way = Math.sign(moved);
      ui.down(target);
      ui.by(way * 11);
      ui.by(moved);
      ui.frame();
      ui.up(200);
    },
    click(detail = 1) {
      const event = { detail, stopped: false, prevented: false, preventDefault() { this.prevented = true; }, stopImmediatePropagation() { this.stopped = true; } };
      for (const fn of listeners.get('click') ?? []) fn(event);
      assert.equal(event.stopped, event.prevented);
      return event.stopped ? '막힘' : '지나감';
    },
  };
  return ui;
}

const start = (dx, dy = 0, { ms = 50, opened = false } = {}) => judgeStart({ dx, dy, ms, opened });

// -- 판정 ----------------------------------------------------------------------------------------------------------
test('가로로 10px을 넘어야 시작한다', () => {
  assert.deepEqual([9, 10, 11].map((dx) => start(dx)), ['wait', 'wait', 'start']);
  for (const opened of [false, 'left']) assert.deepEqual([-9, -10, -11].map((dx) => start(dx, 0, { opened })), ['wait', 'wait', 'start']);
  assert.deepEqual([9, 10, 11].map((dx) => start(dx, 0, { opened: 'right' })), ['wait', 'wait', 'start']);
});

test('세로의 1.5배를 넘어야 시작한다', () => {
  assert.deepEqual([[14, 10], [15, 10], [16, 10], [16, -10], [15, -10], [-15, 10], [-16, 10]].map(([dx, dy]) => start(dx, dy)),
    ['wait', 'wait', 'start', 'start', 'wait', 'wait', 'start']);
});

test('세로가 먼저 10px을 넘으면 포기한다', () => {
  assert.deepEqual([[0, 10], [0, 11], [0, -11], [10, 11], [11, 11], [12, 11]].map(([dx, dy]) => start(dx, dy)),
    ['wait', 'drop', 'drop', 'drop', 'drop', 'wait']);
});

test('열린 서랍이 나온 쪽으로 10px을 넘으면 포기한다', () => {
  assert.deepEqual([10, 11].map((dx) => start(dx, 0, { opened: 'left' })), ['wait', 'drop']);
  assert.deepEqual([-10, -11].map((dx) => start(dx, 0, { opened: 'right' })), ['wait', 'drop']);
});

test('0.5초를 넘게 누르고 있었으면 포기한다', () => {
  assert.deepEqual([500, 501].map((ms) => start(40, 0, { ms })), ['start', 'drop']);
});

test('열린 정도는 0과 1 사이다', () => {
  const at = (isOpen, moved) => progressAt({ isOpen, moved, width: 200 });
  assert.deepEqual([-10, 0, 50, 200, 250].map((moved) => at(false, moved)), [0, 0, 0.25, 1, 1]);
  assert.deepEqual([10, 0, -50, -200, -250].map((moved) => at(true, moved)), [1, 1, 0.75, 0, 0]);
});

test('속도는 마지막 80ms만 본다', () => {
  assert.equal(speedOf([{ x: 0, time: 0 }]), 0);
  assert.equal(speedOf([{ x: 0, time: 0 }, { x: 20, time: 40 }]), 0.5);
  assert.equal(speedOf([{ x: 0, time: 0 }, { x: 200, time: 100 }, { x: 200, time: 180 }]), 0); // 멈췄다가 놓았다
  assert.equal(speedOf([{ x: 0, time: 0 }, { x: 200, time: 100 }, { x: 160, time: 180 }]), -0.5); // 돌아왔다
  assert.equal(speedOf([{ x: 0, time: 0 }, { x: 100, time: 100 }, { x: 100, time: 100 }]), 1); // 화면이 바빠 점이 드물다
});

test('놓을 때 빠르면 그 방향, 아니면 40%를 넘었는지로 정한다', () => {
  const end = (isOpen, progress, speed = 0) => judgeEnd({ isOpen, progress, speed });
  assert.deepEqual([0.39, 0.4, 0.41].map((progress) => end(false, progress)), [false, false, true]);
  assert.deepEqual([0.61, 0.6, 0.59].map((progress) => end(true, progress)), [true, true, false]);
  assert.deepEqual([0.29, 0.3, 0.31].map((speed) => end(false, 0.1, speed)), [false, false, true]);
  assert.deepEqual([-0.29, -0.3, -0.31].map((speed) => end(true, 0.9, speed)), [true, true, false]);
  assert.equal(end(false, 0.9, -0.31), false);
  assert.equal(end(true, 0.1, 0.31), true);
});

test('입력칸, 막아 둔 곳, 지금 가로로 넘치는 상자에서는 밀지 않는다', () => {
  const { room, window } = setup();
  const from = (tag, options) => rootOf(node('span', node(tag, room, options)), [room], window);
  assert.equal(from('p'), room);
  assert.equal(from('button'), room);
  for (const tag of ['input', 'textarea']) assert.equal(from(tag), null, tag);
  assert.equal(from('div', { contenteditable: 'true' }), null);
  assert.equal(from('div', { 'data-swipe': 'off' }), null);
  assert.equal(from('div', { 'data-swipe': 'on' }), room);
  for (const overflowX of ['auto', 'scroll']) {
    assert.equal(from('pre', { overflowX, scrollWidth: 101 }), null, overflowX);
    assert.equal(from('pre', { overflowX, scrollWidth: 100 }), room, overflowX);
  }
  for (const overflowX of ['hidden', 'visible', 'clip']) assert.equal(from('p', { overflowX, scrollWidth: 300 }), room, overflowX);
  assert.equal(rootOf(node('p'), [room], window), null); // 방 밖
});

// -- 손가락 --------------------------------------------------------------------------------------------------------
test('오른쪽으로 밀면 시작한 자리부터 따라오고 넘기면 열린다', () => {
  const ui = setup();
  ui.down();
  ui.by(10);
  ui.frame();
  assert.deepEqual([ui.log, ui.captured], [[], []]);
  ui.by(20);
  ui.frame();
  assert.deepEqual([ui.log, ui.captured], [[0.063], [['room', 1]]]); // 한 번에 30px을 갔으면 손가락이 있는 자리에서 이어진다
  ui.by(30);
  ui.by(30);
  assert.deepEqual(ui.log, [0.063]);
  ui.frame();
  ui.frame();
  assert.deepEqual(ui.log, [0.063, 0.263]); // 프레임마다 한 번
  ui.by(90);
  ui.frame();
  ui.up(200);
  assert.deepEqual(ui.log, [0.063, 0.263, 0.563, '열림']);
  assert.equal(ui.widthReads(), 1);
});

test('천천히 놓으면 너비의 40%가 가른다', () => {
  for (const [part, end] of [[0.39, '닫힘'], [0.41, '열림']]) {
    const ui = setup();
    ui.slide(part * WIDTH);
    assert.deepEqual(ui.log, [part, end]);
  }
  for (const [part, end] of [[0.39, '열림'], [0.41, '닫힘']]) {
    const ui = setup({ open: 'left' });
    ui.slide(-part * WIDTH, ui.panel);
    assert.deepEqual(ui.log, [Number((1 - part).toFixed(3)), end]);
  }
});

test('조금만 밀어도 0.3px/ms보다 빠르면 그 방향으로 간다', () => {
  for (const [speed, end] of [[0.29, '닫힘'], [0.31, '열림']]) {
    const ui = setup();
    ui.down();
    for (let step = 0; step < 10; step += 1) ui.by(speed * 16);
    ui.up();
    assert.equal(ui.log.at(-1), end, String(speed));
  }
  const back = setup();
  back.down();
  back.by(20);
  back.by(250);
  back.by(-40, 0, 80);
  back.up();
  assert.deepEqual(back.log, ['닫힘']); // 많이 열었어도 닫는 쪽으로 튕겼다
});

test('한 번에 튕겨도 열리고, 프레임이 오기 전에 놓으면 onEnd만 온다', () => {
  const ui = setup();
  ui.down();
  ui.by(40);
  ui.up(4);
  ui.frame();
  assert.deepEqual(ui.log, ['열림']);
});

test('반대로 돌아가면 0과 1 사이에서 따라간다', () => {
  const ui = setup();
  ui.down();
  for (const dx of [11, 60, 400, -430, -200]) { ui.by(dx); ui.frame(); }
  assert.deepEqual(ui.log, [0, 0.2, 1, 0.1, 0]);
});

test('왼쪽 서랍은 서랍과 막에서 왼쪽으로만 닫는다', () => {
  for (const name of ['panel', 'shade']) {
    const ui = setup({ open: 'left' });
    ui.slide(200, node('p', ui[name]));
    assert.deepEqual(ui.log, [], name);
    ui.slide(-200, node('p', ui[name]));
    assert.deepEqual(ui.log, [0.333, '닫힘'], name);
    assert.deepEqual(ui.captured, [[name, 1]]);
  }
  const ui = setup({ open: 'left' });
  ui.slide(-200, ui.room);
  ui.slide(200, ui.room);
  assert.deepEqual(ui.log, []);
});

test('닫혔으면 방에서만 연다. 오른쪽으로 밀면 왼쪽, 왼쪽으로 밀면 오른쪽 서랍이다', () => {
  const ui = setup();
  for (const target of [ui.panel, ui.shade]) for (const moved of [200, -200]) ui.slide(moved, target);
  assert.deepEqual(ui.log, []);
  for (const [moved, side] of [[200, 'left'], [-200, 'right']]) {
    ui.slide(moved);
    assert.deepEqual([ui.log.splice(0), ui.sides.splice(0)], [[0.667, '열림'], [side, side]]);
  }
});

test('오른쪽 서랍은 왼쪽으로 튕기면 열리고 오른쪽으로 밀거나 튕기면 닫힌다', () => {
  const ui = setup();
  ui.down();
  ui.by(-40);
  ui.up(4);
  assert.deepEqual([ui.log, ui.sides], [['열림'], ['right']]);
  ui.down();
  for (const dx of [-20, -250, 40]) ui.by(dx, 0, 80);
  ui.up();
  assert.deepEqual([ui.log.at(-1), ui.sides.at(-1)], ['닫힘', 'right']); // 많이 열었어도 닫는 쪽으로 튕겼다
  const opened = setup({ open: 'right' });
  opened.slide(-200, opened.panel);
  assert.deepEqual(opened.log, []);
  opened.slide(200, opened.shade);
  assert.deepEqual([opened.log.splice(0), opened.sides], [[0.333, '닫힘'], ['right', 'right']]);
  opened.down(opened.panel);
  opened.by(40);
  opened.up(4);
  assert.deepEqual(opened.log, ['닫힘']);
});

test('열 수 없는 쪽으로는 시작하지 않는다', () => {
  const ui = setup();
  ui.state.sides = ['left'];
  ui.slide(-200);
  assert.deepEqual([ui.log, ui.captured, ui.click()], [[], [], '지나감']);
  ui.slide(200);
  assert.deepEqual(ui.log, [0.667, '열림']);
});

test('세로로 먼저 간 손가락은 끝까지 보지 않는다', () => {
  for (const [dx, dy] of [[0, 11], [2, -11], [-2, 11]]) {
    const ui = setup();
    ui.down();
    ui.by(dx, dy);
    ui.by(250);
    ui.frame();
    ui.up();
    assert.deepEqual([ui.log, ui.captured], [[], []]);
    ui.slide(200);
    assert.deepEqual(ui.log, [0.667, '열림']); // 다음 손가락은 된다
  }
});

test('길게 누른 뒤의 움직임과 글자를 고른 상태에서는 시작하지 않는다', () => {
  const ui = setup();
  ui.down();
  ui.by(3, 0, 300);
  ui.by(200, 0, 201);
  ui.up();
  assert.deepEqual(ui.log, []);
  ui.down();
  ui.window.selection = { isCollapsed: false }; // 누르는 동안 골라졌다
  ui.by(200);
  ui.up();
  assert.deepEqual(ui.log, []);
  ui.window.selection = null;
  ui.slide(200);
  assert.deepEqual(ui.log, [0.667, '열림']);
});

test('시작한 뒤에는 오래 끌어도 된다', () => {
  const ui = setup();
  ui.down();
  ui.by(11);
  ui.by(150, 300, 3000);
  ui.frame();
  assert.deepEqual(ui.log, [0.5]);
});

test('마우스와 두 번째 손가락은 시작하지 않는다', () => {
  const ui = setup();
  for (const more of [{ pointerType: 'mouse' }, { pointerType: '' }, { isPrimary: false }, { button: 2, pointerType: 'pen' }]) {
    ui.down(ui.room, more);
    ui.by(200);
    ui.up();
  }
  assert.deepEqual(ui.log, []);
  ui.down(ui.room, { pointerType: 'pen' });
  ui.by(200);
  ui.up();
  assert.deepEqual(ui.log, ['열림']);
});

test('끌다가 두 번째 손가락이 닿으면 시작 전으로 돌아간다', () => {
  for (const open of [false, 'left']) {
    const ui = setup({ open });
    const way = open ? -1 : 1;
    ui.down(open ? ui.panel : ui.room);
    ui.by(way * 11);
    ui.by(way * 250);
    ui.fire('pointerdown', { pointerId: 2, isPrimary: false });
    ui.by(way * 10);
    ui.frame();
    ui.up();
    assert.deepEqual(ui.log, [open ? '열림' : '닫힘']);
  }
  const ui = setup();
  ui.down(); // 아직 시작하지 않았다
  ui.fire('pointerdown', { pointerId: 2, isPrimary: false });
  ui.by(200);
  ui.up();
  assert.deepEqual(ui.log, []);
});

test('다른 손가락의 움직임과 뗌은 보지 않는다', () => {
  const ui = setup();
  ui.down();
  ui.by(11);
  for (const type of ['pointermove', 'pointerup', 'pointercancel']) ui.fire(type, { pointerId: 2, clientX: 390 });
  ui.by(150);
  ui.frame();
  assert.deepEqual(ui.log, [0.5]);
});

test('브라우저가 손가락을 가져가면 시작 전으로 돌아간다', () => {
  const ui = setup();
  ui.down();
  ui.by(5, 5);
  ui.fire('pointercancel'); // 세로 스크롤이 시작됐다
  ui.by(200);
  assert.deepEqual(ui.log, []);
  ui.down();
  ui.by(11);
  ui.by(250);
  ui.fire('pointercancel');
  ui.frame();
  assert.deepEqual(ui.log, ['닫힘']);
  const opened = setup({ open: 'left' });
  opened.down(opened.shade);
  opened.by(-11);
  opened.by(-250);
  opened.fire('pointercancel');
  assert.deepEqual(opened.log, ['열림']);
});

test('막힌 동안에는 시작하지 않고, 끄는 중에 막히면 취소한다', () => {
  const ui = setup();
  ui.state.blocked = true;
  ui.slide(200);
  assert.deepEqual(ui.log, []);
  for (const last of [() => ui.by(1), () => ui.up()]) {
    ui.state.blocked = false;
    ui.down();
    ui.by(11);
    ui.by(250);
    ui.state.blocked = true;
    last();
    ui.frame();
    assert.deepEqual(ui.log.splice(0), ['닫힘']);
  }
});

test('뗀 소식이 없던 손가락은 다음 손가락이 닿을 때 끝난다', () => {
  const ui = setup();
  ui.down();
  ui.by(11);
  ui.slide(200);
  assert.deepEqual(ui.log, ['닫힘', 0.667, '열림']);
});

test('이미 끝난 손가락이라 잡지 못해도 이어 간다', () => {
  const ui = setup();
  ui.room.setPointerCapture = () => { throw new Error('NotFoundError'); };
  ui.slide(200);
  assert.deepEqual(ui.log, [0.667, '열림']);
});

test('서랍의 폭이 없으면 시작하지 않는다', () => {
  const ui = setup();
  ui.size(0);
  ui.slide(200);
  assert.deepEqual([ui.log, ui.click()], [[], '지나감']);
});

test('끈 손가락의 click 한 번만 막는다', () => {
  const ui = setup();
  ui.slide(200);
  assert.deepEqual([ui.click(), ui.click()], ['막힘', '지나감']);
});

test('끌지 않은 누름과 자판의 누름은 막지 않는다', () => {
  const ui = setup();
  ui.down();
  ui.by(10);
  ui.up();
  assert.equal(ui.click(), '지나감');
  ui.slide(200);
  assert.deepEqual([ui.click(0), ui.click()], ['지나감', '막힘']);
});

test('click이 오지 않았으면 다음 누름은 산다', () => {
  const ui = setup();
  ui.slide(200);
  ui.timeout();
  assert.equal(ui.click(), '지나감'); // 시간이 지났다
  ui.slide(200);
  ui.down();
  ui.up();
  assert.equal(ui.click(), '지나감'); // 곧바로 다시 눌렀다
  ui.slide(200);
  ui.down();
  ui.by(11);
  ui.timeout(); // 앞 손가락의 정리가 지금 손가락에 닿지 않는다
  ui.up();
  assert.equal(ui.click(), '막힘');
});

test('off는 듣기와 예약을 모두 풀고 더 부르지 않는다', () => {
  const ui = setup();
  assert.equal(ui.count(), 5);
  ui.down();
  ui.by(11);
  ui.by(200);
  ui.off();
  assert.deepEqual([ui.count(), ui.pending()], [0, 0]);
  ui.frame();
  ui.up();
  assert.deepEqual(ui.log, []);

  const ended = setup();
  ended.slide(200);
  ended.off();
  assert.deepEqual([ended.count(), ended.pending()], [0, 0]);
});
