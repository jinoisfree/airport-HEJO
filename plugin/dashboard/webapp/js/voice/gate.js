// 요금 관문(계약 6절). ChatGPT 계정 경로라고 확인된 통화만 연다. 값이 없거나 모르는 모양이면 막는다.
// 막힌 이유는 던지지 않고 값으로 준다. 막힌 결과에는 SDP가 없다. 서버의 오류 글은 싣지 않는다.

/** 세션 답의 `protocol`은 ChatGPT 계정 경로에서만 이 값이다. */
const CHATGPT_PROTOCOL = 'frameless_bidi';
const MINIMUM_HERMES = [1, 0, 4];

/**
 * @typedef {'headMissing'|'headChanged'|'notEnabled'|'unsupported'|'signIn'|'costProtection'|'quota'|'failed'} Block  맥 VoiceSessionBlock
 * @typedef {{ok: true, voice: object}|{ok: false, block: Block, voice?: object}} VoiceCheck  voice는 계약 5절 HeadVoice
 * @typedef {{role: 'user'|'assistant', text: string}} HistoryItem
 */

const blocked = (block, voice) => ({ ok: false, block, ...(voice && { voice }) });

/** `v`가 앞에 붙거나 뒤에 꼬리표가 붙은 버전도 읽는다. 읽지 못하면 지원하지 않는 것으로 본다. */
export function supportsVoice(version) {
  const parts = /^v?(\d+)\.(\d+)\.(\d+)/i.exec(String(version))?.slice(1).map(Number);
  if (!parts) return false;
  const at = parts.findIndex((part, index) => part !== MINIMUM_HERMES[index]);
  return at < 0 || parts[at] > MINIMUM_HERMES[at];
}

function blockOf({ kind, status, code }) {
  if (code === 'head_not_assigned') return 'headMissing';
  if (code === 'voice_quota') return 'quota';
  if (code === 'voice_sign_in') return 'signIn';
  if (code) return 'failed';
  // 코드 없는 404·405는 서버가 이 경로를 모른다는 뜻이다.
  if (kind === 'not_found' || status === 405) return 'unsupported';
  return status === 503 ? 'signIn' : 'failed';
}

/** 로그인 만료는 session.request가 처리하도록 그대로 던진다. */
async function classified(work) {
  try {
    return await work();
  } catch (error) {
    if (error?.kind === 'unauthorized') throw error;
    return blocked(blockOf(error));
  }
}

/** 통화를 시작할 수 있는지 읽기만 해서 확인한다. @returns {Promise<VoiceCheck>} */
export function checkVoice({ api, head }) {
  return classified(async () => {
    const voice = await api.headVoice();
    if (!head || voice.profile !== head) return blocked('headChanged');
    if (!supportsVoice((await api.status()).version)) return blocked('unsupported', voice);
    if (voice.ready !== true) return blocked(voice.ready === false ? 'notEnabled' : 'costProtection', voice);
    const engine = (await api.voiceStatus(head)).engines?.['gpt-live'];
    if (!engine) return blocked('unsupported', voice);
    if (engine.auth !== 'subscription') return blocked('costProtection', voice);
    if (engine.available !== true) return blocked('signIn', voice);
    return { ok: true, voice };
  });
}

/**
 * 세 관문을 차례로 지나 통화를 연다. 다시 연결할 때도 매번 처음부터 확인한다.
 * @param {{api: object, head: string, sdp: string, history: HistoryItem[]}} options
 * @returns {Promise<{ok: true, sdp: string, protocol: string}|{ok: false, block: Block, voice?: object}>}
 */
export function openVoiceSession({ api, head, sdp, history }) {
  return classified(async () => {
    const check = await checkVoice({ api, head });
    if (!check.ok) return check;
    const answer = await api.voiceSession(head, {
      engine: 'gpt-live',
      sdp,
      history: history.map(({ role, text }) => ({
        type: 'message', role, content: [{ type: role === 'assistant' ? 'output_text' : 'input_text', text }],
      })),
    });
    // 다른 계정으로 넘어갔거나(auth_fallback) Nous 크레딧으로 열린(release_id) 표시는 모양을 보지 않고 막는다.
    const hasMoved = (answer.auth_fallback ?? null) !== null || (answer.release_id ?? null) !== null;
    if (answer.protocol !== CHATGPT_PROTOCOL || hasMoved) return blocked('costProtection');
    const answerSdp = answer.transport?.sdp;
    if (typeof answerSdp !== 'string' || !answerSdp) return blocked('failed');
    return { ok: true, sdp: answerSdp, protocol: CHATGPT_PROTOCOL };
  });
}

/** 음성대화 켜기. 사용자가 영향 안내를 보고 누른 때만 부른다. @returns {Promise<VoiceCheck>} */
export function enableVoice({ api }) {
  return classified(async () => ({ ok: true, voice: await api.enableHeadVoice() }));
}
