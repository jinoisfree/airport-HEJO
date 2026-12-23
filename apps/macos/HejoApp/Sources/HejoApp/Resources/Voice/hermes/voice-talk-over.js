import { resampleLinear } from './live-pcm.js'

/**
 * Talk-over detection shared by every voice engine's mic.
 *
 * Chromium's echo canceller (AEC3) mutes the near end for about the first second of double talk:
 * someone who talks over the voice loses their first words ("Actually, just the most important
 * thing" reached the server as "Most thing"), and anything listening to the cancelled capture hears
 * them that much later, so the reply also stops late. When none of the voice's audio reaches the mic
 * (headphones), there is nothing to cancel, so a second capture of the same mic runs with
 * cancellation off (noise suppression and gain control still on). `EchoRoute` decides which one to
 * trust, from the call itself.
 */

/** ~100 ms per frame (xAI guidance for its appends; the talk-over timing below counts these). */
const MIC_FRAME_MS = 100
/** int16 RMS below this is not speech (the canceller's comfort noise sits near 3). */
const QUIET_RMS = 150
/** Frames of the voice playing (cancelled track quiet) the verdict is read over: ~6 s. */
const EVIDENCE_WINDOW = 60
/** No verdict before ~2 s of the voice has played. */
const MIN_EVIDENCE = 20
/** int16 RMS of someone talking into the uncancelled track (AGC holds speech in the thousands). */
const SPEECH_RMS = 600
/** Consecutive loud frames over the voice that count as the user talking: ~200 ms. */
const SPEECH_FRAMES = 2

function rms(frame              )         {
  let sum = 0

  for (const sample of frame) {
    sum += sample * sample
  }

  return frame.length ? Math.sqrt(sum / frame.length) * 32_768 : 0
}

function median(values                   )         {
  const sorted = [...values].sort((a, b) => a - b)

  return sorted[Math.floor(sorted.length / 2)] ?? 0
}

/**
 * Which capture to trust. While the voice plays and the cancelled track hears no one, the
 * uncancelled track carries only the voice's echo: quiet there means no echo path, so the
 * uncancelled track is safe to use and keeps the start of a barge-in. The median shrugs off the
 * few frames where the canceller muted a user who started talking. The route only changes between
 * words, never inside an utterance.
 */
export class EchoRoute {
                   evidence           = []
          uncancelled = false

  /** True: trust the uncancelled frame. */
  pick(cancelledRms        , uncancelledRms        , voicePlaying         )          {
    if (voicePlaying && cancelledRms < QUIET_RMS) {
      this.evidence.push(uncancelledRms)

      if (this.evidence.length > EVIDENCE_WINDOW) {
        this.evidence.shift()
      }
    }

    const echoFree = this.evidence.length >= MIN_EVIDENCE && median(this.evidence) < QUIET_RMS

    if (echoFree !== this.uncancelled && cancelledRms < QUIET_RMS && uncancelledRms < QUIET_RMS) {
      this.uncancelled = echoFree
    }

    return this.uncancelled
  }
}

const UNCANCELLED                        = {
  autoGainControl: true,
  echoCancellation: false,
  noiseSuppression: true
}

/** A second capture with cancellation off, or null when the browser cannot give one. */
export async function openUncancelled()                              {
  try {
    const stream = await navigator.mediaDevices.getUserMedia({
      audio: UNCANCELLED
    })

    if (stream.getAudioTracks?.()[0]?.getSettings?.().echoCancellation === false) {
      return stream
    }

    stream.getTracks().forEach(track => track.stop())
  } catch {
    // The cancelled capture alone still works.
  }

  return null
}

/** One frame's reading of the two captures. */

/** Wire `streams` (cancelled first, then the uncancelled one if any) into one processor, one
 *  channel each, that cuts ~100 ms frames at `rate` for `io`. Muted frames are dropped. */
