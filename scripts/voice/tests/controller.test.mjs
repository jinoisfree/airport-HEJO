// 통화 제어기(controller.js)와 제품 조립(bridge.js)의 시험. 가짜 전송과 가짜 시계만 쓰고 소리와 네트워크는 쓰지 않는다.
// Hermes 원본 훅의 시험(use-voice-live-conversation*.test.ts) 가운데 이 앱에 해당하는 사례의 뜻을 옮겼다.
import assert from 'node:assert/strict'
import fs from 'node:fs'
import test, { mock } from 'node:test'

const base = new URL('../../../apps/macos/HejoApp/Sources/HejoApp/Resources/Voice/', import.meta.url)
const { createController } = await import(new URL('controller.js', base))
const { useLanguage } = await import(new URL('shim/language.js', base))

// ── 가짜 시계와 약속 검사 ───────────────────────────────────────────────

const NOW = new Date(2026, 0, 5, 9, 0, 0).getTime()
const flush = () => new Promise(resolve => setImmediate(resolve))

async function wait(ms) {
  await flush()
  for (let left = ms; left > 0; left -= 50) {
    mock.timers.tick(Math.min(50, left))
    await flush()
  }
}

const windowTimers = {
  clearInterval: id => globalThis.clearInterval(id),
  clearTimeout: id => globalThis.clearTimeout(id),
  setInterval: (run, ms) => globalThis.setInterval(run, ms),
  setTimeout: (run, ms) => globalThis.setTimeout(run, ms)
}
const clock = { ...windowTimers, now: () => Date.now() }

const string = value => typeof value === 'string'
const filled = value => string(value) && value.length > 0
const bool = value => typeof value === 'boolean'
const oneOf = (...values) => value => values.includes(value)
const turns = value =>
  Array.isArray(value) &&
  value.every(
    turn => Object.keys(turn).sort().join() === 'role,text' && ['user', 'assistant'].includes(turn.role) && string(turn.text)
  )

/** 갈래 약속 1절의 `post` 표. 물음표가 붙은 것은 없어도 된다. */
const MESSAGES = {
  cancel: { turnId: filled },
  caption: { final: bool, role: oneOf('user', 'assistant'), text: filled },
  delegate: {
    action: oneOf('new', 'replace', 'append'),
    context: value => string(value) && value.length <= 6_000,
    prompt: filled,
    route: oneOf('fast', 'deep')
  },
  ended: { 'code?': filled, reason: oneOf('user', 'voice', 'error') },
  muted: { on: bool },
  phase: { deep: bool, name: oneOf('connecting', 'listening', 'thinking', 'speaking', 'asking') },
  session: { history: turns, sdp: filled }
}

/** 앱으로 간 메시지가 표와 정확히 같은지, 끝은 한 번뿐이고 마지막인지 본다. */
function checkMessages(sent) {
  for (const message of sent) {
    const shape = MESSAGES[message.type]
    assert.ok(shape, `모르는 메시지: ${message.type}`)
    const names = Object.keys(shape).map(name => name.replace('?', ''))
    for (const key of Object.keys(message)) assert.ok(key === 'type' || names.includes(key), `${message.type}.${key}`)
    for (const [name, valid] of Object.entries(shape)) {
      const key = name.replace('?', '')
      if (name.endsWith('?') && !(key in message)) continue
      assert.ok(valid(message[key]), `${message.type}.${key}: ${JSON.stringify(message[key])}`)
    }
  }
  const ends = sent.filter(message => message.type === 'ended')
  assert.ok(ends.length <= 1, 'ended는 한 번만')
  if (ends.length) assert.equal(sent.at(-1).type, 'ended')
}

const KOREAN = {
  attentionLine: () => '화면에서 확인해 주세요.',
  greeting: hour => `${hour}시 인사.`,
  isCancel: text => /^취소해\.?$/.test(text),
  isRequest: text => /줘\.?$/.test(text),
  isStatusQuestion: text => /^어디까지 됐어\?$/.test(text),
  isStop: text => /^끊어 줘\.?$/.test(text),
  progressLine: (kind, deep) => `진행 ${kind} ${deep}.`,
  promisesWork: text => /볼게요\.?$/.test(text),
  speakable: markdown => markdown.replace(/\*\*/g, '').replace(/\n{2,}/g, ' ').replace(/\n/g, ' ').trim(),
  stripDeepRequest: text => text.replace(/고급 모델로\s*(?:해 ?줘\.?)?/, '').replace(/\s+/g, ' ').trim(),
  wantsDeep: text => text.includes('고급 모델로')
}

// ── 가짜 전송 ───────────────────────────────────────────────────────────

class FakeSession {
  activeDelegationId = null
  audio = { muted: false }
  closed = 0
  connected = true
  context = []
  dropped = 0
  history = null
  spoken = []
  thoughts = []
  track = null

  constructor(handlers, options) {
    this.handlers = handlers
    this.options = options
  }

  async start(history) {
    this.history = history
    await this.options.beforeMic
    if (this.options.failure) throw this.options.failure
    this.track = { enabled: true, stopped: false }
    this.handlers.onMicStream?.({})
    await this.options.beforeAnswer
  }

  contextWindow = () => [...this.context]
  dropQueuedSpeech = () => (this.dropped += 1)
  speak = (id, text) => this.spoken.push([id, text])
  think = (id, text) => this.thoughts.push([id, text])
  setMuted = on => {
    if (this.track) this.track.enabled = !on
  }
  close = () => {
    this.closed += 1
    if (this.track) this.track.stopped = true
  }
}

async function openCall({ start = {}, session: options = {}, reply } = {}) {
  const sent = []
  let session
  let delegations = 0
  const bridge = {
    async post(message) {
      sent.push(message)
      const custom = reply?.(message, delegations)
      if (custom !== undefined) return custom
      if (message.type === 'delegate') return { turnId: `t${++delegations}` }
      return {}
    }
  }
  const controller = createController({
    bridge,
    clock,
    korean: KOREAN,
    transport: handlers => (session = new FakeSession(handlers, options))
  })
  controller.receive({ greeting: false, history: [], type: 'start', ...start })
  await flush()

  let at = 0
  let utterance = 0
  const fragment = (speaker, text, more) => {
    const said = { endMs: at + 400, speaker, startMs: at, text, ...more }
    at += 500
    session.context.push(said)
    session.handlers.onTranscript(said)
    return said
  }
  const call = {
    controller,
    /** 새 마디 하나. `same`이면 앞 마디에 이어진다. */
    hear: (text, { same = false } = {}) => fragment('user', text, { utterance: same ? utterance : ++utterance }),
    voice: (text, more) => fragment('assistant', text, more),
    /** GPT-Live가 지금까지의 말로 위임을 연다. */
    delegate(id, more = {}) {
      session.activeDelegationId = id
      return session.handlers.onDelegation(id, session.contextWindow(), { utterance, ...more })
    },
    /** GPT-Live가 위임하지 않은 말을 넘긴다. */
    aside: text =>
      session.handlers.onDelegation(session.activeDelegationId, session.contextWindow(), {
        action: 'aside',
        request: text,
        utterance
      }),
    async ask(text, id = 'd1') {
      call.hear(text)
      void call.delegate(id)
      await flush()
    },
    turn: (id, state, text = '', activity) =>
      controller.receive({ id, state, text, type: 'turn', ...(activity ? { activity } : {}) }),
    send: (type, values = {}) => controller.receive({ type, ...values }),
    speaking: on => session.handlers.onSpeakingChange(on),
    sent,
    get session() {
      return session
    },
    of: type => sent.filter(message => message.type === type),
    get requests() {
      return call.of('delegate').map(({ action, prompt, route }) => [action, route, prompt])
    },
    get phases() {
      return call.of('phase').map(({ deep, name }) => (deep ? `${name}+` : name))
    },
    get said() {
      return session.spoken.map(([, text]) => text)
    }
  }
  return call
}

