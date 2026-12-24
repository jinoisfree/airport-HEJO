// 관제실 펫이 지금 보일 동작과 컷을 고른다. 맥 OfficeMotion.swift의 옮김이라 이름·상수·난수를 꺼내는 차례가 같다.
// 규칙의 이유는 그 파일의 주석에 있다. 어긋남은 scripts/webapp/office_trace/record.sh가 만든 기록과의 대조로 찾는다.
//
// 시간: update의 now와 quietSince는 같은 시계의 밀리초다(예: Date.now()). 상수는 맥과 같은 초이고, 이름이 Milliseconds로 끝나면 밀리초다.
// 좌표: pointer {x, y}와 box {x, y, width, height}는 화면 왼쪽 위가 0이고 y가 아래로 커지는 CSS px다
//   (clientX·clientY, 관제실 칸의 getBoundingClientRect()). 손가락이 없으면 pointer는 null이다. 칸 밖의 손가락도 그대로 넣는다.
//   그림은 칸 폭에 맞춰 칸 아래쪽에 붙어 위쪽(하늘)만 잘린다고 보고 시선을 잰다.
// 돌려주는 값
//   motion      논리 동작(상태 글, 허락 대기의 강조 테두리): look phone glasses work sleep
//   picture     그릴 바탕 묶음의 이름(office/<picture>.webp·.json)
//   index       그 묶음의 컷 번호(0부터)
//   foreground  낮밤 효과 위에 같은 index로 덧그릴 앞층 묶음의 이름. 없으면 null

const repeat = (value, count) => Array(count).fill(value);
const sum = (values) => values.reduce((total, value) => total + value, 0);

/** 동작마다 컷별 표시 시간(밀리초). 열쇠는 맥의 rawValue이자 그림 묶음의 이름이다. */
export const durationsMilliseconds = {
  look: [440, 90, 80, 80, 90, 80, 70, 80, 370, 90, 80, 80, 90, 80, 70, 80,
    540, 90, 80, 80, 90, 80, 70, 80, 360, 90, 80, 80, 90, 80, 70, 80],
  work: [100, 70, 60, 60, 70, 90, 70, 60, 60, 60, 90, 60, 70, 60, 60, 110],
  glasses: [120, 80, 70, 60, 80, 100, 80, 70, 70, 60, 100, 60, 80, 70, 70, 130],
  phone: [620, 320, 220, 130, 90, 80, 140, 100, 80, 100, 110, 490, 180, 110, 90, 160, 120, 110, 180, 530],
  sleep: [740, 290, 270, 410, 220, 150, 360, 210, 200, 410, 220, 150,
    360, 210, 200, 410, 220, 150, 360, 210, 200, 290, 210, 130],
  'scroll-music': [320, 120, 100, 80, 90, 170, 120, 130, 130, 180],
  'scroll-heart': [320, 120, 100, 80, 90, 170, 120, 130, 130, 180],
  'phone-drop': [210, 130, 130, 130, 90, 90, 90, 90, 90, 90, 90, 90, 150, 40, 40, 40, 40, 40, 100, 60, 60, 40, 40, 40,
    40, 40, 120, 120, 120, 120, 100, 100, 100, 100, 100, 100, 100, 100, 100, 100, 90, 90, 90, 90, 280, 90,
    90, 90, 90, 90, 90, 90, 90, 90, 90, 90, 100, 100, 100, 150, 150, 150, 150, 150, 150, 150, 150, 150,
    150, 150, 150, 220],
  'phone-hunt': [400, ...repeat(40, 142), 440, ...repeat(40, 68), 440],
};

/** 칸 왼쪽 위와 접근성 이름에 쓰는 상태 글. */
export const statusText = {
  look: '쉬는 중', work: '작업 중', glasses: '답 기다리는 중', phone: '허락 대기', sleep: '조는 중',
  'scroll-music': '쉬는 중', 'scroll-heart': '쉬는 중', 'phone-drop': '쉬는 중', 'phone-hunt': '쉬는 중',
};

const foregrounds = { 'phone-hunt': 'phone-hunt-fx' };

const cycleMilliseconds = Object.fromEntries(Object.entries(durationsMilliseconds).map(([motion, values]) => [motion, sum(values)]));

