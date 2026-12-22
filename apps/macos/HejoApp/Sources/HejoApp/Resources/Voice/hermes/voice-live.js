import {
  capabilityScoped,
  hermesApiAs,

  profileScoped,

  resolveOwnerNow
} from '../shim/client.js'
import { hermesApi } from '../shim/hermes.js'
import { LiveCommentaryQueue } from './voice-live-commentary.js'
import { LiveUtteranceHold } from './voice-live-utterance-hold.js'
import { decodeServerEvent, encodeClientEvent,                        parseWireProtocol } from './voice-live-wire.js'
import { openTalkOverTap, TalkOverHold,                  } from './voice-talk-over.js'

/**
 * GPT-Live voice chat: the full-duplex voice frontend that DELEGATES to Hermes.
 *
 * `voice.voice_chat_mode: gpt-live` swaps the chained mic → STT → turn → TTS
 * loop for one OpenAI voice model (`gpt-live-1.1`) that listens and speaks at
 * the same time over WebRTC and has no tools of its own. Whenever the user
 * asks for real work it emits `session.delegation.created`; the desktop turns
 * that into an ordinary Hermes turn on the open session and streams the reply
 * back with `session.commentary.append`, which the voice says aloud.
 * Hermes keeps every capability — model choice, tools, memory, approvals.
 *
 * This module owns the transport only: session creation via the gateway
 * (the OpenAI key never reaches the renderer), the RTCPeerConnection, the
 * `oai-events` data channel, transcript accumulation and the command
 * surface the conversation hook drives. Vendor contract:
 * https://developers.openai.com/api/docs/guides/live-delegation
 */

/** The live (speech-to-speech) engines — `speech/voice/live_engines.py::LIVE_ENGINES`. */
export const LIVE_ENGINE_MODES = ['gpt-live', 'grok-live', 'gemini-live', 'elevenlabs-live']

/** The subscription sign-in that also runs an engine (GPT-Live on ChatGPT, Grok Voice on a
 *  SuperGrok / X Premium+ account). Gemini Live has none: no Google plan covers Live. */
export const LIVE_ENGINE_SIGN_IN

  = {
  // `nous`: the Nous tool gateway also runs GPT-Live on the user's paid Nous credits.
  'gpt-live': {
    account: 'ChatGPT',
    authKey: 'voice.gpt_live.auth',
    nous: true,
    plan: 'ChatGPT',
    provider: 'openai-codex'
  },
  'grok-live': { account: 'xAI', authKey: 'voice.grok_live.auth', plan: 'SuperGrok / X Premium+', provider: 'xai-oauth' }
}

/** The env key each live engine reads; a missing-key row opens Providers → API keys on that
 *  vendor's card (GPT-Live's Nous-credits route needs no key of the user's). */
const ENGINE_KEY                                 = {
  'elevenlabs-live': 'ELEVENLABS_API_KEY',
  'gemini-live': 'GEMINI_API_KEY',
  'gpt-live': 'OPENAI_API_KEY',
  'grok-live': 'XAI_API_KEY'
}

/** Settings → Providers → API keys, scrolled to and expanding `mode`'s vendor key. */
export function engineKeyRoute(mode                )         {
  return `/settings?${new URLSearchParams({ key: ENGINE_KEY[mode], pview: 'keys', tab: 'providers' })}`
}

/** `voice.voice_chat_mode`: `auto` resolves to the first live engine with a key, else chained. */

/** Whose account each live engine runs on (brand names, not translated). */
export const LIVE_ENGINE_VENDOR                                 = {
  'elevenlabs-live': 'ElevenLabs',
  'gemini-live': 'Google',
  'gpt-live': 'OpenAI',
  'grok-live': 'xAI'
}

export function isLiveEngineMode(mode         )                         {
  return typeof mode === 'string' && (LIVE_ENGINE_MODES                     ).includes(mode)
}

/** `voice.<engine>.auth`: which credential a live engine runs on (`speech/voice/live_auth.py`);
 *  `nous` only for an engine whose `LIVE_ENGINE_SIGN_IN` row says `nous`. */