/** 가짜 시계에서 돌리고, 모든 시험에서 앱으로 간 메시지를 표와 맞춰 본다. */
function voiceTest(name, body) {
  test(name, async () => {
    mock.timers.enable({ apis: ['setTimeout', 'setInterval', 'Date'], now: NOW })
    globalThis.window = windowTimers
    useLanguage(KOREAN)
    const calls = []
    try {
      await body(async options => {
        const call = await openCall(options)
        calls.push(call)
        return call
      })
      for (const call of calls) {
        call.send('end')
        await flush()
        checkMessages(call.sent)
        assert.ok(call.session.closed > 0, '끝난 통화는 연결을 놓는다')
        const count = call.sent.length
        await wait(20_000)
        assert.equal(call.sent.length, count, '끝난 뒤에는 아무것도 보내지 않는다')
      }
    } finally {
      mock.timers.reset()
      useLanguage({})
      delete globalThis.window
    }
  })
}

// ── 위임과 답 ───────────────────────────────────────────────────────────

voiceTest('위임을 앱에 넘기고 답을 읽는다', async open => {
  const call = await open({ start: { history: [{ role: 'user', text: '어제 얘기' }, { role: 'assistant', text: '네.' }] } })
  assert.deepEqual(
    call.session.history.map(({ content, role }) => [role, content[0].text]),
    [['user', '어제 얘기'], ['assistant', '네.']]
  )

  await call.ask('내일 제주 날씨 알려줘')
  assert.deepEqual(call.requests, [['new', 'fast', '내일 제주 날씨 알려줘']])
  assert.match(call.of('delegate')[0].context, /User: 내일 제주 날씨 알려줘/)

  call.turn('t1', 'running')
  await wait(3_000)
  call.turn('t1', 'done', '제주는 맑아요. 낮에는 12도예요.')
  await wait(400)
  assert.deepEqual(call.session.spoken, [['d1', '제주는 맑아요. 낮에는 12도예요.']])
  call.speaking(true)
  call.speaking(false)
  assert.deepEqual(call.phases, ['connecting', 'listening', 'thinking', 'listening', 'speaking', 'listening'])
})

voiceTest('쓰는 중인 답은 끝난 문장부터 한 번씩만 읽는다', async open => {
  const call = await open()
  await call.ask('날씨 알려줘')
  await wait(2_000)
  call.turn('t1', 'running', '제주는 맑아요. 부산')
  await wait(400)
  assert.deepEqual(call.said, ['제주는 맑아요.'])
  call.turn('t1', 'running', '제주는 맑아요. 부산은 흐려요. 서울')
  await wait(400)
  call.turn('t1', 'done', '제주는 맑아요. 부산은 흐려요. 서울은 눈이 와요')
  await wait(400)
  assert.deepEqual(call.said, ['제주는 맑아요.', '부산은 흐려요.', '서울은 눈이 와요'])
})

voiceTest('위임의 답보다 먼저 온 turn도 놓치지 않는다', async open => {
  let answer
  const call = await open({
    reply: message => (message.type === 'delegate' ? new Promise(resolve => (answer = resolve)) : undefined)
  })
  await call.ask('날씨 알려줘')
  await wait(2_000)
  call.turn('t1', 'done', '맑아요.')
  await wait(400)
  assert.deepEqual(call.said, [])
  answer({ turnId: 't1' })
  await wait(400)
  assert.deepEqual(call.said, ['맑아요.'])
})

voiceTest('사용자가 한 말이 prompt이고 음성 모델이 고쳐 쓴 말은 context로만 간다', async open => {
  const call = await open()
  call.hear('제주 숙소 찾아줘')
  void call.delegate('d1', { request: '제주도의 호텔을 검색한다' })
  await flush()
  const [message] = call.of('delegate')
  assert.equal(message.prompt, '제주 숙소 찾아줘')
  assert.match(message.context, /제주도의 호텔을 검색한다/)
})

voiceTest('사용자의 말이 없는 위임(음성 모델의 혼잣말)은 넘기지 않는다', async open => {
  const call = await open()
  call.voice('안녕하세요. 친구 신청은 어떻게 됐을까요?')
  void call.delegate('d1')
  await wait(500)
  void call.delegate('d2', { request: '친구 신청 상태를 확인한다' })
  await wait(500)
  assert.deepEqual(call.requests, [])
})

voiceTest('이미 넘긴 말은 다음 요청에 되풀이하지 않고, 이어 말한 요청은 온전히 넘긴다', async open => {
  const call = await open()
  await call.ask('제주 날씨 알려줘')
  call.turn('t1', 'done', '맑아요.')
  await wait(3_000)
  call.hear('숙소도 찾는데')
  call.voice('네, 말씀하세요.')
  call.hear('수영장 있는 데로 골라줘')
  void call.delegate('d2')
  await flush()
  assert.deepEqual(call.requests.at(-1), ['new', 'fast', '숙소도 찾는데 수영장 있는 데로 골라줘'])
})

voiceTest('음성 모델이 스스로 답한 질문은 다음 요청에 붙지 않는다', async open => {
  const call = await open()
  call.hear("What's the tallest mountain in Japan")
  call.voice('Mount Fuji.')
  await wait(5_000)
  call.hear('Can you look up the weather there')
  void call.delegate('d1')
  await flush()
  assert.deepEqual(call.requests, [['new', 'fast', 'Can you look up the weather there']])
})

voiceTest('자막 판정 뒤에 늦게 온 위임은 사용자의 말을 되찾는다', async open => {
  const call = await open()
  call.hear("What's the weather in Tokyo")
  call.voice('The weather in Tokyo, coming right up.')
  await wait(5_000)
  void call.delegate('d1')
  await flush()
  assert.deepEqual(call.requests, [['new', 'fast', "What's the weather in Tokyo"]])
})

voiceTest('맥락은 6000자를 넘지 않고 최근 말을 남긴다', async open => {
  const call = await open()
  for (let index = 0; index < 8; index += 1) call.voice(`${index}번째 이야기 ${'가나다라 '.repeat(220)}`)
  await call.ask('마지막 요청 들어줘')
  const [{ context }] = call.of('delegate')
  assert.ok(context.length <= 6_000 && context.length > 5_000)
  assert.ok(context.endsWith('User: 마지막 요청 들어줘'))
})