export function cutMicFrames(
  audio              ,
  rate        ,
  streams               ,
  io            ,
  muted
)                      {
  const channels = streams.length
  const merger = audio.createChannelMerger(channels)
  streams.forEach((stream, channel) => audio.createMediaStreamSource(stream).connect(merger, 0, channel))
  const processor = audio.createScriptProcessor(4096, channels, 1)
  const frameSamples = (rate * MIC_FRAME_MS) / 1_000
  const route = new EchoRoute()
  let carry = streams.map(() => new Float32Array(0))
  let loudRun = 0

  processor.onaudioprocess = event => {
    const merged = carry.map((tail, channel) => {
      const input = resampleLinear(event.inputBuffer.getChannelData(channel), audio.sampleRate, rate)
      const joined = new Float32Array(tail.length + input.length)
      joined.set(tail)
      joined.set(input, tail.length)

      return joined
    })

    let offset = 0

    while (merged[0].length - offset >= frameSamples) {
      offset += frameSamples

      // A disabled track is silence on both captures: it would teach the route there is no echo.
      if (muted()) {
        loudRun = 0

        continue
      }

      const [cancelledFrame, uncancelledFrame] = merged.map(samples => samples.subarray(offset - frameSamples, offset))
      const playing = io.voicePlaying()
      const uncancelledRms = uncancelledFrame === undefined ? 0 : rms(uncancelledFrame)
      const uncancelled = uncancelledFrame !== undefined && route.pick(rms(cancelledFrame), uncancelledRms, playing)
      const talking = uncancelled && uncancelledRms >= SPEECH_RMS
      loudRun = talking && playing ? loudRun + 1 : 0

      io.onFrame(uncancelled ? uncancelledFrame : cancelledFrame, {
        talkOver: loudRun === SPEECH_FRAMES,
        talking,
        uncancelled
      })
    }

    carry = merged.map(samples => samples.slice(offset))
  }

  // A silent sink keeps the processor running without monitoring the mic.
  const sink = audio.createGain()
  sink.gain.value = 0
  merger.connect(processor)
  processor.connect(sink)
  sink.connect(audio.destination)

  return processor
}

/** A voice silenced for talk-over comes back if the engine has not confirmed a barge-in by then. */
export const TALK_OVER_CONFIRM_MS = 1_500
/** A confirmed silence the engine never ends (it kept its reply going) lifts after this. */
const TALK_OVER_CONFIRMED_MAX_MS = 3_000
/** Talk-over is read at speech rate; nothing a tap reads is sent anywhere. */
const TAP_RATE = 16_000

/**
 * Talk-over for an engine that sends its own (cancelled) capture: an uncancelled twin of the same
 * mic is opened beside `stream` only to read whether the user talks over the voice. Null when the
 * browser gives no twin (the engine's own barge-in still works, just later).
 */
export async function openTalkOverTap(stream             , io               )                              {
  if (typeof AudioContext === 'undefined') {
    return null
  }

  const twin = await openUncancelled()

  if (!twin) {
    return null
  }

  let context                      = null

  const frames = {
    onFrame: (_frame              , talk           ) => {
      if (talk.talkOver) {
        io.onTalkOver()
      }
    },
    voicePlaying: io.voiceAudible
  }

  const release = () => {
    void context?.close().catch(() => undefined)
    twin.getTracks().forEach(track => track.stop())
  }

  try {
    context = openTapContext()
    const node = cutMicFrames(context, TAP_RATE, [stream, twin], frames, io.muted)

    return {
      close: () => {
        node.onaudioprocess = null
        node.disconnect()
        release()
      }
    }
  } catch {
    // The tap is optional: without it the engine's own barge-in still works.
    release()

    return null
  }
}

function openTapContext()               {
  try {
    return new AudioContext({ sampleRate: TAP_RATE })
  } catch {
    return new AudioContext()
  }
}

/**
 * One talk-over silence: the voice goes quiet the moment the mic hears the user over it, and comes
 * back after TALK_OVER_CONFIRM_MS unless the engine confirms the barge-in (a cough, a door). A
 * confirmed silence holds until `release` (the engine cut its reply, or the reply ended), at most
 * TALK_OVER_CONFIRMED_MAX_MS.
 */
export class TalkOverHold {
                   setSilenced
          timer                                            = undefined
          held = false

  constructor(setSilenced                             ) {
    this.setSilenced = setSilenced
  }

  get silenced()          {
    return this.held
  }

  /** The mic heard the user talking over the voice. */
  heard()       {
    if (this.held) {
      return
    }

    this.held = true
    this.setSilenced(true)
    this.timer = setTimeout(() => this.release(), TALK_OVER_CONFIRM_MS)
  }

  /** The engine heard words: stay quiet until `release`, but never past TALK_OVER_CONFIRMED_MAX_MS
   *  (a backchannel, "mm-hmm", that the engine does not cut its reply for). */
  confirm()       {
    if (!this.held) {
      return
    }

    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.release(), TALK_OVER_CONFIRMED_MAX_MS)
  }

  release()       {
    clearTimeout(this.timer)
    this.timer = undefined

    if (this.held) {
      this.held = false
      this.setSilenced(false)
    }
  }
}
