// 서버 맥 미니 모니터. 채팅과 확대 화면이 같은 두 캔버스(그림과 포인터)를 옮겨 쓴다.
// 화면·좌표는 이 모듈을 벗어나지 않는다. 제어권이나 사용자 입력을 보내는 경로가 없다.
import { h, setText } from '../dom.js';

const INTERVAL_MS = Math.ceil(1000 / 3);
const IDLE_MS = 1000;
const RETRY_MS = 2000;
const OFF_MS = 5000;    // 설정을 꺼 둔 동안. 남은 보호를 풀 단추를 보이려고 상태만 확인한다
const GAP_MS = 5000;    // 도구 호출 사이에 확대 화면을 열어 두는 시간
const WAITING = '다음 화면을 기다리는 중';
const POINT_MS = 10000;
const DECODE_MS = 1000;
const MAX_SIDE = 960;
const MAX_BYTES = 384 * 1024;
const MOTION = {
  watch: '화면 확인 중', click: '누르는 중', drag: '드래그 중', type: '입력 중',
  up: '↑ 위로 스크롤 중', down: '↓ 아래로 스크롤 중', left: '← 왼쪽으로 스크롤 중', right: '→ 오른쪽으로 스크롤 중',
};
const BLANK = { hidden: '화면을 불러오지 못했어요', terminal: '터미널에서 조작 중', blocked: 'macOS가 화면 촬영을 차단했어요' };
const SHIELD = { clear: '', pending: '차단 확인 중', protected: '나만 보는 중 · AI는 볼 수 없음', limited: 'AI 차단 미확인' };
const ratio = (value) => Number.isFinite(value) && value >= 0 && value <= 1;

async function decode(window, { frame, step, motion, pointer }) {
  if (typeof frame !== 'string' || frame.length > MAX_BYTES / 3 * 4 || !frame.startsWith('/9j/')
    || !Number.isSafeInteger(step) || step < 1 || typeof motion !== 'string' || !Object.hasOwn(MOTION, motion)) return null;
  if (pointer !== null && (!ratio(pointer?.x) || !ratio(pointer?.y)
    || !(motion === 'click' || (motion === 'drag' && ratio(pointer.from_x) && ratio(pointer.from_y))))) return null;
  const raw = atob(frame);
  const bytes = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
  const picture = await window.createImageBitmap(new Blob([bytes], { type: 'image/jpeg' }));
  if (picture.width > 0 && picture.height > 0 && Math.max(picture.width, picture.height) <= MAX_SIDE) return picture;
  picture.close();
  return null;
}