voiceTest('긴 목록은 앞부분만 읽고 나머지는 화면에 있다고 말한다', async open => {
  const call = await open()
  await call.ask('텐트 비교해줘')
  await wait(3_000)
  call.turn('t1', 'done', '세 개를 비교했어요.\n1. 하프돔이 가장 좋아요.\n2. 빅아그네스\n3. 니모')
  await wait(400)
  const said = call.said.join(' ')
  assert.match(said, /세 개를 비교했어요\..*하프돔이 가장 좋아요\./)
  assert.doesNotMatch(said, /빅아그네스/)
  assert.ok(said.endsWith('나머지 2개와 전체 답은 화면에 있어요.'))
})

voiceTest('긴 답이 물으며 끝나면 그 질문을 마지막에 말한다', async open => {
  const call = await open()
  await call.ask('식당 골라줘')
  await wait(3_000)
  call.turn('t1', 'done', '세 곳이 있어요.\n1. 가온\n2. 나래\n3. 다솜\n어디로 예약할까요?')
  await wait(400)
  assert.ok(call.said.at(-1).endsWith('화면에 있어요. 어디로 예약할까요?'))
})

// ── 끼어들기와 정정 ─────────────────────────────────────────────────────

voiceTest('사용자가 말하는 동안과 음성 모델이 답하는 동안에는 답을 읽지 않는다', async open => {
  const call = await open()
  await call.ask('뉴스 알려줘')
  await wait(5_000)
  call.hear('그런데 열두 곱하기 열둘은')
  call.turn('t1', 'done', '첫째 소식이에요. 둘째 소식이에요.')
  call.turn('t1', 'running', '첫째')
  await wait(1_000)
  assert.deepEqual(call.said, [])
  call.speaking(true)
  await wait(3_000)
  assert.deepEqual(call.said, [])
  call.speaking(false)
  await wait(400)
  assert.deepEqual(call.said, [])
  await wait(600)
  assert.deepEqual(call.said, ['첫째 소식이에요. 둘째 소식이에요.'])
})

voiceTest('읽는 도중 끼어들면 다음 문장을 멈추고 조용해진 뒤 잇는다', async open => {
  const call = await open()
  await call.ask('뉴스 알려줘')
  await wait(2_000)
  call.turn('t1', 'running', '첫째 소식이에요. 둘째')
  await wait(400)
  call.speaking(true)
  call.hear('어')
  call.speaking(false)
  call.turn('t1', 'done', '첫째 소식이에요. 둘째 소식이에요.')
  await wait(1_200)
  assert.deepEqual(call.said, ['첫째 소식이에요.'])
  await wait(800)
  assert.deepEqual(call.said, ['첫째 소식이에요.', '둘째 소식이에요.'])
})

voiceTest('진행 중에 바꾸는 말은 replace이고 옛 요청의 늦은 turn은 무시한다', async open => {
  const call = await open()
  await call.ask('제주 날씨 알려줘')
  call.turn('t1', 'running', '제주')
  await wait(2_000)
  await call.ask('아니 부산 날씨 알려줘', 'd2')
  assert.deepEqual(call.requests.at(-1), ['replace', 'fast', '아니 부산 날씨 알려줘'])
  call.turn('t1', 'running', '제주는 맑아요. 바람이 불어요.')
  call.turn('t1', 'done', '제주는 맑아요. 바람이 불어요.')
  await wait(2_000)
  call.turn('t2', 'done', '부산은 흐려요.')
  await wait(2_000)
  assert.deepEqual(call.session.spoken, [['d2', '부산은 흐려요.']])
})

voiceTest('바뀐 요청이 아직 번호를 받기 전이어도 다음 요청은 차례로 replace로 간다', async open => {
  const waiting = []
  const call = await open({
    reply: message => (message.type === 'delegate' ? new Promise(resolve => waiting.push(resolve)) : undefined)
  })
  await call.ask('첫째 해줘')
  await call.ask('둘째 해줘', 'd2')
  await call.ask('셋째 해줘', 'd3')
  assert.equal(call.requests.length, 1)
  waiting.shift()({ turnId: 't1' })
  await flush()
  assert.deepEqual(call.requests, [['new', 'fast', '첫째 해줘'], ['replace', 'fast', '셋째 해줘']])
})

voiceTest('말하지 못한 끝난 답은 다음 요청의 맥락으로 간다', async open => {
  const call = await open()
  await call.ask('자전거 비교해줘')
  await wait(3_000)
  call.speaking(true)
  call.turn('t1', 'done', '텐웨이즈가 가장 좋아요.')
  await wait(1_000)
  await call.ask('무게도 비교해줘', 'd2')
  const message = call.of('delegate').at(-1)
  assert.equal(message.action, 'new')
  assert.match(message.context, /never spoken.*텐웨이즈가 가장 좋아요\./)
  call.speaking(false)
  await wait(3_000)
  assert.deepEqual(call.said, [])
})

voiceTest('쓰다 만 답은 다음 요청의 맥락에 붙이지 않는다', async open => {
  const call = await open()
  await call.ask('제주 날씨 알려줘')
  call.turn('t1', 'running', '제주는 맑아요. 바람')
  await call.ask('부산 날씨 알려줘', 'd2')
  assert.doesNotMatch(call.of('delegate').at(-1).context, /never spoken/)
})

voiceTest('음성 모델이 위임하지 않은 정정은 append로 진행 중인 답에 덧붙인다', async open => {
  const call = await open({
    reply: (message, count) => (message.action === 'append' ? { turnId: `t${count}` } : undefined)
  })
  await call.ask('이번 주말 날씨 알려줘')
  call.turn('t1', 'running', '', 'tool')
  await wait(3_000)
  call.hear('파리 대신 로마로 해줘')
  await wait(1_500)
  void call.aside('파리 대신 로마로 해줘')
  await flush()
  assert.deepEqual(call.requests.at(-1), ['append', 'fast', '파리 대신 로마로 해줘'])

  // 덧붙인 말을 읽기 전에 쓴 글은 다음 단계가 보일 때까지 읽지 않는다.
  call.turn('t1', 'running', '파리는 추워요. 그', 'tool')
  await wait(3_000)
  assert.deepEqual(call.said, [])
  call.turn('t1', 'done', '로마는 14도예요.')
  await wait(400)
  assert.deepEqual(call.said, ['로마는 14도예요.'])
  assert.deepEqual(call.of('cancel'), [])
})

