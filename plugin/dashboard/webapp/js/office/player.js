// 관제실 재생기. 동작은 motion.js, 낮밤은 daylight.js가 정하고 여기서는 받기·그리기·멈춤만 맡는다.
// 겹치는 차례: 펫 그림(바뀐 칸만) → 낮밤 효과(격자 시각이 바뀔 때만) → 앞층(날파리, 바뀐 칸만).
import { ART_NAMES, daylight, drawBehind, drawFront, gridDate } from './daylight.js';
import { createPlayback, durationsMilliseconds } from './motion.js';

const FRAME_MS = 50;             // 맥과 같은 초당 20번
const REDUCED_FRAME_MS = 1000;   // 동작 줄이기면 신호와 시각만 다시 본다
const RAF_LEAD_MS = 12;          // 타이머 뒤에 화면 갱신을 기다리는 몫
const SIZE = { width: 432, height: 309 };
const FIRST = 'phone';           // 평소 모습. 낮밤 그림과 함께 먼저 받는다
const ART = 'daylight';

/**
 * 컷마다 "칸 → 타일 번호" 표를 만든다. 타일은 나온 차례대로 묶음 그림에 놓이고, 투명한 칸은 -1이다.
 * @param {{grid: [number, number], frames: number[][]}} sheet @returns {Int16Array[]}
 */
export function cellTables({ grid, frames }) {
  let table = new Int16Array(grid[0] * grid[1]).fill(-1);
  let tile = 0;
  return frames.map((cells) => {
    table = table.slice();
    for (const cell of cells) {
      if (cell < 0) table[-cell - 1] = -1;
      else table[cell] = tile++;
    }
    return table;
  });
}

/** 묶음의 한 컷을 담는 그림판. 지금 담긴 표와 다른 칸만 그린다. */
function createLayer(canvas) {
  const ctx = canvas.getContext('2d');
  let sheet = null;
  let shown = null;
  return {
    canvas,
    /** @returns {boolean} 하나라도 그렸는가 */
    show(next, index) {
      const table = next.tables[index];
      if (table === shown) return false;
      const { image, tile, columns, grid: [across] } = next;
      let isChanged = false;
      for (let cell = 0; cell < table.length; cell++) {
        const at = table[cell];
        if (next === sheet && at === shown[cell]) continue;
        const x = (cell % across) * tile;
        const y = Math.floor(cell / across) * tile;
        ctx.clearRect(x, y, tile, tile);
        if (at >= 0) ctx.drawImage(image, (at % columns) * tile, Math.floor(at / columns) * tile, tile, tile, x, y, tile, tile);
        isChanged = true;
      }
      sheet = next;
      shown = table;
      return isChanged;
    },
  };
}

async function read(url) {
  const response = await fetch(url, { priority: 'low' });
  if (!response.ok) throw new Error(`${url} ${response.status}`);
  return response;
}
const readImage = async (url) => createImageBitmap(await (await read(url)).blob());

/**
 * @param {object} options
 * @param {HTMLCanvasElement} options.canvas  부모(관제실 칸)의 아래쪽에 붙은 그림. 부모보다 넓거나 높은 만큼 잘린다
 * @param {string} options.base               그림 폴더의 주소(끝에 /)
 * @param {() => number} options.now          줄지 않는 시각(밀리초)
 * @param {() => number} options.date         지금 시각(1970년부터의 밀리초). 낮밤을 정한다
 * @param {() => number} options.random       0 이상 1 미만
 * @param {number} options.seed               지나가는 비행체를 고르는 정수
 * @param {(frame: {motion: string, index: number}) => void} options.onFrame  논리 동작이나 보이는 컷이 바뀔 때
 */