/** 동작이 시작된 뒤 흐른 시간(초) → 컷 번호. */
function frameAt(motion, elapsed) {
  if (!Number.isFinite(elapsed) || elapsed <= 0) return 0;
  // 0.12초가 119.999…밀리초로 읽혀 컷 경계가 어긋나지 않게 가까운 밀리초로 센다.
  let remaining = Math.round(elapsed * 1000) % cycleMilliseconds[motion];
  return durationsMilliseconds[motion].findIndex((duration) => {
    if (remaining < duration) return true;
    remaining -= duration;
    return false;
  });
}

function baseMotion({ asked, awaitingReply, working }) {
  if (asked) return 'phone';
  if (awaitingReply) return 'glasses';
  return working ? 'work' : 'look';
}

// ── 시선(OfficeLayout). 여기부터는 맥과 같이 y가 위로 커지는 좌표다. ──

const sourceSize = { width: 1482, height: 1062 };
const aspectRatio = sourceSize.width / sourceSize.height;
const gazeAnchorUnit = { x: 0.30, y: 0.62 };
const gazeDeadZone = 16;
const gazeDirections = 32;
const gazeMargin = 24;
const gazeRegionScale = 1.5;
const hiddenGazeDirections = { lowerBound: 8, count: 6 };   // 등을 돌린 방향 컷 8~13
const directionStep = 360 / gazeDirections;

/** 등 돌린 컷은 가까운 옆 컷으로 바꾼다. */
function visibleGazeDirection(direction) {
  if (direction >= 8 && direction <= 10) return 7;
  if (direction >= 11 && direction <= 13) return 14;
  return direction;
}

function inset(rect, dx, dy) {
  return { x: rect.x + dx, y: rect.y + dy, width: rect.width - 2 * dx, height: rect.height - 2 * dy };
}

function isInGazeRegion(pointer, box) {
  const base = inset(box, -gazeMargin, -gazeMargin);
  const region = inset(base, -base.width * (gazeRegionScale - 1) / 2, -base.height * (gazeRegionScale - 1) / 2);
  return pointer.x >= region.x && pointer.x <= region.x + region.width
    && pointer.y >= region.y && pointer.y <= region.y + region.height;
}

/** 시선 기준점에서 본 손가락의 각도(도). 0이 위쪽이고 시계 방향이다. 기준점에서 너무 가까우면 null. */
function gazeAngle(pointer, box) {
  const height = box.width / aspectRatio;
  const dx = pointer.x - (box.x + box.width * gazeAnchorUnit.x);
  const dy = (box.y + height) - height * gazeAnchorUnit.y - pointer.y;
  if (!Number.isFinite(dx) || !Number.isFinite(dy) || Math.hypot(dx, dy) < gazeDeadZone) return null;
  return (Math.atan2(dx, -dy) * 180 / Math.PI + 360) % 360;
}

const gazeFrame = (angle) => Math.round(angle / directionStep) % gazeDirections;

// ── 쉬는 동안의 무작위 행동(OfficeIdle) ──

const seconds = (milliseconds) => milliseconds / 1000;
const phoneCycle = seconds(cycleMilliseconds.phone);
const singlePhoneChance = 0.5;
const longQuiet = 60;
const shortQuietEdges = { scroll: 0.20, hunt: 0.30, doze: 0.85 };
const longQuietEdges = { scroll: 0.10, hunt: 0.18, doze: 0.75 };
const dropCooldown = 120;
const huntCooldown = 180;
const huntDuration = seconds(cycleMilliseconds['phone-hunt']);
const firstMusicChance = 0.5;
const scrollSwitchChance = 0.75;
const dropSleepFrames = 21;
const dropSleepMilliseconds = sum(durationsMilliseconds.sleep.slice(0, dropSleepFrames));
const dropDuration = seconds(dropSleepMilliseconds + cycleMilliseconds['phone-drop']);
const phoneSkipFirst = seconds(durationsMilliseconds.phone[0]);
const scrollCycles = 3;
const scrollDuration = seconds(cycleMilliseconds['scroll-music'] * scrollCycles);
const dozeDuration = seconds(cycleMilliseconds.sleep);
const catchUpLimit = 60;