voiceTest('덧붙인 말에 앱이 새 번호를 주어도 답을 한 번만 읽는다', async open => {
  const call = await open()
  await call.ask('제주 날씨 알려줘')
  call.turn('t1', 'running', '제주는 맑아요. 바')
  await wait(2_000)
  assert.deepEqual(call.said, ['제주는 맑아요.'])
  await call.ask('그리고 숙소도 찾아줘', 'd2')
  assert.deepEqual(call.requests.at(-1), ['append', 'fast', '그리고 숙소도 찾아줘'])
  call.turn('t1', 'done', '제주는 맑아요. 숙소는 바다 앞이에요.')
  call.turn('t2', 'done', '제주는 맑아요. 숙소는 바다 앞이에요.')
  await wait(3_000)
  assert.deepEqual(call.said, ['제주는 맑아요.', '숙소는 바다 앞이에요.'])
})

voiceTest('덧붙이기를 거절당하면 새 요청으로 한 번 더 보낸다', async open => {
  const call = await open({ reply: message => (message.action === 'append' ? { error: 'busy' } : undefined) })
  await call.ask('제주 날씨 알려줘')
  await call.ask('그리고 숙소도 찾아줘', 'd2')
  await flush()
  assert.deepEqual(call.requests.map(([action]) => action), ['new', 'append', 'replace'])
})

voiceTest('맞장구는 넘기지 않고, 끝난 뒤에는 음성 모델이 약속한 말만 새 요청이 된다', async open => {
  const call = await open()
  await call.ask('이번 주말 날씨 알려줘')
  await wait(2_000)
  call.hear('응 좋아')
  await call.aside('응 좋아')
  call.turn('t1', 'done', '맑아요.')
  await wait(3_000)
  call.speaking(true)
  call.speaking(false)
  await wait(3_000)

  const kept = async (said, reply) => {
    call.hear(said)
    await wait(1_500)
    void call.aside(said)
    call.voice(reply)
    await wait(5_000)
  }
  await kept('고마워 정말 잘 들었어', '천만에요.')
  assert.equal(call.requests.length, 1)
  await kept('베를린 날씨는 어떨까 궁금하네', '베를린도 확인해 볼게요.')
  assert.deepEqual(call.requests.at(-1), ['new', 'fast', '베를린 날씨는 어떨까 궁금하네'])
})

voiceTest('진행을 묻는 말은 새 요청이 되지 않고, 섞여 있으면 바꾸는 말만 넘긴다', async open => {
  const call = await open()
  await call.ask('산책로 찾아줘')
  await wait(3_000)
  await call.ask('어디까지 됐어?', 'd2')
  assert.equal(call.requests.length, 1)
  await call.ask('바닷가로 바꿔줘. 어디까지 됐어?', 'd3')
  assert.deepEqual(call.requests.at(-1), ['replace', 'fast', '바닷가로 바꿔줘.'])
})

// ── 취소와 끊기 ─────────────────────────────────────────────────────────

voiceTest('취소하라는 말은 진행 중인 답을 멈추고 통화는 계속한다', async open => {
  const call = await open()
  await call.ask('산책로 찾아줘')
  call.turn('t1', 'running', '첫째')
  await wait(2_000)
  call.hear('취소해')
  await wait(1_600)
  assert.deepEqual(call.of('cancel'), [{ turnId: 't1', type: 'cancel' }])
  void call.delegate('d2')
  await flush()
  call.turn('t1', 'cancelled', '첫째 길이에요. 둘째')
  await wait(3_000)
  assert.equal(call.requests.length, 1)
  assert.deepEqual(call.said, [])
  assert.equal(call.phases.at(-1), 'listening')

  await call.ask('날씨 알려줘', 'd3')
  assert.deepEqual(call.requests.at(-1), ['new', 'fast', '날씨 알려줘'])
})

voiceTest('번호를 받기 전에 취소하면 받자마자 취소하고, 기다리던 요청은 보내지 않는다', async open => {
  const waiting = []
  const call = await open({
    reply: message => (message.type === 'delegate' ? new Promise(resolve => waiting.push(resolve)) : undefined)
  })
  await call.ask('첫째 해줘')
  call.send('cancelTurn')
  await flush()
  assert.deepEqual(call.of('cancel'), [])
  waiting.shift()({ turnId: 't1' })
  await flush()
  assert.deepEqual(call.of('cancel'), [{ turnId: 't1', type: 'cancel' }])

  await call.ask('둘째 해줘', 'd2')
  await call.ask('셋째 해줘', 'd3')
  call.send('cancelTurn')
  waiting.shift()({ turnId: 't2' })
  await flush()
  assert.deepEqual(call.requests.map(([, , prompt]) => prompt), ['첫째 해줘', '둘째 해줘'])
})

voiceTest('앱에서 취소된 답은 더 읽지 않는다', async open => {
  const call = await open()
  await call.ask('산책로 찾아줘')
  await wait(2_000)
  call.turn('t1', 'cancelled', '첫째 길이에요. 둘째 길이에요.')
  await wait(3_000)
  assert.deepEqual(call.said, [])
  assert.equal(call.phases.at(-1), 'listening')
})

voiceTest('끊으라는 말만 하면 끊고, 하던 일은 취소하지 않는다', async open => {
  const call = await open()
  await call.ask('산책로 찾아줘')
  await wait(2_000)
  call.hear('끊어 줘.')
  await wait(2_800)
  assert.deepEqual(call.of('ended'), [])
  await wait(300)
  assert.deepEqual(call.of('ended'), [{ reason: 'voice', type: 'ended' }])
  assert.deepEqual(call.of('cancel'), [])
  assert.ok(call.session.track.stopped)
})

voiceTest('끊으라는 말 뒤에 말이 이어지면 끊지 않는다', async open => {
  const call = await open()
  call.hear('끊어 줘.')
  await wait(1_800)
  call.hear('아니 잠깐 날씨만 알려줘')
  await wait(5_000)
  assert.deepEqual(call.of('ended'), [])
})

voiceTest('끊으라는 말만 위임되면 뒷말을 기다렸다가 요청으로 넘기거나 끊는다', async open => {
  const call = await open()
  call.hear('끊어 줘.')
  void call.delegate('d1')
  await wait(500)
  call.hear(' 아니 날씨 알려줘', { same: true })
  await wait(5_000)
  assert.deepEqual(call.of('ended'), [])
  assert.deepEqual(call.requests, [['new', 'fast', '끊어 줘. 아니 날씨 알려줘']])

  const bare = await open()
  bare.hear('끊어 줘.')
  void bare.delegate('d1')
  await wait(1_600)
  assert.deepEqual(bare.of('ended'), [{ reason: 'voice', type: 'ended' }])
})

// ── 고급 답 ─────────────────────────────────────────────────────────────

voiceTest('말로 고급을 부탁한 요청 한 번만 deep이고 다음은 fast로 돌아온다', async open => {
  const call = await open()
  await call.ask('고급 모델로 일정 짜줘')
  assert.deepEqual(call.requests, [['new', 'deep', '일정 짜줘']])
  await wait(2_000)
  call.turn('t1', 'done', '짰어요.')
  await wait(400)
  call.speaking(true)
  call.speaking(false)
  assert.deepEqual(call.phases, ['connecting', 'listening', 'thinking+', 'listening', 'speaking+', 'listening'])
  await wait(1_000)
  await call.ask('날씨 알려줘', 'd2')
  assert.deepEqual(call.requests.at(-1), ['new', 'fast', '날씨 알려줘'])
})