export function createOfficePlayer({ canvas, base, now, date, random, seed, onFrame }) {
  const makeCanvas = () => Object.assign(canvas.ownerDocument.createElement('canvas'), SIZE);
  const screen = Object.assign(canvas, SIZE).getContext('2d');
  const scene = createLayer(makeCanvas());
  const front = createLayer(makeCanvas());
  const effects = makeCanvas().getContext('2d');

  const playback = createPlayback({ random });
  const motionQuery = globalThis.matchMedia('(prefers-reduced-motion: reduce)');
  const darkQuery = globalThis.matchMedia('(prefers-color-scheme: dark)');
  const packs = new Map();      // 그림 이름 → {base, front}. 받은 것은 페이지가 열려 있는 동안 둔다
  const loading = new Set();
  const art = {};               // 낮밤 그림. 다 모이기 전에는 맥처럼 효과 없이 보인다
  let opening = null;           // 첫 묶음과 낮밤을 받는 일. 끝나기 전에는 아무것도 그리지 않고 나머지도 받지 않는다
  let isOpened = false;
  let wanted = null;

  let signals = { asked: false, awaitingReply: false, working: false };
  let pointer = null;
  let place = null;             // {box, visibleHeight}. 칸 크기가 바뀌면 다시 잰다
  let isActive = false;
  let isVisible = true;
  let timer = null;
  let raf = null;
  let nextAt = 0;

  let shown = null;             // 화면에 있는 {picture, index}
  let held = null;              // 못 받은 동작 대신 이어 보이는 앞 그림 {picture, index, until}
  let effectsKey = null;
  let reported = null;

  // ---- 받기 ----

  /** 같은 것을 겹쳐 받지 않는다. 실패하면 아무것도 남기지 않고, 다음에 골라질 때 다시 받는다. */
  async function load(name, job) {
    if (loading.has(name)) return;
    loading.add(name);
    try {
      await job();
    } catch {
      // 앞 그림을 이어 보인다.
    } finally {
      loading.delete(name);
    }
  }

  async function readSheet(name) {
    const [sheet, image] = await Promise.all([read(`${base}${name}.json`).then((response) => response.json()), readImage(`${base}${name}.webp`)]);
    return { ...sheet, image, tables: cellTables(sheet) };
  }

  const loadPack = (picture, foreground) => load(picture, async () => {
    const [sheet, over] = await Promise.all([readSheet(picture), foreground && readSheet(foreground)]);
    packs.set(picture, { base: sheet, front: over });
  });

  /** 작은 그림 31장이라 하나쯤 놓칠 수 있다. 받은 것은 두고 빠진 것만 다시 받는다. */
  const loadArt = () => load(ART, async () => {
    const missing = ART_NAMES.filter((name) => !art[name]);
    await Promise.allSettled(missing.map(async (name) => { art[name] = await readImage(`${base}${ART}/${name}.png`); }));
  });
  const isArtReady = () => ART_NAMES.every((name) => art[name]);

  function want({ picture, foreground }) {
    if (picture === wanted) return;
    wanted = picture;
    // 첫 받기에서 빠진 것도 여기서 곧바로 한 번 더 받는다. 밤인데 낮 그림이 오래 보이지 않게 한다.
    opening.then(() => {
      if (!isArtReady()) loadArt();
      if (wanted === picture && !packs.has(picture)) loadPack(picture, foreground);
    });
  }

  // ---- 그리기 ----

  function measure() {
    const image = canvas.getBoundingClientRect();
    const room = canvas.parentElement.getBoundingClientRect();
    place = {
      box: { x: image.left, y: room.top, width: image.width, height: room.height },
      visibleHeight: room.height * SIZE.height / image.height,
    };
  }

  /** 고른 그림을 아직 못 받았으면 앞 그림을 이어 간다. 보일 그림이 없으면 null이다. */
  function available({ picture, index }, at, reduced) {
    if (!isOpened) return null;
    if (packs.has(picture)) {
      held = null;
      return { picture, index };
    }
    if (!shown) return null;
    if (!held) {
      // look의 컷은 방향이라 이어 돌리면 고개가 한 바퀴 돈다. 평소 모습으로 돌아간다.
      const from = shown.picture === 'look' && packs.has(FIRST) ? { picture: FIRST, index: 0 } : shown;
      held = { ...from, until: at + durationsMilliseconds[from.picture][from.index] };
    }
    const durations = durationsMilliseconds[held.picture];
    while (!reduced && held.picture !== 'look' && at >= held.until) {
      held.index = (held.index + 1) % durations.length;
      held.until += durations[held.index];
    }
    return { picture: held.picture, index: held.index };
  }

  function draw({ picture, index }, reduced) {
    const pack = packs.get(picture);
    let isChanged = scene.show(pack.base, index);
    if (pack.front) isChanged = front.show(pack.front, index) || isChanged;
    const dark = darkQuery.matches;
    const frame = { ...SIZE, scale: 1, visibleHeight: place.visibleHeight, picture, foreground: pack.front && front.canvas, dark };
    const at = gridDate(date(), reduced, seed);
    const state = daylight(at, { reduced, seed });
    const key = [at, reduced, dark, picture, place.visibleHeight, isArtReady()].join();
    if (key !== effectsKey) {
      effectsKey = key;
      effects.clearRect(0, 0, SIZE.width, SIZE.height);
      drawBehind(effects, state, art, frame);
      isChanged = true;
    }
    if (!isChanged) return;
    screen.drawImage(scene.canvas, 0, 0);
    screen.drawImage(effects.canvas, 0, 0);
    drawFront(screen, state, art, frame);
  }

  /** @returns {number} 다음 컷까지의 시간 */
  function step() {
    const at = now();
    const reduced = motionQuery.matches;
    if (!place) measure();
    const frame = playback.update({ now: at, signals, pointer, box: place.box, reduced });
    want(frame);
    const visible = available(frame, at, reduced);
    if (visible) {
      draw(visible, reduced);
      shown = visible;
    }
    // 졸기 그림이 오기 전에는 평소 모습이 보이므로 글도 그렇게 둔다.
    const motion = frame.motion === 'sleep' && shown?.picture !== 'sleep' ? 'look' : frame.motion;
    const index = shown?.index ?? 0;
    if (motion !== reported?.motion || index !== reported.index) {
      reported = { motion, index };
      onFrame(reported);
    }
    return reduced ? REDUCED_FRAME_MS : FRAME_MS;
  }

  // ---- 재생과 멈춤 ----

  function tick() {
    raf = null;
    // 늦어졌으면 밀린 컷을 몰아서 그리지 않는다.
    nextAt = Math.max(nextAt + step(), now());
    timer = setTimeout(() => {
      timer = null;
      raf = requestAnimationFrame(tick);
    }, Math.max(0, nextAt - now() - RAF_LEAD_MS));
  }

  function apply() {
    const isRunning = timer !== null || raf !== null;
    const shouldRun = isActive && isVisible;
    if (shouldRun === isRunning) return;
    if (shouldRun) {
      opening ??= Promise.all([loadPack(FIRST, null), loadArt()]).then(() => { isOpened = true; });
      wanted = null; // 지금 고른 그림을 못 받은 채 멈췄으면 다시 받는다
      nextAt = now();
      raf = requestAnimationFrame(tick);
    } else {
      clearTimeout(timer);
      cancelAnimationFrame(raf);
      timer = null;
      raf = null;
    }
  }

  // 키보드가 열려 헤더가 접히면 크기가 0이 된다.
  const resizes = new ResizeObserver(([{ contentRect }]) => {
    place = null;
    isVisible = contentRect.width > 0 && contentRect.height > 0;
    apply();
  });
  resizes.observe(canvas.parentElement);

  return {
    /** @param {{asked: boolean, awaitingReply: boolean, working: boolean}} next */
    setSignals(next) { signals = next; },
    /** @param {{x: number, y: number}|null} next 화면 왼쪽 위 기준의 CSS px. 손을 뗐으면 null */
    setPointer(next) { pointer = next; },
    setActive(next) {
      isActive = next;
      apply();
    },
    destroy() {
      isActive = false;
      apply();
      resizes.disconnect();
    },
  };
}