export const LIVE_AUTH_MODES = ['auto', 'subscription', 'api_key', 'nous']

/** A credential a live engine runs on (`speech/voice/live_auth.py` `KIND_*`). */

const LIVE_CREDENTIAL_KINDS                                = ['api_key', 'nous', 'subscription']

/** A call that moved off a credential Auto tried earlier (`auth_fallback` on the session answer):
 *  that credential could not take it, so it runs on the next one. */

function credentialKind(raw         , otherwise                    )                     {
  return LIVE_CREDENTIAL_KINDS.find(kind => kind === raw) ?? otherwise
}

export function parseAuthFallback(raw         )                          {
  if (!raw || typeof raw !== 'object') {
    return null
  }

  const record = raw

  return {
    detail: typeof record.detail === 'string' ? record.detail : '',
    from: credentialKind(record.from, 'subscription'),
    reason: record.reason === 'quota' ? 'quota' : 'refused',
    to: credentialKind(record.to, 'api_key')
  }
}

const CLOSE_TIMEOUT_MS = 15_000
// Host candidates gather in a few ms (no STUN/TURN servers are configured) and the vendor
// answers with what it got, so never hold the call for a full gather.
export const ICE_GATHER_TIMEOUT_MS = 400
// Vendor cap: 500 tokens per append. ~4 chars/token, keep headroom.
const APPEND_CHAR_LIMIT = 1_400
// How much conversation the backend receives per delegation.
const CONTEXT_WINDOW_MS = 5 * 60_000
// Bound by characters, not fragments: transcript deltas are a few words each, so a fragment cap
// silently dropped everything but the last ~30-60s of a long spoken request. Matches the gateway's
// voice_context limit (which keeps the newest tail).
const CONTEXT_MAX_CHARS = 6_000

function parseEngineStatus(raw         )                               {
  if (!raw || typeof raw !== 'object') {
    return undefined
  }

  const record = raw
  const held =
    record.credentials && typeof record.credentials === 'object' ? (record.credentials                           ) : null

  return {
    ...((LIVE_AUTH_MODES                      ).includes(record.auth) && { auth: record.auth                 }),
    ...(held && {
      credentials: {
        apiKey: held.api_key === true,
        ...(typeof held.nous === 'boolean' && { nous: held.nous }),
        subscription: held.subscription === true
      }
    }),
    ...((record.nous_login === 'ready' || record.nous_login === 'refresh') && { nousLogin: record.nous_login }),
    available: Boolean(record.available),
    model: typeof record.model === 'string' ? record.model : '',
    reason: typeof record.reason === 'string' ? record.reason : null,
    source: typeof record.source === 'string' ? record.source : null,
    voice: typeof record.voice === 'string' ? record.voice : ''
  }
}

function parseMode(raw         )                {
  return raw === 'auto' || isLiveEngineMode(raw) ? raw : 'chained'
}

/** The status route's answer, parsed where it enters. An older backend sends only
 *  `mode`/`available` for GPT-Live: that row is synthesized so the menu still offers it. */
export function parseVoiceLiveStatus(response                         )                  {
  const resolved = parseMode(response.mode)
  const mode = resolved === 'auto' ? 'chained' : resolved
  const rawEngines = response.engines && typeof response.engines === 'object' ? response.engines : {}
  const engines                             = {}

  for (const engine of LIVE_ENGINE_MODES) {
    const parsed = parseEngineStatus((rawEngines                           )[engine])

    if (parsed) {
      engines[engine] = parsed
    }
  }

  const top = parseEngineStatus(response) ?? { available: false, model: '', reason: null, source: null, voice: '' }

  if (!response.engines) {
    engines['gpt-live'] = top
  }

  return {
    ...top,
    engines,
    greeting: response.greeting === true,
    mode,
    selected: response.selected === undefined ? mode : parseMode(response.selected)
  }
}

