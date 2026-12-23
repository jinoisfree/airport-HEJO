// 통화 엔진의 시험. 옮겨 온 통화 코드는 진짜를 쓰고 마이크·WebRTC·소리·시계만 가짜다.
import test, { mock } from 'node:test';
import assert from 'node:assert/strict';
import { createVoiceEngine } from '../../dashboard/webapp/js/voice/engine.js';
import { VoiceLiveSession } from '../../dashboard/webapp/js/voice/hermes/voice-live.js';
import { isVoiceStopCommand } from '../../dashboard/webapp/js/voice/hermes/voice-stop-word.js';
import { greeting } from '../../dashboard/webapp/js/voice/korean.js';
import { hermesApiAs } from '../../dashboard/webapp/js/voice/shim/client.js';

const NOW = new Date(2026, 0, 5, 9, 0, 0).getTime();
const flush = () => new Promise((resolve) => setImmediate(resolve));

async function wait(ms) {
  await flush();
  for (let left = ms; left > 0; left -= 50) {
    mock.timers.tick(Math.min(50, left));
    await flush();
  }
}

class FakeTrack {
  enabled = true;
  stopped = false;
  constructor(audio) { this.getSettings = () => ({ echoCancellation: audio?.echoCancellation }); }
  stop() { this.stopped = true; }
}

class FakeStream {
  constructor(tracks) { this.tracks = tracks; }
  getTracks() { return this.tracks; }
  getAudioTracks() { return this.tracks; }
}

/** 브라우저의 `window`처럼 전역 객체 자체에 가짜를 둔다. `microphone`은 요청마다 불리는 가짜 허락 창이다. */
function browser({ microphone, hasMicrophone = true } = {}) {
  const requests = [];
  const tracks = [];
  const peers = [];
  const contexts = [];
  const allow = (constraints) => {
    const track = new FakeTrack(constraints.audio);
    tracks.push(track);
    return new FakeStream([track]);
  };

  class MediaDevices {
    getUserMedia(constraints) {
      assert.ok(this instanceof MediaDevices, '브라우저는 다른 this를 거절한다');
      requests.push(constraints);
      return microphone ? microphone(() => allow(constraints)) : Promise.resolve(allow(constraints));
    }
  }

  class FakePeer extends EventTarget {
    connectionState = 'new';
    iceGatheringState = 'complete';
    localDescription = null;
    remote = null;
    isClosed = false;
    frames = [];
    constructor() { super(); peers.push(this); }
    addTrack(track) { this.track = track; }
    createDataChannel() {
      this.channel = Object.assign(new EventTarget(), {
        readyState: 'connecting',
        send: (frame) => this.frames.push(JSON.parse(frame)),
        close: () => { this.channel.readyState = 'closed'; },
      });
      return this.channel;
    }
    async createOffer() { return { type: 'offer', sdp: 'offer' }; }
    async setLocalDescription(description) { this.localDescription = description; }
    async setRemoteDescription(description) { this.remote = description; }
    close() { this.isClosed = true; }

    receive(event) { this.channel.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(event) })); }
    open() {
      this.channel.readyState = 'open';
      this.receive({ type: 'session.started' });
      this.dispatchEvent(Object.assign(new Event('track'), { track: new FakeTrack() }));
    }
    says(text) { this.receive({ type: 'input_transcript.added', item: { text }, start_ms: 100, end_ms: 500 }); }
    spoken() {
      return this.frames.filter((frame) => frame.channel === 'speakable').map((frame) => frame.content.map((part) => part.text).join(''));
    }
  }

  class FakeAudioContext extends EventTarget {
    state = 'suspended';
    constructor(options) { super(); this.options = options; contexts.push(this); }
    createMediaStreamSource() { return { connect() {}, disconnect() {} }; }
    createAnalyser() {
      return { connect() {}, disconnect() {}, frequencyBinCount: 4, getByteTimeDomainData: (data) => data.fill(128) };
    }
    async resume() {
      assert.notEqual(this.state, 'closed', '닫은 것을 다시 켜지 않는다');
      this.state = 'running';
    }
    async close() {
      assert.ok(!this.isClosing, '두 번 닫으면 브라우저가 오류를 낸다');
      this.isClosing = true;
      await new Promise((resolve) => setTimeout(resolve, 20));
      this.state = 'closed';
    }
  }

  const fakes = {
    Audio: class { muted = false; pause() {} async play() {} },
    AudioContext: FakeAudioContext,
    MediaStream: FakeStream,
    RTCPeerConnection: FakePeer,
    fetch: () => assert.fail('엔진은 직접 요청하지 않는다'),
    navigator: hasMicrophone ? { mediaDevices: new MediaDevices() } : {},
    window: globalThis,
  };
  for (const [name, value] of Object.entries(fakes)) {
    Object.defineProperty(globalThis, name, { configurable: true, value, writable: true });
  }
  return {
    requests, tracks, peers, contexts,
    /** 통화 동안 바뀌는 전역이 모두 원래대로인가. */
    async isRestored() {
      const isPlain = globalThis.AudioContext === FakeAudioContext
        && !(hasMicrophone && Object.hasOwn(globalThis.navigator.mediaDevices, 'getUserMedia'));
      const refused = await hermesApiAs(null, { path: '/api/audio/voice-live/session', body: { history: [], sdp: 'x' } })
        .then(() => false, () => true);
      return isPlain && refused && !isVoiceStopCommand('끊어 줘');
    },
    allClosed: () => tracks.every((track) => track.stopped) && peers.every((peer) => peer.isClosed)
      && contexts.every((context) => context.state === 'closed'),
  };
}

