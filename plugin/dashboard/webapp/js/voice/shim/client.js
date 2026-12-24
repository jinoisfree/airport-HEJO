// Hermes 데스크톱의 `@/api/client` 자리. 통화 세션 요청 하나만 앱(Swift의 요금 관문)으로 넘기고 네트워크는 쓰지 않는다.
let openSession = async () => {
  throw new Error('session opener is not set')
}

/** `open({history, sdp}) → {ok, transport: {type, sdp}, protocol, greeting?}`. 던진 오류는 `VoiceLiveSession.start()`에서 다시 던져진다. */
export function setSessionOpener(open) {
  openSession = open
}

export const resolveOwnerNow = () => null
export const profileScoped = () => ({})
export const capabilityScoped = () => ({})

export async function hermesApiAs(_owner, request) {
  if (request.path !== '/api/audio/voice-live/session') {
    throw new Error('unsupported request')
  }

  return openSession({ history: request.body.history, sdp: request.body.sdp })
}