/** The talked-to profile's status, or `scope`'s (a Settings page editing another agent). */
export async function fetchVoiceLiveStatus(scope               )                                  {
  try {
    const response = await hermesApi                                           ({
      ...(scope === undefined ? profileScoped() : capabilityScoped(scope)),
      path: '/api/audio/voice-live/status'
    })

    return response?.ok ? parseVoiceLiveStatus(response) : null
  } catch {
    // Older backend without the endpoint → chained.
    return null
  }
}

/** The recent conversation a delegation carries, oldest first, bounded by time and total
 *  characters (newest kept). Shared by every engine's transcript. */
export function transcriptWindow(transcript                          )                           {
  const last = transcript.at(-1)

  if (!last) {
    return []
  }

  const floor = last.endMs - CONTEXT_WINDOW_MS
  const kept                           = []
  let chars = 0

  for (let i = transcript.length - 1; i >= 0; i--) {
    const fragment = transcript[i]

    if (fragment.endMs < floor || chars + fragment.text.length > CONTEXT_MAX_CHARS) {
      break
    }

    chars += fragment.text.length
    kept.push(fragment)
  }

  return kept.reverse()
}

/** What a model-voiced engine is told when the call connects (`voice.greeting`'s line as the model). */
export function greetingInstruction(greeting        )         {
  return `The call just connected. Greet the user now with one short line in your own words, like "${greeting}", then listen.`
}

/** Tell a model-voiced engine to say one progress line while the task runs. */
export function progressInstruction(note               )         {
  return (
    `The user's task is still running; it is not finished. Latest status: ${note ?? 'none yet'} ` +
    'Tell the user in one short first-person sentence what you are doing now, from that status only ' +
    '(such as "Still on it, checking prices on the last two now."). Never say any part is done, added ' +
    'or ready, do not guess the result and do not call a tool.'
  )
}

/** The closing line after the start of a long answer, said as is (or paraphrased by GPT-Live). */
export function wrapUpLine(remainingItems        )         {
  const more = remainingItems > 0 ? `There ${remainingItems === 1 ? 'is one more item' : `are ${remainingItems} more items`}` : "There's more"

  return `${more}; the full answer is in the chat.`
}

/** What a model-voiced engine is told to close a long answer whose start it already said. */
export function wrapUpInstruction(fullAnswer        , remainingItems        )         {
  return (
    "You have just said the start of Hermes' answer; the whole answer is shown in the chat. In at most " +
    'two short sentences, without repeating what was said, tell the user what else it covers' +
    (remainingItems > 0 ? ` (${remainingItems} more items)` : '') +
    ' and that the full answer is in the chat. Keep every number exact. Do not call a tool. ' +
    `Full answer: ${fullAnswer.slice(0, APPEND_CHAR_LIMIT)}`
  )
}

function appendText(content        )         {
  return content.replace(/\s+/g, ' ').trim().slice(0, APPEND_CHAR_LIMIT)
}

/** Split a reply into append-sized chunks on sentence boundaries. */
export function chunkForCommentary(text        , limit = APPEND_CHAR_LIMIT)           {
  const clean = text.replace(/\s+/g, ' ').trim()

  if (!clean) {
    return []
  }

  if (clean.length <= limit) {
    return [clean]
  }

  const chunks           = []
  let current = ''

  for (const sentence of clean.split(/(?<=[.!?])\s+/)) {
    if (sentence.length > limit) {
      if (current) {
        chunks.push(current)
        current = ''
      }

      for (let index = 0; index < sentence.length; index += limit) {
        chunks.push(sentence.slice(index, index + limit))
      }

      continue
    }

    const candidate = current ? `${current} ${sentence}` : sentence

    if (candidate.length > limit) {
      chunks.push(current)
      current = sentence
    } else {
      current = candidate
    }
  }

  if (current) {
    chunks.push(current)
  }

  return chunks
}

