// 이벤트 스트림(계약 11.1절): SSE 해석과 끊김·복귀·만료 처리. 무엇을 다시 읽을지는 session.js가 정한다.
import { TIMING } from './contract.js';

const EVENT_ID = /^([0-9A-Za-z]+)-([0-9]+)$/;

function parseObject(text) {
  try {
    const value = JSON.parse(text);
    return value !== null && typeof value === 'object' && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

/**
 * 연결 하나의 SSE 글을 읽는다. 조각은 어디서 잘려도 된다. 빈 줄로 끝나지 않은 마지막 블록은 내보내지 않는다.
 * @param {(event: {id: string|null, type: string, data: object}) => void} onEvent
 */
export function createSseParser(onEvent) {
  let atStart = true;
  let afterCr = false; // 앞 조각이 CR로 끝났다. 이어서 오는 LF는 같은 줄바꿈이다.
  let tail = '';
  let id = null;
  let type = '';
  let data = [];

  function endBlock() {
    const block = { id, type: type || 'message', text: data.join('\n'), hasData: data.length > 0 };
    id = null;
    type = '';
    data = [];
    if (!block.hasData) return;
    // 읽을 수 없는 블록은 id까지 버린다. 뒤 이벤트의 id가 이 자리를 지나가고, 마지막이었다면 다음 연결에서 다시 받을 기회가 남는다.
    const value = parseObject(block.text);
    if (value) onEvent({ id: block.id, type: block.type, data: value });
  }

  function takeLine(line) {
    if (line === '') return endBlock();
    const colon = line.indexOf(':');
    if (colon === 0) return; // 주석(keepalive)
    const field = colon < 0 ? line : line.slice(0, colon);
    let value = colon < 0 ? '' : line.slice(colon + 1);
    if (value.startsWith(' ')) value = value.slice(1);
    if (field === 'data') data.push(value);
    else if (field === 'event') type = value;
    else if (field === 'id') id = value;
    // retry는 무시한다. 대기 시간은 TIMING.reconnectMs를 쓴다.
  }

  return {
    push(text) {
      if (!text) return;
      let from = 0;
      if (atStart && text[0] === '\uFEFF') from = 1;
      atStart = false;
      if (afterCr && text[0] === '\n') from = 1;
      afterCr = false;
      const breaks = /\r\n|\r|\n/g;
      breaks.lastIndex = from;
      for (let found = breaks.exec(text); found; found = breaks.exec(text)) {
        const line = tail + text.slice(from, found.index);
        tail = '';
        from = breaks.lastIndex;
        afterCr = found[0] === '\r' && from === text.length;
        takeLine(line);
      }
      tail += text.slice(from);
    },
  };
}

/**
 * 끊기면 마지막 id로 이어받는 구독 하나. 연결은 언제나 하나뿐이고, 닫은 연결에서 늦게 온 것은 모두 버린다.
 * `now`는 기기가 잠든 동안에도 흐르는 시계여야 한다.
 */
export function createEventStream({
  openEvents,
  onReady = () => {},
  onEvent = () => {},
  onReset = () => {},
  onState = () => {},
  onUnauthorized = () => {},
  now = () => Date.now(),
  setTimer = (fn, ms) => setTimeout(fn, ms),
  clearTimer = (timer) => clearTimeout(timer),
}) {
  let running = false;
  let state = 'stopped';
  let last = null; // {id, epoch, seq}
  let resetPending = false; // 위치를 버렸다. 다음 첫 바이트 뒤에 onReset을 부른다.
  let failures = 0;
  let current = null; // 살아 있는 연결. 비동기 결과는 자기 연결이 이것일 때만 쓴다.
  let waiting = null; // 재연결 대기

  function setState(next) {
    if (state === next) return;
    state = next;
    onState(next);
  }

  /** 마지막 바이트(없으면 연결 시작) 뒤로 지난 시간. 시계가 뒤로 가면 그때부터 다시 잰다. */
  function silentMs(conn) {
    const time = now();
    if (time < conn.lastByteAt) conn.lastByteAt = time;
    return time - conn.lastByteAt;
  }

  function closeAll() {
    if (waiting) clearTimer(waiting.timer);
    waiting = null;
    const conn = current;
    current = null;
    if (!conn) return;
    clearTimer(conn.watchdog);
    conn.controller.abort();
    conn.reader?.cancel().catch(() => {});
  }

  function connect(nextState) {
    closeAll();
    const conn = {
      controller: new AbortController(),
      reader: null,
      since: last?.id,
      lastByteAt: now(),
      readyAt: null,
      watchdog: null,
    };
    current = conn;
    watch(conn, TIMING.streamSilenceMs);
    setState(nextState);
    if (conn === current) read(conn);
  }

  // 화면이 잠기면 타이머가 늦게 돌므로, 타이머는 확인할 때만 알리고 판정은 now()로 한다.
  function watch(conn, delay) {
    conn.watchdog = setTimer(() => {
      if (conn !== current) return;
      const left = TIMING.streamSilenceMs - silentMs(conn);
      if (left > 0) watch(conn, left);
      else ended(null);
    }, delay);
  }

  async function read(conn) {
    try {
      const response = await openEvents({ since: conn.since, signal: conn.controller.signal });
      if (conn !== current) {
        response.body?.cancel().catch(() => {});
        return;
      }
      conn.reader = response.body.getReader();
      const decoder = new TextDecoder();
      const parser = createSseParser((event) => receive(conn, event));
      for (;;) {
        const { done, value } = await conn.reader.read();
        if (conn !== current) return;
        if (done) break;
        if (value.length === 0) continue;
        gotBytes(conn);
        if (conn !== current) return;
        parser.push(decoder.decode(value, { stream: true }));
        if (conn !== current) return;
      }
      ended(null);
    } catch (error) {
      if (conn === current) ended(error);
    }
  }

  function gotBytes(conn) {
    conn.lastByteAt = now();
    if (conn.readyAt !== null) {
      if (conn.lastByteAt - conn.readyAt >= TIMING.streamStaleMs) failures = 0;
      return;
    }
    conn.readyAt = conn.lastByteAt;
    setState('live');
    if (conn !== current) return;
    onReady({ resumed: conn.since !== undefined });
    if (conn !== current || !resetPending) return;
    resetPending = false;
    onReset();
  }

  function receive(conn, event) {
    if (conn !== current) return; // 같은 조각의 앞 이벤트를 처리하다가 멈췄다
    const match = EVENT_ID.exec(event.id ?? '');
    // 형식이 다른 id를 since로 보내면 서버가 거절하므로 위치로 삼지 않는다.
    if (match) {
      const seq = Number(match[2]);
      if (last && last.epoch === match[1] && seq <= last.seq) return;
      last = { id: event.id, epoch: match[1], seq };
    }
    // 첫 바이트만 주고 바로 끊는 서버를 1초마다 두드리지 않도록, 대기 시간은 새 이벤트를 받았거나
    // 첫 바이트 뒤 streamStaleMs가 지나서도 바이트가 왔을 때(gotBytes)만 처음으로 되돌린다.
    failures = 0;
    onEvent(event);
  }

  /** 지금 연결이 끝났다. `error`가 null이면 서버가 닫았거나 응답이 없었다. */
  function ended(error) {
    const { since } = current;
    closeAll();
    if (error?.kind === 'unauthorized') {
      // 먼저 멈춘 뒤 알린다. 알림 안에서 start()를 불러도 그 연결이 남는다.
      running = false;
      setState('stopped');
      onUnauthorized();
      return;
    }
    // since 없이도 만료라고 답하면 이상한 응답이므로 아래의 대기로 보낸다.
    if (error?.kind === 'expired' && since !== undefined) {
      last = null;
      resetPending = true;
      connect('reconnecting');
      return;
    }
    const steps = TIMING.reconnectMs;
    const delay = steps[Math.min(failures, steps.length - 1)];
    failures += 1;
    const wait = { timer: null };
    waiting = wait;
    wait.timer = setTimer(() => {
      if (wait === waiting) connect('reconnecting');
    }, delay);
    setState('reconnecting');
  }

  return {
    start() {
      if (running) return;
      running = true;
      failures = 0;
      connect('connecting');
    },
    stop() {
      if (!running) return;
      running = false;
      closeAll();
      setState('stopped');
    },
    /** 화면 복귀·네트워크 복구. 새 연결은 막 시작한 것으로 치므로 연달아 불러도 다시 연결하지 않는다. */
    wake() {
      if (!running) return;
      if (current && silentMs(current) <= TIMING.streamStaleMs) return;
      // 잠든 동안 쌓인 실패는 지금 네트워크와 상관없다.
      failures = 0;
      connect('reconnecting');
    },
    lastId() {
      return last ? last.id : null;
    },
  };
}