voiceTest('고급 버튼은 다음 요청 한 번에만 쓰이고, 다시 누르면 꺼진다', async open => {
  const call = await open()
  call.send('deepNext', { on: true })
  await call.ask('일정 짜줘')
  call.turn('t1', 'done', '짰어요.')
  await wait(3_000)
  await call.ask('날씨 알려줘', 'd2')
  call.turn('t2', 'done', '맑아요.')
  await wait(3_000)
  call.send('deepNext', { on: true })
  call.send('deepNext', { on: false })
  await call.ask('뉴스 알려줘', 'd3')
  assert.deepEqual(call.requests.map(([, route]) => route), ['deep', 'fast', 'fast'])
})

voiceTest('"고급 모델로 해줘"만 말하면 직전 요청을 고급으로 다시 한다', async open => {
  const call = await open()
  await call.ask('일정 짜줘')
  call.turn('t1', 'done', '짰어요.')
  await wait(3_000)
  await call.ask('고급 모델로 해줘', 'd2')
  assert.deepEqual(call.requests.at(-1), ['new', 'deep', '일정 짜줘'])

  // 진행 중이면 그 답을 바꾼다. 위임되지 않아도 마디가 끝나면 처리하고 늦은 위임은 되풀이하지 않는다.
  const running = await open()
  await running.ask('일정 짜줘')
  await wait(2_000)
  running.hear('고급 모델로 해줘')
  await wait(1_600)
  void running.delegate('d2')
  await flush()
  assert.deepEqual(running.requests, [['new', 'fast', '일정 짜줘'], ['replace', 'deep', '일정 짜줘']])
})

voiceTest('다시 할 요청이 없거나 이미 고급 답이었으면 다음 요청을 고급으로 받는다', async open => {
  const call = await open()
  await call.ask('고급 모델로 해줘')
  assert.deepEqual(call.requests, [])
  assert.match(call.said[0], /다음 요청/)
  await call.ask('일정 짜줘', 'd2')
  call.turn('t1', 'done', '짰어요.')
  await wait(3_000)
  await call.ask('고급 모델로 해줘', 'd3')
  await call.ask('날씨 알려줘', 'd4')
  assert.deepEqual(call.requests, [['new', 'deep', '일정 짜줘'], ['new', 'deep', '날씨 알려줘']])
})

voiceTest('빠른 답 도중의 고급 요청은 덧붙이지 않고 바꾼다', async open => {
  const call = await open()
  await call.ask('제주 날씨 알려줘')
  await wait(2_000)
  call.hear('고급 모델로 숙소도 찾아줘')
  await wait(1_500)
  void call.aside('고급 모델로 숙소도 찾아줘')
  await flush()
  assert.deepEqual(call.requests.at(-1), ['replace', 'deep', '숙소도 찾아줘'])
  await call.ask('그리고 식당도 찾아줘', 'd2')
  assert.deepEqual(call.requests.at(-1), ['append', 'deep', '그리고 식당도 찾아줘'])
})

// ── 진행 안내 ───────────────────────────────────────────────────────────

voiceTest('오래 조용하면 12초에 한 번, 그 뒤 20초마다 진행을 말한다', async open => {
  const call = await open()
  await call.ask('고급 모델로 일정 짜줘')
  call.turn('t1', 'running', '', 'thinking')
  await wait(2_000)
  assert.deepEqual(call.session.thoughts, [])
  await wait(1_000)
  assert.equal(call.session.thoughts.length, 1)
  assert.match(call.session.thoughts[0][1], /still running.*thinking.*more careful/)

  await wait(8_600)
  assert.deepEqual(call.said, [])
  await wait(800)
  assert.deepEqual(call.said, ['진행 thinking true.'])
  call.turn('t1', 'running', '', 'tool')
  await wait(19_000)
  assert.equal(call.said.length, 1)
  await wait(1_400)
  assert.deepEqual(call.said, ['진행 thinking true.', '진행 tool true.'])
  assert.match(call.session.thoughts.at(-1)[1], /using a tool/)
})

voiceTest('답이 끝나면 음성 모델에게 끝났다고 알려 진행 질문에 옛 상태로 답하지 않게 한다', async open => {
  const call = await open()
  await call.ask('자전거 골라줘')
  call.turn('t1', 'running', '', 'tool')
  await wait(4_000)
  call.speaking(true)
  call.turn('t1', 'done', '텐웨이즈를 골랐어요. 가벼워요.')
  await wait(400)
  assert.match(call.session.thoughts.at(-1)[1], /is done and its result is about to be said/)
  call.speaking(false)
  await wait(1_000)
  call.speaking(true)
  await wait(5_000)
  call.hear('다 됐나')
  assert.match(call.session.thoughts.at(-1)[1], /is finished.*텐웨이즈를 골랐어요\./)
  const count = call.session.thoughts.length
  call.speaking(false)
  await wait(5_000)
  assert.equal(call.session.thoughts.length, count)
})

voiceTest('앱이 요청을 거절하거나 답이 실패하면 말로 알리고 통화를 계속한다', async open => {
  const refused = await open({ reply: message => (message.type === 'delegate' ? { error: 'offline' } : undefined) })
  await refused.ask('날씨 알려줘')
  assert.match(refused.said[0], /전달하지 못했어요/)
  assert.equal(refused.phases.at(-1), 'listening')

  const failed = await open()
  await failed.ask('날씨 알려줘')
  failed.turn('t1', 'failed')
  await wait(3_000)
  assert.match(failed.said[0], /답을 끝내지 못했어요/)
  assert.equal(failed.phases.at(-1), 'listening')
})

// ── 허락·질문·보안 입력 ─────────────────────────────────────────────────

voiceTest('허락 카드가 열리면 한 번 안내하고 말로는 아무 답도 보내지 않는다', async open => {
  const call = await open()
  await call.ask('메일 보내줘')
  call.turn('t1', 'running', '', 'tool')
  await wait(3_000)
  call.send('attention', { open: true })
  call.send('attention', { open: true })
  await wait(10_000)
  assert.deepEqual(call.said, ['화면에서 확인해 주세요.'])
  assert.equal(call.phases.at(-1), 'asking')
  assert.match(call.session.thoughts.at(-1)[1], /cannot be approved/)

  // 위임으로 오든, 덧붙임으로 오든, 복구된 위임으로 오든 넘기지 않는다.
  call.hear('응 그거 허락해줘')
  void call.delegate('d2')
  await wait(1_600)
  void call.aside('응 그거 허락해줘')
  call.voice('네, 허락할게요.')
  await wait(3_000)
  assert.equal(call.requests.length, 1)
  assert.deepEqual(call.said, ['화면에서 확인해 주세요.', '화면에서 확인해 주세요.'])

  // 카드가 닫힌 뒤에도 그 말은 요청에도 맥락에도 남지 않는다.
  call.send('attention', { open: false })
  await wait(2_000)
  assert.equal(call.phases.at(-1), 'thinking')
  void call.delegate('d3')
  await flush()
  assert.equal(call.requests.length, 1)
  await call.ask('그리고 숙소도 찾아줘', 'd4')
  const message = call.of('delegate').at(-1)
  assert.equal(message.prompt, '그리고 숙소도 찾아줘')
  assert.doesNotMatch(message.context, /허락/)
  assert.deepEqual(call.of('cancel'), [])
})

