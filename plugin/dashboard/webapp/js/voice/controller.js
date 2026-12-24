// 음성 통화 제어기. Hermes 데스크톱의 use-voice-live-conversation.ts(v1.0.6)를 화면 틀 없이 옮겼다.
// 출처와 라이선스는 hermes/NOTICE.html. 메시지의 모양은 갈래 약속 1절을 따른다.
import { LiveVoiceCaptions } from './hermes/live-voice-captions.js'
import { LiveVoiceCorrections } from './hermes/live-voice-corrections.js'
import { LiveFinishedNote } from './hermes/live-voice-finished-note.js'
import { answeredByVoice, delegationPrompt } from './hermes/live-voice-prompt.js'
import { VoiceFloor } from './hermes/voice-live-floor.js'
import { SpokenLedger, unheardAnswerContext } from './hermes/voice-live-reply.js'
import { toLiveHistory } from './hermes/voice-live.js'
import { voiceFinishedNote } from './hermes/voice-progress.js'
import { capSpokenReply, cutReplyClosing, SENTENCE_END_CHARS } from './hermes/voice-reply-length.js'
import {
  isVoiceRequestWords,
  isVoiceStatusQuestion,
  isVoiceStopCommand,
  isVoiceTaskCancel,
  withoutStatusQuestions
} from './hermes/voice-stop-word.js'

const TICK_MS = 200
/** 마지막 말 뒤 이만큼 조용하면 한 마디가 끝난 것으로 본다. */
const UTTERANCE_SETTLE_MS = 1_500
/** 끊으라는 말 뒤에 말이 이어지는지 더 기다리는 시간. */
const STOP_FOLLOW_UP_MS = 1_500
/** 음성 모델이 스스로 하는 첫 대답을 진행 메모가 끊지 않게 기다린다. */
const PROGRESS_NOTE_HOLD_MS = 2_500
/** 화면 확인 안내를 되풀이하는 최소 간격. */
const ATTENTION_REPEAT_MS = 6_000
/** 카드가 닫힌 직후 늦게 도착한 글은 카드가 열려 있을 때 한 말로 본다. */
const ATTENTION_LATE_MS = 1_000
/** 소리를 멈췄는데 이만큼 새 소리가 없으면 다음 말은 들리게 한다. */
const HUSH_IDLE_MS = 2_500
const CAPTION_SETTLE_MS = 1_200
const CAPTION_GAP_MS = 1_000
const CONTEXT_MAX_CHARS = 6_000

const SEND_FAILED_LINE = '요청을 전달하지 못했어요. 다시 말씀해 주세요.'
const TURN_FAILED_LINE = '답을 끝내지 못했어요. 화면에서 확인해 주세요.'
const DEEP_READY_LINE = '네, 다음 요청은 고급 모델로 답할게요.'
const SAY_AGAIN_LINE = '방금 하신 말씀은 전달하지 않았어요. 다시 말씀해 주세요.'
const moreLine = remaining =>
  remaining > 0 ? `나머지 ${remaining}개와 전체 답은 화면에 있어요.` : '전체 답은 화면에 있어요.'

const NOTE_LABEL = 'Status (do not read out):'
const ATTENTION_NOTE =
  `${NOTE_LABEL} the task is waiting for the user to handle a card on the screen. It cannot be approved, denied or ` +
  'answered by voice. If the user tries, tell them to check the screen. Never say it was approved or answered.'
const ATTENTION_DONE_NOTE = `${NOTE_LABEL} the card on the screen is closed.`
const ACTIVITY_NOTES = { skill: 'using a skill', thinking: 'thinking it through', tool: 'using a tool' }

/** 음성 모델이 새 위임으로 넘긴 말이라도 이렇게 시작하면 진행 중인 답에 덧붙인다. */
const ADDITION_RE =
  /^(?:(?:아|음|어|참)[\s,.]+)?(?:그리고|또|추가로|덧붙여|하나 더|이것도|그것도)(?=[\s,.]|$)|(?:도|까지)\s+(?:같이|함께|추가)/

const SENTENCE_SPLIT_RE = new RegExp(`(?<=[${SENTENCE_END_CHARS}]["'”’)\\]」』]*)\\s+`)