const ANSWER = { ok: true, protocol: 'frameless_bidi', transport: { type: 'answer', sdp: 'answer' } };

function dial(options = {}) {
  const page = browser(options);
  const sent = [];
  const engine = createVoiceEngine({
    window: globalThis,
    async post(message) {
      sent.push(message);
      const custom = options.reply?.(message);
      if (custom !== undefined) return custom;
      if (message.type === 'session') return ANSWER;
      return message.type === 'delegate' ? { turnId: `t${of('delegate').length}` } : {};
    },
  });
  const of = (type) => sent.filter((message) => message.type === type);
  const phases = () => of('phase').map((message) => message.name);
  return { ...page, engine, sent, of, phases };
}

/** 가짜 시계로 약속이 이뤄질 때까지 돌린다. 이뤄진 데 걸린 시간을 돌려준다. */
async function settled(promise, limit = 3_000) {
  let isDone = false;
  promise.then(() => { isDone = true; });
  for (let ms = 0; ms <= limit; ms += 50) {
    await flush();
    if (isDone) return ms;
    await wait(50);
  }
  return assert.fail('끝나지 않았다');
}

function callTest(name, body) {
  test(name, async () => {
    const names = ['Audio', 'AudioContext', 'MediaStream', 'RTCPeerConnection', 'fetch', 'navigator', 'window'];
    const before = names.map((key) => [key, Object.getOwnPropertyDescriptor(globalThis, key)]);
    mock.timers.enable({ apis: ['setTimeout', 'setInterval', 'Date'], now: NOW });
    try {
      await body();
    } finally {
      mock.timers.reset();
      for (const [key, descriptor] of before) {
        delete globalThis[key];
        if (descriptor) Object.defineProperty(globalThis, key, descriptor);
      }
    }
  });
}

const START = { greeting: false, history: [] };

/** 연결된 통화 하나. */
async function connect(call, options = START) {
  call.engine.prime();
  call.engine.start(options);
  await wait(100);
  call.peers.at(-1).open();
  await wait(400);
  return call.peers.at(-1);
}

callTest('prime은 누른 순간 동기로 마이크와 소리를 하나씩 열고 아무것도 알리지 않는다', async () => {
  const call = dial();
  call.engine.prime();
  assert.equal(call.requests.length, 1);
  assert.deepEqual(call.contexts.map((context) => context.state), ['running']);
  call.engine.prime();
  await wait(100);
  assert.equal(call.requests.length, 1);
  assert.equal(call.contexts.length, 1);
  assert.deepEqual(call.sent, []);
  await settled(call.engine.stop());
});

