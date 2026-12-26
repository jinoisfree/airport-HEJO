import test from 'node:test';
import assert from 'node:assert/strict';
import { ART_NAMES } from '../../dashboard/webapp/js/office/daylight.js';
import { durationsMilliseconds } from '../../dashboard/webapp/js/office/motion.js';
import { cellTables, createOfficePlayer } from '../../dashboard/webapp/js/office/player.js';
import { mountOffice, officeSignals } from '../../dashboard/webapp/js/views/office.js';
import { initialState } from '../../dashboard/webapp/js/contract.js';

const GRID = [27, 20];
const CELLS = GRID[0] * GRID[1];
const NOON = Date.UTC(2026, 11, 23, 3, 0, 0);
const COLUMNS = { phone: 64, 'phone-hunt-fx': 8 };

/** 컷마다 몇 칸만 바뀌는 작은 가짜 묶음. 앞층은 칸이 나타났다가 투명해진다. */
function fakeSheet(name) {
  const isFront = name.endsWith('-fx');
  const count = durationsMilliseconds[isFront ? name.slice(0, -3) : name].length;
  const frames = Array.from({ length: count }, (_, at) => {
    if (at === 0) return Array.from({ length: CELLS }, (__, cell) => (isFront ? -(cell + 1) : cell));
    if (isFront) return at % 2 ? [at % CELLS, (at * 5) % CELLS] : [-((at - 1) % CELLS) - 1];
    return [...new Set([at % CELLS, (at * 7) % CELLS, (at * 31) % CELLS])];
  });
  return { version: 1, size: [432, 309], tile: 16, grid: GRID, columns: COLUMNS[name] ?? 64, frames };
}

/** 시험 쪽에서 따로 되살린 한 컷: 칸 → '묶음:타일' */
function expectedCells(name, index) {
  const cells = new Map();
  let tile = 0;
  fakeSheet(name).frames.slice(0, index + 1).forEach((frame) => frame.forEach((cell) => {
    if (cell < 0) cells.delete(-cell - 1);
    else cells.set(cell, `${name}:${tile++}`);
  }));
  return cells;
}

/** 그린 칸을 기억하는 가짜 그림판. 쓰지 않는 함수는 아무 일도 하지 않는다. */
function fakeCanvas(log) {
  const cells = new Map();
  const canvas = { cells, blits: [], getContext: () => context };
  const own = {
    canvas,
    clearRect: (x, y, width) => { if (width === 16) cells.delete(y / 16 * GRID[0] + x / 16); },
    drawImage(image, ...at) {
      if (image.sheet && at.length === 8) {
        const [sx, sy, , , x, y] = at;
        cells.set(y / 16 * GRID[0] + x / 16, `${image.sheet}:${sy / 16 * fakeSheet(image.sheet).columns + sx / 16}`);
        log.tiles += 1;
      } else canvas.blits.push(image);
    },
    createLinearGradient: () => ({ addColorStop() {} }),
  };
  const context = new Proxy(own, { get: (target, key) => (key in target ? target[key] : () => {}), set: () => true });
  return canvas;
}

