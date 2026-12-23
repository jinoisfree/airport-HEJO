// Hermes와 HEJO 플러그인 호출, 오류 분류. 경로와 오류 모양의 원본은 docs/api-contract.md다.
import { LIMITS, PLUGIN_ID, TIMING } from './contract.js';

const ASSET_PREFIX = '/dashboard-plugins/';
const PLUGIN_API = `/api/plugins/${PLUGIN_ID}`;

/** 화면은 kind와 code만 쓴다. message에는 서버의 글이나 요청 내용을 넣지 않는다. */
export class ApiError extends Error {
  /** @param {{kind: import('./contract.js').ErrorKind, status?: number, code?: string|null, details?: object|null}} info */
  constructor({ kind, status = 0, code = null, details = null }) {
    super(code ? `${kind} (${code})` : kind);
    this.name = 'ApiError';
    this.kind = kind;
    this.status = status;
    this.code = code;
    this.details = details;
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
  return new ApiError({ kind: kindOf(status, code, body), status, code, details });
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
    method = 'GET', body, accept = 'application/json', redirect = 'follow', signal, send = fetch, waitMs = timeoutMs,
  } = {}, read) {
    const controller = new AbortController();
    const cancel = () => controller.abort();
    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; controller.abort(); }, waitMs);
    if (signal?.aborted) cancel();
    else signal?.addEventListener('abort', cancel, { once: true });

    const headers = { Accept: accept };
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    try {
      const response = await send(base + path, {
        method, headers, redirect,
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

  return {
    status: () => json('/api/status'),
    providers: () => json('/api/auth/providers'),
    me: () => json('/api/auth/me'),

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

    topics: (projectId, { before, after, limit = LIMITS.topics } = {}) =>
      plugin(withQuery(`/projects/${seg(projectId)}/topics`, { limit, before, after })),
    topic: (id) => plugin(`/topics/${seg(id)}`),
    messages: (topicId, { before, after, limit = LIMITS.messages } = {}) =>
      plugin(withQuery(`/topics/${seg(topicId)}/messages`, { limit, before, after })),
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

    send(topicId, { text, to, clientMessageId }) {
      const body = { text, client_message_id: clientMessageId };
      if (to?.length) body.to = to; // 없으면 서버가 받는 직원을 정한다.
      return plugin(`/topics/${seg(topicId)}/messages`, { method: 'POST', body });
    },
    respond: (pendingId, body) => plugin(`/pending/${seg(pendingId)}/respond`, { method: 'POST', body }),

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
