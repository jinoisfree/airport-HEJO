// 아이폰의 푸시 허용과 말로 한 푸시의 Face ID 확인(계약 1.13절 11번, 6절 기기 서명·말로 한 푸시).
// 글자 모양의 기대값은 공통 표본과 계약 예시에서 온다. 기기는 node의 P-256 열쇠로 진짜 서명하는 대역이고, 받은 서명은 계약의 서버 규칙대로 확인한다.
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, sign, verify } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { ApiError } from '../../dashboard/webapp/js/api.js';
import { LIMITS } from '../../dashboard/webapp/js/contract.js';
import { createOutbox } from '../../dashboard/webapp/js/outbox.js';
import { canonicalJson, consentText, createKey, isPasskeyAddress, pushDigest, registrationValue } from '../../dashboard/webapp/js/passkey.js';
import { createSession } from '../../dashboard/webapp/js/session.js';
import { createSigning } from '../../dashboard/webapp/js/signing.js';
import { createStore } from '../../dashboard/webapp/js/store.js';
import { createUi } from '../../dashboard/webapp/js/ui.js';
import { sheets } from '../../dashboard/webapp/js/views/passkey.js';

const read = (path) => JSON.parse(readFileSync(new URL(path, import.meta.url), 'utf8'));
const example = (name) => read(`../../../docs/api-examples/plugin/${name}.json`);
const SAMPLES = read('../studio/fixtures/approval_digest.json');
const NUMBER = example('studio-consent-post-passkey').response;
const SAID = example('studio-approvals-post-said');
const { sign_request: REQUEST, ...TOPIC } = example('topics-get-push-offer').response;
const [RECORD] = TOPIC.offers;
const { origin: ORIGIN, credential_id: KEY_ID, id: DEVICE } = NUMBER.devices[1];

const sha256 = (data) => createHash('sha256').update(data).digest();
const settle = async () => { for (let i = 0; i < 6; i += 1) await new Promise((resolve) => { setTimeout(resolve); }); };
const refused = (name) => Object.assign(new Error(name), { name });
const p256 = () => generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const spki = (key) => { const der = key.export({ type: 'spki', format: 'der' }); return new Uint8Array(der).buffer; };
/** 공개키의 65바이트 점(x963). 등록 값을 만드는 코드와 다른 길(JWK)로 낸다. */
const pointOf = (key) => { const { x, y } = key.export({ format: 'jwk' }); return Buffer.concat([Buffer.of(4), Buffer.from(x, 'base64url'), Buffer.from(y, 'base64url')]); };

/** passkey를 가진 아이폰의 브라우저. `keys`는 이 기기에 있는 열쇠(열쇠 번호 → 열쇠 짝)다. */
function createPhone({ origin = ORIGIN, keys = new Map([[KEY_ID, p256()]]) } = {}) {
  const { protocol, hostname } = new URL(origin);
  const phone = { keys, created: [], signed: [], copied: [], refuse: null, wait: null };
  phone.window = {
    location: { protocol, hostname, origin },
    navigator: {
      clipboard: { writeText: async (text) => { phone.copied.push(text); } },
      credentials: {
        async create({ publicKey }) {
          phone.created.push(publicKey);
          if (phone.refuse) throw phone.refuse;
          const { publicKey: key, privateKey } = p256();
          const id = Buffer.from(`new_key_${phone.created.length}`).toString('base64url');
          keys.set(id, { publicKey: key, privateKey });
          return { id, response: { getPublicKey: () => spki(key), getPublicKeyAlgorithm: () => -7 } };
        },
        async get({ publicKey }) {
          phone.signed.push(publicKey);
          await phone.wait;
          if (phone.refuse) throw phone.refuse;
          const id = publicKey.allowCredentials.map((item) => Buffer.from(item.id).toString('base64url')).find((item) => keys.has(item));
          const clientData = Buffer.from(JSON.stringify({ type: 'webauthn.get', challenge: Buffer.from(publicKey.challenge).toString('base64url'), origin, crossOrigin: false }));
          const authData = Buffer.concat([sha256(publicKey.rpId), Buffer.of(0b101, 0, 0, 0, 1)]);
          const signature = sign('sha256', Buffer.concat([authData, sha256(clientData)]), keys.get(id).privateKey);
          const bytes = (buffer) => new Uint8Array(buffer).buffer;
          return { id, response: { signature: bytes(signature), authenticatorData: bytes(authData), clientDataJSON: bytes(clientData) } };
        },
      },
    },
  };
  return phone;
}

