import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { test } from 'node:test';
import { ApiError, createApi, originBase } from '../../dashboard/webapp/js/api.js';

const BASE = 'https://example.com/hermes';
const example = (name) => JSON.parse(readFileSync(new URL(`../../../docs/api-examples/${name}.json`, import.meta.url), 'utf8'));
const reply = (status, body) => new Response(typeof body === 'string' ? body : JSON.stringify(body), { status });

/** 정해 둔 응답을 차례로 주고 요청을 기록한다. */
function fakeApi(...replies) {
  const calls = [];
  const fetch = async (url, init) => {
    calls.push({ url, ...init, json: init.body === undefined ? undefined : JSON.parse(init.body) });
    const next = replies.shift();
    if (next instanceof Error) throw next;
    return next;
  };
  return { api: createApi({ fetch, base: BASE }), calls };
}

async function caught(promise) {
  try {
    await promise;
  } catch (error) {
    return error;
  }
  return assert.fail('오류가 나야 한다');
}

async function failure(promise) {
  const error = await caught(promise);
  assert.ok(error instanceof ApiError, String(error));
  return { kind: error.kind, status: error.status, code: error.code };
}

/** 실제 소켓으로 확인한다. handler가 응답을 끝내지 않아도 시험 뒤 연결을 닫는다. */
async function serve(t, handler, timeoutMs) {
  const server = createServer(handler);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  return createApi({ fetch: globalThis.fetch, base: `http://127.0.0.1:${server.address().port}`, timeoutMs });
}

test('originBase는 출처와 프록시 하위 경로를 돌려준다', () => {
  assert.equal(originBase('https://example.com/dashboard-plugins/hejo_app/webapp/js/api.js'), 'https://example.com');
  assert.equal(originBase('https://example.com/a/b/dashboard-plugins/hejo_app/webapp/js/main.js?v=1'), 'https://example.com/a/b');
  assert.equal(originBase('http://127.0.0.1:8080/js/api.js'), 'http://127.0.0.1:8080');
});

test('각 호출의 방법과 주소', async () => {
  const P = `${BASE}/api/plugins/hejo_app`;
  const cases = [
    [(api) => api.status(), 'GET', `${BASE}/api/status`],
    [(api) => api.providers(), 'GET', `${BASE}/api/auth/providers`],
    [(api) => api.me(), 'GET', `${BASE}/api/auth/me`],
    [(api) => api.project('a/b?c'), 'GET', `${P}/projects/a%2Fb%3Fc`],
    [(api) => api.head(), 'GET', `${P}/head`],
    [(api) => api.topics('p 1', { after: 'c+/=' }), 'GET', `${P}/projects/p%201/topics?limit=30&after=c%2B%2F%3D`],
    [(api) => api.topic('t#1'), 'GET', `${P}/topics/t%231`],
    [(api) => api.messages('t/1', { before: 'c1', limit: 5 }), 'GET', `${P}/topics/t%2F1/messages?limit=5&before=c1`],
    [(api) => api.pending(), 'GET', `${P}/pending`],
    [(api) => api.respond('p/1', { choice: 'deny' }), 'POST', `${P}/pending/p%2F1/respond`],
    [(api) => api.artifact('a/1', 2), 'GET', `${P}/artifacts/a%2F1/versions/2`],
  ];
  for (const [call, method, url] of cases) {
    const { api, calls } = fakeApi(reply(200, { ok: true }));
    assert.deepEqual(await call(api), { ok: true });
    assert.equal(calls.length, 1);
    assert.equal(calls[0].method, method);
    assert.equal(calls[0].url, url);
    assert.equal(calls[0].credentials, 'same-origin');
    assert.equal(calls[0].cache, 'no-store');
  }
});

test('메시지 전송과 대기 응답의 본문', async () => {
  const sent = example('plugin/messages-send-ok').response;
  const { api, calls } = fakeApi(reply(201, sent), reply(201, sent), reply(200, {}));
  assert.deepEqual(await api.send('t1', { text: '안녕', to: ['atlas'], clientMessageId: 'c1' }), sent);
  await api.send('t1', { text: '안녕', to: [], clientMessageId: 'c2' });
  await api.respond('pnd1', { answers: { q1: null } });
  assert.deepEqual(calls.map((call) => call.json), [
    { text: '안녕', to: ['atlas'], client_message_id: 'c1' },
    { text: '안녕', client_message_id: 'c2' },
    { answers: { q1: null } },
  ]);
  assert.equal(calls[0].headers['Content-Type'], 'application/json');
});