const FINAL_STATES = new Set(['done', 'failed', 'cancelled'])
const TURN_STATES = new Set(['queued', 'running', ...FINAL_STATES])

const oneLine = text => text.replace(/\s+/g, ' ').trim()

/** 뒤쪽(최근 말)을 남기고 한도에 맞춘다. */
function newestContext(text) {
  return text.slice(-CONTEXT_MAX_CHARS).replace(/^[\uDC00-\uDFFF]/, '').trim()
}

/** 통화는 계속하고 하던 일만 멈추라는 말. */
const cancelsTask = text => !isVoiceStopCommand(text) && isVoiceTaskCancel(text)

/** 지금 들리는 말을 앱에 보내는 자막. 저장되는 글이 아니다. */
class CallCaptions {
  lines = { assistant: null, user: null }
  timer = null

  constructor({ clock, isSpeaking, show }) {
    this.clock = clock
    this.isSpeaking = isSpeaking
    this.show = show
  }

  user(fragment, utterance) {
    if (this.lines.user && this.lines.user.key !== utterance) this.close('user')
    this.add('user', fragment, utterance)
  }

  assistant(fragment) {
    const line = this.lines.assistant
    if (line && fragment.startMs - line.endMs > CAPTION_GAP_MS) this.close('assistant')
    this.add('assistant', fragment)
    this.clock.clearTimeout(this.timer)
    const settle = () => {
      if (this.isSpeaking()) this.timer = this.clock.setTimeout(settle, CAPTION_SETTLE_MS)
      else this.close('assistant')
    }
    this.timer = this.clock.setTimeout(settle, CAPTION_SETTLE_MS)
  }

  add(role, fragment, key) {
    const line = (this.lines[role] ??= { key, shown: '', text: '' })
    line.text += fragment.text
    line.endMs = fragment.endMs
    const text = oneLine(line.text)
    if (text && text !== line.shown) {
      line.shown = text
      this.show(role, text, false)
    }
  }

  close(role) {
    const line = this.lines[role]
    this.lines[role] = null
    if (role === 'assistant') this.clock.clearTimeout(this.timer)
    if (line?.shown) this.show(role, line.shown, true)
  }

  flush() {
    this.close('user')
    this.close('assistant')
  }
}