function createIdle(start, random) {
  let activity = 'phone';   // phone scroll hunt doze drop
  let activityStart = start;
  let activityEnd = start;
  // 반복을 줄이는 기억. restart 뒤에도 남는다.
  let lastScroll = null;
  let lastDropEnd = null;
  let lastHuntEnd = null;

  /** 난수를 0 이상 1 미만으로 맞춘다. */
  function unit() {
    const value = random();
    return Number.isFinite(value) ? Math.min(Math.max(value, 0), 0.999999) : 0;
  }

  function begin(next, at, duration) {
    activity = next;
    activityStart = at;
    activityEnd = at + duration;
  }

  function beginPhone(at, { skipFirstFrame = false } = {}) {
    const cycles = unit() < singlePhoneChance ? 1 : 2;
    begin('phone', at - (skipFirstFrame ? phoneSkipFirst : 0), phoneCycle * cycles);
  }

  function chooseScroll() {
    const draw = unit();
    if (lastScroll === null) return draw < firstMusicChance ? 'scroll-music' : 'scroll-heart';
    const other = lastScroll === 'scroll-music' ? 'scroll-heart' : 'scroll-music';
    return draw < scrollSwitchChance ? other : lastScroll;
  }

  const dropCoolingDown = (time) => lastDropEnd !== null && time - lastDropEnd < dropCooldown;
  const huntCoolingDown = (time) => lastHuntEnd !== null && time - lastHuntEnd < huntCooldown;

  function choose(at, quietSince) {
    const quiet = Math.max(0, at - quietSince);
    const edges = quiet >= longQuiet ? longQuietEdges : shortQuietEdges;
    const choice = unit();
    // 날파리 금지 중이면 날파리 몫도 스크롤이다.
    if (choice < edges.scroll || (choice < edges.hunt && huntCoolingDown(at))) {
      lastScroll = chooseScroll();
      begin('scroll', at, scrollDuration);
    } else if (choice < edges.hunt) {
      begin('hunt', at, huntDuration);
      lastHuntEnd = activityEnd;
    } else if (choice < edges.doze || dropCoolingDown(at)) {
      begin('doze', at, dozeDuration);
    } else {
      begin('drop', at, dropDuration);
      lastDropEnd = activityEnd;
    }
  }

  function advance(now, quietSince) {
    if (!Number.isFinite(now)) return;
    if (now - activityEnd > catchUpLimit) {
      beginPhone(now);
      return;
    }
    while (now >= activityEnd) {
      if (activity === 'phone') choose(activityEnd, quietSince);
      // phone-drop·phone-hunt의 마지막 컷이 phone 첫 컷과 같은 자세라 둘째 컷부터 잇는다.
      else beginPhone(activityEnd, { skipFirstFrame: activity === 'drop' || activity === 'hunt' });
    }
  }

  beginPhone(start);

  return {
    /** 휴대폰 구간부터 다시 시작한다. */
    restart: (at) => beginPhone(at),

    frame(now, quietSince) {
      advance(now, quietSince);
      const elapsed = now - activityStart;
      const show = (motion, picture, at = elapsed) => ({ motion, picture, index: frameAt(picture, at) });
      if (activity === 'phone') return show('look', 'phone');
      if (activity === 'scroll') return show('look', lastScroll);
      if (activity === 'hunt') return show('look', 'phone-hunt');
      const inDrop = Math.round(elapsed * 1000) - dropSleepMilliseconds;
      if (activity === 'doze' || inDrop < 0) return show('sleep', 'sleep');
      return show('look', 'phone-drop', seconds(inDrop));
    },
  };
}

// ── 손가락 따라보기와 재생 상태(OfficePlayback) ──

const gazeHold = 2.5;
const gazeStep = 0.025;
const gazeHysteresis = 0.75;
const ringCount = gazeDirections - hiddenGazeDirections.count;

const wrap = (value) => ((value % ringCount) + ringCount) % ringCount;
/** 표시 방향 컷과 등 돌린 컷을 뺀 26칸 원의 자리를 서로 바꾼다. */
const ringPosition = (direction) => (direction < hiddenGazeDirections.lowerBound ? direction : direction - hiddenGazeDirections.count);
const directionAtRing = (position) => (position < hiddenGazeDirections.lowerBound ? position : position + hiddenGazeDirections.count);

function createGaze(rawTarget, now) {
  return { rawTarget, movedAt: now, shown: visibleGazeDirection(rawTarget), clock: now };
}

/** now까지 gazeStep마다 한 칸씩 목표 쪽으로 돌린다. */
function turn(gaze, now) {
  if (!Number.isFinite(now) || now <= gaze.clock) return;
  const target = visibleGazeDirection(gaze.rawTarget);
  const from = ringPosition(gaze.shown);
  const clockwise = wrap(ringPosition(target) - from);
  if (clockwise === 0) {
    gaze.clock = now;
    return;
  }
  // 정반대(13칸)면 시계 방향이다.
  const forward = clockwise <= ringCount / 2;
  const distance = forward ? clockwise : ringCount - clockwise;
  // 0.075초가 2.999…칸으로 읽혀 한 칸 덜 돌지 않게 아주 작은 여유를 둔다.
  const steps = Math.floor((now - gaze.clock) / gazeStep + 1e-6);
  if (steps <= 0) return;
  if (steps >= distance) {
    gaze.shown = target;
    gaze.clock = now;
  } else {
    gaze.shown = directionAtRing(wrap(from + (forward ? steps : -steps)));
    gaze.clock += steps * gazeStep;
  }
}

