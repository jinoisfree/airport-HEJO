// passkey(WebAuthn) 열쇠를 만들고, 말로 지시한 푸시에 그 열쇠로 서명한다. 글자 모양의 원본은 계약 6절 기기 서명이다.
// 위는 계산만 하고, 브라우저의 열쇠를 부르는 것은 아래의 createKey와 signPush뿐이다.
import { fromBase64url, toBase64 } from './base64.js';
import { sha256Hex } from './sha256.js';

const ES256 = -7;
/** P-256 공개키(SPKI) 91바이트의 고정된 앞부분. 마지막 04부터가 등록하는 65바이트 점이다. */
const P256_HEAD = '3059301306072a8648ce3d020106082a8648ce3d03010703420004';
const P256_BYTES = 91;
const POINT_AT = 26;

const toHex = (bytes) => Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');

/** 등록 값의 주소 규칙과 같다: https로 여는 이름이고 IP 주소가 아니다. localhost도 예외가 아니라서 https일 때만 된다. */
export const isPasskeyAddress = ({ protocol, hostname }) => protocol === 'https:' && !/^\[|^[\d.]+$/.test(hostname);

/** 번호 응답의 기기 가운데 이 주소에서 쓸 수 있는 열쇠. */
export const keysAt = (devices, origin) => devices.filter((device) => device.kind === 'passkey' && device.origin === origin);

/** 키 이름순이고 공백이 없는 JSON. 글자를 이스케이프하는 규칙은 JSON.stringify와 같다. */
export function canonicalJson(value) {
  if (value === null || typeof value !== 'object') return JSON.stringify(value);
  return `{${Object.keys(value).sort().map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(',')}}`;
}

/** 말로 지시한 푸시의 지문. @param {import('./contract.js').PushRecord} record @param {string} messageId 지시한 글 */
export const pushDigest = (record, messageId) => sha256Hex(canonicalJson({
  profile: record.developer, operation: 'push', body: { approval: record, message_id: messageId },
}));

/** 서명할 글. 어느 열쇠를 쓸지는 기기에서 정해지므로 기기 자리에는 언제나 passkey라고 쓴다. */
export const consentText = (digest, { nonce, expires }) => ['HEJO-Studio-consent-v1', 'passkey', digest, nonce, expires].join('\n');

/** 맥 앱에 붙여 넣을 등록 값 한 줄. 공개해도 되는 값뿐이다. P-256 열쇠가 아니면 오류다. */
export function registrationValue({ id, response }, origin) {
  const key = new Uint8Array(response.getPublicKey() ?? 0);
  const isP256 = response.getPublicKeyAlgorithm() === ES256 && key.length === P256_BYTES && toHex(key).startsWith(P256_HEAD);
  if (!isP256) throw new Error('P-256 열쇠가 아니다');
  return `HEJO-passkey-v1 ${toBase64(key.slice(POINT_AT))} ${id} ${origin}`;
}

const descriptors = (keys) => keys.map((key) => ({ type: 'public-key', id: fromBase64url(key.credential_id) }));

/**
 * Face ID로 새 열쇠를 만들고 등록 값을 돌려준다. `keys`(이미 등록된 열쇠)가 이 기기에 있으면 InvalidStateError다.
 * 증명을 받지 않아 challenge를 확인하는 곳이 없다. 등록은 관리자가 등록 값으로 한다.
 */
export async function createKey({ navigator, location }, { keys, random }) {
  const credential = await navigator.credentials.create({ publicKey: {
    challenge: random(32),
    rp: { id: location.hostname, name: 'HEJO' },
    user: { id: random(16), name: 'HEJO 푸시', displayName: 'HEJO 푸시' },
    pubKeyCredParams: [{ type: 'public-key', alg: ES256 }],
    excludeCredentials: descriptors(keys),
    authenticatorSelection: { authenticatorAttachment: 'platform', userVerification: 'required' },
    attestation: 'none',
  } });
  return registrationValue(credential, location.origin);
}

/** Face ID를 받아 `consent` 여섯 키를 만든다. `number`는 `POST /studio/consent`의 응답이다. */
export async function signPush({ navigator, location }, { record, messageId, number }) {
  const { nonce, expires } = number;
  const keys = keysAt(number.devices, location.origin);
  const digest = sha256Hex(consentText(pushDigest(record, messageId), number));
  const { id, response } = await navigator.credentials.get({ publicKey: {
    challenge: Uint8Array.from(digest.match(/../g), (pair) => parseInt(pair, 16)),
    rpId: location.hostname,
    allowCredentials: descriptors(keys),
    userVerification: 'required',
  } });
  return {
    device: keys.find((key) => key.credential_id === id).id, nonce, expires,
    signature: toBase64(response.signature),
    authenticator_data: toBase64(response.authenticatorData),
    client_data: toBase64(response.clientDataJSON),
  };
}