export function createController({ transport, bridge, korean, clock }) {
  let session = null
  let started = false
  let connected = false
  let ended = false
  let ticker = null
  let greeting = ''
  let muted = false
  let phase = { deep: false, name: '' }

  // 말하는 사람과 소리
  const floor = new VoiceFloor()
  let speaking = false
  /** 글을 읽으라고 넘겼지만 아직 소리가 나지 않았다. */
  let voiceDue = false
  /** 사용자가 멈춘 소리가 다 지나갈 때까지 들리지 않게 한다(멈춘 시각). */
  let hushedAt = null
  /** 답을 읽는 중이다. 사용자가 말하기 전까지 다음 문장은 조용해지기를 기다리지 않는다. */
  let resultFlowing = false
  let resultDeep = false

  // 사용자의 말
  let utteranceId = 0
  let utteranceText = ''
  let utteranceFragments = []
  let utteranceTimer = null
  let stopTimer = null
  /** 이미 누군가 처리한 마지막 사용자 말. 다음 요청은 이 뒤부터다. */
  let delegatedThrough = null
  /** 자막 판정이 '음성 모델이 답한 말'로 넘기기 전의 경계(늦은 위임이 되찾는다). */
  let captionTakenFrom = null
  let generation = 0

  // 요청과 답
  /** 지금 답을 기다리거나 읽는 요청 하나. */
  let task = null
  /** 직전 요청(고급으로 다시 하기). */
  let last = null
  let deepNext = false
  let taskInCall = false
  const ledger = new SpokenLedger()
  const corrections = new LiveVoiceCorrections()
  /** 앱에서 아직 끝나지 않은 답의 번호(이미 바뀐 요청의 것도 포함). */
  const openTurns = new Set()
  const knownTurns = new Set()
  /** `delegate`의 답보다 먼저 도착한 turn. */
  const earlyTurns = new Map()
  let sending = Promise.resolve()
  let awaitingReplies = 0

  // 화면의 허락·질문·보안 입력
  let attentionOpen = false
  let attentionDue = false
  let attentionSaidAt = null
  let attentionClosedAt = null
  /** 카드가 열려 있을 때 한 말. 요청에도 맥락에도 넣지 않는다. */
  const blockedFragments = new WeakSet()
  const blockedUtterances = new Set()
  /** 끝난 마디에서 이미 처리한 말(취소, 고급 요청). */
  const handledUtterances = new Set()

  const now = () => clock.now()
  const live = () => session !== null && !ended

  /** 앱과의 연결이 깨지면 마이크를 열어 둔 채 남지 않도록 통화를 끝낸다. */
  async function post(message) {
    try {
      return await bridge.post(message)
    } catch {
      finish('error', connected ? 'connection_lost' : 'start_failed')
      return undefined
    }
  }

  const captions = new CallCaptions({
    clock,
    isSpeaking: () => speaking,
    show: (role, text, final) => void post({ final, role, text, type: 'caption' })
  })

  const finishedNote = new LiveFinishedNote({
    delegating: () => task !== null,
    floorFree: at => floor.free(at),
    session: () => session
  })

  // 음성 모델이 스스로 답한 말을 가려내 다음 요청에 다시 넣지 않는다. 화면에 쓰는 줄은 만들지 않는다.
  const answeredLines = new LiveVoiceCaptions({
    begin: () => null,
    filedHeard: endMs => {
      const context = heardContext()
      const from = delegatedThrough ? context.indexOf(delegatedThrough) : -1
      const filed = context.findLast(
        (fragment, index) => index > from && fragment.speaker === 'user' && fragment.endMs <= endMs
      )
      if (filed && answeredByVoice(context, filed)) {
        captionTakenFrom = { from: delegatedThrough }
        delegatedThrough = filed
      }
    },
    isSpeaking: () => speaking
  })

  // ── 상태 ──────────────────────────────────────────────────────────────

  function refreshPhase() {
    if (ended || !started) return
    let name = 'listening'
    if (!connected) name = 'connecting'
    else if (attentionOpen) name = 'asking'
    else if (speaking && hushedAt === null) name = 'speaking'
    else if (task) name = 'thinking'

    const taskDeep = task?.route === 'deep'
    const deep = name === 'thinking' ? taskDeep : name === 'speaking' && (resultDeep || taskDeep)
    if (name === phase.name && deep === phase.deep) return
    phase = { deep, name }
    void post({ deep, name, type: 'phase' })
  }

  /** 모든 종료 경로가 지나는 곳. 마이크를 먼저 놓고 한 번만 알린다. */
  function finish(reason, code) {
    if (ended) return
    ended = true
    clock.clearInterval(ticker)
    clock.clearTimeout(utteranceTimer)
    clock.clearTimeout(stopTimer)
    answeredLines.dispose()
    finishedNote.cancel()
    const closing = session
    session = null
    task = null
    try {
      closing?.close()
    } finally {
      captions.flush()
      void bridgeEnded(code ? { code, reason, type: 'ended' } : { reason, type: 'ended' })
    }
  }

  async function bridgeEnded(message) {
    try {
      await bridge.post(message)
    } catch {
      // 앱이 이미 웹 보기를 놓았다.
    }
  }

  // ── 소리 ──────────────────────────────────────────────────────────────

  function say(text, id = task?.id ?? null) {
    voiceDue = true
    session.speak(id, text)
  }

  function forgetUnsaid() {
    ledger.clear()
    session?.dropQueuedSpeech?.()
  }

  /** 지금 나는 소리만 멈춘다. 읽던 답이면 그 답의 나머지도 읽지 않고, 하던 일은 계속한다. */
  function hush() {
    if (!live()) return
    session.dropQueuedSpeech?.()
    attentionDue = false
    if (task && !ledger.empty) task.readingStopped = true
    if (speaking || voiceDue) {
      hushedAt = now()
      muteVoice(true)
    }
    refreshPhase()
  }

  function muteVoice(on) {
    if (session?.audio) session.audio.muted = on
  }

  function liftHush() {
    hushedAt = null
    muteVoice(false)
  }

  function onSpeakingChange(on) {
    floor.mouthSpeakingChange(on, now())
    speaking = on
    voiceDue = false
    corrections.voiceSpeaking(on, now())
    if (!on) {
      if (hushedAt !== null) liftHush()
      if (!task) resultDeep = false
    }
    refreshPhase()
  }

  // ── 사용자의 말 ───────────────────────────────────────────────────────

  const withoutBlocked = fragments => fragments.filter(fragment => !blockedFragments.has(fragment))
  const heardContext = () => withoutBlocked(session?.contextWindow() ?? [])

  function onTranscript(fragment) {
    const aboutCard =
      attentionOpen || (attentionClosedAt !== null && now() - attentionClosedAt < ATTENTION_LATE_MS)

    if (fragment.speaker !== 'user') {
      // 음성 모델이 "허락할게요"라고 잘못 말해도 헤드에게 전해지지 않게 한다.
      if (aboutCard) blockedFragments.add(fragment)
      answeredLines.voiceSaid(fragment)
      if (hushedAt === null) captions.assistant(fragment)
      return
    }

    answeredLines.userSaid(fragment)
    floor.userHeard(now())
    resultFlowing = false
    finishedNote.send()

    const utterance = fragment.utterance ?? (utteranceText ? utteranceId : utteranceId + 1)
    if (utterance !== utteranceId) {
      utteranceText = ''
      utteranceFragments = []
    }
    utteranceId = utterance
    corrections.userHeard(Boolean(utteranceText), now())
    utteranceText += fragment.text
    utteranceFragments.push(fragment)
    captions.user(fragment, utterance)

    if (aboutCard || blockedUtterances.has(utterance)) blockUtterance()

    // 끊으라는 말 뒤에 말이 이어졌다: 끊지 않는다.
    clock.clearTimeout(stopTimer)
    clock.clearTimeout(utteranceTimer)
    utteranceTimer = clock.setTimeout(utteranceSettled, UTTERANCE_SETTLE_MS)
  }

  function blockUtterance() {
    blockedUtterances.add(utteranceId)
    for (const fragment of utteranceFragments) blockedFragments.add(fragment)
  }

  /** 한 마디가 끝났다. 음성 모델이 위임하지 않는 말(끊기, 취소, 고급 요청)은 여기서 처리한다. */
  function utteranceSettled() {
    const text = oneLine(utteranceText)
    const fragment = utteranceFragments.at(-1)
    utteranceText = ''
    utteranceFragments = []
    captions.close('user')
    if (!live() || !text) return

    if (isVoiceStopCommand(text)) {
      stopTimer = clock.setTimeout(() => finish('voice'), STOP_FOLLOW_UP_MS)
      return
    }

    if (blockedUtterances.has(utteranceId)) {
      // 취소는 일을 멈추는 쪽이라 받는다. 그 밖의 말은 카드의 답이 될 수 있어 넘기지 않는다.
      if (task && cancelsTask(text)) cancelTask()
      else if (attentionOpen) remindAttention()
      else if (isVoiceRequestWords(text)) say(SAY_AGAIN_LINE)
      return
    }

    if (fragment === delegatedThrough) return

    if (cancelsTask(text) && (task || corrections.resultAiring)) {
      take(fragment)
      stopWork()
      return
    }

    const { context, prompt } = delegationPrompt(heardContext(), delegatedThrough)
    if (onlyWantsDeep(prompt)) {
      take(fragment)
      deepAgain(session.activeDelegationId ?? null, context)
    }
  }

  function take(fragment) {
    delegatedThrough = fragment
    captionTakenFrom = null
    handledUtterances.add(utteranceId)
    generation += 1
  }

  // ── 위임 ──────────────────────────────────────────────────────────────

  const asideView = {
    contextWindow: heardContext,
    generation: () => generation,
    live,
    quietFor: at => floor.quietFor(at),
    speaking: () => speaking,
    taskOpen: () => task !== null
  }

  /** 카드가 열려 있거나 카드가 열렸을 때 한 말이면 헤드에게 넘기지 않는다. */
  const mustNotSend = utterance => attentionOpen || blockedUtterances.has(utterance)

  function heardForDelegation(context) {
    const taken = captionTakenFrom
    captionTakenFrom = null
    const heard = delegationPrompt(context, delegatedThrough)
    return !heard.said && taken
      ? { heard: delegationPrompt(context, taken.from), owned: taken.from }
      : { heard, owned: delegatedThrough }
  }

  async function onDelegation(id, rawContext, options) {
    const utterance = options?.utterance ?? utteranceId
    if (mustNotSend(utterance)) return

    if (options?.action === 'cancel') {
      delegatedThrough = delegationPrompt(withoutBlocked(rawContext), delegatedThrough).through
      stopWork()
      return
    }

    const aside = options?.action === 'aside'
    const { heard, owned } = heardForDelegation(withoutBlocked(rawContext))
    // 덧붙임의 `request`는 사용자가 한 말이다. 위임의 `request`는 음성 모델이 고쳐 쓴 말이라 맥락에만 넣는다.
    const said = aside ? oneLine(options.request ?? '') : heard.said
    const rewritten = aside ? '' : oneLine(options?.request ?? '')
    let prompt = (taskInCall && withoutStatusQuestions(said)) || said

    if (aside) {
      const wanted = korean.wantsDeep(said) || (await corrections.concernsTask(said, asideView))
      if (!wanted || !live() || mustNotSend(utterance) || handledUtterances.has(utterance)) return
    } else if (!prompt || (taskInCall && isVoiceStatusQuestion(prompt))) {
      // 사용자가 한 말이 없거나 진행을 묻는 말이다. 뒤의 것은 음성 모델이 상태 메모로 답한다.
      if (task && task.id === null) task.id = id
      delegatedThrough = heard.through
      return
    }

    if (cancelsTask(prompt) && (task || corrections.resultAiring)) {
      delegatedThrough = heard.through
      stopWork()
      return
    }

    const mine = ++generation
    answeredLines.delegated()
    let { context, through } = heard

    // 끊으라는 말만 넘어왔으면 뒷말이 있는지 기다렸다가 다시 읽는다.
    if (isVoiceStopCommand(prompt)) {
      await new Promise(resolve => clock.setTimeout(resolve, UTTERANCE_SETTLE_MS))
      if (!live() || mustNotSend(utterance) || mine !== generation) return
      const reread = delegationPrompt(heardContext(), owned)
      if (!reread.prompt || isVoiceStopCommand(reread.prompt)) {
        finish('voice')
        return
      }
      ;({ context, prompt, through } = reread)
    }

    delegatedThrough = through
    if (rewritten && rewritten !== said) context += `\nVoice assistant's restatement of the request: ${rewritten}`

    if (onlyWantsDeep(prompt)) {
      deepAgain(id, context)
      return
    }

    const deep = deepNext || korean.wantsDeep(prompt)
    const words = korean.wantsDeep(prompt) ? oneLine(korean.stripDeepRequest(prompt)) : prompt
    const adds = aside || ADDITION_RE.test(words)

    // 끼워 넣은 말은 모델을 바꾸지 못한다. 빠른 답 도중의 고급 요청은 바꾸는 요청으로 보낸다.
    if (adds && task && taskBusy(task) && (!deep || task.route === 'deep')) {
      if (!aside) task.id = id
      deepNext = deep ? false : deepNext
      append(task, words, context)
    } else {
      startTask(id, words, context, deep ? 'deep' : 'fast')
    }
  }

  const onlyWantsDeep = text => korean.wantsDeep(text) && !korean.stripDeepRequest(text).trim()

  /** "고급 모델로 해줘"만 말했다: 직전 요청을 고급으로 다시 한다. 다시 할 것이 없으면 다음 요청에 쓴다. */
  function deepAgain(id, context) {
    if (last && last.route !== 'deep') {
      startTask(id, last.prompt, context, 'deep')
    } else if (!(task && taskBusy(task))) {
      deepNext = true
      say(DEEP_READY_LINE, id)
    }
  }

  const taskBusy = job => job.inflight > 0 || [...job.turns.values()].some(turn => !FINAL_STATES.has(turn.state))

  function startTask(id, prompt, context, route) {
    const unheard = unheardAnswer()
    task = {
      cancelled: false,
      doneNoted: false,
      id,
      inflight: 0,
      note: null,
      progressAt: 0,
      readingStopped: false,
      route,
      steps: 0,
      submittedAt: now(),
      turns: new Map()
    }
    last = { prompt, route }
    if (route === 'deep') deepNext = false
    taskInCall = true
    resultFlowing = false
    resultDeep = false
    corrections.requestChanged()
    finishedNote.cancel()
    forgetUnsaid()
    floor.touch(task.submittedAt)
    refreshPhase()

    const extra = unheard.length ? `\n${unheardAnswerContext(unheard)}` : ''
    delegate(task, prompt, context + extra, false)
  }

  function append(job, words, context) {
    // 멈춘 읽기는 덧붙인 말의 답부터 다시 한다.
    if (job.readingStopped) {
      ledger.mark(ledger.unsaid(sentences(replyText(job), true)))
      job.readingStopped = false
    }
    delegate(job, words, context, true)
  }

  /** 앱에 차례로 넘긴다. 기다리는 동안 바뀌거나 취소된 요청은 보내지 않는다. */
  function delegate(job, prompt, context, adds) {
    job.inflight += 1
    sending = sending.then(async () => {
      if (ended || job.cancelled || job !== task) {
        job.inflight -= 1
        return
      }

      const adding = adds && [...job.turns.values()].some(turn => !FINAL_STATES.has(turn.state))
      const action = adding ? 'append' : openTurns.size > 0 ? 'replace' : 'new'
      awaitingReplies += 1
      const reply = await post({ action, context: newestContext(context), prompt, route: job.route, type: 'delegate' })
      awaitingReplies -= 1
      job.inflight -= 1
      const early = earlyTurns.get(reply?.turnId)
      if (awaitingReplies === 0) earlyTurns.clear()
      if (ended) return

      if (typeof reply?.turnId !== 'string' || !reply.turnId) {
        delegateRefused(job, prompt, context, adding)
        return
      }

      if (action === 'replace') openTurns.clear()
      accepted(job, reply.turnId, early)
      if (job !== task) return
      last = { prompt: adding ? `${last.prompt} ${prompt}` : prompt, route: job.route }
      // 헤드가 덧붙인 말을 읽기 전에 쓴 답은 다음 단계가 보일 때까지 읽지 않는다.
      if (adding) corrections.asideJoined(job.steps)
    })
  }

  function accepted(job, id, early) {
    const again = knownTurns.has(id)
    knownTurns.add(id)
    if (job.cancelled) {
      if (!again) void post({ turnId: id, type: 'cancel' })
      return
    }
    if (!job.turns.has(id)) {
      job.turns.set(id, { activity: undefined, state: 'queued', text: '' })
      openTurns.add(id)
    }
    if (early) onTurn(early)
  }

  function delegateRefused(job, prompt, context, adding) {
    if (job !== task) return
    if (adding) {
      // 끼워 넣지 못했다: 원본처럼 새 요청으로 한 번 더 보낸다.
      startTask(job.id, prompt, context, job.route)
      return
    }
    if (!taskBusy(job)) task = null
    say(SEND_FAILED_LINE, job.id)
    refreshPhase()
  }

  /** 하던 일을 멈추라는 말. 일이 끝나 답을 읽는 중이면 읽기를 멈춘다. */
  function stopWork() {
    if (task) cancelTask()
    else hush()
  }

  function cancelTask() {
    const job = task
    if (!job) return
    generation += 1
    const reading = !ledger.empty
    job.cancelled = true
    task = null
    resultFlowing = false
    corrections.requestChanged()
    forgetUnsaid()
    if (reading) hush()
    for (const [id, turn] of job.turns) {
      openTurns.delete(id)
      if (!FINAL_STATES.has(turn.state)) void post({ turnId: id, type: 'cancel' })
    }
    refreshPhase()
  }

  // ── 답 ────────────────────────────────────────────────────────────────

  function onTurn({ activity, id, state, text }) {
    if (typeof id !== 'string' || !TURN_STATES.has(state)) return
    if (FINAL_STATES.has(state)) openTurns.delete(id)

    const turn = task?.turns.get(id)
    if (!turn) {
      // 이미 바뀐 요청의 늦은 소식은 버리고, 아직 번호를 모르는 답만 잠깐 맡아 둔다.
      if (awaitingReplies > 0 && !knownTurns.has(id)) earlyTurns.set(id, { activity, id, state, text })
      return
    }
    if (FINAL_STATES.has(turn.state)) return

    if ((turn.activity === 'tool' || turn.activity === 'skill') && activity !== turn.activity) task.steps += 1
    turn.activity = activity
    turn.state = state
    if (typeof text === 'string' && (text || state !== 'done')) turn.text = text
  }

  /** 이 요청의 답 전체. 덧붙인 말에 앱이 새 번호를 주었으면 이어 붙이고, 겹치는 글은 한 번만 쓴다. */
  function replyText(job) {
    const texts = [...job.turns.values()].map(turn => turn.text).filter(text => text.trim())
    return texts.filter((text, index) => !texts.some((other, at) => at > index && other.startsWith(text))).join('\n\n')
  }

  function outcome(job) {
    const states = [...job.turns.values()].map(turn => turn.state)
    return states.includes('done') ? 'done' : states.includes('failed') ? 'failed' : 'cancelled'
  }

  /** 소리 내 읽을 문장들. 쓰는 중이면 바뀔 수 있는 마지막 문장은 빼고 준다. */
  function sentences(markdown, final) {
    const parts = korean.speakable(markdown).split(SENTENCE_SPLIT_RE).filter(Boolean)
    return final ? parts : parts.slice(0, -1)
  }

  /** 끝났지만 조용해지기를 기다리다 말하지 못한 문장. */
  function unheardAnswer() {
    if (!task || taskBusy(task) || task.readingStopped || outcome(task) !== 'done') return []
    return ledger.unsaid(sentences(replyText(task), true))
  }

  function tick() {
    if (!live()) return
    const at = now()

    if (hushedAt !== null) {
      if (!speaking && at - hushedAt >= HUSH_IDLE_MS) {
        voiceDue = false
        liftHush()
        refreshPhase()
      } else {
        // 옮겨 온 코드의 끼어들기 처리가 소리를 되살리지 못하게 한다.
        muteVoice(true)
      }
    }

    if (greeting && session.connected) {
      say(greeting, null)
      greeting = ''
    }

    if (attentionDue && floor.free(at)) {
      attentionDue = false
      attentionSaidAt = at
      say(korean.attentionLine())
    }

    if (task) driveTask(task, at)
  }

  function driveTask(job, at) {
    const busy = taskBusy(job)
    const result = busy ? null : outcome(job)

    if (result === 'cancelled') {
      forgetUnsaid()
      settle(null)
      return
    }
    if (result === 'failed') {
      if (!floor.free(at)) return
      say(TURN_FAILED_LINE)
      settle(null)
      return
    }

    const text = replyText(job)
    const response = text
      ? corrections.speakable(
          { bubbles: [{ correction: 0, id: 'reply', text }], corrections: 0, id: 'reply', pending: busy, text },
          { settled: !busy, steps: job.steps }
        )
      : null

    if (busy && !attentionOpen) noteProgress(job, at)
    if (busy && !response && !attentionOpen && ledger.empty && floor.progressDue(at, job.progressAt)) {
      job.progressAt = at
      say(korean.progressLine(currentActivity(job), job.route === 'deep'))
    }

    if (response && !job.readingStopped) {
      if (readReply(job, response.text, at, !busy)) settle(response.text)
    } else if (!busy) {
      settle(text || null)
    }
  }

  const currentActivity = job => [...job.turns.values()].findLast(turn => !FINAL_STATES.has(turn.state))?.activity ?? null

  /** 진행을 물으면 음성 모델이 답할 수 있게 바뀐 상태만 조용히 알려 둔다. */
  function noteProgress(job, at) {
    if (at - job.submittedAt < PROGRESS_NOTE_HOLD_MS) return
    const doing = ACTIVITY_NOTES[currentActivity(job)] ?? 'working on the answer'
    const slow = job.route === 'deep' ? '; the more careful model is on it, so it takes longer' : ''
    const note = `${NOTE_LABEL} the task is still running, nothing is finished; latest: ${doing}${slow}.`
    if (note === job.note) return
    job.note = note
    session.think(job.id, note)
  }

  /** 말해도 될 때 아직 말하지 않은 문장을 넘긴다. 다 넘겼으면 참. */
  function readReply(job, text, at, final) {
    if (final && !job.doneNoted) {
      job.doneNoted = true
      session.think(job.id, voiceFinishedNote(text, false))
    }

    // 긴 답은 앞부분만 읽고 나머지는 화면에 있다고 말한다.
    const capped = capSpokenReply(text, { streaming: !final })
    const unsaid = ledger.unsaid(sentences(capped.text, final || capped.cut))
    const mayRelease = resultFlowing ? !floor.userTalking(at) : floor.free(at)

    if (unsaid.length > 0 && mayRelease) {
      say(unsaid.join(' '))
      ledger.mark(unsaid)
      resultFlowing = true
      resultDeep = job.route === 'deep'
      corrections.resultHandedOff()
    }

    if (!final || ((unsaid.length > 0 || capped.cut) && !mayRelease)) return false

    if (capped.cut) {
      const closing = moreLine(capped.remainingItems)
      say(capped.ask ? cutReplyClosing({ ...capped, ask: korean.speakable(capped.ask) }, closing) : closing)
    }
    return true
  }

  /** 답을 다 넘겼다. 나중에 진행을 물으면 끝났다고 답하도록 메모를 예약한다. */
  function settle(text) {
    const job = task
    task = null
    corrections.requestChanged()
    if (text || ledger.empty) finishedNote.schedule(session, job.id, text)
    ledger.clear()
    refreshPhase()
  }

  // ── 허락·질문·보안 입력 ───────────────────────────────────────────────

  function onAttention(open) {
    if (open === attentionOpen) return
    attentionOpen = open
    attentionDue = open
    if (open) {
      attentionClosedAt = null
      // 말하던 중이면 그 마디 전체를 카드의 답이 될 수 있는 말로 본다.
      if (utteranceText) blockUtterance()
      session?.think(task?.id ?? null, ATTENTION_NOTE)
    } else {
      attentionClosedAt = now()
      session?.think(task?.id ?? null, ATTENTION_DONE_NOTE)
      if (task) task.note = null
    }
    refreshPhase()
  }

  function remindAttention() {
    if (attentionSaidAt === null || now() - attentionSaidAt >= ATTENTION_REPEAT_MS) attentionDue = true
  }

  // ── 시작과 앱의 명령 ──────────────────────────────────────────────────

  /** 끝난 통화의 늦은 부름은 버린다. */
  const whileLive =
    callback =>
    (...args) =>
      live() ? callback(...args) : undefined

  const handlers = {
    onClosed: whileLive(() => finish('error', connected ? 'connection_lost' : 'start_failed')),
    onDelegation: whileLive(onDelegation),
    onError: whileLive((_message, fatal) => {
      if (fatal) finish('error', connected ? 'connection_lost' : 'start_failed')
    }),
    // 마이크가 열리기 전에 음소거했으면 열린 트랙에 다시 적용한다.
    onMicStream: whileLive(() => {
      if (muted) session.setMuted(true)
    }),
    onSpeakingChange: whileLive(onSpeakingChange),
    onTranscript: whileLive(onTranscript),
    onTranscriptCut: whileLive((item, heard) => answeredLines.voiceCut(item, heard)),
    onUserSpeaking: whileLive(on => {
      floor.userSpeakingChange(on, now())
      if (on) {
        resultFlowing = false
        finishedNote.send()
      }
    })
  }

  async function start(message) {
    if (started || ended) return
    started = true
    refreshPhase()
    if (message.greeting === true) greeting = korean.greeting(new Date(now()).getHours())

    try {
      session = transport(handlers)
      await session.start(toLiveHistory(message.history ?? []))
    } catch (error) {
      finish('error', error?.callCode ?? (error?.name === 'NotAllowedError' ? 'microphone_denied' : 'start_failed'))
      return
    }

    if (!live()) return
    connected = true
    ticker = clock.setInterval(tick, TICK_MS)
    refreshPhase()
  }

  const commands = {
    attention: ({ open }) => onAttention(open === true),
    cancelTurn: cancelTask,
    deepNext: ({ on }) => {
      deepNext = on === true
    },
    end: () => finish('user'),
    mute: ({ on }) => {
      muted = on === true
      session?.setMuted(muted)
      void post({ on: muted, type: 'muted' })
    },
    start: message => void start(message),
    stopSpeaking: hush,
    turn: onTurn
  }

  return {
    /** 앱의 명령. 통화가 열리기를 기다리지 않고 바로 돌아온다. */
    receive(message) {
      if (ended || !message || !Object.hasOwn(commands, message.type)) return
      commands[message.type](message)
    }
  }
}
