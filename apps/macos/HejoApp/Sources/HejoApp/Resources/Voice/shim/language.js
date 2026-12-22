// 옮겨 온 Hermes 통화 코드의 영어 판정에 이 앱의 언어 판정을 더하는 자리.
// 제어기가 시작할 때 한 번 채운다. 비어 있으면 Hermes 원래 판정만 쓴다.
const own = {}

/** `{isStop, isCancel, isStatusQuestion, isRequest, promisesWork}`(모두 `text → boolean`, 없는 것은 건너뛴다). */
export function useLanguage(judges) {
  for (const key of Object.keys(own)) delete own[key]
  Object.assign(own, judges)
}

export function judged(name, text) {
  return own[name]?.(text) === true
}