/** Seed history for a new Live session from the chat transcript (text turns only). */
export function toLiveHistory(
  turns                                                     ,
  maxMessages = 24,
  maxChars = 6_000
)                       {
  const out                       = []
  let budget = maxChars

  for (const turn of [...turns].reverse()) {
    const text = turn.text.replace(/\s+/g, ' ').trim().slice(0, 1_200)

    if (!text) {
      continue
    }

    if (out.length >= maxMessages || budget - text.length < 0) {
      break
    }

    budget -= text.length
    out.unshift({
      content: [{ text, type: turn.role === 'assistant' ? 'output_text' : 'input_text' }],
      role: turn.role,
      type: 'message'
    })
  }

  return out
}

async function waitForIceGathering(connection                   )                {
  if (connection.iceGatheringState === 'complete') {
    return
  }

  await new Promise      ((resolve, reject) => {
    const timeout = window.setTimeout(() => {
      connection.removeEventListener('icegatheringstatechange', onState)
      resolve()
    }, ICE_GATHER_TIMEOUT_MS)

    function onState() {
      if (connection.iceGatheringState !== 'complete') {
        return
      }

      window.clearTimeout(timeout)
      connection.removeEventListener('icegatheringstatechange', onState)
      resolve()
    }

    connection.addEventListener('icegatheringstatechange', onState)
    connection.addEventListener('connectionstatechange', () => {
      if (connection.connectionState === 'failed') {
        window.clearTimeout(timeout)
        reject(new Error('WebRTC connection failed'))
      }
    })
  })
}

export class VoiceLiveSession                               {
           audio
  /** Whose (connection, profile) this session dials; null → the active scope.
   *  A Bot chat runs its GPT-Live session on the Bot's own profile, so the
   *  voice configured there is the voice that answers. */
                   owner
                   handlers
          peer                           = null
          events                        = null
          microphone                     = null
          closeTimer                = null
          finalized = false
          started = false
  /** `voice.greeting` from the session response; said once on the first `session.started`. */
          greeting = ''
  /** The call's data-channel dialect, named by the backend when it opened the call. */
          wireProtocol                   = 'live'
          eventCounter = 0
          transcript                           = []
          speakingProbe                = null
          analyser                      = null
          audioContext                      = null
          lastSpeaking = false
          micMuted = false
  /** Reads the user talking over the voice off an uncancelled twin of the mic (voice-talk-over). */
          talkOverTap                     = null
  /** The voice muted in place (locally: GPT-Live's own cut still truncates its reply) the moment
   *  the user talks over it. Their words transcribed confirm it; it lifts once the remote track
   *  goes quiet, after TALK_OVER_CONFIRM_MS with no words (a cough), or at the latest 3 s after
   *  words GPT-Live kept talking through (a backchannel). */
                   talkOver = new TalkOverHold(silenced => {
    // Hung up: the voice stays silent whatever the hold says.
    this.audio.muted = silenced || this.hangingUp
  })
  /** The user hung up: terminal for media. Set before any release starts; every unmute path and
   *  every late capture checks it. */
          hangingUp = false
  /** The newest task note, held until the user next speaks (see `think`). */
          heldNote                                                       = null
  /** Utterance tracking and the delegation hold (`voice-live-utterance-hold.ts`). */
                   utterances
  /** What the voice says now is text it was handed to read (`speak`): from that hand-off until the
   *  user next speaks or the voice is asked for words of its own (`progress`). */
          relaying = false
  /** Where on the call's clock the latest hand-off was made: user words that started before it
   *  were said before the voice began reading (their transcript lands late), so they end nothing. */
          relayFromMs = 0
  /** How far the call's clock runs behind wall time, from the least-delayed event seen so far. */
          clockLagMs                = null
  /** Results wait here while the voice is still voicing the previous one (voice-live-commentary.ts). */
                   commentary = new LiveCommentaryQueue(
    (delegationId, content) => {
      this.relaying = true
      this.relayFromMs = this.callClockNow()
      this.appendCommentary(delegationId, content)
    },
    () => this.utterances.pending
  )
  sessionId                = null
  /** A call on Nous credits: the gateway session the backend ends at hang-up (`release_id` in the
   *  session answer; `handleStarted` replaces `sessionId` with the vendor's own id). Cleared once
   *  the release is asked for, so it is asked for once. */
          releaseId                = null
  /** Where the session was created (connection + profile, resolved once), so the release reaches
   *  that backend profile even if the app switched gateways or profiles before the call tore down. */
          releaseOwner                       = null
  /** The delegation currently being answered by Hermes; late results for an
   *  older id are dropped by the conversation hook. */
  activeDelegationId                = null