/** 계약 6절의 서버 확인. `digest`는 서버가 저장한 기록으로 낸 지문이다. */
function accepts(consent, digest, publicKey) {
  const [authData, clientData, signature] = ['authenticator_data', 'client_data', 'signature'].map((key) => Buffer.from(consent[key], 'base64'));
  const said = JSON.parse(clientData);
  const text = ['HEJO-Studio-consent-v1', 'passkey', digest, consent.nonce, consent.expires].join('\n');
  return said.type === 'webauthn.get' && said.challenge === sha256(text).toString('base64url') && said.origin === ORIGIN
    && authData.subarray(0, 32).equals(sha256(new URL(ORIGIN).hostname)) && (authData[32] & 0b101) === 0b101
    && verify('sha256', Buffer.concat([authData, sha256(clientData)]), publicKey, signature);
}

const project = (id) => ({ id, name: id, kind: 'general', lead_profile: null, status: 'DEPARTED', members: [] });
const page = (items) => ({ items, page: { limit: 30, before: null, after: null } });
const OTHER = { ...TOPIC, id: 'topic_other', flight_no: 1, offers: undefined };

/** 로그인해 헤드 주제를 연 웹앱. 상태·세션·보내기·확인 창은 진짜이고 서버와 기기만 대역이다. */
async function openApp({ phone = createPhone(), topic = TOPIC, number = () => NUMBER, approve = () => SAID.response, send = null } = {}) {
  const calls = [];
  const toasts = [];
  let stream = null;
  let ids = 0;
  const replies = {
    status: () => ({ auth_required: true }), me: () => ({ user_id: 'user_1', display_name: 'Example User' }), logout: () => undefined,
    projects: () => [project(TOPIC.project_id)], project, head: () => ({ profile: '', project_id: null }), agents: () => ({ items: [] }),
    topics: () => page([env.topic, OTHER].filter(({ id }) => !env.gone.has(id))), pending: () => ({ items: [], card_topics: [] }),
    topic: (id) => env.found(id, env.topic), messages: (id) => env.found(id, page([])),
    recentTopics: () => ({ items: [env.topic], truncated: false }), unreadTopics: () => ({ items: [] }),
    send: send ?? (() => ({ message: { id: REQUEST.message_id, topic_id: TOPIC.id, seq: 1 }, deliveries: [] })),
    studioConsent: number, approvePush: approve,
  };
  const api = Object.fromEntries(Object.entries(replies).map(([name, reply]) => [name, async (...args) => {
    calls.push([name, ...args]);
    return reply(...args);
  }]));
  const store = createStore();
  const ui = createUi({ store, setTimeout: () => 0, clearTimeout() {} });
  const session = createSession({
    api, store, ui, window: phone.window, createEventStream: (handlers) => { stream = handlers; return { start() {}, stop() {}, wake() {} }; },
  });
  const env = {
    phone, topic, calls, toasts, store, session, ui, clock: 0,
    gone: new Set(), // 다른 기기에서 지운 주제의 id
    found(id, value) {
      if (env.gone.has(id)) throw new ApiError({ kind: 'not_found', status: 404, code: 'topic_not_found', contract: true });
      return value;
    },
    /** 끊겼던 연결이 다시 이어진다. 놓친 것은 이때 다시 읽고, 못 보낸 글도 이때 저절로 다시 보낸다. */
    async relive() { stream.onState('live'); stream.onReady({ resumed: false }); await settle(); },
    of: (name) => calls.filter((call) => call[0] === name).map(([, ...args]) => args),
    get confirm() { return store.get().confirm; },
    /** 입력칸에서 보낸다. 화면(views/composer.js)이 하듯 그때의 승인 기록을 함께 넘긴다. */
    async say(text = '그거 푸시해') { env.outbox.send(TOPIC.id, { text, to: [], offers: session.topicOf(TOPIC.id).offers }); await settle(); },
    async emit(type, data) { stream.onEvent({ id: null, type, data }); await settle(); },
    /** 내가 쓴 글이 서버에 저장됐다는 이벤트. `clientId`가 없으면 다른 기기가 보낸 글이다. */
    arrive: (clientId, id = REQUEST.message_id) => env.emit('message.created', {
      topic_id: TOPIC.id, ...(clientId && { client_message_id: clientId }), deliveries: [],
      message: { id, topic_id: TOPIC.id, seq: 1, author_kind: 'user', text: '그거 푸시해', state: 'completed' },
    }),
    async change(values) {
      env.topic = { ...env.topic, ...values };
      await env.emit('topic.updated', { topic: env.topic, previous_status: env.topic.status, reason: 'status' });
    },
    ask: (request = REQUEST) => env.change({ sign_request: request }),
    async press(answer) { ui.answer(answer); await settle(); },
  };
  store.subscribe((state) => { if (state.toast && state.toast.id !== toasts.at(-1)?.id) toasts.push(state.toast); });
  const signing = createSigning({ api, store, session, ui, window: phone.window, random: (bytes) => new Uint8Array(bytes), now: () => env.clock });
  env.signing = signing;
  env.outbox = createOutbox({ api, store, session, now: () => 0, newId: () => `c${(ids += 1)}`, onUnauthorized() {}, onSent: signing.remember });
  session.onLive(() => env.outbox.onLive());
  await session.boot();
  await env.relive();
  assert.equal(store.get().topicId, TOPIC.id);
  return env;
}

