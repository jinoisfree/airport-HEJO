// 관제실 낮밤. 계산은 맥 원본으로 만든 기록(scripts/webapp/daylight_trace/trace.sh)과, 그리기는 기록하는 가짜 판으로 대조한다.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';

// 한국이 아닌 시간대로 고정한다. 기기의 현지 시각을 쓰면 모두 어긋난다.
process.env.TZ = 'America/Los_Angeles';

const created = [];
globalThis.document = { createElement: (tag) => { assert.equal(tag, 'canvas'); const canvas = fakeCanvas(); created.push(canvas); return canvas; } };

const { ART_NAMES, daylight, drawBehind, drawFront, gridDate, redrawRate } = await import('../../dashboard/webapp/js/office/daylight.js');

const record = JSON.parse(readFileSync(new URL('./fixtures/office-daylight.json', import.meta.url), 'utf8'));
const near = (actual, expected, what, limit = 1e-6) => assert.ok(Math.abs(actual - expected) <= limit, `${what}: ${actual} != ${expected}`);

// ---- 계산 ----

test('기록이 지금의 맥 원본으로 만든 것이다', () => {
  const source = readFileSync(new URL('../../../apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeDaylight.swift', import.meta.url));
  assert.equal(createHash('sha256').update(source).digest('hex'), record.sha256, 'bash scripts/webapp/daylight_trace/trace.sh 로 다시 만든다');
});

test('네 계절의 하루, 경계 시각, 동작 줄이기, 비행체가 맥 기록과 1e-6 안에서 같다', () => {
  assert.deepEqual(record.runs.map(({ seed }) => seed), [0, 4821, 99999]);
  const seen = { rows: 0, reduced: 0, flights: 0 };
  for (const { seed, rows } of record.runs) {
    for (const [ms, reduced, hour, seconds, coffee, snack, darkness, predawn, lights, roomTint, name, progress, rate, grid] of rows) {
      const at = `seed ${seed}, ${ms}`;
      const state = daylight(ms, { reduced, seed });
      near(state.hour, hour, `${at} hour`);
      near(state.seconds, seconds, `${at} seconds`);
      near(state.darkness, darkness, `${at} darkness`);
      near(state.predawn, predawn, `${at} predawn`);
      near(state.lights, lights, `${at} lights`);
      near(state.roomTint, roomTint, `${at} roomTint`);
      assert.equal(state.reduced, reduced, at);
      assert.equal(state.coffee, coffee, `${at} coffee`);
      assert.equal(state.snack, snack, `${at} snack`);
      assert.equal(state.flight?.name ?? null, name, `${at} flight`);
      if (name) near(state.flight.progress, progress, `${at} progress`);
      assert.equal(redrawRate(ms, reduced, seed), rate, `${at} rate`);
      near(gridDate(ms, reduced, seed) / 1000, grid, `${at} grid`);
      seen.rows++;
      if (reduced) seen.reduced++;
      if (name) seen.flights++;
    }
  }
  assert.ok(seen.rows > 1100 && seen.reduced >= 96 && seen.flights > 90, JSON.stringify(seen));
});

test('구간마다 비행체가 맥과 같은 초에 같은 이름으로 나온다', () => {
  const names = new Set();
  for (const { seed, plans } of record.runs) {
    for (const [slot, second, name] of plans) {
      const start = (slot * 75 + second) * 1000;
      assert.deepEqual(daylight(start, { seed }).flight, { name, progress: 0 }, `seed ${seed}, 구간 ${slot}`);
      assert.equal(daylight(start + 11999, { seed }).flight.name, name);
      assert.equal(daylight(start + 12000, { seed }).flight?.progress ?? 0, 0, '12초 뒤에 끝난다');
      names.add(name);
    }
  }
  assert.deepEqual([...names].sort(), ['land', 'ship', 'side', 'take', 'ufo']);
});

