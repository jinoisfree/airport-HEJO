// 관제실 창밖의 낮과 밤. 맥 Pet/Office/OfficeDaylight.swift의 계산과 그리기를 옮겼다.
// 맥과 같이 기기의 시간대와 상관없이 언제나 한국 시각(UTC+9)으로 그린다.

/**
 * @typedef {object} Daylight 한 시각의 상태값. 이름과 뜻은 맥 `OfficeDaylight`와 같다.
 * @property {number} hour 한국 시각 0 이상 24 미만
 * @property {number} seconds 1970년부터의 초. 동작 줄이기면 0(구름·별·김이 멈춘다)
 * @property {boolean} reduced
 * @property {number} coffee 컵 그림 번호 0~16
 * @property {boolean} snack 라면과 김이 보이는 시간대(20시~3시)
 * @property {number} darkness 0~1
 * @property {number} predawn 0~1
 * @property {number} lights 0~1
 * @property {number} roomTint 방 전체에 입히는 남색의 양
 * @property {{name: string, progress: number}|null} flight 지나가는 비행체
 *
 * @typedef {object} Frame 그릴 영역. ctx의 지금 변환에서 (0, 0)부터 (width, height)까지가 432×309 장면 전체다.
 *   칸이 장면보다 작으면 부르는 쪽이 ctx를 옮겨 놓고 부른다(맥은 아래쪽에 붙이고 위와 양옆을 자른다).
 * @property {number} width 장면 전체의 폭
 * @property {number} height 장면 전체의 높이
 * @property {number} scale 1단위가 몇 픽셀인지. 안쪽 판의 해상도에만 쓴다. ctx를 키우지는 않는다.
 * @property {number} [visibleHeight] 아래쪽부터 실제로 보이는 높이. 천장 등·구름·달이 이 위쪽 끝에 맞춰 내려온다. 없으면 height
 * @property {string} [picture] 보이는 그림의 동작 이름(`work`, `glasses`, …). 창 가림 그림을 고른다.
 * @property {CanvasImageSource|null} [foreground] 앞층 그림(432×309 비율, 투명). drawFront만 쓴다.
 * @property {boolean} [dark] 어두운 화면인지. 맥 시스템 색이 밝고 어두움에 따라 조금 다르다.
 *
 * 차례: 바탕 그림 → drawBehind → drawFront. 두 함수는 위에 덧칠만 하므로 투명한 판에 그려 두었다가
 * 바탕 그림 위에 얹어도 된다. `daylight`에는 `gridDate`가 준 시각을 넣고, `seed`는 세 함수에 같은 값을 준다.
 */

/** W/office/daylight/ 의 그림 이름(확장자 없음). art는 이 이름 → 그림이고, 하나라도 없으면 맥처럼 효과를 그리지 않는다. */
export const ART_NAMES = ['sky', 'window-work', 'window-idle', 'window-glasses',
  'cloud', 'sun', 'panel0', 'panel1', 'ramen', 'take', 'land', 'side', 'ship', 'ufo',
  ...Array.from({ length: 17 }, (_, i) => `cup${i}`)];

const WIDTH = 432;
const HEIGHT = 309;
const FULL_TURN = Math.PI * 2;

// 페이지마다 한 번 정한다. 같은 구간을 다시 그려도 기체가 바뀌지 않는다.
const pageSeed = Math.floor(Math.random() * 100000);

const clamp = (value) => Math.min(1, Math.max(0, value));

// MARK: 계산

const MASK = 0xffffffffffffffffn;
const rotate = (value, bits) => ((value << bits) | (value >> (64n - bits))) & MASK;

