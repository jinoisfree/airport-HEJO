// 바이트와 base64. 열쇠를 다루는 두 곳(push.js, passkey.js)이 함께 쓴다.

/** 바이트를 표준 base64로. */
export const toBase64 = (buffer) => btoa(String.fromCharCode(...new Uint8Array(buffer)));

/** base64url(`=`이 없어도 된다)을 바이트로. */
export const fromBase64url = (text) => Uint8Array.from(atob(text.replace(/-/g, '+').replace(/_/g, '/')), (char) => char.charCodeAt(0));