test('seed를 주지 않으면 페이지마다 정한 하나를 세 함수가 함께 쓴다', () => {
  const noon = 1797865200000 + 12 * 3600000;
  const flying = Array.from({ length: 150 }, (_, i) => noon + i * 1000).filter((ms) => daylight(ms).flight);
  assert.equal(flying.length, 24, '75초마다 12초');
  for (const ms of flying) {
    assert.equal(redrawRate(ms, false), 20);
    assert.equal(gridDate(ms + 30, false), ms);
  }
});

// ---- 그리기 ----

function fakeCanvas() {
  const canvas = { width: 300, height: 150, log: [], isFake: true };
  const kept = ['globalAlpha', 'globalCompositeOperation', 'fillStyle', 'strokeStyle', 'lineWidth', 'imageSmoothingQuality'];
  const saved = [];
  const write = (op, args) => canvas.log.push({ op, args, alpha: ctx.globalAlpha, mode: ctx.globalCompositeOperation, fill: ctx.fillStyle });
  const ctx = {
    canvas, globalAlpha: 1, globalCompositeOperation: 'source-over', fillStyle: '', strokeStyle: '', lineWidth: 1, imageSmoothingQuality: 'low',
    save() { saved.push(kept.map((key) => ctx[key])); },
    restore() { saved.pop().forEach((value, i) => { ctx[kept[i]] = value; }); },
    createLinearGradient: (...line) => {
      const gradient = { line, stops: [], addColorStop(at, color) { this.stops.push([at, color]); } };
      write('gradient', [gradient]);
      return gradient;
    },
    // 판을 비우면 앞서 그린 것은 없어진다.
    clearRect(...args) { canvas.log.length = 0; write('clearRect', args); },
    getDepth: () => saved.length,
  };
  for (const op of ['setTransform', 'scale', 'translate', 'rotate', 'beginPath', 'closePath', 'arc', 'moveTo', 'lineTo', 'fill', 'stroke', 'fillRect', 'drawImage']) {
    ctx[op] = (...args) => write(op, args);
  }
  canvas.getContext = () => ctx;
  return canvas;
}

const art = Object.fromEntries(ART_NAMES.map((name) => [name, { name }]));
const FRAME = { width: 432, height: 309, scale: 1, visibleHeight: 309, picture: 'phone' };
const kst = (hour) => 1797865200000 + hour * 3600000;

function paint(state, frame = {}, sprites = art) {
  const canvas = fakeCanvas();
  const ctx = canvas.getContext();
  const whole = { ...FRAME, ...frame };
  drawBehind(ctx, state, sprites, whole);
  drawFront(ctx, state, sprites, whole);
  assert.equal(ctx.getDepth(), 0, 'ctx를 받은 그대로 돌려준다');
  return canvas.log;
}

const SKIES = {
  'rgb(5 15 59)': '밤', 'rgb(255 141 40)': '노을빛', 'rgb(115 199 255)': '낮 하늘', 'rgb(97 85 245)': '노을 하늘',
  'rgb(0 136 255)': '새벽 하늘', 'rgb(8 15 51)': '밤 하늘', 'rgb(0 0 0)': '깊은 밤 하늘',
};
const stopsOf = (canvas) => canvas.log.find(({ op }) => op === 'gradient')?.args[0].stops;

/** 판에 얹은 것을 이름과 투명도로 줄인다. */
function outline(log) {
  return log.flatMap(({ op, args, alpha, fill }) => {
    const shown = Number(alpha.toFixed(4));
    if (op === 'fillRect') return [`방 ${fill} ${shown}`];
    if (op === 'stroke') return [`김 ${shown}`];
    if (op !== 'drawImage') return [];
    const [image] = args;
    if (!image.isFake) return [`${image.name} ${shown}`];
    const stops = stopsOf(image);
    if (stops) return [`${SKIES[stops[0][1]]} ${shown}`];
    return [`${image.log.some((item) => item.args[0]?.name === 'cloud') ? '하늘 안' : '창밖'} ${shown}`];
  });
}
const layerOf = (log, sprite) => log.find(({ op, args }) => op === 'drawImage' && args[0].isFake && args[0].log.some((item) => item.args[0]?.name === sprite)).args[0].log;
const outsideOf = (log) => log.filter(({ op, args }) => op === 'drawImage' && args[0].isFake && !stopsOf(args[0])).at(-1).args[0].log;
/** 가운데 좌표와 크기 */
const placed = ({ args: [, x, y, w, h] }) => [x + w / 2, y + h / 2, w, h].map((value) => Number(value.toFixed(6)));