/** 확인 창도, 번호도, 서명도, 승인도 없었다. */
function assertIgnored(env, why) {
  assert.deepEqual([env.confirm, env.of('studioConsent'), env.phone.signed, env.of('approvePush'), env.toasts], [null, [], [], [], []], why);
}

// ---- 지문과 서명 글 ----

test('지문과 서명 글은 공통 표본과 바이트까지 같다. 한글, 이모지, 따옴표, /, 줄바꿈, null (AC-P6)', () => {
  assert.ok(SAMPLES.length >= 5);
  for (const { name, profile, record, message_id: messageId, canonical, digest, device, nonce, expires, text } of SAMPLES) {
    assert.equal(canonicalJson({ profile, operation: 'push', body: { approval: record, message_id: messageId } }), canonical, name);
    assert.equal(pushDigest(record, messageId), digest, name);
    const shuffled = Object.fromEntries(Object.entries(record).reverse());
    assert.equal(pushDigest(shuffled, messageId), digest, `${name}: 받은 키 순서와 상관없다`);
    assert.equal(consentText(digest, { nonce, expires }), text.replace(device, 'passkey'), name);
  }
});

// ---- 등록 값 ----

test('등록 값은 이름, 65바이트 공개키, 열쇠 번호, 주소 네 칸 한 줄이다', () => {
  const { publicKey } = p256();
  const response = { getPublicKey: () => spki(publicKey), getPublicKeyAlgorithm: () => -7 };
  assert.equal(pointOf(publicKey).length, 65);
  assert.equal(registrationValue({ id: KEY_ID, response }, ORIGIN), `HEJO-passkey-v1 ${pointOf(publicKey).toString('base64')} ${KEY_ID} ${ORIGIN}`);
});

test('P-256이 아니거나 길이가 다른 열쇠로는 등록 값을 만들지 않는다', () => {
  const good = spki(p256().publicKey);
  const other = spki(generateKeyPairSync('ec', { namedCurve: 'secp256k1' }).publicKey);
  for (const [why, key, algorithm] of [
    ['다른 알고리즘', good, -257], ['브라우저가 모르는 열쇠', null, -7], ['짧다', good.slice(0, 90), -7], ['P-384', spki(generateKeyPairSync('ec', { namedCurve: 'secp384r1' }).publicKey), -7],
    ['다른 곡선', other, -7], ['길다', new Uint8Array([...new Uint8Array(good), 0]).buffer, -7],
  ]) {
    assert.throws(() => registrationValue({ id: KEY_ID, response: { getPublicKey: () => key, getPublicKeyAlgorithm: () => algorithm } }, ORIGIN), /P-256/, why);
  }
});

test('https로 여는 이름에서만 된다. IP 주소와 http는 안 되고 localhost도 예외가 아니다', () => {
  for (const [address, expected] of [
    ['https://hejo.example.com', true], ['https://hejo.example.com:8443', true], ['https://localhost:8443', true],
    ['http://hejo.example.com', false], ['http://localhost:9000', false], ['https://127.0.0.1', false], ['https://[::1]:8443', false],
  ]) assert.equal(isPasskeyAddress(new URL(address)), expected, address);
});