  constructor(handlers                   , owner                    = null) {
    this.handlers = handlers
    this.owner = owner
    this.utterances = new LiveUtteranceHold({
      activeDelegationId: () => this.activeDelegationId,
      asideExpired: () => this.commentary.clear(),
      contextWindow: () => this.contextWindow(),
      delegationRecovered: id => this.delegationOpened(id),
      finalized: () => this.finalized,
      onDelegation: (id, context, options) => handlers.onDelegation(id, context, options)
    })
    this.audio = new Audio()
    this.audio.autoplay = true
  }

  get connected()          {
    return this.started && this.events?.readyState === 'open'
  }

          nextEventId(prefix        )         {
    this.eventCounter += 1

    return `${prefix}_${this.eventCounter}`
  }

          send(event                         )          {
    if (!this.events || this.events.readyState !== 'open') {
      return false
    }

    for (const frame of encodeClientEvent(this.wireProtocol, event)) {
      this.events.send(JSON.stringify(frame))
    }

    return true
  }

  /** Recent conversation, oldest first (see `transcriptWindow`). */
  contextWindow()                           {
    return transcriptWindow(this.transcript)
  }

  async start(history                      )                {
    if (this.peer) {
      throw new Error('GPT-Live session already started')
    }

    // An insecure origin (a Webapp opened over plain HTTP from another machine) has no
    // mediaDevices. Fail before opening a peer, with the error the recorder's copy maps to
    // "microphone unsupported", instead of a TypeError on the missing API.
    if (!navigator.mediaDevices?.getUserMedia) {
      throw new DOMException('Microphone capture is unavailable here', 'NotSupportedError')
    }

    const connection = new RTCPeerConnection()
    this.peer = connection

    connection.addEventListener('track', event => {
      if (this.hangingUp) {
        return
      }

      const stream = new MediaStream([event.track])
      this.audio.srcObject = stream
      void this.audio.play().catch(() => undefined)
      this.armSpeakingProbe(stream)
    })
    connection.addEventListener('connectionstatechange', () => {
      if (connection.connectionState === 'failed' || connection.connectionState === 'disconnected') {
        this.finish('connection_lost', null)
      }
    })

    const microphone = await navigator.mediaDevices.getUserMedia({
      audio: { autoGainControl: true, echoCancellation: true, noiseSuppression: true }
    })

    // A hangup during any await below already ran finish(): stop what arrived late, go no further.
    if (this.finalized || this.hangingUp) {
      microphone.getTracks().forEach(track => track.stop())

      return
    }

    this.microphone = microphone
    this.handlers.onMicStream?.(microphone)
    const tapIO = {
      muted: () => this.micMuted,
      onTalkOver: () => {
        if (!this.hangingUp && !this.finalized) {
          this.talkOver.heard()
        }
      },
      // The probe's speaking read (sound within the last ~0.4 s): one 10 ms analyser window every
      // 100 ms misses quiet syllables, and talk-over needs the voice audible on consecutive frames.
      voiceAudible: () => this.lastSpeaking && !this.talkOver.silenced
    }
    void openTalkOverTap(microphone, tapIO).then(tap => {
      if (this.finalized || this.hangingUp) {
        tap?.close()
      } else {
        this.talkOverTap = tap
      }
    })

    for (const track of this.microphone.getAudioTracks()) {
      connection.addTrack(track, this.microphone)
    }

    // Register the data channel before the offer so its m-line is negotiated.
    const events = connection.createDataChannel('oai-events')
    this.events = events
    events.addEventListener('message', ({ data }) => this.handleEvent(String(data)))
    events.addEventListener('close', () => {
      if (!this.finalized) {
        this.finish('connection_lost', null)
      }
    })

    const offer = await connection.createOffer()
    await connection.setLocalDescription(offer)
    await waitForIceGathering(connection)

    if (this.finalized) {
      return
    }

    const sdp = connection.localDescription?.sdp

    if (!sdp) {
      throw new Error('Missing local SDP offer')
    }

    // Resolved once, ambient connection included: the create and the release must reach the same
    // backend profile even when the user switches gateways mid-call.
    const requestOwner = resolveOwnerNow(this.owner ?? undefined)

    const response = await hermesApiAs

      (requestOwner, {
      body: { engine: 'gpt-live', history, sdp },
      method: 'POST',
      path: '/api/audio/voice-live/session',
      // Above the backend's whole-start budget (speech/voice/live_auth.py STARTUP_BUDGET_S, 40 s,
      // fallbacks included), so a session it opens is never answered after this wait gave up.
      timeoutMs: 45_000
    })

    // A session the backend opened on Nous credits is billed until it is released, also when
    // the hangup landed during the request.
    this.releaseId = typeof response?.release_id === 'string' && response.release_id ? response.release_id : null
    this.releaseOwner = requestOwner

    if (this.finalized) {
      this.release()

      return
    }

    if (!response?.ok || !response.transport?.sdp) {
      throw new Error('GPT-Live session creation failed')
    }

    this.sessionId = response.session?.id ?? null
    this.wireProtocol = parseWireProtocol(response.protocol)
    this.greeting = response.greeting?.trim() ?? ''
    const fallback = parseAuthFallback(response.auth_fallback)

    if (fallback) {
      this.handlers.onAuthFallback?.(fallback)
    }
    await connection.setRemoteDescription({ sdp: response.transport.sdp, type: 'answer' })
  }

