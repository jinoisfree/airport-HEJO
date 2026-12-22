// 웹 보기의 제품 조립: 앱 메시지 ↔ 제어기 ↔ 옮겨 온 Hermes 통화 코드. 마이크와 소리의 뒤처리를 맡는다.
import { createController } from './controller.js'
import { VoiceLiveSession } from './hermes/voice-live.js'
import * as korean from './korean.js'
import { setSessionOpener } from './shim/client.js'
import { useLanguage } from './shim/language.js'

const MIC_TIMEOUT_MS = 5_000
/** 끊는다는 말이 상대에게 나갈 시간을 주고 연결을 놓는다. */
const CLOSE_GRACE_MS = 1_000

const clock = {
  clearInterval: id => window.clearInterval(id),
  clearTimeout: id => window.clearTimeout(id),
  now: () => Date.now(),
  setInterval: (run, ms) => window.setInterval(run, ms),
  setTimeout: (run, ms) => window.setTimeout(run, ms)
}

const post = async message => window.webkit.messageHandlers.hejoVoice.postMessage(message)

/** 제어기가 `ended`의 코드로 그대로 쓰는 오류. */
const callError = code => Object.assign(new Error(code), { callCode: code })

/** 이 통화가 연 마이크를 모두 지켜본다(통화 코드는 끼어들기 감지용으로 하나를 더 연다). */
function guardMicrophones(devices) {
  const streams = new Set()
  const waiting = new Set()
  let muted = false
  let closed = false

  const stop = stream => stream.getTracks().forEach(track => track.stop())
  const applyMute = stream => {
    for (const track of stream.getAudioTracks()) track.enabled = !muted
  }

  if (devices?.getUserMedia) {
    const open = devices.getUserMedia.bind(devices)

    devices.getUserMedia = constraints =>
      new Promise((resolve, reject) => {
        if (closed) {
          reject(callError('start_failed'))
          return
        }

        let settled = false
        const settle = finish => {
          if (settled) return
          settled = true
          clock.clearTimeout(timer)
          waiting.delete(abandon)
          finish()
        }
        const abandon = () => settle(() => reject(callError('start_failed')))
        const timer = clock.setTimeout(() => settle(() => reject(callError('microphone_timeout'))), MIC_TIMEOUT_MS)
        waiting.add(abandon)

        Promise.resolve()
          .then(() => open(constraints))
          .then(
            stream => {
              // 기다리기를 그만둔 뒤에 열린 마이크는 바로 닫는다.
              if (settled) {
                stop(stream)
                return
              }
              settle(() => {
                streams.add(stream)
                applyMute(stream)
                resolve(stream)
              })
            },
            error => settle(() => reject(error))
          )
      })
  }

  return {
    close() {
      closed = true
      for (const abandon of [...waiting]) abandon()
      streams.forEach(stop)
      streams.clear()
    },
    setMuted(on) {
      muted = on
      streams.forEach(applyMute)
    }
  }
}

/** 보이지 않는 웹 보기에서는 AudioContext가 멈춘 채 만들어질 수 있다. 멈추면 다시 켠다. */
function keepAudioRunning() {
  const Native = globalThis.AudioContext
  if (!Native) return

  globalThis.AudioContext = class extends Native {
    constructor(...args) {
      super(...args)
      const wake = () => {
        if (this.state === 'suspended' || this.state === 'interrupted') void this.resume().catch(() => undefined)
      }
      this.addEventListener('statechange', wake)
      wake()
    }
  }
}

const microphones = guardMicrophones(navigator.mediaDevices)
keepAudioRunning()

class CallSession extends VoiceLiveSession {
  setMuted(on) {
    super.setMuted(on)
    microphones.setMuted(on)
  }

  close() {
    super.close()
    microphones.close()
    if (!this.finalized) clock.setTimeout(() => this.finish('close_requested', null), CLOSE_GRACE_MS)
  }
}

setSessionOpener(async ({ history, sdp }) => {
  const turns = history.map(({ content, role }) => ({ role, text: content.map(part => part.text).join('') }))
  let answer

  try {
    answer = await post({ history: turns, sdp, type: 'session' })
  } catch {
    throw callError('start_failed')
  }

  if (answer?.ok !== true || !answer.transport?.sdp) {
    throw callError(typeof answer?.code === 'string' && answer.code ? answer.code : 'start_failed')
  }

  return { ok: true, protocol: answer.protocol, transport: answer.transport }
})

useLanguage({
  isCancel: korean.isCancel,
  isRequest: korean.isRequest,
  isStatusQuestion: korean.isStatusQuestion,
  isStop: korean.isStop,
  promisesWork: korean.promisesWork
})

const controller = createController({
  bridge: { post },
  clock,
  korean,
  transport: handlers => new CallSession(handlers)
})

globalThis.hejoVoice = Object.freeze({ receive: message => controller.receive(message) })