test('열쇠는 P-256만, Face ID를 거쳐, 이 주소의 이름으로 만들고 이미 등록된 열쇠는 뺀다', async () => {
  const phone = createPhone({ origin: 'https://hejo.example.com:8443' });
  const value = await createKey(phone.window, { keys: [{ credential_id: KEY_ID }], random: (bytes) => new Uint8Array(bytes).fill(7) });
  const [options] = phone.created;
  assert.deepEqual(options.pubKeyCredParams, [{ type: 'public-key', alg: -7 }]);
  assert.deepEqual([options.rp.id, options.authenticatorSelection.userVerification, options.attestation], ['hejo.example.com', 'required', 'none']);
  assert.deepEqual(options.excludeCredentials, [{ type: 'public-key', id: new Uint8Array(Buffer.from(KEY_ID, 'base64url')) }]);
  assert.equal(options.challenge.length, 32);
  assert.match(value, /^HEJO-passkey-v1 [A-Za-z0-9+/]{87}= [A-Za-z0-9_-]+ https:\/\/hejo\.example\.com:8443$/);
});

// ---- 서명 ----

test('이 화면에서 보낸 글의 요청이면 내용을 보이고, 누르면 Face ID를 받아 한 번 보낸다', async () => {
  const env = await openApp();
  await env.say();
  assertIgnored(env, '요청이 오기 전');
  await env.ask();
  assert.equal(env.confirm.action, '푸시');
  assert.deepEqual(env.confirm.body.split('\n'), ['HJ012 · 설정 창 글자 크기 고치기', '커밋 bbbbbbb · 브랜치 main', '', '푸시만 합니다. 릴리스는 하지 않습니다.']);
  assert.deepEqual([env.phone.signed, env.of('approvePush')], [[], []], '누르기 전');

  await env.press(true);
  assert.equal(env.of('studioConsent').length, 1);
  const [{ rpId, userVerification, allowCredentials }] = env.phone.signed;
  assert.deepEqual([rpId, userVerification, allowCredentials.map(({ id }) => Buffer.from(id).toString('base64url'))], ['hejo.example.com', 'required', [KEY_ID]]);
  const [[body]] = env.of('approvePush');
  assert.deepEqual([body.approval_id, body.message_id, Object.keys(body)], ['apr_example_1', 'msg_example_40', Object.keys(SAID.request.body)]);
  assert.deepEqual(Object.keys(body.consent), Object.keys(SAID.request.body.consent));
  assert.deepEqual([body.consent.device, body.consent.nonce, body.consent.expires], [DEVICE, NUMBER.nonce, NUMBER.expires]);
  assert.ok(accepts(body.consent, pushDigest(RECORD, REQUEST.message_id), env.phone.keys.get(KEY_ID).publicKey));
  assert.equal(env.toasts.length, 1);
});

test('확인 창은 서식으로 읽힐 수 있는 제목과 브랜치도 기록의 글자 그대로 보인다', async () => {
  const branch = 'feature/__draft__';
  const env = await openApp({ topic: { ...TOPIC, offers: [{ ...RECORD, title: '_설정_ `창`', branch }] } });
  await env.say();
  await env.ask();
  assert.deepEqual(env.confirm.body.split('\n').slice(0, 2), ['HJ012 · _설정_ `창`', `커밋 bbbbbbb · 브랜치 ${branch}`]);
});

test('주제를 다시 읽어 안 요청도, 새로 연결한 뒤의 요청도 같다', async () => {
  const env = await openApp();
  await env.say();
  env.topic = { ...env.topic, sign_request: REQUEST };
  await env.session.reload();
  await settle();
  await env.press(true);
  assert.equal(env.of('approvePush').length, 1);
});

test('취소하거나 Face ID를 그만두면 아무것도 보내지 않고 다시 묻지도 않는다 (AC-P5)', async () => {
  for (const [why, answer, refuse] of [['취소', false, null], ['Face ID를 그만둠', true, refused('NotAllowedError')]]) {
    const env = await openApp();
    env.phone.refuse = refuse;
    await env.say();
    await env.ask();
    await env.press(answer);
    assert.deepEqual([env.phone.signed.length, env.of('approvePush')], [refuse ? 1 : 0, []], why);
    assert.match(env.toasts.at(-1).text, /푸시하지 않았어요/, why);
    await env.change({ title: '새 제목' });
    assert.equal(env.confirm, null, why);
  }
});