  /** The call is connected: say the configured greeting once, then record the session. */
          handleStarted(sessionId                    )       {
    if (!this.started && this.greeting) {
      this.appendCommentary(null, this.greeting)
    }

    this.started = true
    this.sessionId = sessionId ?? this.sessionId
  }

          armSpeakingProbe(stream             )       {
    try {
      const context = new AudioContext()
      const source = context.createMediaStreamSource(stream)
      const analyser = context.createAnalyser()
      analyser.fftSize = 512
      source.connect(analyser)
      this.audioContext = context
      this.analyser = analyser
      const buffer = new Uint8Array(analyser.frequencyBinCount)
      let quietFrames = 0

      this.speakingProbe = window.setInterval(() => {
        analyser.getByteTimeDomainData(buffer)
        let peak = 0

        for (const sample of buffer) {
          peak = Math.max(peak, Math.abs(sample - 128))
        }

        const loud = peak > 6
        quietFrames = loud ? 0 : quietFrames + 1

        if (loud) {
          this.commentary.voiceHeard()
        }
        const speaking = loud || quietFrames < 4

        if (speaking !== this.lastSpeaking) {
          this.lastSpeaking = speaking
          this.handlers.onSpeakingChange?.(speaking)
        }

        // The reply the user talked over was cut (or ended): what comes next is heard.
        if (!speaking) {
          this.talkOver.release()
        }
      }, 100)
    } catch {
      // No analyser → no speaking indicator; the conversation still works.
    }
  }

          handleEvent(raw        )       {
    let event

    try {
      event = decodeServerEvent(JSON.parse(raw)                           )
    } catch {
      return
    }

    // Hung up: only the server's close still matters. A transcript or error the channel delivers
    // while the call winds down belongs to a call the user already left.
    if (this.hangingUp && event.type !== 'session.closed') {
      return
    }

    switch (event.type) {
      case 'session.started':
        this.handleStarted(event.session?.id)

        return

      case 'session.input_transcript.delta':
      case 'session.output_transcript.delta':
        this.handleTranscript(event)

        return

      case 'session.delegation.created': {
        const id = event.delegation?.id

        if (id && !this.utterances.joinsRecovery(id)) {
          this.delegationOpened(id)
          this.utterances.delegationCreated(id)
        }

        return
      }

      case 'error': {
        const code = event.error?.code ?? ''

        // Late appends after our own close are expected noise.
        if (code === 'context_injection_incomplete') {
          return
        }

        this.handlers.onError(event.error?.message ?? 'GPT-Live error', false)

        return
      }

      case 'session.closed':
        this.finish(event.reason ?? 'closed', event.usage?.seconds ?? null)

        return

      default:
        return
    }
  }

