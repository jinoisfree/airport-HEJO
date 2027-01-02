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

test('서버 맥 미니 모니터는 로그인한 같은 출처에 쿼리 없는 단건 요청만 보낸다', async () => {
  for (const name of ['get', 'set', 'idle', 'shield']) {
    const item = example('plugin/mac-preview-' + name);
    const { api, calls } = fakeApi(new Response(JSON.stringify(item.response), { headers: item.response_headers }));
    assert.deepEqual(await api.macPreview(item.request.body), item.response);
    const [call] = calls;
    assert.equal(calls.length, 1);
    assert.equal(call.url, BASE + '/api/plugins/hejo_app/head/mac-preview');
    assert.equal(call.method, 'POST');
    assert.equal(call.mode, 'same-origin');
    assert.equal(call.credentials, 'same-origin');
    assert.equal(call.cache, 'no-store');
    assert.equal(call.redirect, 'error');
    assert.equal(call.headers['Content-Type'], 'application/json');
    assert.deepEqual(call.json, item.request.body);
  }
});

test('미니 모니터는 저장 금지 응답만 받고 만료와 취소를 구별한다', async () => {
  const { api } = fakeApi(reply(200, { enabled: true }), reply(401, {}));
  assert.equal((await failure(api.macPreview({ action: 'get' }))).code, 'bad_response');
  assert.equal((await failure(api.macPreview({ action: 'get' }))).kind, 'unauthorized');
  const controller = new AbortController();
  const pending = createApi({
    base: BASE, fetch: (_, { signal }) => new Promise((_, reject) => signal.addEventListener('abort', () => reject(signal.reason))),
  }).macPreview({ action: 'read', topic_id: 't', delivery_id: 'd' }, controller.signal);
  controller.abort();
  await assert.rejects(pending, { name: 'AbortError' });
});