test('이 화면이 보내지 않았거나, 보낸 뒤에 나타났거나, 푸시가 아닌 기록이면 조용히 넘긴다', async () => {
  const release = { ...RECORD, approval_id: 'apr_example_2', kind: 'release' };
  const cases = {
    '다른 기기가 보낸 글': async (env) => { await env.say(); await env.ask({ ...REQUEST, message_id: 'msg_other' }); },
    '보낸 뒤에 나타난 기록': async (env) => { await env.change({ offers: undefined }); await env.say(); await env.change({ offers: [RECORD] }); await env.ask(); },
    '그 글을 보낸 뒤에 바뀐 승인 번호': async (env) => { await env.say(); await env.change({ offers: [{ ...RECORD, approval_id: 'apr_new' }] }); await env.ask({ ...REQUEST, approval_id: 'apr_new' }); },
    '종류가 푸시가 아닌 기록': async (env) => { await env.change({ offers: [release] }); await env.say(); await env.ask({ ...REQUEST, approval_id: release.approval_id }); },
    '페이지를 다시 연 뒤': async (env) => { await env.ask(); },
    '음성 통화로 간 글': async (env) => { await env.arrive('voice_1'); await env.ask(); },
    // 새 대화를 시작할 때는 보여 준 기록이 없다. 입력칸의 대기 글이 아니라서 적히지도 않는다.
    '새로 시작한 대화의 첫 글': async (env) => { await env.arrive('start_1'); await env.ask(); },
  };
  for (const [why, run] of Object.entries(cases)) {
    const env = await openApp();
    await run(env);
    assertIgnored(env, why);
  }
});

test('같은 요청은 한 번만 다룬다. 늦은 응답과 이벤트가 다시 와도 그렇다', async () => {
  const env = await openApp();
  await env.say();
  await env.ask();
  await env.press(true);
  await env.ask();
  await env.arrive('c1');
  env.signing.remember({ topicId: TOPIC.id, offers: [RECORD] }, REQUEST.message_id);
  await env.ask();
  assert.deepEqual([env.confirm, env.phone.signed.length, env.of('approvePush').length], [null, 1, 1]);
});

test('서버가 같은 번호로 내용을 바꿔 보내도 보낼 때의 사본으로 보이고 서명한다 (AC-P4)', async () => {
  const env = await openApp();
  await env.say();
  const changed = { ...RECORD, commit: 'd'.repeat(40), title: '다른 것' };
  await env.change({ offers: [changed] });
  await env.ask();
  assert.match(env.confirm.body, /설정 창 글자 크기 고치기\n커밋 bbbbbbb /);
  await env.press(true);
  const [[{ consent }]] = env.of('approvePush');
  const { publicKey } = env.phone.keys.get(KEY_ID);
  assert.deepEqual([RECORD, changed].map((record) => accepts(consent, pushDigest(record, REQUEST.message_id), publicKey)), [true, false]);
});

test('보내기의 응답을 잃어도 이벤트로 자기 글을 알고, 보낼 때의 사본을 쓴다', async () => {
  const env = await openApp({ send: () => { throw new ApiError({ kind: 'network' }); } });
  await env.say();
  await env.change({ offers: [{ ...RECORD, title: '나중 제목' }] });
  await env.arrive('c1');
  await env.ask();
  assert.match(env.confirm.body, /설정 창 글자 크기 고치기/);
  await env.press(true);
  assert.equal(env.of('approvePush').length, 1);
});

test('끊긴 사이 다른 승인이 나타난 뒤 다시 보낸 글은 처음 보낼 때의 승인에만 서명한다. 저절로 보내든 눌러서 보내든 같다', async () => {
  const later = { ...RECORD, approval_id: 'apr_later', title: '나중 개발', commit: 'd'.repeat(40) };
  for (const [why, resend] of [
    ['다시 이어져 저절로', (env) => env.relive()],
    ['다시 보내기를 눌러', async (env) => { env.outbox.retry(env.store.get().sends[0].id); await settle(); }],
  ]) {
    let isCut = true;
    const env = await openApp({ send: () => {
      if (isCut) throw new ApiError({ kind: 'network' });
      return { message: { id: REQUEST.message_id, topic_id: TOPIC.id, seq: 1 }, deliveries: [] };
    } });
    await env.say();
    await env.change({ offers: [later] });
    isCut = false;
    await resend(env);
    const ids = env.of('send').map(([, { clientMessageId }]) => clientMessageId);
    assert.deepEqual([ids, env.store.get().sends], [['c1', 'c1'], []], why);
    await env.ask({ ...REQUEST, approval_id: later.approval_id });
    assertIgnored(env, why);
    await env.ask();
    assert.match(env.confirm.body, /설정 창 글자 크기 고치기\n커밋 bbbbbbb /, why);
  }
});