voiceTest('카드가 열리고 닫히는 순간에 걸친 말도 넘기지 않는다', async open => {
  const call = await open()
  await call.ask('메일 보내줘')
  await wait(2_000)
  call.hear('응 그거')
  call.send('attention', { open: true })
  await wait(200)
  call.send('attention', { open: false })
  call.hear(' 허락해줘', { same: true })
  void call.delegate('d2')
  await wait(3_000)
  assert.equal(call.requests.length, 1)
  assert.match(call.said.at(-1), /다시 말씀해 주세요/)

  call.send('attention', { open: true })
  call.send('attention', { open: false })
  await wait(500)
  call.hear('늦게 도착한 허락해줘')
  void call.delegate('d3')
  await wait(3_000)
  assert.equal(call.requests.length, 1)
})

voiceTest('덧붙임을 판정하는 동안 카드가 열려도 넘기지 않는다', async open => {
  const call = await open()
  await call.ask('날씨 알려줘')
  call.turn('t1', 'done', '맑아요.')
  await wait(3_000)
  call.speaking(true)
  call.speaking(false)
  await wait(3_000)
  call.hear('저번에 말한 메일 보내줘')
  await wait(1_500)
  void call.aside('저번에 말한 메일 보내줘')
  call.speaking(true)
  call.voice('네, 확인해 볼게요.')
  await wait(400)
  call.send('attention', { open: true })
  call.speaking(false)
  await wait(5_000)
  assert.equal(call.requests.length, 1)
})

voiceTest('카드가 열려 있어도 취소와 끊기는 말로 된다', async open => {
  const call = await open()
  await call.ask('메일 보내줘')
  await wait(2_000)
  call.send('attention', { open: true })
  await wait(2_000)
  call.hear('취소해')
  await wait(1_600)
  assert.deepEqual(call.of('cancel'), [{ turnId: 't1', type: 'cancel' }])
  call.hear('끊어 줘')
  await wait(3_100)
  assert.deepEqual(call.of('ended'), [{ reason: 'voice', type: 'ended' }])
})

// ── 음소거와 소리 멈추기 ────────────────────────────────────────────────

voiceTest('음소거하면 마이크 트랙이 꺼지고 풀면 켜진다', async open => {
  const call = await open()
  call.send('mute', { on: true })
  assert.equal(call.session.track.enabled, false)
  call.send('mute', { on: false })
  assert.equal(call.session.track.enabled, true)
  assert.deepEqual(call.of('muted').map(({ on }) => on), [true, false])
})

voiceTest('마이크가 열리기 전에 음소거하면 꺼진 채로 열린다', async open => {
  let openMic
  const call = await open({ session: { beforeMic: new Promise(resolve => (openMic = resolve)) } })
  call.send('mute', { on: true })
  openMic()
  await flush()
  assert.equal(call.session.track.enabled, false)
  assert.equal(call.phases.at(-1), 'listening')
})

voiceTest('stopSpeaking은 읽던 답의 소리만 멈추고 일과 통화는 계속한다', async open => {
  const call = await open()
  await call.ask('뉴스 알려줘')
  await wait(2_000)
  call.turn('t1', 'running', '첫째 소식이에요. 둘째')
  await wait(400)
  call.speaking(true)
  call.send('stopSpeaking')
  assert.equal(call.session.audio.muted, true)
  assert.equal(call.phases.at(-1), 'thinking')

  // 끼어들기 처리가 소리를 되살려도 읽던 소리가 지나갈 때까지 들리지 않는다.
  call.session.audio.muted = false
  await wait(400)
  assert.equal(call.session.audio.muted, true)
  call.turn('t1', 'done', '첫째 소식이에요. 둘째 소식이에요.')
  await wait(5_000)
  call.speaking(false)
  assert.equal(call.session.audio.muted, false)
  await wait(3_000)
  assert.deepEqual(call.said, ['첫째 소식이에요.'])
  assert.deepEqual([call.of('cancel'), call.of('ended')], [[], []])

  await call.ask('날씨 알려줘', 'd2')
  await wait(2_000)
  call.turn('t2', 'done', '맑아요.')
  await wait(400)
  assert.equal(call.said.at(-1), '맑아요.')
})

voiceTest('답을 읽기 전의 다른 소리를 멈추면 답은 나중에 읽는다', async open => {
  const call = await open()
  await call.ask('뉴스 알려줘')
  call.speaking(true)
  call.send('stopSpeaking')
  call.speaking(false)
  await wait(1_000)
  call.turn('t1', 'done', '첫째 소식이에요.')
  await wait(2_000)
  assert.deepEqual(call.said, ['첫째 소식이에요.'])
  assert.equal(call.session.audio.muted, false)

  // 넘겼지만 소리가 나지 않은 말을 멈춘 경우에도 영영 조용하지 않다.
  call.send('stopSpeaking')
  assert.equal(call.session.audio.muted, true)
  await wait(2_800)
  assert.equal(call.session.audio.muted, false)
})

// ── 인사와 자막 ─────────────────────────────────────────────────────────

voiceTest('인사는 켜져 있을 때 연결된 뒤 한 번만 한다', async open => {
  const call = await open({ start: { greeting: true } })
  call.session.connected = false
  await wait(1_000)
  assert.deepEqual(call.said, [])
  call.session.connected = true
  await wait(3_000)
  assert.deepEqual(call.session.spoken, [[null, '9시 인사.']])

  const quiet = await open()
  await wait(1_000)
  assert.deepEqual(quiet.said, [])
})

voiceTest('자막은 그 말의 지금까지 전체 글이고 끝나면 final이다', async open => {
  const call = await open()
  call.hear('내일 ')
  call.hear('날씨', { same: true })
  call.speaking(true)
  call.voice('네, ')
  call.voice('확인할게요.')
  await wait(1_600)
  call.speaking(false)
  await wait(1_300)
  assert.deepEqual(
    call.of('caption').map(({ final, role, text }) => [role, text, final]),
    [
      ['user', '내일', false],
      ['user', '내일 날씨', false],
      ['assistant', '네,', false],
      ['assistant', '네, 확인할게요.', false],
      ['user', '내일 날씨', true],
      ['assistant', '네, 확인할게요.', true]
    ]
  )
})

// ── 끝 ──────────────────────────────────────────────────────────────────