function setup({ random = () => 0.1, reduced = false, date = () => NOON, fails = () => false } = {}) {
  const log = { tiles: 0, requests: [], frames: [] };
  const clock = { now: 1000, jobs: new Map(), id: 0 };
  const queue = (fn, at) => { clock.jobs.set(++clock.id, { fn, at }); return clock.id; };
  const holds = [];
  const made = [];
  const make = () => { const canvas = fakeCanvas(log); made.push(canvas); return canvas; };
  let observe;

  Object.assign(globalThis, {
    setTimeout: (fn, ms) => queue(fn, clock.now + ms),
    clearTimeout: (id) => clock.jobs.delete(id),
    requestAnimationFrame: (fn) => queue(fn, Math.floor(clock.now / 16 + 1) * 16),
    cancelAnimationFrame: (id) => clock.jobs.delete(id),
    matchMedia: (query) => ({ matches: query.includes('reduced-motion') && reduced }),
    ResizeObserver: class { constructor(fn) { observe = (width, height) => fn([{ contentRect: { width, height } }]); } observe() {} disconnect() {} },
    document: { createElement: make },
    async fetch(url) {
      const name = url.replace(/^.*\/office\//, '');
      log.requests.push(name);
      const held = holds.find((item) => item.pattern.test(name));
      if (held) await held.promise;
      if (fails(name)) throw new TypeError('network');
      const sheet = name.replace(/\.\w+$/, '');
      return { ok: true, json: async () => fakeSheet(sheet), blob: async () => ({ sheet: name.startsWith('daylight/') ? null : sheet, name }) };
    },
    createImageBitmap: async (blob) => blob,
  });

  const canvas = make();
  canvas.ownerDocument = globalThis.document;
  canvas.getBoundingClientRect = () => ({ left: 0, top: 0, width: 200, height: 143 });
  canvas.parentElement = { getBoundingClientRect: () => ({ left: 0, top: 5, width: 180, height: 138 }) };
  const player = createOfficePlayer({ canvas, base: '/app/office/', now: () => clock.now, date, random, seed: 7, onFrame: (frame) => log.frames.push(frame) });
  const [, scene, front, effects] = made;

  const settle = () => new Promise((resolve) => { setImmediate(() => setImmediate(resolve)); });
  /** 시계를 돌린다. 할 일을 하나 끝낼 때마다 받기가 끝나게 하고 `each`를 부른다. */
  async function run(ms, each = () => {}) {
    const end = clock.now + ms;
    for (;;) {
      const [id, job] = [...clock.jobs].sort((a, b) => a[1].at - b[1].at)[0] ?? [];
      if (!job || job.at > end) break;
      clock.jobs.delete(id);
      clock.now = Math.max(clock.now, job.at);
      job.fn(clock.now);
      await settle();
      each();
    }
    clock.now = end;
  }
  return {
    player, clock, log, canvas, scene, front, effects, run, settle, resize: (...size) => observe(...size),
    hold(pattern) {
      const item = { pattern };
      item.promise = new Promise((resolve) => { item.release = () => { holds.splice(holds.indexOf(item), 1); resolve(); }; });
      holds.push(item);
      return item.release;
    },
    last: () => log.frames.at(-1),
    picture: () => scene.cells.get(CELLS - 1)?.split(':')[0],
    asked: (name) => log.requests.filter((item) => item === name).length,
  };
}

/** views/office.js가 쓰는 만큼만 흉내 낸 요소. 화면의 모양은 브라우저 시험이 본다. */
function fakeElement() {
  const names = new Set();
  const attributes = {};
  const node = {
    dataset: {}, children: [], hidden: false, names, attributes,
    classList: { toggle: (name, isOn) => (isOn ? names.add(name) : names.delete(name)) },
    set className(value) { for (const name of value.split(' ')) names.add(name); },
    append(...nodes) { for (const child of nodes) { child.parentElement = node; node.children.push(child); } },
    setAttribute(name, value) { if (name === 'hidden') node.hidden = true; else attributes[name] = value; },
    addEventListener() {}, removeEventListener() {},
    closest: () => node,
    getBoundingClientRect: () => ({ left: 0, top: 0, width: 393, height: 174 }),
  };
  return node;
}

/** 화면에 붙인 관제실. 그림은 setup의 가짜 시계와 받기로 돈다. */
function mounted() {
  const { clock, log, run } = setup();
  const make = () => Object.assign(fakeCanvas(log), {
    dataset: {}, ownerDocument: globalThis.document, setAttribute() {}, getBoundingClientRect: () => ({ left: 0, top: 0, width: 393, height: 281 }),
  });
  Object.assign(globalThis.document, { createElement: (tag) => (tag === 'canvas' ? make() : fakeElement()), createTextNode: (data) => ({ data }) });
  globalThis.Node = Object;
  let state = { ...initialState(), phase: 'ready', head: { state: 'ready', profile: 'h', projectId: 'p-head' } };
  let render;
  const root = fakeElement();
  const office = mountOffice(root, {
    store: { get: () => state, subscribe: (fn) => { render = fn; return () => { render = null; }; } }, now: () => NOON,
    window: { document: Object.assign(fakeElement(), { visibilityState: 'visible' }), performance: { now: () => clock.now } },
  });
  const [box] = root.children;
  return { office, box, setupNote: box.children[1], run, set(change) { state = { ...state, ...change }; render?.(state); } };
}

const SIGNALS = { asked: false, awaitingReply: false, working: false };
const sameCells = (canvas, name, index) => assert.deepEqual([...canvas.cells].sort(), [...expectedCells(name, index)].sort(), `${name} ${index}`);

test('컷마다 칸의 타일 번호를 나온 차례대로 세고 투명한 칸은 비운다', () => {
  const tables = cellTables({ grid: [2, 2], frames: [[0, 1, 2, -4], [3, 1], [-1], []] });
  assert.deepEqual(tables.map((table) => [...table]), [[0, 1, 2, -1], [0, 4, 2, 3], [-1, 4, 2, 3], [-1, 4, 2, 3]]);
});

test('첫 묶음과 낮밤을 다 받기 전에는 그리지 않고, 나머지는 골라진 때만 받는다', async () => {
  const office = setup({ random: () => 0.6 }); // 휴대폰 2바퀴 → 졸기
  const release = office.hold(/^daylight\/ufo/);
  assert.deepEqual(office.log.requests, [], '켜기 전에는 받지 않는다');
  office.player.setActive(true);
  await office.run(500);
  const first = ['phone.json', 'phone.webp', ...ART_NAMES.map((name) => `daylight/${name}.png`)];
  assert.deepEqual([...office.log.requests].sort(), first.sort());
  assert.equal(office.canvas.blits.length, 0);

  release();
  await office.run(200);
  assert.ok(office.canvas.blits.length > 0);
  assert.equal(office.picture(), 'phone');
  assert.equal(office.log.requests.length, first.length);

  await office.run(9000);
  assert.deepEqual(office.log.requests.slice(first.length).sort(), ['sleep.json', 'sleep.webp']);
  assert.equal(office.picture(), 'sleep');
});

test('화면의 표와 다른 칸만 그리고, 바뀐 것이 없으면 아무것도 그리지 않는다', async () => {
  const office = setup();
  office.player.setActive(true);
  await office.run(100);
  let { index } = office.last();
  let { tiles } = office.log;
  let blits = office.canvas.blits.length;
  assert.equal(tiles, CELLS, '첫 컷은 모든 칸');
  let moved = 0;
  let still = 0;
  await office.run(3600, () => {
    const now = office.last().index;
    const [before, after] = [expectedCells('phone', index), expectedCells('phone', now)];
    const changed = [...after].filter(([cell, tile]) => before.get(cell) !== tile).length;
    assert.equal(office.log.tiles - tiles, changed, `${index} → ${now}`);
    if (now === index) still += office.canvas.blits.length === blits;
    else moved += 1;
    ({ tiles } = office.log);
    blits = office.canvas.blits.length;
    index = now;
  });
  assert.ok(moved >= 15, `${moved}번 바뀜`);
  assert.ok(still >= 20, `${still}번은 그대로`);
});

test('시간이 크게 건너뛰어도 고른 컷이 그대로 되살아나고, 앞층의 투명해진 칸은 지워진다', async () => {
  const draws = [0.1, 0.25]; // 휴대폰 1바퀴 → 날파리
  const office = setup({ random: () => draws.shift() ?? 0.1 });
  office.player.setActive(true);
  await office.run(4500);
  assert.equal(office.picture(), 'phone-hunt');
  const seen = new Set();
  for (const jump of [700, 1900, 90, 2600, 1300, 60, 700]) {
    office.clock.now += jump;
    await office.run(60);
    const { index, motion } = office.last();
    assert.equal(motion, 'look');
    assert.equal(office.picture(), 'phone-hunt');
    sameCells(office.scene, 'phone-hunt', index);
    sameCells(office.front, 'phone-hunt-fx', index);
    seen.add(index);
  }
  assert.ok(seen.size >= 6, [...seen].join());
  assert.ok(office.canvas.blits.includes(office.front), '앞층이 화면에 얹혔다');
  await office.run(3000);
  assert.equal(office.picture(), 'phone');
  sameCells(office.scene, 'phone', office.last().index);
});

test('못 받은 동작이 골라지면 글은 바로 바뀌고 앞 동작을 이어 보이다가 다 받으면 바꾼다', async () => {
  const office = setup();
  office.player.setActive(true);
  await office.run(700);
  const release = office.hold(/^work/);
  office.player.setSignals({ ...SIGNALS, working: true });
  const from = office.last().index;
  const indexes = [];
  await office.run(1000, () => indexes.push(office.last().index));
  assert.equal(office.last().motion, 'work');
  assert.equal(office.picture(), 'phone');
  assert.ok(indexes.every((index, at) => index >= (indexes[at - 1] ?? from)), '컷이 되돌아가지 않는다');
  assert.ok(new Set(indexes).size >= 4, indexes.join());

  release();
  await office.run(100);
  assert.equal(office.picture(), 'work');
  sameCells(office.scene, 'work', office.last().index);
});

test('졸기 그림이 오기 전에는 평소 모습의 글을 둔다', async () => {
  const office = setup({ random: () => 0.6 });
  office.player.setActive(true);
  const release = office.hold(/^sleep/);
  await office.run(8500);
  assert.equal(office.asked('sleep.json'), 1);
  assert.equal(office.last().motion, 'look');
  release();
  await office.run(100);
  assert.equal(office.last().motion, 'sleep');
});

test('받기에 실패하면 앞 동작을 유지하고 다음에 골라질 때만 다시 받는다', async () => {
  let isDown = true;
  const office = setup({ fails: (name) => isDown && name.startsWith('work') });
  office.player.setActive(true);
  await office.run(300);
  office.player.setSignals({ ...SIGNALS, working: true });
  await office.run(2000);
  assert.equal(office.asked('work.json'), 1, '골라져 있는 동안 되풀이해 받지 않는다');
  assert.equal(office.picture(), 'phone');

  isDown = false;
  office.player.setSignals(SIGNALS);
  await office.run(200);
  office.player.setSignals({ ...SIGNALS, working: true });
  await office.run(200);
  assert.equal(office.asked('work.json'), 2);
  assert.equal(office.picture(), 'work');
});

test('낮밤 그림 하나를 놓치면 효과 없이 보이고, 바로 한 번과 다음 동작 때 빠진 것만 다시 받는다', async () => {
  let isDown = true;
  const office = setup({ fails: (name) => isDown && name === 'daylight/sun.png' });
  office.player.setActive(true);
  await office.run(2000);
  assert.equal(office.picture(), 'phone');
  assert.equal(office.effects.blits.length, 0);
  assert.equal(office.asked('daylight/sun.png'), 2);
  isDown = false;
  office.player.setSignals({ ...SIGNALS, working: true });
  await office.run(300);
  assert.equal(office.asked('daylight/sun.png'), 3);
  assert.equal(office.asked('daylight/sky.png'), 1);
  assert.ok(office.effects.blits.length > 0);
});

test('멈추면 타이머도 그리기도 없고, 다시 켜면 이어진다', async () => {
  const office = setup();
  office.player.setActive(true);
  await office.run(700);
  const stops = [
    [() => office.player.setActive(false), () => office.player.setActive(true)],
    [() => office.resize(0, 0), () => office.resize(180, 138)], // 키보드가 열려 헤더가 접혔다
  ];
  for (const [stop, start] of stops) {
    stop();
    const { tiles, frames: { length } } = office.log;
    const blits = office.canvas.blits.length;
    assert.equal(office.clock.jobs.size, 0);
    await office.run(2000);
    assert.deepEqual([office.log.tiles, office.log.frames.length, office.canvas.blits.length], [tiles, length, blits]);
    start();
    await office.run(700);
    assert.ok(office.log.frames.length > length);
  }
  office.resize(0, 0);
  office.player.setActive(false);
  office.player.setActive(true);
  assert.equal(office.clock.jobs.size, 0, '접혀 있으면 켜도 돌지 않는다');
  office.resize(180, 138);
  office.player.setActive(true);
  assert.equal(office.clock.jobs.size, 1, '겹쳐 돌지 않는다');
  office.player.destroy();
  assert.equal(office.clock.jobs.size, 0);
});

test('초당 20번 넘게 그리지 않는다', async () => {
  const office = setup();
  office.player.setActive(true);
  await office.run(300);
  let steps = 0;
  office.player.setPointer({ x: 1, y: 1 });
  await office.run(4000, () => { steps += 1; });
  assert.ok(steps / 2 <= 81 && steps / 2 >= 75, `${steps / 2}번`); // 한 번에 타이머와 화면 갱신이 하나씩
});

test('동작 줄이기면 첫 컷에 머물고 1초마다 신호만 확인한다', async () => {
  const office = setup({ reduced: true });
  office.player.setActive(true);
  await office.run(1500);
  assert.equal(office.picture(), 'phone');
  const { tiles } = office.log;
  let steps = 0;
  await office.run(6000, () => { steps += 1; });
  assert.ok(steps / 2 <= 7, `${steps / 2}번`);
  assert.equal(office.log.tiles, tiles);
  assert.deepEqual(office.last(), { motion: 'look', index: 0 });
  office.player.setSignals({ ...SIGNALS, awaitingReply: true });
  await office.run(2200);
  assert.deepEqual(office.last(), { motion: 'glasses', index: 0 });
  assert.equal(office.picture(), 'glasses');
});

test('손가락 쪽을 보고, 손을 떼고 2.5초가 지나면 평소 모습으로 돌아온다', async () => {
  const office = setup();
  office.player.setActive(true);
  await office.run(300);
  office.player.setPointer({ x: 60, y: 200 });
  await office.run(60);
  office.player.setPointer({ x: 60, y: 201 }); // 시선 기준점(60, 약 89)의 바로 아래
  await office.run(200);
  assert.equal(office.picture(), 'look');
  assert.equal(office.last().index, 16);
  office.player.setPointer(null);
  await office.run(2700);
  assert.equal(office.picture(), 'phone');
});

test('상태 글은 듣기 시작할 때 바로, 그 뒤에는 동작이 바뀔 때만 알린다', async () => {
  const { office, box, setupNote, run, set } = mounted();
  const seen = [];
  const off = office.onStatus((status) => seen.push(status));
  assert.deepEqual(seen, [{ text: '쉬는 중', motion: 'look' }]);
  await run(1000);
  assert.equal(seen.length, 1, '컷만 바뀌면 알리지 않는다');

  set({ projects: [{ id: 'p2', status: 'BOARDING' }] });
  await run(300);
  assert.deepEqual(seen.slice(1), [{ text: '작업 중', motion: 'work' }]);
  assert.equal(box.attributes['aria-label'], '관제실, 작업 중');

  set({ head: { state: 'missing', profile: null, projectId: null } });
  assert.equal(box.names.has('office-off'), true);
  assert.equal(setupNote.hidden, false);
  assert.match(box.attributes['aria-label'], /헤드를 지정하세요$/);

  set({ expired: true });
  assert.equal(setupNote.hidden, true, '연결이 끊긴 때에는 헤드 안내를 보이지 않는다');

  const { length } = seen;
  off();
  set({ expired: false, head: { state: 'ready', profile: 'h', projectId: 'p-head' } });
  assert.equal(seen.length, length);
  office.destroy();
});

test('신호는 모든 프로젝트의 대기와 보안 입력, 열린 주제의 답, 헤드 밖 프로젝트의 작업에서 정한다', () => {
  const base = {
    ...initialState(), phase: 'ready', topicId: 't1', head: { state: 'ready', profile: 'h', projectId: 'p-head' },
    projects: [{ id: 'p-head', status: 'STANDBY' }, { id: 'p2', status: 'STANDBY' }],
    topics: { ...initialState().topics, items: [{ id: 't1', status: 'BOARDING' }, { id: 't2', status: 'BOARDING' }] },
  };
  const chat = (...items) => ({ ...base.chat, topicId: 't1', items });
  const on = (change) => Object.entries(officeSignals({ ...base, ...change })).filter(([, value]) => value).map(([name]) => name);
  assert.deepEqual(on({}), []);
  assert.deepEqual(on({ pending: [{ id: 'a', project_id: 'p2', topic_id: 'x' }] }), ['asked']);
  assert.deepEqual(on({ secure: { ...base.secure, items: [{ id: 's' }] } }), ['asked']);
  assert.deepEqual(on({ cardTopicIds: ['t9'] }), [], '고객 카드는 펫의 신호가 아니다');
  assert.deepEqual(on({ projects: [{ id: 'p2', status: 'BOARDING' }] }), ['working']);
  assert.deepEqual(on({ projects: [{ id: 'p-head', status: 'BOARDING' }] }), [], '맥의 프로젝트 목록에는 헤드가 없다');
  assert.deepEqual(on({ chat: chat({ author_kind: 'user', state: 'completed' }) }), ['awaitingReply']);
  assert.deepEqual(on({ chat: chat({ author_kind: 'agent', state: 'streaming' }, { author_kind: 'agent', state: 'completed' }) }), ['awaitingReply']);
  assert.deepEqual(on({ chat: chat({ author_kind: 'user', state: 'completed' }), topicId: 't3' }), []);
  assert.deepEqual(on({ pending: [{ id: 'a' }], expired: true }), []);
  assert.deepEqual(on({ pending: [{ id: 'a' }], phase: 'login' }), []);
});