test('다른 기기가 같은 글을 보내 본문으로 짝이 맞아도 자기 글로 보지 않는다', async () => {
  const env = await openApp({ send: () => { throw new ApiError({ kind: 'network' }); } });
  await env.say();
  await env.arrive(null, 'msg_other');
  assert.equal(env.store.get().sends[0].messageId, 'msg_other', '화면은 본문만으로 짝을 맞췄다');
  await env.ask({ ...REQUEST, message_id: 'msg_other' });
  assertIgnored(env);
});

test('다른 확인 창이 떠 있으면 닫힌 뒤에 묻고, 다른 주제를 보고 있어도 묻는다', async () => {
  const env = await openApp();
  await env.say();
  const first = env.ui.confirm({ title: '보관할까요?', action: '보관' });
  await env.ask();
  assert.equal(env.confirm.title, '보관할까요?');
  await env.session.selectTopic(OTHER.id);
  await env.press(true);
  assert.equal(await first, true, '먼저 뜬 창의 답이 바뀌지 않는다');
  assert.equal(env.confirm.title, '이 개발을 푸시할까요?');
  await env.press(true);
  assert.equal(env.of('approvePush').length, 1);
});

test('번호를 받는 사이 다른 확인 창이 떠도 바꾸지 않고, 닫히면 새 번호로 묻는다', async () => {
  let give;
  const env = await openApp({ number: () => new Promise((resolve) => { give = () => resolve(NUMBER); }) });
  await env.say();
  await env.ask();
  env.ui.confirm({ title: '지울까요?', action: '지우기' });
  give();
  await settle();
  assert.equal(env.confirm.title, '지울까요?');
  await env.press(false);
  give();
  await settle();
  assert.deepEqual([env.confirm.title, env.of('studioConsent').length], ['이 개발을 푸시할까요?', 2]);
});

test('창이 떠 있는 동안 요청이 사라지면 창을 닫고 아무것도 보내지 않는다', async () => {
  const env = await openApp();
  await env.say();
  await env.ask();
  assert.ok(env.confirm);
  await env.change({ sign_request: undefined });
  assert.deepEqual([env.confirm, env.phone.signed, env.of('approvePush'), env.toasts], [null, [], [], []]);
});

test('지워진 주제에 쓰던 글을 보이는 창이 푸시 확인을 밀어내면 취소로 보지 않고, 그 창이 닫힌 뒤 다시 묻는다', async () => {
  const env = await openApp();
  env.session.setDraft(OTHER.id, { text: '쓰던 글', to: [] });
  await env.say();
  await env.ask();
  assert.equal(env.confirm.title, '이 개발을 푸시할까요?');
  env.gone.add(OTHER.id);
  await env.relive();
  assert.deepEqual([env.confirm.title, env.toasts], ['주제가 지워졌어요', []]);
  await env.press(true);
  assert.deepEqual([env.phone.copied, env.confirm?.title, env.of('studioConsent').length], [['쓰던 글'], '이 개발을 푸시할까요?', 2]);
  assert.deepEqual([env.phone.signed, env.of('approvePush')], [[], []], '누르기 전');
  await env.press(true);
  assert.equal(env.of('approvePush').length, 1);
});

test('푸시를 묻던 주제가 지워지면 그 창만 닫히고, 거기에 쓰던 글을 보이는 창은 남는다', async () => {
  const env = await openApp();
  env.session.setDraft(TOPIC.id, { text: '쓰던 글', to: [] });
  await env.say();
  await env.ask();
  env.gone.add(TOPIC.id);
  await env.relive();
  assert.equal(env.confirm?.title, '주제가 지워졌어요');
  await env.press(true);
  assert.deepEqual([env.phone.copied, env.confirm, env.phone.signed, env.of('approvePush')], [['쓰던 글'], null, [], []]);
});

test('이 주소로 등록된 열쇠가 없으면 창 대신 등록 방법을 알린다', async () => {
  const [mac, phoneKey] = NUMBER.devices;
  for (const devices of [[mac], [mac, { ...phoneKey, origin: 'https://old.example.com' }], []]) {
    const env = await openApp({ number: () => ({ ...NUMBER, devices }) });
    await env.say();
    await env.ask();
    assert.deepEqual([env.confirm, env.phone.signed, env.of('approvePush')], [null, [], []]);
    assert.match(env.toasts[0].text, /이 아이폰에서 푸시 허용/);
  }
});