          delegationOpened(id        )       {
    this.activeDelegationId = id
    this.commentary.keepOnly(id)
  }

          handleTranscript(event                 )       {
    const fragment = this.transcriptFragment(event)

    // The user's transcript trails their audio; the voice's can run ahead of its playback.
    if (fragment.speaker === 'user') {
      this.noteCallClock(event.end_ms)
    }

    this.transcript.push(fragment)

    if (this.transcript.length > 2_000) {
      this.transcript.splice(0, this.transcript.length - 1_500)
    }

    const said = fragment.text.trim() !== ''

    if (fragment.speaker === 'user' && said && fragment.startMs >= this.relayFromMs) {
      this.relaying = false
    }

    if (fragment.speaker === 'user' && said) {
      this.talkOver.confirm()
    }

    if (fragment.speaker === 'assistant' && said) {
      this.commentary.voiceHeard()
    }

    this.handlers.onTranscript?.(fragment)

    if (fragment.speaker === 'user') {
      this.deliverHeldNote()
      this.utterances.heardUser(fragment.text)
    } else if (said && !fragment.relayed) {
      this.utterances.heardVoice(fragment.text)
    }
  }

  /** Quiet task state for the live model ("Hermes is running the tests…"). Held, not sent: live,
   *  GPT-Live answers every thinking append it gets while idle with an unprompted line, although
   *  the vendor documents it as "not spoken on append" and offers no flag to suppress a reply. The
   *  newest note goes out when the user starts talking, the one moment it may be asked for. */
  think(delegationId               , content        )       {
    const text = appendText(content)

    if (text) {
      this.heldNote = { delegationId, text }
    }
  }

          transcriptFragment(event                 )                         {
    const user = event.type === 'session.input_transcript.delta'

    return {
      endMs: event.end_ms ?? 0,
      speaker: user ? 'user' : 'assistant',
      startMs: event.start_ms ?? 0,
      text: event.delta ?? '',
      ...(user ? { utterance: this.utterances.openUtterance() } : this.relaying ? { relayed: true          } : {})
    }
  }

  /** GPT-Live has no speech-started event: the first input transcript delta is the earliest sign. */
          deliverHeldNote()       {
    const note = this.heldNote

    if (note) {
      this.heldNote = null
      this.appendThinking(note.delegationId, note.text)
    }
  }

          appendThinking(delegationId               , text        )       {
    this.send({
      content: text,
      delegation_id: this.utterances.wireId(delegationId),
      event_id: this.nextEventId('think'),
      type: 'session.thinking.append'
    })
  }

  /** A result the voice should say aloud (GPT-Live is trained to paraphrase it; the persona's
   *  result policy asks for it as given): what it says next is that result. */
  speak(delegationId               , content        )       {
    this.commentary.say(delegationId, content)
  }

  dropQueuedSpeech()       {
    this.utterances.releaseAsides()
    this.commentary.clear()
  }

          noteCallClock(endMs                    )       {
    if (endMs) {
      const lag = Date.now() - endMs
      this.clockLagMs = this.clockLagMs === null ? lag : Math.min(this.clockLagMs, lag)
    }
  }

  /** Now on the call's clock (0 before any timed event: every user word then counts as new). */
          callClockNow()         {
    return this.clockLagMs === null ? 0 : Date.now() - this.clockLagMs
  }