test('미니 모니터는 두 초 동안 응답이 없으면 읽기를 취소하고 시간 초과로 알린다', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  let active;
  const api = createApi({
    base: BASE, fetch: (_, { signal }) => new Promise((_, reject) => {
      active = signal;
      signal.addEventListener('abort', () => reject(signal.reason));
    }),
  });
  const reading = failure(api.macPreview({ action: 'read', topic_id: 't', delivery_id: 'd' }));
  t.mock.timers.tick(1999);
  assert.equal(active.aborted, false);
  t.mock.timers.tick(1);
  assert.equal(active.aborted, true);
  assert.deepEqual(await reading, { kind: 'network', status: 0, code: 'timeout' });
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
    [(api) => api.recentTopics(), 'GET', `${P}/recent-topics`],
    [(api) => api.recentTopics({ projectId: null, q: '', limit: 30 }), 'GET', `${P}/recent-topics?limit=30`],
    [(api) => api.recentTopics({ projectId: 'p/1', priority: true, limit: 100 }), 'GET', `${P}/recent-topics?limit=100&project_id=p%2F1&priority=true`],
    [(api) => api.recentTopics({ projectId: 'p/1', q: '50% 할인&', limit: 100 }), 'GET', `${P}/recent-topics?limit=100&project_id=p%2F1&q=50%25+%ED%95%A0%EC%9D%B8%26`],
    [(api) => api.unreadTopics(), 'GET', `${P}/unread-topics`],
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

test('압축은 12분, 그 밖의 읽기는 20초를 기다린다', async (t) => {
  const waits = [];
  t.mock.method(globalThis, 'setTimeout', (_fn, ms) => { waits.push(ms); });
  const { api } = fakeApi(reply(200, {}), reply(200, {}));
  await api.compress('t', 'a');
  await api.context('t', 'a');
  assert.deepEqual(waits, [720000, 20000]);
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

const PLUGIN = `${BASE}/api/plugins/hejo_app`;

test('새 화면이 쓰는 요청의 방법, 주소, 본문', async () => {
  const body = { any: 1 };
  const cases = [
    [(api) => api.renameTopic('t/1', '제목'), 'PATCH', '/topics/t%2F1', { title: '제목' }],
    [(api) => api.pinTopic('t/1', true), 'PUT', '/topics/t%2F1/pin', { pinned: true }],
    [(api) => api.pinTopic('t/1', false), 'PUT', '/topics/t%2F1/pin', { pinned: false }],
    [(api) => api.markRead('t/1', 7), 'POST', '/topics/t%2F1/read', { seq: 7 }],
    [(api) => api.archiveTopic('t'), 'POST', '/topics/t/archive', {}],
    [(api) => api.deleteTopic('t'), 'DELETE', '/topics/t', undefined],
    [(api) => api.interrupt('t'), 'POST', '/topics/t/interrupt', {}],
    [(api) => api.interrupt('t', ['head']), 'POST', '/topics/t/interrupt', { profiles: ['head'] }],
    [(api) => api.retryDelivery('d'), 'POST', '/deliveries/d/retry', {}],
    [(api) => api.rate('m', 'good'), 'PUT', '/messages/m/rating', { rating: 'good' }],
    [(api) => api.rate('m', null), 'PUT', '/messages/m/rating', { rating: null }],
    [(api) => api.createTopic('p', body), 'POST', '/projects/p/topics', body],
    [(api) => api.startTopic('p', body), 'POST', '/projects/p/topics/start', body],
    [(api) => api.uploadAttachment('t', body), 'POST', '/topics/t/attachments', body],
    [(api) => api.attachment('t', 'a'), 'GET', '/topics/t/attachments/a', undefined],
    [(api) => api.agents(), 'GET', '/agents', undefined],
    [(api) => api.agentConfig('a b'), 'GET', '/agents/a%20b/config', undefined],
    [(api) => api.agentSettings('t', 'a'), 'GET', '/topics/t/agents/a/settings', undefined],
    [(api) => api.putAgentSettings('t', 'a', body), 'PUT', '/topics/t/agents/a/settings', body],
    [(api) => api.context('t', 'a'), 'GET', '/topics/t/agents/a/context', undefined],
    [(api) => api.compress('t', 'a'), 'POST', '/topics/t/agents/a/compress', {}],
    [(api) => api.models('a b'), 'GET', '/models?agent=a+b', undefined],
    [(api) => api.headSkills(), 'GET', '/head/skills', undefined],
    [(api) => api.answerSettingCard('c/1', body), 'POST', '/head/setting-cards/c%2F1', body],
    [(api) => api.undoSetting('s/1'), 'POST', '/head/setting-changes/s%2F1', { action: 'undo' }],
    [(api) => api.answerSmsCard('c/1', 'send'), 'POST', '/head/sms-cards/c%2F1', { action: 'send' }],
    [(api) => api.studioConsent(), 'POST', '/studio/consent', {}],
    [(api) => api.approvePush(body), 'POST', '/studio/approvals', body],
    [(api) => api.secureInputs('t'), 'GET', '/topics/t/secure-inputs', undefined],
    [(api) => api.cancelSecure('s'), 'POST', '/secure-inputs/s/cancel', {}],
    [(api) => api.securePicture('s'), 'GET', '/secure-inputs/s/picture', undefined],
    [(api) => api.headVoice(), 'GET', '/head/voice', undefined],
    [(api) => api.enableHeadVoice(), 'PUT', '/head/voice', {}],
    [(api) => api.pushKey(), 'GET', '/push', undefined],
    [(api) => api.putPush(body), 'PUT', '/push/subscription', body],
    [(api) => api.deletePush(body), 'DELETE', '/push/subscription', body],
    [(api) => api.pushPresence(body), 'POST', '/push/presence', body],
    [(api) => api.pushTest(body), 'POST', '/push/test', body],
  ];
  for (const [call, method, path, sent] of cases) {
    const { api, calls } = fakeApi(reply(200, { ok: true }));
    assert.deepEqual(await call(api), { ok: true });
    assert.deepEqual([calls.length, calls[0].method, calls[0].url, calls[0].json], [1, method, PLUGIN + path, sent]);
  }
});

test('보내기의 새 칸은 값이 있을 때만 싣는다', async () => {
  const { api, calls } = fakeApi(reply(200, {}), reply(200, {}), reply(201, {}));
  await api.send('t', { text: '가', to: ['a'], clientMessageId: 'c', attachments: ['att'], mode: 'steer', voice: { call_id: 'v' } });
  await api.send('t', { text: '나', to: [], clientMessageId: 'd', attachments: [] });
  await api.send('t', { text: '승인', clientMessageId: 'card-m1-0', mode: 'queue', customerCardId: 'm1' });
  assert.deepEqual(calls[0].json, { text: '가', client_message_id: 'c', to: ['a'], attachments: ['att'], mode: 'steer', voice: { call_id: 'v' } });
  assert.deepEqual(calls[1].json, { text: '나', client_message_id: 'd' });
  assert.deepEqual([calls[2].method, calls[2].url, calls[2].json], ['POST', PLUGIN + '/topics/t/messages', {
    text: '승인', client_message_id: 'card-m1-0', mode: 'queue', customer_card_id: 'm1',
  }]);
});

test('브라우저 조작의 세 요청은 그 카드의 제어 값을 싣고 다른 제출은 싣지 않는다', async () => {
  const { api, calls } = fakeApi(...Array.from({ length: 4 }, () => reply(200, {})));
  await api.secureScreen('s', 'aa');
  await api.secureScreenInput('s', 'aa', { action: 'tap' });
  await api.submitSecure('s', { action: 'done' }, 'aa');
  await api.submitSecure('s', { value: '1' });
  assert.deepEqual(calls.map((call) => [call.method, call.url.slice(PLUGIN.length), call.headers['X-Hejo-Control']]), [
    ['GET', '/secure-inputs/s/screen', 'aa'], ['POST', '/secure-inputs/s/screen', 'aa'],
    ['POST', '/secure-inputs/s', 'aa'], ['POST', '/secure-inputs/s', undefined],
  ]);
});

test('사진은 바이트로 주고 버전은 보내지 않는다', async () => {
  const { api, calls } = fakeApi(new Response(new Uint8Array([1, 2, 3]), { status: 200 }), reply(404, { error: { code: 'agent_not_found' } }));
  assert.equal((await api.avatar('a b', 'v1')).size, 3);
  assert.equal(calls[0].url, `${PLUGIN}/agents/a%20b/avatar`);
  assert.equal((await failure(api.avatar('x', null))).status, 404);
});

test('계약 오류 본문만 확정된 거절로 알린다', async () => {
  const bodies = [
    [{ error: { code: 'invalid_value', message: 'x' } }, true],
    [{ error: 'session_expired', code: 'x' }, false],
    [{ error: { message: 'x' } }, false],
    [{ detail: 'x' }, false],
    ['<html>', false],
  ];
  for (const [body, contract] of bodies) {
    const { api } = fakeApi(reply(422, body));
    assert.equal((await caught(api.createTopic('p', {}))).contract, contract, JSON.stringify(body));
  }
});

test('음성 요청은 프로필을 붙이고, 비면 보내지 않는다', async () => {
  const { api, calls } = fakeApi(reply(200, { ok: 1 }), reply(200, { sdp: 'x' }));
  await api.voiceStatus('a b');
  await api.voiceSession('a b', { sdp: 'y' });
  assert.deepEqual(calls.map((call) => [call.method, call.url]), [
    ['GET', `${BASE}/api/audio/voice-live/status?profile=a+b`], ['POST', `${BASE}/api/audio/voice-live/session?profile=a+b`],
  ]);
  assert.equal((await failure(api.voiceStatus(''))).code, 'voice_profile_missing');
  assert.equal((await failure(api.voiceSession(null, {}))).code, 'voice_profile_missing');
  assert.equal(calls.length, 2);
});

test('통화 연결의 실패를 이유로 바꾸고 Hermes의 글은 싣지 않는다', async () => {
  const cases = [
    [502, 'Live session failed (429: usage limit)', 'voice_quota'],
    [502, 'Live session failed (401: token)', 'voice_sign_in'],
    [502, 'Live session failed (403: token)', 'voice_sign_in'],
    [503, 'not signed in', 'voice_sign_in'],
    [502, 'Live session failed (500: x)', null],
  ];
  for (const [status, detail, code] of cases) {
    const { api } = fakeApi(reply(status, { detail }));
    const error = await caught(api.voiceSession('a', {}));
    assert.deepEqual([error.status, error.code], [status, code], detail);
    assert.equal(JSON.stringify({ ...error, message: error.message }).includes('Live session'), false);
  }
});