/** Swift `Hasher`(SipHash-1-3, 열쇠 0)에 정수 둘을 넣은 값의 아래 63비트. 맥 기록과 대조할 수 있게 같은 계산을 쓴다. */
function hash(first, second) {
  let a = 0x736f6d6570736575n;
  let b = 0x646f72616e646f6dn;
  let c = 0x6c7967656e657261n;
  let d = 0x7465646279746573n;
  const round = () => {
    a = (a + b) & MASK; b = rotate(b, 13n) ^ a; a = rotate(a, 32n);
    c = (c + d) & MASK; d = rotate(d, 16n) ^ c;
    a = (a + d) & MASK; d = rotate(d, 21n) ^ a;
    c = (c + b) & MASK; b = rotate(b, 17n) ^ c; c = rotate(c, 32n);
  };
  for (const word of [BigInt.asUintN(64, BigInt(first)), BigInt.asUintN(64, BigInt(second)), 16n << 56n]) {
    d ^= word; round(); a ^= word;
  }
  c ^= 0xffn;
  round(); round(); round();
  return (a ^ b ^ c ^ d) & (MASK >> 1n);
}

const FLIGHTS = ['side', 'land', 'take'];

function flightName(roll) {
  if (roll <= 3) return 'ufo';
  return roll <= 7 ? 'ship' : FLIGHTS[roll % 3];
}

// 75초 구간마다 한 번만 계산한다.
const plan = { slot: NaN, seed: NaN, delay: 0, name: '' };

function flightAt(seconds, seed) {
  const slot = Math.floor(seconds / 75);
  if (plan.slot !== slot || plan.seed !== seed) {
    const value = hash(slot, seed);
    plan.slot = slot;
    plan.seed = seed;
    plan.delay = Number(value % 48n);
    plan.name = flightName(Number(value / 48n % 100n));
  }
  const progress = (seconds - slot * 75 - plan.delay) / 12;
  return progress >= 0 && progress < 1 ? { name: plan.name, progress } : null;
}

const hourAt = (time) => ((time / 3600 + 9) % 24 + 24) % 24;
const isSnackTime = (hour) => hour >= 20 || hour < 3;

/** @returns {Daylight} */
export function daylight(dateMs, { reduced = false, seed = pageSeed } = {}) {
  const time = dateMs / 1000;
  const hour = hourAt(time);
  const evening = hour < 12 ? hour + 24 : hour;
  const darkness = clamp(Math.min(evening - 17, 31 - evening) / 2);
  const lights = clamp((darkness - 0.42) * 6);
  return {
    hour,
    seconds: reduced ? 0 : time,
    reduced,
    coffee: Math.trunc(Math.min(16, ((hour + 19) % 24) * 16 / 18)),
    snack: isSnackTime(hour),
    darkness,
    predawn: hour >= 23 ? hour - 23 : clamp(6 - hour),
    lights,
    roomTint: darkness * (0.30 - 0.22 * lights),
    flight: reduced ? null : flightAt(time, seed),
  };
}

/** 효과를 다시 그리는 초당 횟수: 동작 줄이기 1, 비행체가 지나가면 20, 김이 보이면 10, 그 밖 4. */
export function redrawRate(dateMs, reduced, seed = pageSeed) {
  if (reduced) return 1;
  const time = dateMs / 1000;
  if (flightAt(time, seed)) return 20;
  return isSnackTime(hourAt(time)) ? 10 : 4;
}

/** 다시 그리는 격자로 내려 맞춘 시각(ms). 이 값이 앞서 그린 값과 같으면 다시 그리지 않아도 된다. */
export function gridDate(dateMs, reduced, seed = pageSeed) {
  const rate = redrawRate(dateMs, reduced, seed);
  return Math.floor(dateMs / 1000 * rate) * (1000 / rate);
}

// MARK: 그리기

// macOS 27.2의 SwiftUI 시스템 색. 기록(T/fixtures/office-daylight.json)의 colors와 같다.
const COLORS = {
  light: { indigo: 'rgb(97 85 245)', orange: 'rgb(255 141 40)', yellow: 'rgb(255 204 0)', blue: 'rgb(0 136 255)' },
  dark: { indigo: 'rgb(109 124 255)', orange: 'rgb(255 146 48)', yellow: 'rgb(255 214 0)', blue: 'rgb(0 145 255)' },
};

const STARS = Array.from({ length: 46 }, (_, i) => ({ x: i * 137 % WIDTH, y: i * i * 17 % 101 + 12 }));
const CLOUD_TOPS = [33, 58, 25, 49];
const RUNWAY = Array.from({ length: 10 }, (_, i) => (i / 10) ** 1.75)
  .flatMap((f) => [236 + 28 * f, 257 + 128 * f].map((x) => ({ x, y: 135 + 68 * f, r: 1 + f })));