          appendCommentary(delegationId               , content        )       {
    for (const chunk of chunkForCommentary(content)) {
      this.send({
        content: chunk,
        delegation_id: this.utterances.wireId(delegationId),
        event_id: this.nextEventId('say'),
        type: 'session.commentary.append'
      })
    }
  }

  /** A spoken progress line in the voice's own words. Never commentary: GPT-Live paraphrases
   *  commentary aloud, so the note inside it was read out word for word. A thinking append that
   *  asks for one line is the vendor's documented way to get a reply without dictating it. */
  progress(delegationId               , note               )       {
    this.relaying = false
    this.appendThinking(delegationId, appendText(progressInstruction(note)))
  }

  wrapUp(delegationId               , _fullAnswer        , remainingItems        )       {
    this.speak(delegationId, wrapUpLine(remainingItems))
  }

  /** Steer the live persona mid-conversation (session-wide). */
  instruct(content        )       {
    const text = content.trim().slice(0, APPEND_CHAR_LIMIT)

    if (text) {
      this.send({
        content: text,
        delegation_id: null,
        event_id: this.nextEventId('instr'),
        type: 'session.instructions.append'
      })
    }
  }

  setMuted(muted         )       {
    this.micMuted = muted

    for (const track of this.microphone?.getAudioTracks() ?? []) {
      track.enabled = !muted
    }

    this.send({
      event_id: this.nextEventId(muted ? 'mute' : 'unmute'),
      type: muted ? 'session.input_audio.mute' : 'session.input_audio.unmute'
    })
  }

  /** Hang up: the user's media stops now (mic, both captures, the talk-over detector, the voice),
   *  `session.close` goes out on the data channel at once, and the call tears down on
   *  `session.closed` (or a timeout). On Nous credits the gateway close runs beside it, never
   *  gating it. */
  close()       {
    if (this.finalized || this.hangingUp) {
      return
    }

    this.commentary.dispose()
    // Nothing is handed to Hermes from a call that is hanging up (a recovery due inside the close).
    this.utterances.dispose()
    this.stopMedia()
    this.release()
    this.closeOverDataChannel()
  }

  /** Terminal for what the user hears and what the call hears; safe to repeat. */
          stopMedia()       {
    this.hangingUp = true
    this.microphone?.getTracks().forEach(track => track.stop())
    this.talkOverTap?.close()
    this.talkOverTap = null
    this.talkOver.release()

    if (this.speakingProbe) {
      window.clearInterval(this.speakingProbe)
      this.speakingProbe = null
    }

    this.analyser?.disconnect()
    this.audio.muted = true
    this.audio.pause()
  }

          closeOverDataChannel()       {
    if (this.finalized) {
      return
    }

    if (!this.send({ type: 'session.close' })) {
      this.finish('close_requested', null)

      return
    }

    this.closeTimer = window.setTimeout(() => this.finish('close_requested', null), CLOSE_TIMEOUT_MS)
  }

  /** End a Nous-credits session on the gateway through the backend (which holds the credential
   *  that opened it): once, best effort. A missed close is billed at most until the gateway's
   *  5-minute sweep, so nothing retries it or waits on it. */
          release()       {
    const releaseId = this.releaseId

    if (!releaseId) {
      return
    }

    this.releaseId = null
    void hermesApiAs(this.releaseOwner ?? resolveOwnerNow(), {
      body: { engine: 'gpt-live', release_id: releaseId },
      method: 'POST',
      path: '/api/audio/voice-live/release',
      timeoutMs: 25_000
    }).catch(() => undefined)
  }

          finish(reason        , usageSeconds               )       {
    if (this.finalized) {
      return
    }

    this.finalized = true

    if (this.closeTimer) {
      window.clearTimeout(this.closeTimer)
      this.closeTimer = null
    }

    this.utterances.dispose()
    this.commentary.dispose()
    this.stopMedia()
    void this.audioContext?.close().catch(() => undefined)
    this.events?.close()
    this.peer?.close()
    this.audio.srcObject = null
    // A call that dropped on Nous credits is still released.
    this.release()
    this.handlers.onClosed(reason, usageSeconds)
  }
}