test('창을 오래 두었다가 누르면 번호를 새로 받아 서명한다', async () => {
  const fresh = { ...NUMBER, nonce: 'f'.repeat(64), expires: NUMBER.expires + 60 };
  const numbers = [NUMBER, fresh];
  const env = await openApp({ number: () => numbers.shift() });
  await env.say();
  await env.ask();
  env.clock += 55000;
  await env.press(true);
  const [[{ consent }]] = env.of('approvePush');
  assert.deepEqual([consent.nonce, consent.expires], [fresh.nonce, fresh.expires]);
  assert.ok(accepts(consent, pushDigest(RECORD, REQUEST.message_id), env.phone.keys.get(KEY_ID).publicKey));
});

test('거절된 까닭을 쉬운 말로 알리고, 결과를 몰라도 다시 보내지 않는다', async () => {
  const contractError = (name, kind) => { const { status, response } = example(name); return new ApiError({ kind, status, code: response.error.code, contract: true }); };
  for (const [error, text] of [
    [contractError('studio-approvals-post-unsigned', 'forbidden'), /받아들이지 않아 푸시하지 않았어요/],
    [contractError('studio-approvals-post-stale', 'conflict'), /바뀌었거나 이미 처리돼 푸시하지 않았어요/],
    [contractError('studio-approvals-post-error', 'server'), /연결하지 못해 푸시하지 않았어요/],
    [new ApiError({ kind: 'network', code: 'timeout' }), /결과를 아직 몰라요/],
  ]) {
    const env = await openApp({ approve: () => { throw error; } });
    await env.say();
    await env.ask();
    await env.press(true);
    await env.ask();
    assert.equal(env.of('approvePush').length, 1);
    assert.match(env.toasts.at(-1).text, text);
    assert.doesNotMatch(env.toasts.at(-1).text, /[a-z]_|[0-9a-f]{7}/, '코드나 해시를 보이지 않는다');
  }
});

test('로그아웃하면 사본을 버리고, Face ID를 받는 중이었어도 보내지 않는다', async () => {
  let done;
  const env = await openApp();
  env.phone.wait = new Promise((resolve) => { done = resolve; });
  await env.say();
  await env.ask();
  await env.press(true);
  assert.equal(env.phone.signed.length, 1);
  env.signing.remember({ topicId: TOPIC.id, offers: [RECORD] }, 'msg_2');
  await env.session.logout();
  done();
  await settle();
  assert.deepEqual([env.of('approvePush'), env.toasts], [[], []]);

  // 같은 화면에 다시 들어왔고, 로그아웃하기 전에 보낸 글의 요청이 와 있다.
  env.store.update((state) => ({ ...state, phase: 'ready', topics: { ...state.topics, items: [{ ...TOPIC, sign_request: { ...REQUEST, message_id: 'msg_2' } }] } }));
  await settle();
  assert.deepEqual([env.confirm, env.of('studioConsent').length], [null, 1]);
});

test('기억하는 글의 수에는 끝이 있고 오래된 것부터 잊는다', async () => {
  const env = await openApp();
  for (let i = 0; i <= LIMITS.signable; i += 1) env.signing.remember({ topicId: TOPIC.id, offers: [RECORD] }, `msg_${i}`);
  await env.ask({ ...REQUEST, message_id: 'msg_0' });
  assertIgnored(env, '가장 오래된 글');
  await env.ask({ ...REQUEST, message_id: 'msg_1' });
  assert.ok(env.confirm);
});

// ---- 이 아이폰에서 푸시 허용 창 ----

class FakeNode {
  constructor(text = '') { Object.assign(this, { text, children: [], dataset: {}, attributes: {}, heard: {}, hidden: false, disabled: false }); }
  append(...nodes) { this.children.push(...nodes); }
  replaceChildren(...nodes) { this.children = nodes; }
  setAttribute(name, value) { this.attributes[name] = value; }
  addEventListener(type, fn) { this.heard[type] = fn; }
  get textContent() { return this.text + this.children.map((child) => child.textContent).join(''); }
  set textContent(text) { this.children = []; this.text = text; }
  find(testid) { return this.dataset.testid === testid ? this : this.children.map((child) => child.find(testid)).find(Boolean); }
}

