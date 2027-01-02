// Hermes와 HEJO 플러그인 호출, 오류 분류. 경로와 오류 모양의 원본은 docs/api-contract.md다.
import { LIMITS, PLUGIN_ID, TIMING } from './contract.js';

const ASSET_PREFIX = '/dashboard-plugins/';
const PLUGIN_API = `/api/plugins/${PLUGIN_ID}`;

/** 화면은 kind와 code만 쓴다. message에는 서버의 글이나 요청 내용을 넣지 않는다. */
export class ApiError extends Error {
  /**
   * `contract`는 HEJO 계약 오류 본문({error: {code}})이었다는 뜻이다. Hermes나 프록시의 오류는 code가 있어도 거짓이다.
   * 이것이 참인 4xx만 서버가 아무것도 만들지 않았다고 볼 수 있다.
   * @param {{kind: import('./contract.js').ErrorKind, status?: number, code?: string|null, details?: object|null, contract?: boolean}} info
   */
  constructor({ kind, status = 0, code = null, details = null, contract = false }) {
    super(code ? `${kind} (${code})` : kind);
    this.name = 'ApiError';
    this.kind = kind;
    this.status = status;
    this.code = code;
    this.details = details;
    this.contract = contract;
  }
}

/** 모듈 주소에서 '/dashboard-plugins/' 앞부분(출처 + 프록시 하위 경로)을 돌려준다. */
export function originBase(moduleUrl) {
  const { origin, pathname } = new URL(moduleUrl);
  const index = pathname.lastIndexOf(ASSET_PREFIX);
  return index < 0 ? origin : origin + pathname.slice(0, index);
}

const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);

function parseJson(text) {
  try {
    return JSON.parse(text);
  } catch {
    return undefined;
  }
}

function kindOf(status, code, body) {
  if (status === 401) return 'unauthorized';
  if (status === 403) return 'forbidden';
  if (status === 404) return body.detail === 'Plugin not found' ? 'plugin_off' : 'not_found';
  if (status === 410 || code === 'invalid_cursor') return 'expired';
  if (status === 409) return 'conflict';
  if (status === 429) return 'rate_limited';
  return status >= 400 && status < 500 ? 'invalid' : 'server';
}

/** 플러그인 오류는 {error: {code, details}}, Hermes 오류는 {error: '코드'} 또는 {detail}이다. */
function errorFrom(status, text) {
  const parsed = parseJson(text);
  const body = isObject(parsed) ? parsed : {};
  const source = isObject(body.error) ? body.error : { code: body.error };
  const code = typeof source.code === 'string' ? source.code : null;
  const details = isObject(source.details) ? source.details : null;
  return new ApiError({ kind: kindOf(status, code, body), status, code, details, contract: isObject(body.error) && code !== null });
}