// 초승달: 반지름 12인 원에서 (-6, -5)에 있는 반지름 11인 원을 뺀 모양. 두 원이 만나는 각도로 두 호를 잇는다.
const MOON = (() => {
  const gap = Math.hypot(6, 5);
  return {
    axis: Math.atan2(-5, -6),
    outer: Math.acos((144 + gap * gap - 121) / (24 * gap)),
    inner: Math.acos((121 + gap * gap - 144) / (22 * gap)),
  };
})();

/** 432×309 좌표를 쓰는 안쪽 판을 비워서 준다. 관제실은 하나뿐이라 이름마다 한 장을 계속 다시 쓴다. */
const layers = {};

function openLayer(name, frame) {
  if (!layers[name]) {
    const canvas = document.createElement('canvas');
    layers[name] = { canvas, ctx: canvas.getContext('2d') };
  }
  const { canvas, ctx } = layers[name];
  const width = Math.max(1, Math.ceil(frame.width * frame.scale));
  const height = Math.max(1, Math.ceil(frame.height * frame.scale));
  if (canvas.width !== width || canvas.height !== height) {
    canvas.width = width;
    canvas.height = height;
  }
  ctx.setTransform(width / WIDTH, 0, 0, height / HEIGHT, 0, 0);
  ctx.globalAlpha = 1;
  ctx.globalCompositeOperation = 'source-over';
  ctx.imageSmoothingQuality = 'high';
  ctx.clearRect(0, 0, WIDTH, HEIGHT);
  return layers[name];
}

/** 판에 그린 것을 가림 그림의 알파만큼만 남긴다. */
function crop({ canvas, ctx }, mask) {
  ctx.globalAlpha = 1;
  ctx.globalCompositeOperation = 'destination-in';
  ctx.drawImage(mask, 0, 0, WIDTH, HEIGHT);
  return canvas;
}

function cover(ctx, image, opacity = 1) {
  ctx.globalAlpha = opacity;
  ctx.drawImage(image, 0, 0, WIDTH, HEIGHT);
}

// 창밖에 입히는 색: 이름 → 하늘에만 입히는지, 위에서 아래로의 색.
const TINTS = {
  warm: { isSky: false, colors: ({ orange }) => [orange, orange] },
  night: { isSky: false, colors: () => ['rgb(5 15 59)', 'rgb(5 15 59)'] },
  daySky: { isSky: true, colors: () => ['rgb(115 199 255)', 'rgb(163 217 255)', 'rgb(255 255 255)'] },
  duskSky: { isSky: true, colors: ({ indigo, orange, yellow }) => [indigo, orange, yellow] },
  dawnSky: { isSky: true, colors: ({ blue, yellow }) => [blue, 'rgb(255 186 150)', yellow] },
  nightSky: { isSky: true, colors: ({ indigo }) => ['rgb(8 15 51)', indigo] },
  predawnSky: { isSky: true, colors: () => ['rgb(0 0 0)', 'rgb(15 33 69)'] },
};

// 색마다 가림 그림대로 미리 오려 둔 판. 맥은 칠할 때마다 따로 오리므로, 한꺼번에 오리면 창틀의 부드러운 가장자리가 달라진다.
// 아래 값이 바뀌면 다시 만들고, 그 밖에는 투명도만 바꿔 얹는다.
const view = { art: null, pane: null, top: NaN, dark: false, width: 0, height: 0, scale: 0, version: 0 };

function setView(art, pane, top, { dark = false, width, height, scale }) {
  if (view.art === art && view.pane === pane && view.top === top && view.dark === dark
    && view.width === width && view.height === height && view.scale === scale) return;
  Object.assign(view, { art, pane, top, dark, width, height, scale });
  view.version++;
}