test('결과물 한 판과 파일 사본은 계약 예시 그대로 읽는다', async () => {
  const file = example('plugin/artifacts-file-ok');
  const missing = example('plugin/artifacts-version-not-found');
  const { api, calls } = fakeApi(reply(200, file.response), reply(missing.status, missing.response), reply(200, { name: 'a', data_base64: '한글' }), reply(200, {}));
  const { name, bytes } = await api.artifactFile('art_example_3', 1);
  assert.deepEqual([name, new TextDecoder().decode(bytes), bytes.length], ['report.csv', 'name,value\r\na,1\r\nb,2\r\n', file.response.size]);
  assert.equal(new URL(calls[0].url).pathname, `${new URL(BASE).pathname}${file.path}`);
  assert.deepEqual(await failure(api.artifact('art_example_1', 9)), { kind: 'not_found', status: 404, code: 'artifact_version_not_found' });
  for (let i = 0; i < 2; i += 1) assert.equal((await failure(api.artifactFile('a', 1))).code, 'bad_response');
});

test('projects는 모든 페이지를 모으고 같은 id는 한 번만 준다', async () => {
  const { api, calls } = fakeApi(
    reply(200, { items: [{ id: 'a' }, { id: 'b' }], page: { after: 'c1' } }),
    reply(200, { items: [{ id: 'b' }, { id: 'c' }], page: { after: null } }),
  );
  assert.deepEqual((await api.projects()).map((item) => item.id), ['a', 'b', 'c']);
  assert.deepEqual(calls.map((call) => new URL(call.url).search), ['?limit=50', '?limit=50&after=c1']);
});

test('projects는 이미 쓴 커서가 다시 오면 멈춘다', async () => {
  const page = (id, after) => reply(200, { items: [{ id }], page: { after } });
  const { api, calls } = fakeApi(page('a', 'c1'), page('b', 'c2'), page('c', 'c1'), page('d', null));
  assert.deepEqual((await api.projects()).map((item) => item.id), ['a', 'b', 'c']);
  assert.equal(calls.length, 3);
});

test('계약 예시의 오류를 분류한다', async () => {
  const cases = [
    ['hermes/auth-me-gated-401', 'unauthorized', 'unauthenticated'],
    ['hermes/gated-session-expired-401', 'unauthorized', 'session_expired'],
    ['hermes/forbidden-403', 'forbidden', null],
    ['hermes/plugin-not-enabled-404', 'plugin_off', null],
    ['plugin/topics-get-not-found', 'not_found', 'topic_not_found'],
    ['plugin/projects-list-cursor-expired', 'expired', 'cursor_expired'],
    ['plugin/topics-list-invalid-cursor', 'expired', 'invalid_cursor'],
    ['plugin/pending-respond-already-resolved', 'conflict', 'already_resolved'],
    ['plugin/messages-send-invalid', 'invalid', 'invalid_request'],
  ];
  for (const [name, kind, code] of cases) {
    const { status, response } = example(name);
    const { api } = fakeApi(reply(status, response));
    assert.deepEqual(await failure(api.pending()), { kind, status, code }, name);
  }
});

test('예시에 없는 상태의 분류', async () => {
  const cases = [
    [422, { detail: [] }, 'invalid'],
    [429, { detail: 'Too many' }, 'rate_limited'],
    [404, { detail: 'Not Found' }, 'not_found'],
    [503, { detail: 'down' }, 'server'],
    [502, '<html>Bad Gateway</html>', 'server'],
  ];
  for (const [status, body, kind] of cases) {
    const { api } = fakeApi(reply(status, body));
    assert.deepEqual(await failure(api.head()), { kind, status, code: null });
  }
});

test('details는 전하고 서버의 글은 message에 넣지 않는다', async () => {
  const { api } = fakeApi(reply(400, { error: { code: 'invalid_request', message: '비밀 글', details: { field: 'to' } } }));
  const error = await caught(api.pending());
  assert.deepEqual(error.details, { field: 'to' });
  assert.ok(!error.message.includes('비밀 글'));
});

test('JSON 객체가 아닌 2xx는 bad_response다', async () => {
  for (const body of ['<!doctype html><title>Login</title>', '', 'null', '[]']) {
    const { api } = fakeApi(reply(200, body));
    assert.deepEqual(await failure(api.me()), { kind: 'server', status: 200, code: 'bad_response' });
  }
  const { api } = fakeApi(reply(200, {}));
  assert.deepEqual(await failure(api.projects()), { kind: 'server', status: 200, code: 'bad_response' });
});