callTest('인사, 위임, 답, 음소거, 끊기가 이어지고 누른 순간 연 마이크와 소리만 쓴다', async () => {
  const call = dial();
  const peer = await connect(call, { greeting: true, history: [{ role: 'user', text: '어제 얘기' }] });
  assert.deepEqual(call.of('session'), [{ type: 'session', sdp: 'offer', history: [{ role: 'user', text: '어제 얘기' }] }]);
  assert.deepEqual(peer.remote, { type: 'answer', sdp: 'answer' });
  assert.deepEqual(call.phases().slice(0, 2), ['connecting', 'listening']);
  assert.deepEqual(peer.spoken(), [greeting(9)]);
  assert.equal(peer.track, call.tracks[0]);
  // 끼어들기 감지용 두 번째 마이크는 열지 않는다.
  assert.deepEqual([call.requests.length, call.contexts.length], [1, 1]);
  assert.equal(call.tracks[0].stopped, false);

  await wait(3_000);
  peer.says('내일 제주 날씨 알려 줘');
  peer.receive({ type: 'delegation.created', item: { id: 'd1', target: 'client', type: 'delegation' } });
  await wait(1_700);
  assert.deepEqual(call.of('delegate').map(({ action, prompt, route }) => [action, route, prompt]), [['new', 'fast', '내일 제주 날씨 알려 줘']]);
  call.engine.send({ type: 'turn', id: 't1', state: 'done', text: '제주는 **맑아요**.' });
  await wait(2_000);
  assert.equal(peer.spoken().at(-1), '제주는 맑아요.');

  call.engine.send({ type: 'mute', on: true });
  assert.equal(call.tracks[0].enabled, false);
  call.engine.send({ type: 'mute', on: false });
  assert.equal(call.tracks[0].enabled, true);
  assert.deepEqual(call.of('muted').map((message) => message.on), [true, false]);

  call.engine.send({ type: 'end' });
  assert.ok(call.tracks[0].stopped, '마이크는 누른 즉시 닫힌다');
  assert.equal(peer.frames.at(-1).type, 'session.close');
  await wait(1_100);
  assert.ok(call.allClosed(), 'stop()을 부르지 않아도 모두 닫힌다');
  assert.deepEqual(call.sent.at(-1), { type: 'ended', reason: 'user' });
  assert.equal(call.of('ended').length, 1);
  assert.ok(await call.isRestored());
});

callTest('말로 끊으면 voice로 끝나고 스스로 놓는다', async () => {
  const call = dial();
  const peer = await connect(call);
  peer.says('끊어 줘');
  await wait(4_500);
  assert.deepEqual(call.of('ended'), [{ type: 'ended', reason: 'voice' }]);
  assert.ok(call.allClosed() && await call.isRestored());
});

callTest('끊은 뒤 같은 엔진으로 다시 통화하고 두 번째 통화도 끝까지 된다', async () => {
  const call = dial();
  await connect(call);
  await settled(call.engine.stop());
  assert.ok(call.allClosed() && await call.isRestored());

  const peer = await connect(call, { ...START, greeting: true });
  assert.deepEqual([call.requests.length, call.peers.length, call.contexts.length], [2, 2, 2]);
  assert.equal(peer.track, call.tracks[1]);
  assert.equal(call.tracks[1].stopped, false);
  assert.deepEqual(peer.spoken(), [greeting(9)]);
  await wait(3_000);
  peer.says('내일 부산 날씨 알려 줘');
  peer.receive({ type: 'delegation.created', item: { id: 'd1', target: 'client', type: 'delegation' } });
  await wait(1_700);
  assert.equal(call.of('delegate').at(-1)?.prompt, '내일 부산 날씨 알려 줘');
  await settled(call.engine.stop());
  assert.ok(call.allClosed() && await call.isRestored());
});

callTest('앞 통화가 연결을 놓는 사이에 다시 걸어도 서로 건드리지 않는다', async () => {
  const call = dial();
  const old = await connect(call);
  call.engine.send({ type: 'end' });
  assert.equal(old.isClosed, false, '끊는다는 말이 나갈 시간을 준다');
  const peer = await connect(call);
  assert.equal(call.tracks[0].stopped, true);
  assert.equal(call.tracks[1].stopped, false);
  await wait(1_100);
  assert.deepEqual([old.isClosed, peer.isClosed, call.tracks[1].stopped, call.contexts[1].state], [true, false, false, 'running']);
  assert.equal(await call.isRestored(), false, '두 번째 통화가 쓰는 전역은 그대로다');
  await settled(call.engine.stop());
  assert.ok(call.allClosed() && await call.isRestored());
});

callTest('stop은 앞 통화가 놓는 것까지 기다린다', async () => {
  const call = dial();
  const old = await connect(call);
  call.engine.send({ type: 'end' });
  call.engine.prime();
  await settled(call.engine.stop());
  assert.ok(old.isClosed && call.allClosed());
});