test('낮: 낮 하늘과 구름, 꺼진 천장 등, 커피만 그린다', () => {
  const log = paint(daylight(kst(12), { reduced: true }));
  assert.deepEqual(outline(log), ['낮 하늘 1', '하늘 안 1', 'panel0 1', 'cup6 1']);
  const clouds = layerOf(log, 'cloud').filter(({ args }) => args[0]?.name === 'cloud');
  assert.deepEqual(clouds.map(placed), [[-54, 33, 73, 36], [81, 58, 73, 36], [216, 25, 73, 36], [351, 49, 73, 36]]);
  assert.ok(clouds.every(({ alpha }) => alpha === 0.9));
  assert.deepEqual(placed(log.find(({ args }) => args[0]?.name === 'cup6')), [44, 271.5, 38, 55]);
});

test('밤: 방의 남색부터 라면의 김까지 맥과 같은 차례와 투명도로 겹친다', () => {
  const log = paint(daylight(kst(22), { reduced: true }));
  assert.deepEqual(outline(log), [
    '방 rgb(97 85 245) 0.08', '밤 0.73', '낮 하늘 1', '밤 하늘 1', '하늘 안 1', '창밖 1',
    'panel0 1', 'panel1 1', 'cup15 1', 'ramen 1', '김 0.78', '김 0.78', '김 0.78',
  ]);
  const midnight = outline(paint(daylight(kst(0), { reduced: true })));
  assert.equal(midnight[4], '깊은 밤 하늘 0.76', '별보다 먼저 깔린다');
});

test('노을과 새벽: 해의 자리와 하늘 색이 다르다', () => {
  const dusk = paint(daylight(kst(18), { reduced: true }));
  assert.deepEqual(outline(dusk), [
    '방 rgb(97 85 245) 0.0972', '노을빛 0.23', '밤 0.365', '낮 하늘 1', '노을 하늘 1', '밤 하늘 0.18', '하늘 안 1', '창밖 1',
    'panel0 1', 'panel1 0.48', 'cup11 1',
  ]);
  assert.deepEqual(placed(layerOf(dusk, 'sun').find(({ args }) => args[0]?.name === 'sun')), [281, 90, 62, 62]);
  const dawn = paint(daylight(kst(6.5), { reduced: true }));
  assert.ok(outline(dawn).includes('새벽 하늘 0.7059'));
  assert.deepEqual(placed(layerOf(dawn, 'sun').find(({ args }) => args[0]?.name === 'sun')), [202, 68.5, 62, 62]);
});

test('밤하늘: 별 46개는 반짝이고, 달은 별 위 구름 아래에 있다', () => {
  const state = daylight(kst(22) + 250, { seed: 0 });
  const sky = layerOf(paint(state), 'cloud');
  const stars = sky.filter(({ op, args }) => op === 'arc' && args[2] === 0.95);
  assert.equal(stars.length, 46);
  for (const [i, { args: [x, y], alpha }] of stars.entries()) {
    assert.deepEqual([x, y], [i * 137 % 432, i * i * 17 % 101 + 12]);
    near(alpha, 0.7 + 0.28 * Math.sin(state.seconds + x), `별 ${i}`);
  }
  const [outer, inner] = sky.filter(({ op, args }) => op === 'arc' && args[2] > 10);
  assert.deepEqual(outer.args.slice(0, 3), [344, 34, 12]);
  assert.deepEqual(inner.args.slice(0, 3), [338, 29, 11]);
  // 두 호의 끝이 만나야 초승달이 닫힌다.
  const tip = ([x, y, r, from, to], angle) => [x + r * Math.cos(angle === 'from' ? from : to), y + r * Math.sin(angle === 'from' ? from : to)];
  for (const [a, b] of [['to', 'from'], ['from', 'to']]) {
    const [p, q] = [tip(outer.args, a), tip(inner.args, b)];
    near(p[0], q[0], '달 끝 x', 1e-9);
    near(p[1], q[1], '달 끝 y', 1e-9);
  }
  const moonFill = sky.findLast(({ op }) => op === 'fill');
  assert.equal(moonFill.fill, 'rgb(255 204 0)');
  assert.ok(sky.indexOf(moonFill) > sky.indexOf(stars.at(-1)) && sky.indexOf(moonFill) < sky.findIndex(({ args }) => args[0]?.name === 'cloud'));
  near(sky.find(({ args }) => args[0]?.name === 'cloud').alpha, 0.14, '밤 구름');
  // 하늘은 창과 하늘 가림 그림을 모두 거친다.
  assert.deepEqual(sky.filter(({ mode, op }) => op === 'drawImage' && mode === 'destination-in').map(({ args }) => args[0].name), ['window-idle', 'sky']);
});