/** 통화 연결의 실패. Hermes는 이유를 detail 글로만 준다(계약 6절 요금 관문). 글은 전하지 않는다. */
function voiceErrorFrom(status, text) {
  const parsed = parseJson(text);
  const detail = isObject(parsed) && typeof parsed.detail === 'string' ? parsed.detail : '';
  if (status === 502 && detail.includes('(429:')) return new ApiError({ kind: 'rate_limited', status, code: 'voice_quota' });
  if (status === 503 || (status === 502 && /\((?:401|403):/.test(detail))) return new ApiError({ kind: 'server', status, code: 'voice_sign_in' });
  return errorFrom(status, text);
}

const badResponse = (status) => new ApiError({ kind: 'server', status, code: 'bad_response' });

function withQuery(path, query) {
  const params = new URLSearchParams();
  for (const [key, value] of Object.entries(query)) {
    if (value !== null && value !== undefined) params.set(key, String(value));
  }
  const text = params.toString();
  return text ? `${path}?${text}` : path;
}

/** `openStream`은 이벤트 스트림만 여는 fetch다. 브라우저에서는 xhr.js의 것을 쓴다(이유는 그 파일에). */
export function createApi({ fetch, openStream = fetch, base, timeoutMs = TIMING.requestMs }) {
  /**
   * 요청 하나를 보내고 `read(response)`가 끝날 때까지 시간을 잰다.
   * signal은 read가 끝난 뒤에도 이어져, 넘겨준 스트림을 끊을 수 있다.
   */
  async function request(path, {
    method = 'GET', body, accept = 'application/json', redirect = 'follow', mode, signal, send = fetch, waitMs = timeoutMs, control = null,
  } = {}, read) {
    const controller = new AbortController();
    const cancel = () => controller.abort();
    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; controller.abort(); }, waitMs);
    if (signal?.aborted) cancel();
    else signal?.addEventListener('abort', cancel, { once: true });

    const headers = { Accept: accept };
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    if (control) headers['X-Hejo-Control'] = control;
    try {
      const response = await send(base + path, {
        method, headers, redirect, mode,
        body: body === undefined ? undefined : JSON.stringify(body),
        credentials: 'same-origin', cache: 'no-store', signal: controller.signal,
      });
      return await read(response);
    } catch (error) {
      signal?.removeEventListener('abort', cancel);
      if (signal?.aborted) {
        throw error?.name === 'AbortError' ? error : new DOMException('취소됨', 'AbortError');
      }
      if (error instanceof ApiError) {
        controller.abort(); // 읽지 않은 본문의 연결을 놓는다.
        throw error;
      }
      throw new ApiError({ kind: 'network', code: timedOut ? 'timeout' : 'connection_failed' });
    } finally {
      clearTimeout(timer);
    }
  }

  async function readJson(response) {
    const text = await response.text();
    if (!response.ok) throw errorFrom(response.status, text);
    const value = parseJson(text);
    if (!isObject(value)) throw badResponse(response.status);
    return value;
  }

  const json = (path, options) => request(path, options, readJson);
  const plugin = (path, options) => json(PLUGIN_API + path, options);
  const seg = encodeURIComponent;
  const agentPath = (topicId, profile, name) => `/topics/${seg(topicId)}/agents/${seg(profile)}/${name}`;
  const securePath = (id, name = '') => `/secure-inputs/${seg(id)}${name}`;

  /** 음성 요청은 프로필이 빠지면 Hermes가 다른 프로필의 설정을 읽는다. 빈 채로는 보내지 않는다. */
  function voicePath(name, profile) {
    if (!profile) throw new ApiError({ kind: 'invalid', code: 'voice_profile_missing' });
    return withQuery(`/api/audio/voice-live/${name}`, { profile });
  }

  return {
    status: () => json('/api/status'),
    providers: () => json('/api/auth/providers'),
    me: (signal) => json('/api/auth/me', { signal }),

    async login({ provider, username, password }) {
      try {
        return await json('/auth/password-login', { method: 'POST', body: { provider, username, password, next: '/' } });
      } catch (error) {
        // 여기의 401은 세션 만료가 아니라 틀린 비밀번호다.
        if (error instanceof ApiError && error.status === 401) {
          throw new ApiError({ kind: 'invalid', status: 401, code: 'invalid_credentials' });
        }
        throw error;
      }
    },

    // 성공 응답은 로그인 화면으로 가는 302다. 따라가지 않으면 브라우저는 opaqueredirect(상태 0)로 준다.
    logout: () => request('/auth/logout', { method: 'POST', redirect: 'manual' }, async (response) => {
      if (response.type === 'opaqueredirect' || (response.status >= 200 && response.status < 400)) return;
      throw errorFrom(response.status, await response.text());
    }),

    async projects() {
      const found = new Map();
      const visited = new Set();
      let after = null;
      do {
        visited.add(after);
        const result = await plugin(withQuery('/projects', { limit: LIMITS.projects, after }));
        if (!Array.isArray(result.items)) throw badResponse(200);
        for (const item of result.items) if (!found.has(item.id)) found.set(item.id, item);
        after = result.page?.after ?? null;
      } while (after !== null && !visited.has(after));
      return [...found.values()];
    },
    project: (id) => plugin(`/projects/${seg(id)}`),
    head: () => plugin('/head'),
    macPreview: (body, signal) => request(PLUGIN_API + '/head/mac-preview', {
      method: 'POST', body, signal, redirect: 'error', mode: 'same-origin',
      waitMs: body.action === 'read' ? 2000 : timeoutMs,
    }, async (response) => {
      // 민감한 응답은 오류 본문도 앱으로 올리지 않는다.
      const { status, headers } = response;
      if (!response.ok) throw new ApiError({ kind: kindOf(status, null, {}), status });
      if (status !== 200 || !/(?:^|,)\s*no-store\s*(?:,|$)/i.test(headers.get('Cache-Control') || '')) throw badResponse(status);
      return readJson(response);
    }),

    topics: (projectId, { before, after, limit = LIMITS.topics } = {}) =>
      plugin(withQuery(`/projects/${seg(projectId)}/topics`, { limit, before, after })),
    /** 모든 프로젝트(또는 그 프로젝트)의 주제를 마지막 글의 최근순으로. 빈 `q`는 싣지 않는다. @returns {Promise<{items: object[], truncated: boolean}>} */
    recentTopics: ({ projectId, q, limit, priority } = {}) => plugin(withQuery('/recent-topics', { limit, project_id: projectId, q: q || null, priority })),
    /** 새 글이 있는 주제와 마지막 새 글의 순번. @returns {Promise<{items: {topic_id: string, project_id: string, seq: number}[]}>} */
    unreadTopics: () => plugin('/unread-topics'),
    /** 그 순번까지 읽었다고 적는다. 서버의 읽은 자리는 앞으로만 간다. */
    markRead: (topicId, seq) => plugin(`/topics/${seg(topicId)}/read`, { method: 'POST', body: { seq } }),
    topic: (id) => plugin(`/topics/${seg(id)}`),
    messages: (topicId, { before, after, limit = LIMITS.messages, includeQueue = false } = {}) =>
      plugin(withQuery(`/topics/${seg(topicId)}/messages`, { limit, before, after, include_queue: includeQueue && before == null && after == null ? 1 : undefined })),
    pending: () => plugin('/pending'),
    artifact: (id, version) => plugin(`/artifacts/${seg(id)}/versions/${seg(version)}`),
    /** 파일 사본. 서버가 말한 mime은 쓰지 않는다. @returns {Promise<{name: string, bytes: Uint8Array}>} */
    async artifactFile(id, version) {
      const file = await plugin(`/artifacts/${seg(id)}/versions/${seg(version)}/file`, { waitMs: TIMING.fileMs });
      try {
        const raw = atob(file.data_base64);
        const bytes = new Uint8Array(raw.length);
        for (let i = 0; i < raw.length; i += 1) bytes[i] = raw.charCodeAt(i);
        return { name: String(file.name), bytes };
      } catch {
        throw badResponse(200);
      }
    },

    /** `attachments`는 첨부 id 배열. 빈 칸은 싣지 않는다. */
    send(topicId, { text, to, clientMessageId, attachments, mode, voice, customerCardId }) {
      const body = { text, client_message_id: clientMessageId };
      if (to?.length) body.to = to; // 없으면 서버가 받는 직원을 정한다.
      if (attachments?.length) body.attachments = attachments;
      if (mode) body.mode = mode;
      if (voice) body.voice = voice;
      if (customerCardId != null) body.customer_card_id = customerCardId;
      return plugin(`/topics/${seg(topicId)}/messages`, { method: 'POST', body });
    },
    respond: (pendingId, body) => plugin(`/pending/${seg(pendingId)}/respond`, { method: 'POST', body }),
    /** `profiles`가 없으면 그 주제의 진행 중인 답 전부. */
    interrupt: (topicId, profiles) => plugin(`/topics/${seg(topicId)}/interrupt`, { method: 'POST', body: profiles ? { profiles } : {} }),
    retryDelivery: (id) => plugin(`/deliveries/${seg(id)}/retry`, { method: 'POST', body: {} }),
    rate: (messageId, rating) => plugin(`/messages/${seg(messageId)}/rating`, { method: 'PUT', body: { rating } }),

    createTopic: (projectId, body) => plugin(`/projects/${seg(projectId)}/topics`, { method: 'POST', body }),
    startTopic: (projectId, body) => plugin(`/projects/${seg(projectId)}/topics/start`, { method: 'POST', body, waitMs: TIMING.uploadMs }),
    renameTopic: (id, title) => plugin(`/topics/${seg(id)}`, { method: 'PATCH', body: { title } }),
    pinTopic: (id, pinned) => plugin(`/topics/${seg(id)}/pin`, { method: 'PUT', body: { pinned } }),
    topicGroups: (projectId) => plugin(`/projects/${seg(projectId)}/topic-groups`),
    /** `body`는 {revision, op, …}(계약 6절 **주제 묶음**). */
    changeTopicGroups: (projectId, body) => plugin(`/projects/${seg(projectId)}/topic-groups`, { method: 'POST', body }),
    classifyTopics: (projectId, body) => plugin(`/projects/${seg(projectId)}/topic-groups/classify`, { method: 'POST', body }),
    archiveTopic: (id) => plugin(`/topics/${seg(id)}/archive`, { method: 'POST', body: {} }),
    deleteTopic: (id) => plugin(`/topics/${seg(id)}`, { method: 'DELETE' }),
    uploadAttachment: (topicId, body) => plugin(`/topics/${seg(topicId)}/attachments`, { method: 'POST', body, waitMs: TIMING.uploadMs }),
    attachment: (topicId, id) => plugin(`/topics/${seg(topicId)}/attachments/${seg(id)}`, { waitMs: TIMING.fileMs }),

    agents: () => plugin('/agents'),
    agentConfig: (profile) => plugin(`/agents/${seg(profile)}/config`),
    /** 사진 바이트. `_version`은 부르는 쪽의 캐시 열쇠이며 보내지 않는다. @returns {Promise<Blob>} */
    avatar: (profile, _version) => request(`${PLUGIN_API}/agents/${seg(profile)}/avatar`, { accept: 'image/png' }, async (response) => {
      if (!response.ok) throw errorFrom(response.status, await response.text());
      return response.blob();
    }),
    agentSettings: (topicId, profile) => plugin(agentPath(topicId, profile, 'settings')),
    putAgentSettings: (topicId, profile, body) => plugin(agentPath(topicId, profile, 'settings'), { method: 'PUT', body }),
    context: (topicId, profile) => plugin(agentPath(topicId, profile, 'context')),
    compress: (topicId, profile) => plugin(agentPath(topicId, profile, 'compress'), { method: 'POST', body: {}, waitMs: TIMING.compressMs }),
    models: (profile) => plugin(withQuery('/models', { agent: profile })),
    headSkills: () => plugin('/head/skills'),

    /** 설정 확인 카드에 답한다. `device_id`는 싣지 않는다. 그래서 맥 앱 전용 줄은 서버가 적용하지 않는다(계약 6절). */
    answerSettingCard: (id, body) => plugin(`/head/setting-cards/${seg(id)}`, { method: 'POST', body, waitMs: TIMING.settingMs }),
    undoSetting: (id) => plugin(`/head/setting-changes/${seg(id)}`, { method: 'POST', body: { action: 'undo' }, waitMs: TIMING.settingMs }),
    /** `action`은 'send'나 'deny'다. 실제 문자가 나가므로 결과를 몰라도 다시 보내지 않는다. */
    answerSmsCard: (id, action) => plugin(`/head/sms-cards/${seg(id)}`, { method: 'POST', body: { action }, waitMs: TIMING.smsMs }),
    answerChoiceCard: (topicId, id, optionId) => plugin(`/topics/${seg(topicId)}/choice-cards/${seg(id)}/respond`, { method: 'POST', body: { option_id: optionId } }),

    /** 서명에 쓸 한 번짜리 번호와 등록된 기기. 번호는 60초 뒤 무효다. */
    devHub: (body, signal) => plugin("/studio/jobs", { method: "POST", body, signal, redirect: "error", mode: "same-origin" }),
    studioConsent: () => plugin('/studio/consent', { method: 'POST', body: {} }),
    /** 서명한 푸시를 실행한다. 실제로 푸시되므로 결과를 몰라도 다시 보내지 않는다. */
    approvePush: (body) => plugin('/studio/approvals', { method: 'POST', body, waitMs: TIMING.approvalMs }),

    secureInputs: (topicId) => plugin(`/topics/${seg(topicId)}/secure-inputs`),
    /** 화면 조작 카드의 완료에는 그 카드의 `control`이 있어야 한다. */
    submitSecure: (id, body, control = null) => plugin(securePath(id), { method: 'POST', body, control }),
    cancelSecure: (id) => plugin(securePath(id, '/cancel'), { method: 'POST', body: {} }),
    securePicture: (id) => plugin(securePath(id, '/picture')),
    secureScreen: (id, control) => plugin(securePath(id, '/screen'), { control }),
    secureScreenInput: (id, control, body) => plugin(securePath(id, '/screen'), { method: 'POST', body, control }),

    headVoice: () => plugin('/head/voice'),
    enableHeadVoice: () => plugin('/head/voice', { method: 'PUT', body: {} }),
    voiceStatus: async (profile) => json(voicePath('status', profile)),
    voiceSession: async (profile, body) => request(voicePath('session', profile), { method: 'POST', body, waitMs: TIMING.voiceMs }, async (response) => {
      const text = await response.text();
      if (!response.ok) throw voiceErrorFrom(response.status, text);
      const value = parseJson(text);
      if (!isObject(value)) throw badResponse(response.status);
      return value;
    }),

    pushKey: () => plugin('/push'),
    putPush: (body) => plugin('/push/subscription', { method: 'PUT', body }),
    deletePush: (body) => plugin('/push/subscription', { method: 'DELETE', body }),
    pushPresence: (body) => plugin('/push/presence', { method: 'POST', body }),
    pushTest: (body) => plugin('/push/test', { method: 'POST', body }),

    /** 헤더가 올 때까지만 시간을 잰다. 그 뒤의 침묵은 events.js가 판단하고 signal로 끊는다. */
    openEvents: ({ since, signal } = {}) =>
      request(withQuery(`${PLUGIN_API}/events`, { since }), { accept: 'text/event-stream', signal, send: openStream }, async (response) => {
        if (!response.ok) throw errorFrom(response.status, await response.text());
        const type = response.headers.get('Content-Type') || '';
        if (!type.toLowerCase().startsWith('text/event-stream')) throw badResponse(response.status);
        return response;
      }),
  };
}