/** 어느 단계에서 끊는가. `late`는 끊은 뒤에야 마이크가 허락되고, `slow`는 끊은 뒤에야 세션의 답이 온다. */
const STAGES = {
  '누른 직후 마이크를 기다릴 때': { late: true, sessions: 0, async run({ engine }) { engine.prime(); } },
  '마이크만 열렸을 때': { sessions: 0, async run({ engine }) { engine.prime(); await wait(100); } },
  '시작했지만 마이크를 기다릴 때': { late: true, sessions: 0, async run({ engine }) { engine.prime(); engine.start(START); await wait(100); } },
  '세션의 답을 기다릴 때': { slow: true, sessions: 1, async run({ engine }) { engine.prime(); engine.start(START); await wait(100); } },
  '연결된 뒤 말할 때': { sessions: 1, remote: { type: 'answer', sdp: 'answer' }, async run(call) { (await connect(call)).says('내일 날씨'); } },
};
for (const [stage, { late, slow, sessions, remote = null, run }] of Object.entries(STAGES)) {
  callTest(`stop: ${stage} 끊어도 모두 닫고 더 알리지 않는다`, async () => {
    let arrive;
    let answer;
    const call = dial({
      microphone: late ? (allow) => new Promise((resolve) => { arrive = () => resolve(allow()); }) : undefined,
      reply: slow ? (message) => (message.type === 'session' ? new Promise((resolve) => { answer = () => resolve(ANSWER); }) : undefined) : undefined,
    });
    await run(call);
    assert.equal(call.of('session').length, sessions);
    const before = call.sent.length;
    const stopping = call.engine.stop();
    assert.ok(call.tracks.every((track) => track.stopped), '마이크는 부른 즉시 닫힌다');
    assert.ok(await settled(stopping) <= 1_050);
    assert.ok(call.allClosed() && await call.isRestored());

    arrive?.();
    answer?.();
    await wait(5_000);
    assert.equal(call.tracks.length, 1);
    assert.ok(call.allClosed(), '늦게 허락된 마이크도 바로 닫는다');
    for (const peer of call.peers) assert.deepEqual(peer.remote, remote);
    assert.equal(call.sent.length, before, '끊은 뒤에는 알리지 않는다');
    await settled(call.engine.stop());
  });
}

callTest('끊은 뒤 늦게 온 start와 통화가 없을 때의 명령은 버린다', async () => {
  const call = dial();
  call.engine.send({ type: 'mute', on: true });
  call.engine.start(START);
  await settled(call.engine.stop());
  call.engine.prime();
  await settled(call.engine.stop());
  call.engine.start(START);
  call.engine.send({ type: 'end' });
  await wait(200);
  assert.deepEqual([call.requests.length, call.peers.length, call.sent.length], [1, 0, 0]);
  assert.ok(call.allClosed());
});

callTest('시작 전에 온 끊기는 알리고 끝내며 마이크를 닫는다', async () => {
  const call = dial();
  call.engine.prime();
  await wait(100);
  call.engine.send({ type: 'end' });
  call.engine.start(START);
  await wait(200);
  assert.deepEqual(call.sent, [{ type: 'ended', reason: 'user' }]);
  assert.ok(call.allClosed() && call.peers.length === 0);
});

callTest('앱이 세션을 거절하거나 답하지 못하면 받은 코드로 한 번만 끝낸다', async () => {
  const cases = [
    [() => ({ ok: false, code: 'cost_protection' }), 'cost_protection'],
    [() => ({ ok: false }), 'start_failed'],
    [() => ({ ok: true }), 'start_failed'],
    [() => null, 'start_failed'],
    [() => Promise.reject(new Error('gone')), 'start_failed'],
  ];
  for (const [reply, code] of cases) {
    const call = dial({ reply: (message) => (message.type === 'session' ? reply() : undefined) });
    call.engine.prime();
    call.engine.start(START);
    await wait(200);
    assert.deepEqual(call.of('ended'), [{ type: 'ended', reason: 'error', code }]);
    assert.equal(call.peers[0].remote, null);
    assert.ok(call.allClosed() && await call.isRestored());
  }
});