/** 활동 사이에는 검증된 도착점 하나만 잠깐 둔다. 화면 확인 중에는 점을 그리지 않는다. */
function createPointer(window, timers, canvas) {
  const calm = window.matchMedia('(prefers-reduced-motion: reduce)');
  let animation, expiry, point = null, lastStep = 0;

  function clear(keepPoint = false) {
    window.cancelAnimationFrame(animation);
    canvas.width = canvas.height = 0;
    if (!keepPoint) {
      timers.clear(expiry);
      point = null;
    }
  }

  function show({ step, motion, pointer }, width, height) {
    const fresh = step !== lastStep;
    lastStep = step;
    if (!pointer) return clear(motion === 'watch');
    const begin = window.performance.now();
    if (point && begin >= point.until) clear();
    if (!fresh && point?.x === pointer.x && point.y === pointer.y && canvas.width === width && canvas.height === height) return;
    window.cancelAnimationFrame(animation);
    canvas.width = width;
    canvas.height = height;
    const ctx = canvas.getContext('2d');
    const drag = motion === 'drag';
    const start = drag ? { x: pointer.from_x, y: pointer.from_y } : point;
    point = { x: pointer.x, y: pointer.y, until: begin + POINT_MS };
    timers.clear(expiry);
    expiry = timers.set(() => clear(), POINT_MS);
    const move = !fresh || !start ? 0 : drag ? 420 : 240;
    const ripple = fresh && !drag ? 260 : 0;
    const size = Math.max(width, height) / 1120; // 시안의 포인터 좌표계
    function draw(time) {
      const elapsed = calm.matches ? move + ripple : Math.max(0, time - begin);
      const t = move ? Math.min(1, elapsed / move) : 1;
      const eased = t * t * (3 - 2 * t);
      const at = (key) => start ? start[key] + (pointer[key] - start[key]) * eased : pointer[key];
      const x = at('x') * width, y = at('y') * height;
      ctx.clearRect(0, 0, width, height);
      ctx.save();
      ctx.strokeStyle = ctx.fillStyle = '#ffcf5a';
      ctx.lineWidth = 5 * size;
      if (drag) {
        ctx.strokeStyle = '#ffcd52';
        ctx.lineWidth = 7 * size;
        ctx.beginPath();
        ctx.moveTo(start.x * width, start.y * height);
        ctx.lineTo(x, y);
        ctx.stroke();
      }
      if (elapsed >= move && elapsed < move + ripple) {
        const phase = (elapsed - move) / ripple;
        ctx.globalAlpha = 1 - phase;
        ctx.beginPath();
        ctx.arc(x, y, (12 + phase * 47) * size, 0, 2 * Math.PI);
        ctx.stroke();
        ctx.globalAlpha = 1;
      }
      ctx.translate(x, y);
      ctx.scale(size, size);
      // 화면 맨 끝을 눌러도 화살촉은 그 자리에 두고 꼬리와 AI 글자만 화면 안으로 돌린다.
      const dx = x + 85 * size > width ? -1 : 1;
      const dy = y + 66 * size > height ? -1 : 1;
      ctx.beginPath();
      ctx.moveTo(0, 0);
      ctx.lineTo(5 * dx, 38 * dy);
      ctx.lineTo(15 * dx, 26 * dy);
      ctx.lineTo(36 * dx, 25 * dy);
      ctx.closePath();
      ctx.strokeStyle = '#182138';
      ctx.lineWidth = 3;
      ctx.fill();
      ctx.stroke();
      const left = dx > 0 ? 25 : -85;
      const top = dy > 0 ? 30 : -66;
      ctx.beginPath();
      ctx.roundRect(left, top, 60, 36, 15);
      ctx.fill();
      ctx.fillStyle = '#162238';
      ctx.font = 'bold 23px -apple-system, sans-serif';
      ctx.fillText('AI', left + 16, top + 26);
      ctx.restore();
      if (elapsed < move + ripple) animation = window.requestAnimationFrame(draw);
    }
    draw(begin);
  }

  return { show, clear, reset() { lastStep = 0; } };
}