test('활주로 불빛 20쌍은 창 안에만, 주황 위에 노랑으로 놓인다', () => {
  const outside = outsideOf(paint(daylight(kst(22), { reduced: true })));
  const dots = outside.filter(({ op }) => op === 'arc').map(({ args: [x, y, r], alpha, fill }) => [x, y, r, alpha, fill]);
  assert.equal(dots.length, 40);
  assert.deepEqual(dots.slice(0, 4), [
    [236, 135, 3, 0.36, 'rgb(255 141 40)'], [236, 135, 1, 1, 'rgb(255 204 0)'],
    [257, 135, 3, 0.36, 'rgb(255 141 40)'], [257, 135, 1, 1, 'rgb(255 204 0)'],
  ]);
  assert.deepEqual(outside.filter(({ mode, op }) => op === 'drawImage' && mode === 'destination-in').map(({ args }) => args[0].name), ['window-idle']);
});

test('비행체 다섯 가지가 맥의 길을 따라간다', () => {
  // 맥 원본의 식에 진행도를 넣어 따로 계산한 값: [가운데 x, 가운데 y, 폭, 높이, 기울기]. top은 19.
  const paths = [
    ['side', 0.5, [216, 62.5, 86, 52, -0.12]],
    ['take', 0.55, [247, 128, 70, 42, 0]],
    ['take', 1, [247, -42, 25, 15, 0]],
    ['land', 0, [197, -30, 28, 16.8, 0]],
    ['land', 1, [338, 233, 128, 76.8, 0]],
    ['ufo', 0.2, [370, 59 + 5 * Math.sin(4.8), 77, 46, 0]],
    ['ufo', 1, [340, 233 + 5 * Math.sin(24), 77, 46, 0]],
    ['ship', 0, [342, 225, 75, 45, -0.92]],
    ['ship', 1, [480, -33, 75, 45, -0.92]],
  ];
  for (const [name, progress, expected] of paths) {
    const state = { ...daylight(kst(12), { reduced: true }), flight: { name, progress } };
    const outside = outsideOf(paint(state, { visibleHeight: 290 }));
    const at = outside.findIndex(({ args }) => args[0]?.name === name);
    const [x, y, w, h] = placed(outside[at]);
    const move = outside.find(({ op }) => op === 'translate')?.args ?? [0, 0];
    const angle = outside.find(({ op }) => op === 'rotate')?.args[0] ?? 0;
    [x + move[0], y + move[1], w, h, angle].forEach((value, i) => near(value, expected[i], `${name} ${progress} [${i}]`));
  }
});