voiceTest('시작 실패는 이유를 가려 한 번만 알리고 마이크를 놓는다', async open => {
  const cases = [
    [new DOMException('no', 'NotAllowedError'), 'microphone_denied'],
    [new DOMException('no', 'NotFoundError'), 'start_failed'],
    [Object.assign(new Error('x'), { callCode: 'microphone_timeout' }), 'microphone_timeout'],
    [Object.assign(new Error('x'), { callCode: 'quota' }), 'quota'],
    [new Error('Missing local SDP offer'), 'start_failed']
  ]
  for (const [failure, code] of cases) {
    const call = await open({ session: { failure } })
    call.session.handlers.onClosed('connection_lost', null)
    await flush()
    assert.deepEqual(call.of('ended'), [{ code, reason: 'error', type: 'ended' }])
  }
})

voiceTest('연결이 끊기면 connection_lost이고 늦은 부름은 아무 일도 하지 않는다', async open => {
  const call = await open()
  await call.ask('날씨 알려줘')
  call.session.handlers.onClosed('connection_lost', 12)
  await flush()
  assert.deepEqual(call.of('ended'), [{ code: 'connection_lost', reason: 'error', type: 'ended' }])
  const count = call.sent.length
  call.hear('늦은 말')
  call.speaking(true)
  void call.delegate('d2')
  call.send('mute', { on: true })
  call.turn('t1', 'done', '맑아요.')
  await wait(5_000)
  assert.equal(call.sent.length, count)
  assert.deepEqual(call.said, [])
})

voiceTest('앱에 보내지 못하면 통화를 끝낸다', async open => {
  const call = await open({
    reply: message => (message.type === 'delegate' ? Promise.reject(new Error('gone')) : undefined)
  })
  await call.ask('날씨 알려줘')
  await flush()
  assert.deepEqual(call.of('ended'), [{ code: 'connection_lost', reason: 'error', type: 'ended' }])
  assert.ok(call.session.track.stopped)
})

voiceTest('여는 중에 끊으면 바로 끝나고 다시 시작하지 않는다', async open => {
  let openMic
  const call = await open({ session: { beforeMic: new Promise(resolve => (openMic = resolve)) } })
  call.send('end')
  openMic()
  await flush()
  call.send('start', { greeting: false, history: [] })
  await flush()
  assert.deepEqual(call.of('ended'), [{ reason: 'user', type: 'ended' }])
  assert.deepEqual(call.phases, ['connecting'])
})

voiceTest('모르는 명령과 모양은 버린다', async open => {
  const call = await open()
  for (const message of [null, 'end', {}, { type: 'toString' }, { type: 'constructor' }, { type: 'turn' }, { id: 't1', state: '?', type: 'turn' }]) {
    call.controller.receive(message)
  }
  await flush()
  assert.deepEqual(call.phases, ['connecting', 'listening'])
})

// ── 제품 조립(bridge.js) ────────────────────────────────────────────────

class FakeTrack {
  enabled = true
  stopped = false
  constructor(echoCancellation = true) {
    this.getSettings = () => ({ echoCancellation })
  }
  stop() {
    this.stopped = true
  }
}

const node = () => ({ connect() {}, disconnect() {}, gain: { value: 1 } })

class FakeStream {
  constructor(tracks = [new FakeTrack()]) {
    this.tracks = tracks
  }
  getTracks = () => this.tracks
  getAudioTracks = () => this.tracks
}

let bridges = 0

/** bridge.js를 새로 불러 가짜 WebKit·WebRTC·마이크 위에서 돌린다. */
async function openBridge({ microphone, post } = {}) {
  const sent = []
  const streams = []
  const peers = []
  const contexts = []

  class FakePeer extends EventTarget {
    connectionState = 'new'
    iceGatheringState = 'complete'
    localDescription = null
    closed = false
    constructor() {
      super()
      peers.push(this)
    }
    addTrack() {}
    createDataChannel() {
      this.channel = Object.assign(new EventTarget(), {
        close: () => (this.channel.readyState = 'closed'),
        readyState: 'connecting',
        send: frame => this.frames.push(JSON.parse(frame))
      })
      return this.channel
    }
    frames = []
    createOffer = async () => ({ sdp: 'offer', type: 'offer' })
    setLocalDescription = async description => void (this.localDescription = description)
    setRemoteDescription = async description => void (this.remote = description)
    close = () => void (this.closed = true)
    receive(event) {
      this.channel.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(event) }))
    }
  }

  class FakeAudioContext extends EventTarget {
    state = 'suspended'
    constructor() {
      super()
      contexts.push(this)
    }
    createMediaStreamSource = node
    createChannelMerger = node
    createScriptProcessor = node
    createGain = node
    createAnalyser = () => ({ ...node(), frequencyBinCount: 4, getByteTimeDomainData: data => data.fill(128) })
    resume = async () => void (this.state = 'running')
    close = async () => void (this.state = 'closed')
  }

  const getUserMedia =
    microphone ??
    (async ({ audio }) => {
      const stream = new FakeStream([new FakeTrack(audio.echoCancellation)])
      streams.push(stream)
      return stream
    })
  const globals = {
    Audio: class {
      muted = false
      pause() {}
      play = async () => {}
    },
    AudioContext: FakeAudioContext,
    MediaStream: FakeStream,
    RTCPeerConnection: FakePeer,
    navigator: { mediaDevices: { getUserMedia } },
    window: {
      ...windowTimers,
      webkit: {
        messageHandlers: {
          hejoVoice: {
            async postMessage(message) {
              sent.push(message)
              const custom = post?.(message)
              if (custom !== undefined) return custom
              if (message.type === 'session') {
                return { ok: true, protocol: 'frameless_bidi', transport: { sdp: 'answer', type: 'answer' } }
              }
              return message.type === 'delegate' ? { turnId: 't1' } : {}
            }
          }
        }
      }
    }
  }
  for (const [name, value] of Object.entries(globals)) {
    Object.defineProperty(globalThis, name, { configurable: true, value, writable: true })
  }

  await import(new URL(`bridge.js?시험=${++bridges}`, base))
  return {
    contexts,
    of: type => sent.filter(message => message.type === type),
    get peer() {
      return peers[0]
    },
    receive: message => globalThis.hejoVoice.receive(message),
    sent,
    streams
  }
}

function bridgeTest(name, body) {
  test(name, async () => {
    const names = ['Audio', 'AudioContext', 'MediaStream', 'RTCPeerConnection', 'navigator', 'window', 'hejoVoice']
    const before = names.map(key => [key, Object.getOwnPropertyDescriptor(globalThis, key)])
    mock.timers.enable({ apis: ['setTimeout', 'setInterval', 'Date'], now: NOW })
    const calls = []
    try {
      await body(async options => {
        const call = await openBridge(options)
        calls.push(call)
        return call
      })
      for (const call of calls) checkMessages(call.sent)
    } finally {
      mock.timers.reset()
      useLanguage({})
      for (const [key, descriptor] of before) {
        delete globalThis[key]
        if (descriptor) Object.defineProperty(globalThis, key, descriptor)
      }
    }
  })
}