function isBeyondHysteresis(gaze, angle) {
  const difference = Math.abs(angle - gaze.rawTarget * directionStep) % 360;
  return Math.min(difference, 360 - difference) > gazeHysteresis * directionStep;
}

const showsIdle = (motion) => motion === 'look' || motion === 'phone';
const result = (motion, picture, index) => ({ motion, picture, index, foreground: foregrounds[picture] ?? null });

/** @param {{random?: () => number}} options 0 이상 1 미만의 수. 필요할 때마다 하나씩 꺼낸다. */
export function createPlayback({ random = Math.random } = {}) {
  let motion = 'look';
  let motionStart = null;
  let quietSince = null;
  let signals = null;
  let pointer = null;
  let gaze = null;
  let idle = null;

  /** 움직인 손가락을 시선에 넣는다. */
  function follow(moved, box, now) {
    if (!isInGazeRegion(pointer, box)) {
      gaze = null;
      return;
    }
    const angle = moved ? gazeAngle(pointer, box) : null;
    if (angle === null) return;
    if (gaze && now - gaze.movedAt < gazeHold) {
      turn(gaze, now);
      gaze.movedAt = now;
      if (isBeyondHysteresis(gaze, angle)) gaze.rawTarget = gazeFrame(angle);
    } else {
      gaze = createGaze(gazeFrame(angle), now);
    }
  }

  return {
    /**
     * @param {object} input now는 줄지 않는 시각. box를 모르면 null(방향 컷을 쓰지 않는다). reduced는 동작 줄이기.
     *   quietSince는 이 함수가 모르는 활동(스크롤·입력)이 마지막으로 있던 시각이다. 없으면 맥처럼 신호와 손가락만으로 센다.
     */
    update({ now: nowMilliseconds, signals: next, quietSince: activeAt = null, pointer: point = null, box = null, reduced = false }) {
      const now = seconds(nowMilliseconds);
      // 신호 변화와 손가락 움직임은 조용함을 깬다. 처음 받은 값은 변화로 세지 않는다.
      const { asked, awaitingReply, working } = next;
      const signalsChanged = signals !== null
        && (signals.asked !== asked || signals.awaitingReply !== awaitingReply || signals.working !== working);
      signals = { asked, awaitingReply, working };

      let pointerMoved = false;
      if (point) {
        const y = -point.y;
        pointerMoved = pointer !== null && (pointer.x !== point.x || pointer.y !== y);
        pointer = { x: point.x, y };
        if (box) follow(pointerMoved, { x: box.x, y: -(box.y + box.height), width: box.width, height: box.height }, now);
      }

      const nextMotion = baseMotion(signals);
      const nextShowsIdle = showsIdle(nextMotion);
      if (!nextShowsIdle || signalsChanged || pointerMoved || quietSince === null) quietSince = now;
      if (activeAt !== null) quietSince = Math.max(quietSince, seconds(activeAt));

      if (nextMotion !== motion || motionStart === null) {
        const wasShowingIdle = motionStart !== null && showsIdle(motion);
        motion = nextMotion;
        motionStart = now;
        // 처음이거나 작업·안경에서 돌아오면 휴대폰 구간부터 다시 시작한다. 쉬기와 허락 대기 사이는 이어 간다.
        if (nextShowsIdle && !wasShowingIdle) {
          if (idle) idle.restart(now);
          else idle = createIdle(now, random);
        }
      }
      if (!nextShowsIdle) gaze = null;

      if (reduced) return result(motion, nextShowsIdle ? 'phone' : motion, 0);
      if (!nextShowsIdle) return result(motion, motion, frameAt(motion, now - motionStart));
      if (gaze && now - gaze.movedAt < gazeHold) {
        turn(gaze, now);
        return result(motion, 'look', gaze.shown);
      }
      gaze = null;
      const frame = idle.frame(now, quietSince);
      // 허락 대기는 그림을 그대로 두고 논리 동작만 바꾼다.
      return result(motion === 'phone' ? 'phone' : frame.motion, frame.picture, frame.index);
    },
  };
}