test('보이는 높이가 줄면 천장 등·구름·달·하늘 색이 함께 내려온다', () => {
  const log = paint(daylight(kst(22), { reduced: true }), { width: 216, height: 154.5, visibleHeight: 138 });
  assert.deepEqual(log.find(({ op }) => op === 'scale').args, [0.5, 0.5]);
  assert.deepEqual(placed(log.find(({ args }) => args[0]?.name === 'panel0')), [216, 41.5, 432, 17]);
  const sky = layerOf(log, 'cloud');
  assert.equal(placed(sky.find(({ args }) => args[0]?.name === 'cloud'))[1], 66);
  assert.equal(sky.find(({ op, args }) => op === 'arc' && args[2] === 12).args[1], 67);
  const night = log.find(({ args }) => args[0]?.isFake && stopsOf(args[0])).args[0].log.find(({ op }) => op === 'gradient');
  assert.deepEqual(night.args[0].line, [0, 33, 0, 125]);
});

test('창 가림 그림은 보이는 동작을 따르고, 색은 맥의 밝은·어두운 화면 값이다', () => {
  for (const [picture, name] of [['work', 'window-work'], ['glasses', 'window-glasses'], ['phone-hunt', 'window-idle'], [undefined, 'window-idle']]) {
    const log = paint(daylight(kst(22), { reduced: true }), { picture });
    for (const { args } of log.filter((item) => item.args[0]?.isFake)) {
      assert.equal(args[0].log.find(({ mode }) => mode === 'destination-in').args[0].name, name, `${picture}`);
    }
  }
  const css = (rgb) => `rgb(${rgb.join(' ')})`;
  for (const dark of [false, true]) {
    const { indigo, orange, yellow, blue } = record.colors[dark ? 'dark' : 'light'];
    const skies = (hour) => paint(daylight(kst(hour), { reduced: true }), { dark }).filter((item) => item.args[0]?.isFake).map(({ args }) => stopsOf(args[0])?.map((stop) => stop[1]));
    assert.deepEqual(skies(18)[0], [css(orange), css(orange)]);
    assert.deepEqual(skies(18)[3], [css(indigo), css(orange), css(yellow)]);
    assert.deepEqual(skies(6)[3], [css(blue), 'rgb(255 186 150)', css(yellow)]);
  }
});

test('앞층은 맨 위에 그리고 방의 남색만 같은 양으로 입힌다', () => {
  const foreground = { name: '날파리' };
  const log = paint(daylight(kst(22), { reduced: true }), { foreground });
  const [, tint] = log.slice(log.findIndex(({ args }) => args[0] === foreground)).filter(({ op }) => op === 'drawImage');
  assert.equal(outline(log).indexOf('날파리 1'), outline(log).length - 2);
  near(tint.alpha, 0.08, '남색');
  const [fill, mask] = tint.args[0].log.filter(({ op }) => op === 'fillRect' || op === 'drawImage');
  assert.equal(fill.fill, 'rgb(97 85 245)');
  assert.ok(mask.mode === 'destination-in' && mask.args[0] === foreground);
  assert.deepEqual(outline(paint(daylight(kst(12), { reduced: true }), { foreground })).slice(-1), ['날파리 1'], '낮에는 입히지 않는다');
});

test('낮밤 그림이 하나라도 없으면 효과 없이 앞층만 그린다', () => {
  const foreground = { name: '날파리' };
  const state = daylight(kst(22), { reduced: true });
  for (const sprites of [null, { ...art, cup3: undefined }]) {
    assert.deepEqual(outline(paint(state, { foreground }, sprites)), ['날파리 1']);
    assert.deepEqual(paint(state, {}, sprites), []);
  }
});

test('이어 그릴 때 판과 하늘 색을 새로 만들지 않는다', () => {
  const at = (ms) => paint(daylight(kst(22) + ms, { seed: 0 }));
  at(0);
  const before = created.length;
  const skies = (log) => log.filter(({ args }) => args[0]?.isFake && stopsOf(args[0])).map(({ args }) => args[0].log.find(({ op }) => op === 'gradient').args[0]);
  const first = skies(at(100));
  const second = skies(at(200));
  assert.equal(created.length, before);
  assert.equal(first.length, 3);
  first.forEach((gradient, i) => assert.equal(second[i], gradient));
  const other = skies(paint(daylight(kst(22), { seed: 0 }), { picture: 'work' }));
  assert.notEqual(other[0], first[0], '창 가림이 바뀌면 다시 오린다');
});