const START = { greeting: false, history: [], type: 'start' }

bridgeTest('bridge: 연결, 인사, 위임, 답, 음소거, 끊기가 실제 통화 코드로 이어진다', async open => {
  const korean = await import(new URL('korean.js', base))
  const call = await open()
  call.receive({ ...START, greeting: true, history: [{ role: 'user', text: '어제 얘기' }] })
  await wait(100)
  assert.deepEqual(call.of('session'), [{ history: [{ role: 'user', text: '어제 얘기' }], sdp: 'offer', type: 'session' }])
  assert.deepEqual(call.peer.remote, { sdp: 'answer', type: 'answer' })

  call.peer.channel.readyState = 'open'
  call.peer.receive({ type: 'session.started' })
  await wait(400)
  const spoken = () =>
    call.peer.frames.filter(frame => frame.channel === 'speakable').map(frame => frame.content.map(part => part.text).join(''))
  assert.deepEqual(spoken(), [korean.greeting(9)])

  await wait(3_000)
  call.peer.receive({ end_ms: 500, item: { text: '내일 제주 날씨 알려 줘' }, start_ms: 100, type: 'input_transcript.added' })
  call.peer.receive({ item: { id: 'd1', target: 'client', type: 'delegation' }, type: 'delegation.created' })
  await wait(1_700)
  assert.deepEqual(
    call.of('delegate').map(({ action, prompt, route }) => [action, route, prompt]),
    [['new', 'fast', '내일 제주 날씨 알려 줘']]
  )
  call.receive({ id: 't1', state: 'done', text: '제주는 **맑아요**.', type: 'turn' })
  await wait(2_000)
  assert.deepEqual(spoken().at(-1), '제주는 맑아요.')

  call.receive({ on: true, type: 'mute' })
  // 끼어들기 감지용으로 하나 더 연 마이크까지 꺼진다.
  assert.deepEqual(call.streams.map(({ tracks: [track] }) => [track.enabled, track.stopped]), [[false, false], [false, false]])
  call.receive({ on: false, type: 'mute' })
  assert.ok(call.streams[0].tracks[0].enabled)

  call.receive({ type: 'end' })
  await flush()
  assert.ok(call.streams.every(stream => stream.tracks.every(track => track.stopped)))
  assert.equal(call.peer.frames.at(-1).type, 'session.close')
  assert.deepEqual(call.of('ended'), [{ reason: 'user', type: 'ended' }])
  await wait(1_100)
  assert.ok(call.peer.closed)
})

bridgeTest('bridge: 앱이 세션을 거절하거나 답하지 못하면 받은 코드로 한 번만 끝낸다', async open => {
  const cases = [
    [() => ({ code: 'cost_protection', ok: false }), 'cost_protection'],
    [() => ({ ok: false }), 'start_failed'],
    [() => ({ ok: true }), 'start_failed'],
    [() => null, 'start_failed'],
    [() => Promise.reject(new Error('gone')), 'start_failed']
  ]
  for (const [answer, code] of cases) {
    const call = await open({ post: message => (message.type === 'session' ? answer() : undefined) })
    call.receive(START)
    await wait(1_500)
    assert.deepEqual(call.of('ended'), [{ code, reason: 'error', type: 'ended' }])
    assert.equal(call.peer.remote, undefined)
    assert.ok(call.peer.closed && call.streams.every(stream => stream.tracks[0].stopped))
  }
})

bridgeTest('bridge: 마이크 거절, 다른 마이크 오류, 5초 초과를 가린다', async open => {
  const cases = [
    [async () => { throw new DOMException('no', 'NotAllowedError') }, 'microphone_denied'],
    [async () => { throw new DOMException('no', 'NotFoundError') }, 'start_failed']
  ]
  for (const [microphone, code] of cases) {
    const call = await open({ microphone })
    call.receive(START)
    await wait(100)
    assert.deepEqual(call.of('ended'), [{ code, reason: 'error', type: 'ended' }])
  }

  let arrive
  const late = new FakeStream()
  const call = await open({ microphone: () => new Promise(resolve => (arrive = resolve)) })
  call.receive(START)
  await wait(4_900)
  assert.deepEqual(call.of('ended'), [])
  await wait(200)
  assert.deepEqual(call.of('ended'), [{ code: 'microphone_timeout', reason: 'error', type: 'ended' }])
  arrive(late)
  await flush()
  assert.ok(late.tracks[0].stopped)
})

bridgeTest('bridge: 여는 중에 끊으면 늦게 열린 마이크를 바로 닫는다', async open => {
  let arrive
  const late = new FakeStream()
  const call = await open({ microphone: () => new Promise(resolve => (arrive = resolve)) })
  call.receive(START)
  await wait(100)
  call.receive({ type: 'end' })
  arrive(late)
  await wait(6_000)
  assert.ok(late.tracks[0].stopped && call.peer.closed)
  assert.deepEqual(call.of('ended'), [{ reason: 'user', type: 'ended' }])
})

bridgeTest('bridge: 마이크가 열리기 전의 음소거가 열린 트랙에 적용된다', async open => {
  let arrive
  const stream = new FakeStream()
  const call = await open({ microphone: () => new Promise(resolve => (arrive = resolve)) })
  call.receive(START)
  await wait(100)
  call.receive({ on: true, type: 'mute' })
  arrive(stream)
  await wait(100)
  assert.equal(stream.tracks[0].enabled, false)
  call.receive({ type: 'end' })
})

bridgeTest('bridge: 멈춘 AudioContext를 다시 켠다', async open => {
  const call = await open()
  call.receive(START)
  await wait(100)
  call.peer.dispatchEvent(Object.assign(new Event('track'), { track: new FakeTrack() }))
  await flush()
  assert.ok(call.contexts.length > 0)
  assert.ok(call.contexts.every(context => context.state === 'running'))
  const [context] = call.contexts
  context.state = 'suspended'
  context.dispatchEvent(new Event('statechange'))
  await flush()
  assert.equal(context.state, 'running')
  call.receive({ type: 'end' })
  await wait(1_100)
  assert.ok(call.contexts.every(({ state }) => state === 'closed'))
})

bridgeTest('bridge: 연결이 끊기면 마이크를 놓고 connection_lost로 끝낸다', async open => {
  const call = await open()
  call.receive(START)
  await wait(100)
  call.peer.connectionState = 'failed'
  call.peer.dispatchEvent(new Event('connectionstatechange'))
  await flush()
  assert.deepEqual(call.of('ended'), [{ code: 'connection_lost', reason: 'error', type: 'ended' }])
  assert.ok(call.streams.every(stream => stream.tracks[0].stopped) && call.peer.closed)
})

test('call.html은 모듈 스크립트 하나만 있다', () => {
  const page = fs.readFileSync(new URL('call.html', base), 'utf8')
  assert.deepEqual(page.match(/<script[^>]*>/g), ['<script type="module" src="bridge.js">'])
  assert.doesNotMatch(page, /<style|style=|\son\w+=|https?:/)
})