export function createMacPreview({ api, session, timers, window, ui }) {
  const title = h('strong', { role: 'status' });
  const action = h('b', {});
  const stop = h('button', { class: 'btn btn-danger press', type: 'button', testid: 'mac-preview-stop', on: { click: () => configure(false) } }, '바로 끄기');
  const guard = h('button', { class: 'btn press', type: 'button', testid: 'mac-preview-shield', on: { click: changeShield } });
  const status = h('p', { class: 'mac-preview-shield', role: 'status' });
  const zoom = h('button', { class: 'btn press', type: 'button', testid: 'mac-preview-zoom', on: { click: toggle } });
  const image = h('canvas', {});
  const mouse = h('canvas', { 'aria-hidden': 'true' });
  const pointer = createPointer(window, timers, mouse);
  const view = h('button', { class: 'mac-preview-view', type: 'button', on: { click: toggle } }, image, mouse);
  const interrupted = h('div', { class: 'mac-preview-blocked', hidden: true });
  const foot = h('div', { class: 'mac-preview-bar' }, action, h('small', {}, '보기 전용'), zoom);
  const box = h('section', { class: 'mac-preview', testid: 'mac-preview', 'aria-label': '서버 맥 미니 모니터', hidden: true },
    h('div', { class: 'mac-preview-bar' }, title, stop), view, interrupted,
    h('div', { class: 'mac-preview-bar' }, guard, status), foot);
  const dialog = h('dialog', { class: 'mac-preview-dialog', 'aria-label': '서버 맥 확대 화면', on: { cancel(event) { event.preventDefault(); toggle(); } } });
  const slot = h('div', { class: 'mac-preview-slot' }, box, dialog);
  const setting = h('button', { class: 'btn press mac-preview-setting', type: 'button', testid: 'mac-preview-setting',
    on: { click: () => configure(enabled === null ? null : !enabled) } });

  function sizeLabel(big) {
    const text = big ? '작게 보기' : '크게 보기';
    setText(zoom, text);
    view.setAttribute('aria-label', '서버 맥 화면 ' + text + ', 보기 전용');
  }
  let gap = null, opener = null;
  function shrink() {
    timers.clear(gap);
    gap = null;
    if (!dialog.open) return;
    dialog.close();
    slot.insertBefore(box, dialog);
    slot.style.removeProperty('--monitor-height');
    sizeLabel(false);
  }
  function toggle(event) {
    if (dialog.open) {
      shrink();
      if (view.hidden) blank(emptyState);
      opener?.focus({ preventScroll: true });
      sync();
      return;
    }
    opener = event.currentTarget;
    slot.style.setProperty('--monitor-height', box.offsetHeight + 'px');
    dialog.append(box);
    dialog.showModal();
    sizeLabel(true);
    zoom.focus();   // 첫 단추인 '바로 끄기'에 초점이 가지 않게 한다
  }

  // manual은 사용자가 가린 것, auto는 자동 감지가 막은 것이다. 어느 쪽이든 '이어서 하기'로 이 답에서만 푼다.
  let manual = false, auto = false, changing = false, emptyState;
  const held = () => manual || auto;
  function shield(state) {
    if (held() && state === 'clear') state = 'limited';
    if (state !== 'clear') pointer.clear();
    status.hidden = state === 'clear';
    status.dataset.state = state;
    setText(status, SHIELD[state]);
    setText(guard, held() ? '이어서 하기' : 'AI 눈 가리기');
    guard.disabled = changing;
  }
  async function changeShield() {
    if (changing || !target) return;
    const own = target, enabled = !held();
    changing = true;
    shield('pending');
    const result = await session.request(() => api.macPreview({ action: 'shield', enabled, ...own }));
    if (target !== own || result.stale) return;
    changing = false;
    abortRead();
    if (result.ok && result.value?.manual === enabled) {
      // 수동 설정의 접수와 실제 AI 차단은 다르다. 서버의 다음 읽기에서 확인한 때만 보호 중으로 표시한다.
      manual = enabled;
      auto = false;
      shield('pending');
      if (view.hidden) blank(emptyState ?? 'idle');
    } else {
      shield('limited');
      blank('idle');
      ui.toast('AI 차단 설정을 확인하지 못했어요.');
    }
    sync();
  }

  function blank(state, keepPoint = false) {
    emptyState = state;
    image.width = image.height = 0;
    pointer.clear(keepPoint);
    // 도구 호출 사이의 짧은 빈틈에는 그림만 지우고 확대 화면은 열어 둔다.
    const waiting = dialog.open && ['idle', 'terminal', 'hidden'].includes(state);
    view.hidden = true;
    zoom.hidden = !waiting;
    interrupted.hidden = foot.hidden = state !== 'blocked' && !waiting;
    setText(interrupted, interrupted.hidden ? '' : BLANK[state] || WAITING);
    box.hidden = !Object.hasOwn(BLANK, state) && !(state === 'idle' && (held() || waiting));
    stop.hidden = blocked || dormant;
    setText(title, box.hidden ? '' : state === 'blocked' ? '화면 전송 중단' : BLANK[state] || '서버 맥');
    setText(action, state === 'blocked' ? '시스템 차단' : '');
    if (!waiting) shrink();
    else gap ??= timers.set(() => { shrink(); blank(emptyState); sync(); }, GAP_MS);
  }
  function show(data, picture) {
    image.width = picture.width;
    image.height = picture.height;
    image.getContext('2d').drawImage(picture, 0, 0);
    if (!held() && !changing && status.dataset.state === 'clear') pointer.show(data, picture.width, picture.height);
    setText(title, '화면 전체를 보여 주는 중');
    setText(action, MOTION[data.motion]);
    timers.clear(gap);
    gap = null;
    interrupted.hidden = true;
    setText(interrupted, '');
    box.hidden = view.hidden = zoom.hidden = foot.hidden = stop.hidden = false;
  }

  // 설정 조회보다 나중에 누른 끄기가 우선한다. 실패해도 설정을 다시 확인하기 전에는 이 화면에서 중지한다.
  // blocked는 이 화면에서 누른 끄기를 확인하기 전이거나 저장하지 못한 상태, dormant는 서버의 설정이 꺼진 상태다.
  let enabled = null, settingRun = 0, saving = false, blocked = false, dormant = false;
  async function configure(value = null) {
    if (saving) return;
    const own = ++settingRun;
    const write = value !== null;
    saving = write;
    setting.disabled = true;
    setText(setting, write ? '미니 모니터 설정 중…' : '미니 모니터 확인 중…');
    if (write) { blocked = true; sync(); }
    const result = await session.request(() => api.macPreview(write ? { action: 'set', enabled: value } : { action: 'get' }));
    if (own !== settingRun || result.stale) return;
    saving = false;
    setting.disabled = false;
    enabled = result.ok && typeof result.value?.enabled === 'boolean' ? result.value.enabled : null;
    if (enabled === null || (write && enabled !== value)) {
      enabled = null;
      setText(setting, '미니 모니터 설정 다시 읽기');
      setting.removeAttribute('aria-pressed');
      if (write) ui.toast('모든 기기의 미니 모니터 설정을 바꾸지 못했어요. 계정에서 다시 확인해 주세요.');
      return;
    }
    setting.setAttribute('aria-pressed', String(enabled));
    setText(setting, '서버 맥 미니 모니터 · ' + (enabled ? '켬' : '끔'));
    blocked = false;
    dormant = !enabled;
    timers.clear(timer);
    timer = null;
    if (write) ui.toast(enabled ? '미니 모니터를 켰어요.' : '모든 기기에서 미니 모니터를 껐어요.');
    sync();
  }

  let target = null, visible = false, away = false, offline = false;
  let controller = null, timer = null, decodeTimer = null, lastRead = -Infinity, retryAt = 0;
  let activityId = null, activeTool = false, lastDelivery = null;

  // 도구 시작 전에 차단된 호출에는 활동 자체가 없다. 답하는 동안에는 초당 한 번 상태만 확인한다.
  function activities(items) {
    const activity = items?.findLast(({ kind, name }) => kind === 'tool' && (name === 'computer_use' || name === 'terminal'));
    const id = activity?.id ?? null;
    const active = activity?.state === 'running';
    if (activityId === id && activeTool === active) return;
    if (activeTool || !active || activity?.name === 'terminal') pause({ keepPoint: activity?.name === 'computer_use', keepManual: true });
    activityId = id;
    activeTool = active;
    timers.clear(timer);
    timer = null;
    sync();
  }

  function abortRead() {
    timers.clear(decodeTimer);
    decodeTimer = null;
    controller?.abort();
    controller = null;
  }
  function pause({ keepPoint = false, keepManual = false } = {}) {
    timers.clear(timer);
    timer = null;
    abortRead();
    // 차단 확인은 이번 그림에, 보호 설정은 같은 답 전체에 귀속된다.
    shield('clear');
    blank(keepManual ? 'idle' : undefined, keepPoint);
  }
  function readFailed() {
    pause({ keepManual: true });
    retryAt = window.performance.now() + RETRY_MS;
    sync();
  }
  function sync() {
    if (!target || away || offline || document.visibilityState !== 'visible' || (!visible && !dialog.open)) {
      retryAt = 0;
      pause();
      return;
    }
    if (blocked) {
      shrink();
      pause({ keepManual: true });
      return;
    }
    if (controller || timer !== null) return;
    const wait = Math.max(retryAt, lastRead + (dormant ? OFF_MS : activeTool ? INTERVAL_MS : IDLE_MS)) - window.performance.now();
    if (wait > 0) timer = timers.set(() => { timer = null; sync(); }, Math.ceil(wait));
    else read();
  }
  async function read() {
    const own = controller = new AbortController();
    lastRead = window.performance.now();
    const result = await session.request(() => api.macPreview({ action: 'read', ...target }, own.signal));
    if (own.signal.aborted) return;
    // 권한 거절·만료·구버전에는 멈추고, 일시적인 실패에는 보이는 답에서 읽기만 다시 한다.
    if (result.stale || (!result.ok && !['network', 'server'].includes(result.error?.kind))) return setTarget(null);
    const data = result.value;
    if (!result.ok) return readFailed();
    // 서버에 도우미가 없으면 이 답에서는 다시 묻지 않는다.
    if (data?.available === false) return setTarget(null);
    const { shield: state = 'clear', manual: active = false, auto: automatic = false } = data || {};
    if (typeof data?.state !== 'string' || typeof state !== 'string' || !Object.hasOwn(SHIELD, state) || typeof active !== 'boolean'
      || typeof automatic !== 'boolean') return readFailed();
    let picture;
    if (data.state === 'visible') {
      decodeTimer = timers.set(() => { if (controller === own) readFailed(); }, DECODE_MS);
      picture = await decode(window, data).catch(() => null);
      if (own.signal.aborted) { picture?.close(); return; }
      timers.clear(decodeTimer);
      decodeTimer = null;
      if (!picture) return readFailed();
    } else if (data.frame !== null || (!['idle', 'off'].includes(data.state) && !Object.hasOwn(BLANK, data.state))) return readFailed();
    controller = null;
    dormant = data.state === 'off';
    if (!changing) {
      manual = active;
      auto = automatic;
      shield(state);
    }
    if (picture) {
      try { show(data, picture); } catch { return readFailed(); } finally { picture.close(); }
    } else {
      if (dormant) shrink();
      blank(dormant ? 'idle' : data.state, data.state === 'idle' && !held() && state === 'clear' && !changing);
    }
    sync();
  }

  function setTarget(message) {
    target = null;
    visible = false;
    changing = false;
    activityId = null;
    activeTool = false;
    retryAt = 0;
    pause();
    if (message) {
      // 다음 답은 다른 기기에서 설정을 바꿨을 수 있어 새로 확인한다. 끄기를 저장하지 못했다면 계속 멈춰 둔다.
      dormant = false;
      if (lastDelivery !== message.delivery_id) {
        pointer.reset();
        manual = auto = false;
      }
      lastDelivery = message.delivery_id;
      target = { topic_id: message.topic_id, delivery_id: message.delivery_id };
      activities(message.activities);
    }
  }
  function leave() { away = true; sync(); }
  function enter() { away = false; sync(); }
  function lost() { offline = true; sync(); }
  function back() { offline = false; sync(); }
  sizeLabel(false);
  const forget = session.onForget(() => {
    setTarget(null);
    lastDelivery = null;
    settingRun++;
    saving = blocked = dormant = manual = auto = false;
    enabled = null;
    setting.removeAttribute('aria-pressed');
    setText(setting, '');
  });
  document.addEventListener('visibilitychange', sync);
  window.addEventListener('pagehide', leave);
  window.addEventListener('pageshow', enter);
  window.addEventListener('offline', lost);
  window.addEventListener('online', back);
  return {
    slot, setting, loadSetting: () => configure(), setTarget, activities,
    seen(value) { visible = value; sync(); },
    destroy() {
      setTarget(null);
      forget();
      document.removeEventListener('visibilitychange', sync);
      window.removeEventListener('pagehide', leave);
      window.removeEventListener('pageshow', enter);
      window.removeEventListener('offline', lost);
      window.removeEventListener('online', back);
    },
  };
}