callTest('마이크 거절, 다른 마이크 오류, 마이크가 없는 페이지를 가린다', async () => {
  const cases = [
    [{ microphone: async () => { throw new DOMException('no', 'NotAllowedError'); } }, 'microphone_denied'],
    [{ microphone: async () => { throw new DOMException('no', 'NotFoundError'); } }, 'start_failed'],
    [{ microphone: () => { throw new TypeError('no'); } }, 'start_failed'],
    [{ hasMicrophone: false }, 'start_failed'],
  ];
  for (const [options, code] of cases) {
    const call = dial(options);
    call.engine.prime();
    await wait(100);
    assert.deepEqual(call.sent, [], '거절도 start 뒤에 알린다');
    call.engine.start(START);
    await wait(100);
    assert.deepEqual(call.of('ended'), [{ type: 'ended', reason: 'error', code }]);
    assert.ok(call.allClosed() && await call.isRestored());
  }
});

callTest('허락 창은 60초 기다리고, 넘으면 끝낸 뒤 늦게 열린 마이크를 닫는다', async () => {
  let arrive;
  const call = dial({ microphone: (allow) => new Promise((resolve) => { arrive = () => resolve(allow()); }) });
  call.engine.prime();
  call.engine.start(START);
  await wait(59_900);
  assert.deepEqual(call.of('ended'), []);
  await wait(200);
  assert.deepEqual(call.of('ended'), [{ type: 'ended', reason: 'error', code: 'microphone_timeout' }]);
  arrive();
  await flush();
  assert.ok(call.tracks.length === 1 && call.allClosed());
});

callTest('마이크가 열리기 전의 음소거가 열린 마이크에 적용된다', async () => {
  let arrive;
  const call = dial({ microphone: (allow) => new Promise((resolve) => { arrive = () => resolve(allow()); }) });
  call.engine.prime();
  call.engine.send({ type: 'mute', on: true });
  call.engine.start(START);
  await wait(100);
  arrive();
  await wait(100);
  assert.equal(call.tracks[0].enabled, false);
  assert.deepEqual(call.of('muted'), [{ type: 'muted', on: true }]);
  await settled(call.engine.stop());
});

callTest('멈춘 소리를 다시 켜고, 닫은 뒤에는 켜지 않는다', async () => {
  const call = dial();
  await connect(call);
  const [context] = call.contexts;
  for (const state of ['suspended', 'interrupted']) {
    context.state = state;
    context.dispatchEvent(new Event('statechange'));
    await flush();
    assert.equal(context.state, 'running');
  }
  await settled(call.engine.stop());
  context.dispatchEvent(new Event('statechange'));
  await flush();
  assert.equal(context.state, 'closed');
});

callTest('연결이 끊기면 connection_lost로 끝내고 모두 닫는다', async () => {
  const call = dial();
  const peer = await connect(call);
  peer.connectionState = 'failed';
  peer.dispatchEvent(new Event('connectionstatechange'));
  await flush();
  assert.deepEqual(call.of('ended'), [{ type: 'ended', reason: 'error', code: 'connection_lost' }]);
  // 통화 코드가 먼저 닫기 시작한 소리도 stop()이 끝까지 기다린다.
  await settled(call.engine.stop());
  assert.ok(call.allClosed() && await call.isRestored());
});

callTest('누른 순간의 마이크 요청은 옮겨 온 통화 코드의 요청과 같다', async () => {
  const page = browser();
  createVoiceEngine({ post: async () => ({}), window: globalThis }).prime();
  const session = new VoiceLiveSession({ onClosed() {}, onDelegation() {}, onError() {} });
  void session.start([]).catch(() => {});
  await flush();
  session.close();
  assert.equal(page.requests.length >= 2, true);
  assert.deepEqual(page.requests[0], page.requests[1]);
});

callTest('누른 순간 켜지지 않은 소리는 마이크가 열린 뒤 다시 켠다', async () => {
  let isAllowed = false;
  const call = dial({ microphone: async (allow) => { await flush(); isAllowed = true; return allow(); } });
  const Sound = globalThis.AudioContext;
  const { resume } = Sound.prototype;
  Sound.prototype.resume = async function () { if (isAllowed) await resume.call(this); }; // 사파리: 마이크가 열리기 전에는 켜 주지 않는다
  await connect(call);
  assert.deepEqual([call.contexts.length, call.contexts[0].state], [1, 'running']);
  await settled(call.engine.stop());
});