test('login은 본문을 보내고 401을 틀린 비밀번호로 본다', async () => {
  const account = { provider: 'basic', username: 'user@example.com', password: 'pw-example' };
  const { api, calls } = fakeApi(reply(200, { ok: true, next: '/' }), reply(401, { detail: 'Invalid credentials' }), reply(429, { detail: 'x' }));
  await api.login(account);
  assert.equal(calls[0].method, 'POST');
  assert.equal(calls[0].url, `${BASE}/auth/password-login`);
  assert.deepEqual(calls[0].json, { provider: 'basic', username: 'user@example.com', password: 'pw-example', next: '/' });
  const error = await caught(api.login(account));
  assert.deepEqual([error.kind, error.status, error.code], ['invalid', 401, 'invalid_credentials']);
  assert.ok(!`${error.stack}${JSON.stringify(error)}`.includes('pw-example'));
  assert.equal((await failure(api.login(account))).kind, 'rate_limited');
});

test('logout은 opaqueredirect를 성공으로, 거절과 무응답은 오류로 본다', async () => {
  const opaque = { type: 'opaqueredirect', status: 0, ok: false, text: () => assert.fail('본문을 읽지 않는다') };
  const { api, calls } = fakeApi(opaque, reply(403, { detail: 'Forbidden' }), reply(500, 'x'), new TypeError('fetch failed'));
  await api.logout();
  assert.equal(calls[0].method, 'POST');
  assert.equal(calls[0].url, `${BASE}/auth/logout`);
  assert.equal(calls[0].redirect, 'manual');
  assert.equal((await failure(api.logout())).kind, 'forbidden');
  assert.equal((await failure(api.logout())).kind, 'server');
  assert.equal((await failure(api.logout())).kind, 'network');
});

test('logout은 302를 따라가지 않는다', async (t) => {
  const paths = [];
  const api = await serve(t, (request, response) => {
    paths.push(request.url);
    response.writeHead(302, { Location: '/login' }).end();
  });
  await api.logout();
  assert.deepEqual(paths, ['/auth/logout']);
});

test('연결 실패는 network다', async () => {
  const { api } = fakeApi(new TypeError('fetch failed'));
  assert.deepEqual(await failure(api.status()), { kind: 'network', status: 0, code: 'connection_failed' });
});

test('헤더가 온 뒤 본문이 멈춰도 시간 초과가 난다', { timeout: 5000 }, async (t) => {
  const api = await serve(t, (_request, response) => { response.writeHead(200); response.write('{"items":'); }, 100);
  assert.deepEqual(await failure(api.pending()), { kind: 'network', status: 0, code: 'timeout' });
});

test('openEvents는 since를 보내고, 연결 뒤에는 시간 제한 없이 signal로만 끊긴다', { timeout: 5000 }, async (t) => {
  let seen;
  const api = await serve(t, (request, response) => {
    seen = { url: request.url, accept: request.headers.accept };
    response.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8' });
    response.flushHeaders();
    setTimeout(() => response.write('retry: 3000\n\n'), 400);
  }, 150);
  const controller = new AbortController();
  const response = await api.openEvents({ since: 'ab12-7', signal: controller.signal });
  assert.deepEqual(seen, { url: '/api/plugins/hejo_app/events?since=ab12-7', accept: 'text/event-stream' });
  const reader = response.body.getReader();
  assert.equal(new TextDecoder().decode((await reader.read()).value), 'retry: 3000\n\n');
  controller.abort();
  assert.equal((await caught(reader.read())).name, 'AbortError');
});

test('openEvents의 연결 지연은 network, 사용자 취소는 AbortError다', { timeout: 5000 }, async (t) => {
  const slow = await serve(t, () => {}, 100);
  assert.deepEqual(await failure(slow.openEvents({})), { kind: 'network', status: 0, code: 'timeout' });

  const patient = await serve(t, () => {}, 4000);
  const controller = new AbortController();
  setTimeout(() => controller.abort(), 50);
  const during = await caught(patient.openEvents({ signal: controller.signal }));
  assert.equal(during.name, 'AbortError');
  const before = await caught(patient.openEvents({ signal: controller.signal }));
  assert.equal(before.name, 'AbortError');
});

test('openEvents의 오류 상태와 HTML 응답', async () => {
  const expired = example('plugin/events-since-expired');
  const invalid = example('plugin/events-since-invalid');
  const { api, calls } = fakeApi(reply(expired.status, expired.response), reply(invalid.status, invalid.response),
    reply(401, { error: 'session_expired' }), reply(200, '<html></html>'));
  assert.deepEqual(await failure(api.openEvents({ since: 'x' })), { kind: 'expired', status: 410, code: 'cursor_expired' });
  assert.deepEqual(await failure(api.openEvents({ since: 'x' })), { kind: 'expired', status: 400, code: 'invalid_cursor' });
  assert.equal((await failure(api.openEvents({}))).kind, 'unauthorized');
  assert.equal((await failure(api.openEvents({}))).code, 'bad_response');
  assert.equal(calls[2].url, `${BASE}/api/plugins/hejo_app/events`);
});
