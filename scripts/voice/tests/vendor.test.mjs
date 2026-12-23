// 옮겨 온 Hermes 통화 코드가 그대로 불러와지고, 앱 연결부(shim)가 약속대로 동작하는지 본다.
import assert from 'node:assert/strict'
import fs from 'node:fs'
import test from 'node:test'

const base = new URL('../../../apps/macos/HejoApp/Sources/HejoApp/Resources/Voice/', import.meta.url)
const load = path => import(new URL(path, base))

test('모든 모듈이 불러와진다', async () => {
  const names = fs.readdirSync(new URL('hermes/', base)).filter(name => name.endsWith('.js'))
  assert.equal(names.length, 18)
  for (const name of names) await load(`hermes/${name}`)
})

test('통화 코드는 네트워크 요청이나 저장소를 직접 쓰지 않는다', () => {
  for (const folder of ['hermes/', 'shim/']) {
    for (const name of fs.readdirSync(new URL(folder, base)).filter(name => name.endsWith('.js'))) {
      const code = fs.readFileSync(new URL(folder + name, base), 'utf8')
      assert.doesNotMatch(code, /\bfetch\(|XMLHttpRequest|new WebSocket|localStorage|sessionStorage|indexedDB/, name)
    }
  }
})

test('세션 요청만 앱으로 넘어간다', async () => {
  const client = await load('shim/client.js')
  const seen = []
  client.setSessionOpener(async request => (seen.push(request), { ok: true }))
  const body = { engine: 'gpt-live', history: [], sdp: 'v=0\r\n' }
  assert.deepEqual(await client.hermesApiAs(null, { body, path: '/api/audio/voice-live/session' }), { ok: true })
  assert.deepEqual(seen, [{ history: [], sdp: 'v=0\r\n' }])
  await assert.rejects(client.hermesApiAs(null, { body, path: '/api/audio/voice-live/release' }))
})

test('한국어 판정이 영어 판정에 더해지고 비우면 사라진다', async () => {
  const { useLanguage } = await load('shim/language.js')
  const words = await load('hermes/voice-stop-word.js')
  const { promisesWork } = await load('hermes/voice-live-promise.js')
  useLanguage({
    isCancel: text => text === '취소해',
    isRequest: text => text === '날씨 알려줘',
    isStatusQuestion: text => text === '다 됐어?',
    isStop: text => text === '끊어 줘',
    promisesWork: text => text === '확인해 볼게요'
  })
  assert.ok(words.isVoiceStopCommand('끊어 줘') && words.isVoiceStopCommand('stop'))
  assert.ok(words.isVoiceTaskCancel('취소해') && words.isVoiceStatusQuestion('다 됐어?'))
  assert.ok(words.isVoiceRequestWords('날씨 알려줘') && !words.isVoiceRequestWords('다 됐어?'))
  assert.ok(promisesWork('확인해 볼게요') && promisesWork("I'll check that"))
  useLanguage({})
  assert.ok(!words.isVoiceStopCommand('끊어 줘') && !promisesWork('확인해 볼게요') && words.isVoiceStopCommand('stop'))
})