function tint(ctx, name, opacity) {
  if (opacity <= 0) return;
  if (layers[name]?.version !== view.version) {
    const { isSky, colors } = TINTS[name];
    const layer = openLayer(name, view);
    const fill = layer.ctx.createLinearGradient(0, view.top, 0, 125);
    colors(view.dark ? COLORS.dark : COLORS.light).forEach((color, i, all) => fill.addColorStop(i / (all.length - 1), color));
    layer.ctx.fillStyle = fill;
    layer.ctx.fillRect(0, 0, WIDTH, HEIGHT);
    crop(layer, view.pane);
    if (isSky) crop(layer, view.art.sky);
    layer.version = view.version;
  }
  cover(ctx, layers[name].canvas, opacity);
}

function fillRoom(ctx, color, opacity) {
  if (opacity <= 0) return;
  ctx.globalAlpha = opacity;
  ctx.fillStyle = color;
  ctx.fillRect(0, 0, WIDTH, HEIGHT);
}

function stamp(ctx, sprite, x, y, width, height, opacity = 1, angle = 0) {
  if (opacity <= 0) return;
  ctx.globalAlpha = opacity;
  if (angle === 0) {
    ctx.drawImage(sprite, x - width / 2, y - height / 2, width, height);
    return;
  }
  ctx.save();
  ctx.translate(x, y);
  ctx.rotate(angle);
  ctx.drawImage(sprite, -width / 2, -height / 2, width, height);
  ctx.restore();
}

function dot(ctx, x, y, radius, opacity) {
  ctx.globalAlpha = opacity;
  ctx.beginPath();
  ctx.arc(x, y, radius, 0, FULL_TURN);
  ctx.fill();
}

function drawStars(air, starlight, time) {
  air.fillStyle = 'rgb(255 255 255)';
  for (const { x, y } of STARS) dot(air, x, y, 0.95, starlight * (0.7 + 0.28 * Math.sin(time + x)));
}

function drawMoon(air, y, starlight, color) {
  const { axis, outer, inner } = MOON;
  air.globalAlpha = starlight;
  air.fillStyle = color;
  air.beginPath();
  air.arc(344, y, 12, axis + outer, axis - outer + FULL_TURN);
  air.arc(338, y - 5, 11, axis + Math.PI + inner, axis + Math.PI - inner, true);
  air.closePath();
  air.fill();
}

function drawRunway(outside, dark, colors) {
  for (const { x, y, r } of RUNWAY) {
    outside.fillStyle = colors.orange;
    dot(outside, x, y, r + 2, 0.36 * dark);
    outside.fillStyle = colors.yellow;
    dot(outside, x, y, r, dark);
  }
}

function drawFlight(outside, { name, progress: q }, top, art) {
  const z = Math.max(0, (q - 0.55) / 0.45);
  const early = Math.min(1, q / 0.55);
  const sprite = art[name];
  if (name === 'side') {
    stamp(outside, sprite, 540 * q - 54, top + 58 - 29 * q, 86, 52, 1, -0.12);
  } else if (name === 'take') {
    const k = 1.25 - q;
    stamp(outside, sprite, 325 - 78 * early, 236 - 108 * early - 170 * z * z, 100 * k, 60 * k);
  } else if (name === 'land') {
    const k = 0.28 + q;
    stamp(outside, sprite, 197 + 50 * early + 91 * z, -30 + 158 * early + 105 * z, 100 * k, 60 * k);
  } else if (name === 'ufo') {
    stamp(outside, sprite, 490 - 240 * Math.min(1, q / 0.4) + 90 * z * z,
      top + 40 + 5 * Math.sin(q * 24) + (193 - top) * z * z, 77, 46);
  } else {
    stamp(outside, sprite, 250 + 92 * Math.max(0, 1 - q * 3) + 230 * z,
      225 - 91 * Math.min(1, q * 3) - 167 * z, 75, 45, 1, -0.92);
  }
}

function drawSteam(ctx, time) {
  ctx.globalAlpha = 0.78;
  ctx.strokeStyle = 'rgb(255 255 255)';
  ctx.lineWidth = 1.6;
  for (let i = 0; i < 3; i++) {
    ctx.beginPath();
    for (let j = 0; j <= 16; j++) {
      const x = 78 + i * 6 + 2 * Math.sin(time * 2 + j * 0.32 + i);
      if (j === 0) ctx.moveTo(x, 259); else ctx.lineTo(x, 259 - j);
    }
    ctx.stroke();
  }
}

