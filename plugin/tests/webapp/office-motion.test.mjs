// 맥 원본(OfficeMotion.swift)이 만든 기록과 웹앱의 동작 선택을 처음부터 끝까지 대조한다.
// 기록은 scripts/webapp/office_trace/record.sh가 만든다. 글자 하나는 동작 하나이고(motions의 letter),
// "lf0a3"은 논리 동작 look, 그림 phone-hunt, 컷 10(36진수 두 자리)이 세 번 이어졌다는 뜻이다.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { createPlayback, durationsMilliseconds, statusText } from '../../dashboard/webapp/js/office/motion.js';

const read = (path) => readFileSync(new URL(path, import.meta.url));
const { source, motions, scenes } = JSON.parse(read('./fixtures/office-motion.json'));
const nameOf = Object.fromEntries(Object.entries(motions).map(([name, { letter }]) => [letter, name]));

const expand = (pairs) => pairs.flatMap(([count, value]) => Array(count).fill(value));
const pairs = (values) => values.map(([first, second]) => [first, second]);

/** 순번마다 나와야 할 {motion, picture, index}. */
function framesOf(scene) {
  return expand(pairs(scene.frames.flatMap((row) => row.split(' ')).map((run) => {
    const [, motion, picture, index, count] = /^([a-z])([a-z])([0-9a-z]{2})(\d*)$/.exec(run);
    return [Number(count || 1), { motion: nameOf[motion], picture: nameOf[picture], index: parseInt(index, 36) }];
  })));
}

function inputOf({ signals: [asked, awaitingReply, working], pointer, box, ...rest }) {
  return {
    ...rest,
    signals: { asked: asked === 1, awaitingReply: awaitingReply === 1, working: working === 1 },
    pointer: pointer && { x: pointer[0], y: pointer[1] },
    box: box && { x: box[0], y: box[1], width: box[2], height: box[3] },
  };
}

test('기록은 지금의 맥 원본에서 나왔다', () => {
  assert.equal(createHash('sha256').update(read(`../../../${source.path}`)).digest('hex'), source.sha256,
    'OfficeMotion.swift가 바뀌었다. motion.js를 맞추고 scripts/webapp/office_trace/record.sh를 다시 돌린다');
});

test('동작마다 컷 시간과 상태 글이 맥과 같다', () => {
  const pick = (key) => Object.fromEntries(Object.entries(motions).map(([name, motion]) => [name, motion[key]]));
  assert.deepEqual(durationsMilliseconds, pick('durations'));
  assert.deepEqual(statusText, pick('status'));
});

test('같은 시각·신호·손가락·난수에서 맥과 같은 컷을 고른다', () => {
  for (const scene of scenes) {
    const expected = framesOf(scene);
    const steps = expand(scene.steps);
    assert.equal(steps.length, expected.length, scene.name);
    const changes = new Map(scene.inputs);
    const draws = [...scene.draws];
    let tick = 0;
    let now = scene.start;
    let input = { pointer: null };
    // 난수는 맥이 꺼낸 그 순번에 그 차례로만 준다.
    const playback = createPlayback({
      random() {
        assert.equal(draws[0]?.[0], tick, `${scene.name}: ${tick}번째에서 난수를 맥과 다르게 꺼냈다`);
        return draws.shift()[1] ?? NaN;
      },
    });
    for (; tick < steps.length; tick += 1) {
      now += steps[tick];
      input = { ...input, ...changes.get(tick) };
      const { foreground, ...frame } = playback.update({ now, ...inputOf(input) });
      const wanted = expected[tick];
      if (frame.motion !== wanted.motion || frame.picture !== wanted.picture || frame.index !== wanted.index) {
        assert.deepEqual(frame, wanted, `${scene.name}: ${tick}번째(${now - scene.start}ms)`);
      }
      assert.equal(foreground, motions[wanted.picture].foreground, scene.name);
    }
    assert.deepEqual(draws, [], `${scene.name}: 맥이 꺼낸 난수를 다 쓰지 않았다`);
  }
});

test('기록에 모든 동작·컷·전환이 나온다', () => {
  const cuts = new Set();
  const moves = new Set();
  const name = ({ motion, picture }) => (motion === 'sleep' ? 'look:sleep' : `${motion}:${picture}`);
  for (const scene of scenes) {
    framesOf(scene).forEach((frame, tick, frames) => {
      cuts.add(`${frame.picture}-${frame.index}`);
      if (tick > 0) moves.add(`${name(frames[tick - 1])} → ${name(frame)}`);
    });
  }

  // 등을 돌린 방향 컷 8~13은 맥도 보이지 않는다.
  const wantedCuts = Object.entries(motions).flatMap(([picture, { durations }]) => durations.map((_, index) => `${picture}-${index}`))
    .filter((cut) => !/^look-(8|9|1[0-3])$/.test(cut));
  assert.equal(wantedCuts.length, 407);
  assert.deepEqual([...cuts].sort(), wantedCuts.sort());

  const resting = ['phone', 'scroll-music', 'scroll-heart', 'phone-hunt', 'sleep', 'phone-drop'];
  const busy = ['work:work', 'glasses:glasses'];
  const wanted = [['work:work', 'glasses:glasses'], ['glasses:glasses', 'work:work']];
  for (const motion of ['look', 'phone']) {
    const own = (picture) => `${motion}:${picture}`;
    const other = motion === 'look' ? 'phone' : 'look';
    for (const picture of ['scroll-music', 'scroll-heart', 'phone-hunt', 'sleep']) {
      wanted.push([own('phone'), own(picture)], [own(picture), own('phone')]);
    }
    wanted.push([own('sleep'), own('phone-drop')], [own('phone-drop'), own('phone')]);
    for (const picture of resting) wanted.push([own(picture), own('look')], [own('look'), own(picture)]);
    for (const picture of [...resting, 'look']) {
      wanted.push([own(picture), `${other}:${picture}`], ...busy.map((to) => [own(picture), to]));
    }
    for (const from of busy) wanted.push([from, own('phone')], [from, own('look')]);
  }
  assert.equal(wanted.length, 96);
  assert.deepEqual(wanted.map(([from, to]) => `${from} → ${to}`).filter((move) => !moves.has(move)), []);
});

test('손가락과 칸을 몰라도 쉬는 모습을 고른다', () => {
  const playback = createPlayback();
  const signals = { asked: false, awaitingReply: false, working: false };
  assert.deepEqual(playback.update({ now: 0, signals }), { motion: 'look', picture: 'phone', index: 0, foreground: null });
  assert.deepEqual(playback.update({ now: 700, signals }), { motion: 'look', picture: 'phone', index: 1, foreground: null });
});