/** 창을 연다. `click`은 보이고 막히지 않은 버튼만 누른다. */
async function openSheet(env) {
  globalThis.Node = FakeNode;
  globalThis.document = {
    createElement: () => new FakeNode(), createTextNode: (text) => new FakeNode(text), importNode: () => new FakeNode(),
    getElementById: () => ({ content: { querySelector: () => ({}) } }),
  };
  const body = new FakeNode();
  const close = sheets.passkey.mount(body, null, { store: env.store, signing: env.signing, ui: env.ui, window: env.phone.window });
  await settle();
  const action = body.find('passkey-action');
  return {
    body, close,
    get state() { return body.find('passkey-state').dataset.state; },
    get button() { return action.hidden ? null : action.textContent; },
    get result() { return body.find('passkey-result').textContent; },
    async click() {
      if (!action.hidden && !action.disabled) action.heard.click();
      await settle();
    },
  };
}

test('허용을 누르면 열쇠를 만들고 등록 값과 다음 할 일을 준다. 등록이 끝나면 허용됨이다', async () => {
  const devices = [NUMBER.devices[0]];
  const env = await openApp({ number: () => ({ ...NUMBER, devices: [...devices] }) });
  let sheet = await openSheet(env);
  assert.deepEqual([sheet.state, sheet.button], ['off', '이 아이폰에서 푸시 허용']);
  await sheet.click();
  assert.equal(sheet.state, 'made');
  assert.match(sheet.body.textContent, /맥 앱의 설정 > 에이전트 관리 > AI 개발실에서 ‘아이폰 등록 값’에 붙여 넣으세요/);
  await sheet.click();
  const [value] = env.phone.copied;
  const [id] = [...env.phone.keys.keys()].slice(-1);
  assert.equal(value, `HEJO-passkey-v1 ${pointOf(env.phone.keys.get(id).publicKey).toString('base64')} ${id} ${ORIGIN}`);
  assert.equal(env.phone.created.length, 1);

  sheet.close();
  sheet = await openSheet(env);
  assert.equal(sheet.state, 'made', '창을 닫았다 열어도 이 화면에서는 다시 복사할 수 있다');
  sheet.close();
  devices.push({ id: DEVICE, kind: 'passkey', credential_id: id, origin: ORIGIN });
  sheet = await openSheet(env);
  assert.deepEqual([sheet.state, sheet.body.find('passkey-state').textContent.startsWith('허용됨')], ['on', true]);
});

test('이미 허용된 아이폰에서 다시 누르거나 Face ID를 그만두면 이유를 보인다', async () => {
  const env = await openApp();
  const sheet = await openSheet(env);
  assert.deepEqual([sheet.state, sheet.button], ['on', '이 아이폰도 허용']);
  env.phone.refuse = refused('InvalidStateError');
  await sheet.click();
  assert.deepEqual([sheet.state, sheet.result], ['on', '이 아이폰은 이미 허용돼 있어요.']);
  assert.deepEqual(env.phone.created[0].excludeCredentials.map(({ id }) => Buffer.from(id).toString('base64url')), [KEY_ID]);
  env.phone.refuse = refused('NotAllowedError');
  await sheet.click();
  assert.match(sheet.result, /마치지 않아/);
  env.phone.refuse = null;
  await sheet.click();
  assert.deepEqual([sheet.state, sheet.result], ['made', '']);
});

test('IP 주소나 http로 열면 버튼 대신 이유를 보이고 서버에도 묻지 않는다', async () => {
  for (const origin of ['http://hejo.example.com', 'https://127.0.0.1:8443', 'http://localhost:9000']) {
    const env = await openApp({ phone: createPhone({ origin }) });
    const sheet = await openSheet(env);
    assert.deepEqual([sheet.state, sheet.button, env.of('studioConsent')], ['blocked', null, []], origin);
    assert.match(sheet.body.textContent, /https로 시작하고 숫자\(IP\)가 아닌 이름으로 된 주소/);
    await sheet.click();
    assert.equal(env.phone.created.length, 0);
  }
});

test('등록된 열쇠를 읽지 못하면 알리고 다시 확인할 수 있다. 로그아웃하면 등록 값도 사라진다', async () => {
  let isDown = true;
  const env = await openApp({ number: () => { if (isDown) throw new ApiError({ kind: 'network' }); return { ...NUMBER, devices: [] }; } });
  const sheet = await openSheet(env);
  assert.deepEqual([sheet.state, sheet.button], ['failed', '다시 확인']);
  isDown = false;
  await sheet.click();
  assert.deepEqual([sheet.state, sheet.result], ['off', '']);
  await sheet.click();
  assert.equal(sheet.state, 'made');
  sheet.close();
  await env.session.logout();
  assert.deepEqual(env.store.get().signing, { keys: null, making: false, value: null, error: null });
});