const hasAll = (art) => ART_NAMES.every((name) => art?.[name]);

/** 바탕 그림 위, 앞층 아래의 효과를 모두 그린다. @param {Daylight} state @param {Frame} frame */
export function drawBehind(ctx, state, art, frame) {
  if (!hasAll(art)) return;
  const { hour, seconds, darkness: dark } = state;
  const colors = frame.dark ? COLORS.dark : COLORS.light;
  const top = Math.max(0, HEIGHT - (frame.visibleHeight ?? frame.height) * HEIGHT / frame.height);
  const dusk = Math.max(0, 1 - Math.abs(hour - 18) / 1.7);
  const dawn = Math.max(0, 1 - Math.abs(hour - 6) / 1.7);
  const warmth = Math.max(dawn, dusk);

  ctx.save();
  ctx.scale(frame.width / WIDTH, frame.height / HEIGHT);
  ctx.imageSmoothingQuality = 'high';
  fillRoom(ctx, colors.indigo, state.roomTint);

  const pane = art[frame.picture === 'work' || frame.picture === 'glasses' ? `window-${frame.picture}` : 'window-idle'];
  setView(art, pane, top, frame);
  tint(ctx, 'warm', warmth * 0.23);
  tint(ctx, 'night', dark * 0.73);
  tint(ctx, 'daySky', 1);
  tint(ctx, 'duskSky', dusk);
  tint(ctx, 'dawnSky', dawn);
  tint(ctx, 'nightSky', dark * (1 - warmth * 0.64));
  tint(ctx, 'predawnSky', state.predawn * 0.76);

  const air = openLayer('air', frame);
  if (dark > 0) {
    const starlight = dark * (1 - warmth);
    drawStars(air.ctx, starlight, seconds);
    drawMoon(air.ctx, top + 34, starlight, colors.yellow);
  }
  if (warmth > 0) {
    const isMorning = hour < 12;
    stamp(air.ctx, art.sun, isMorning ? 202 : 281, 90 + (isMorning ? 6 - hour : hour - 18) * 43, 62, 62, Math.min(1, warmth * 2));
  }
  for (let i = 0; i < 4; i++) {
    stamp(air.ctx, art.cloud, (seconds * 0.7 + i * 135) % 540 - 54, top + CLOUD_TOPS[i], 73, 36, 0.9 - dark * 0.76);
  }
  crop(air, pane);
  cover(ctx, crop(air, art.sky));

  // 맥은 활주로 불빛을 구름보다 먼저 그리지만 불빛은 하늘보다 아래에만 있어 차례가 바뀌어도 같다.
  if (dark > 0 || state.flight) {
    const outside = openLayer('outside', frame);
    if (dark > 0) drawRunway(outside.ctx, dark, colors);
    if (state.flight) drawFlight(outside.ctx, state.flight, top, art);
    cover(ctx, crop(outside, pane));
  }

  stamp(ctx, art.panel0, 216, top + 8.5, 432, 17);
  stamp(ctx, art.panel1, 216, top + 8.5, 432, 17, state.lights);
  stamp(ctx, art[`cup${state.coffee}`], 44, 271.5, 38, 55);
  if (state.snack) {
    stamp(ctx, art.ramen, 88.5, 271.5, 53, 63);
    drawSteam(ctx, seconds);
  }
  ctx.restore();
}

/** 앞층(날파리·짜증 풍선)을 맨 위에 그린다. 창밖 색은 입히지 않고 방의 남색만 앞층 알파 안에 입힌다. @param {Daylight} state @param {Frame} frame */
export function drawFront(ctx, state, art, frame) {
  if (!frame.foreground) return;
  ctx.save();
  ctx.scale(frame.width / WIDTH, frame.height / HEIGHT);
  ctx.imageSmoothingQuality = 'high';
  cover(ctx, frame.foreground);
  if (hasAll(art) && state.roomTint > 0) {
    const room = openLayer('room', frame);
    fillRoom(room.ctx, (frame.dark ? COLORS.dark : COLORS.light).indigo, 1);
    cover(ctx, crop(room, frame.foreground), state.roomTint);
  }
  ctx.restore();
}
