// 첨부 고르기·올리기와 사진(보낸 것, 파일 결과물) 읽기. 상태에는 칩만 두고 파일 원본과 그림은 여기 메모리에만 둔다.
// 요청 모양과 한도의 원본은 docs/api-contract.md 3·6절, 거절 문구는 맥 AttachmentRules.swift다.
import { LIMITS, errorText } from './contract.js';

const LIMIT_TEXT = `${LIMITS.attachBytes / (1024 * 1024)}MB`;
const SECRET_TEXT = '시크릿 대화에는 파일과 사진을 붙일 수 없어요.';
const NAME_CHARS = 255;
const EXTENSION_CHARS = 16;
const PREVIEW_SIDE = 168;          // 56px 칸을 3배 화면에 그리는 크기
const PHOTO_SIDE = 2048;           // 확대해도 또렷하고, 여덟 장이 100MB를 넘지 않는 크기
const PHOTOS = 8;
const PHOTO_PIXELS = 50_000_000;   // 아이폰의 4,800만 화소 사진은 열고, 작은 파일에 수억 화소를 담은 것은 풀지 않는다
const READ_BYTES = 1536 * 1024;  // 파일을 한 번에 읽는 크기. 3의 배수여야 base64를 그대로 이을 수 있다
const DECODE_CHARS = 512 * 1024;   // base64를 한 번에 푸는 글자 수. 4의 배수여야 한다
const JPEG = 'image/jpeg';
const JPEG_QUALITY = .92;
const CANVAS_AREA = 4096 * 4096;   // 오래된 아이폰 사파리의 canvas가 담는 넓이
const HEIC_MIME = /^image\/hei[cf]/i;
const HEIC_NAME = /\.hei[cf]$/i;
const LOCKED = ['sending', 'unknown', 'expired'];
const UNREADABLE = Object.freeze({ kind: 'invalid', code: 'file_unreadable' });
const UNDECODABLE = Object.freeze({ kind: 'invalid', code: 'photo_undecodable' });
const UNSUPPORTED = Object.freeze({ kind: 'invalid', code: 'photo_unsupported' });
const DAMAGED = Object.freeze({ kind: 'invalid', code: 'photo_damaged' });
const TOO_LARGE = Object.freeze({ kind: 'invalid', code: 'photo_too_large' });
const PNG_HEAD = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]; // 서명과 첫 구간(IHDR)의 길이·이름

/** @typedef {import('./contract.js').Upload} Upload */
/** @typedef {import('./contract.js').Attachment} Attachment */

export const isNewTopic = (draftKey) => Boolean(draftKey?.startsWith('new:'));

/** 새 주제를 보내는 중이거나 결과를 모르면 첨부도 바꾸지 못한다. 다시 보내는 내용이 처음과 같아야 한다. */
export function isLocked(state, draftKey) {
  return isNewTopic(draftKey) && LOCKED.includes(state.starts[draftKey.slice('new:'.length)]?.state);
}

/** Hermes는 HEIC를 그림으로 받지 않아 JPEG로 바꿔 보낸다. 형식을 비워 주는 브라우저가 있어 이름도 본다. */
const isHeic = ({ name, mime }) => HEIC_MIME.test(mime) || HEIC_NAME.test(name);

/** 서버와 같은 기준이다. HEIC는 JPEG가 될 것이므로 그림이다. */
const kindOf = (file) => (file.mime.toLowerCase().startsWith('image/') || isHeic(file) ? 'image' : 'file');

/** 이름은 1~255자다. 길면 확장자를 남기고 줄인다. */
function fileName(name) {
  const text = String(name ?? '').trim() || '첨부';
  const chars = [...text];
  if (chars.length <= NAME_CHARS) return text;
  const dot = chars.lastIndexOf('.');
  const extension = dot > 0 && chars.length - dot <= EXTENSION_CHARS ? chars.slice(dot) : [];
  return [...chars.slice(0, NAME_CHARS - extension.length), ...extension].join('');
}

/**
 * 붙일 수 없는 이유. 실패한 칩은 지우거나 다시 올릴 것이므로 세지 않는다. 새 주제는 한 요청에 모두 실어 합계도 본다.
 * HEIC는 보낼 크기를 아직 모르므로 개수만 보고, 바꾼 뒤에 다시 본다.
 */
function refusal(file, uploads, isTogether) {
  const { name, size } = file;
  const isSized = !isHeic(file);
  if (size <= 0) return `${name}: 빈 파일은 올릴 수 없어요.`;
  if (isSized && size > LIMITS.attachBytes) return `${name}: 파일 하나는 ${LIMIT_TEXT}까지 올릴 수 있어요.`;
  const live = uploads.filter((item) => item.state !== 'failed');
  if (live.length >= LIMITS.attachTotal) return `첨부는 한 메시지에 ${LIMITS.attachTotal}개까지 붙일 수 있어요.`;
  if (kindOf(file) === 'image' && live.filter((item) => item.kind === 'image').length >= LIMITS.attachImages) {
    return `이미지는 한 메시지에 ${LIMITS.attachImages}개까지 붙일 수 있어요.`;
  }
  if (isTogether && isSized) {
    const total = live.reduce((sum, item) => isHeic(item) ? sum : sum + item.size, size);
    if (total > LIMITS.attachBytes) return `${name}: 한 번에 보내는 첨부는 모두 합쳐 ${LIMIT_TEXT}까지예요.`;
  }
  return '';
}

const failure = ({ kind, code }) => Object.assign(new Error(code || kind), { kind, code });

/** PNG·JPEG 파일의 머리에 적힌 가로와 세로. 그림을 풀지 않는다. 읽을 수 없으면 null. @param {Uint8Array} bytes */
export function photoSize(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const sized = (width, height) => (width && height ? { width, height } : null);
  try {
    if (PNG_HEAD.every((byte, at) => bytes[at] === byte)) return sized(view.getUint32(16), view.getUint32(20));
    if (view.getUint16(0) !== 0xFFD8) return null;
    // 구간은 FF, 종류, 길이(2바이트) 순이다. 내용은 건너뛴다. EXIF 안에 다른 크기의 작은 사진이 들어 있다.
    for (let at = 2; ; at += 2 + view.getUint16(at + 2)) {
      while (view.getUint16(at) === 0xFFFF) at += 1; // 구간 사이는 FF로 채울 수 있다
      const kind = view.getUint16(at) - 0xFF00;
      if (kind < 0xC0 || (kind >= 0xD0 && kind <= 0xDA)) return null; // 크기보다 먼저 올 수 없다
      if (kind <= 0xCF && ![0xC4, 0xC8, 0xCC].includes(kind)) return sized(view.getUint16(at + 7), view.getUint16(at + 5));
    }
  } catch {
    return null; // 크기가 나오기 전에 파일이 끝났다
  }
}

export function createAttach({ api, store, session, newId, window, timers }) {
  const listeners = new Set();
  let decoding = Promise.resolve();  // 큰 사진을 한꺼번에 풀면 메모리가 모자라 하나씩 푼다

  // 아래는 한 사용자의 것이라 로그아웃하면 모두 버린다.
  let held = new Map();     // 칩 id → {file, data, preview}. data는 새 주제에 함께 보낼 base64
  let running = new Set();  // 지금 차례로 올리고 있는 draftKey
  let photos = new Map();   // '주제/첨부' → 보낸 사진. 가장 오래 안 쓴 것이 앞
  let loading = new Map();

  const list = (key) => store.get().uploads[key] ?? [];
  /** 이 초안에 붙일 수 없는 이유. 새 주제 카드의 시크릿 모드는 views/newtopic.js가 막는다. */
  const refusalFor = (key, file, uploads) => (session.topicOf(key)?.secret ? SECRET_TEXT : refusal(file, uploads, isNewTopic(key)));
  const tell = (key, text) => { for (const fn of [...listeners]) fn(key, text); };

  function setList(key, change) {
    store.update((state) => {
      const before = state.uploads[key] ?? [];
      const after = change(before);
      if (after === before) return state;
      const { [key]: _, ...rest } = state.uploads;
      return { ...state, uploads: after.length ? { ...rest, [key]: after } : rest };
    });
  }

  /** 그 사이 지운 칩이면 아무 일도 하지 않는다. id는 다시 쓰지 않으므로 늦은 응답이 다른 칩에 섞이지 않는다. */
  const patch = (key, id, values) => setList(key, (items) => (
    items.some((item) => item.id === id) ? items.map((item) => (item.id === id ? { ...item, ...values } : item)) : items));

  function drop(key, items) {
    if (!items.length) return;
    for (const { id } of items) {
      held.get(id)?.preview?.then((bitmap) => bitmap?.close());
      held.delete(id);
    }
    setList(key, (now) => now.filter((item) => !items.some(({ id }) => id === item.id)));
  }

  // ---- 읽기와 올리기 ----

  const readPart = (blob) => new Promise((resolve, reject) => {
    const reader = new window.FileReader();
    reader.onload = () => {
      const comma = reader.result.indexOf(',');
      if (comma < 0) reject(failure(UNREADABLE));
      else resolve(reader.result.slice(comma + 1));
    };
    reader.onerror = () => reject(failure(UNREADABLE));
    reader.readAsDataURL(blob);
  });

  /** 16 MiB를 한 번에 바꾸면 화면이 멈추므로 나누어 읽는다. */
  async function readBase64(file) {
    const parts = [];
    for (let at = 0; at < file.size; at += READ_BYTES) parts.push(await readPart(file.slice(at, at + READ_BYTES)));
    return parts.join('');
  }

  /** 한 초안의 파일을 고른 순서대로 하나씩 처리한다. */
  async function pump(key) {
    const mine = running;
    if (mine.has(key)) return;
    mine.add(key);
    while (mine === running) {
      const next = list(key).find((item) => item.state === 'reading');
      if (!next) break;
      await work(key, next);
    }
    mine.delete(key);
  }

  async function work(key, item) {
    const { id } = item;
    const own = held.get(id);
    const sent = isHeic(item) ? await convert(key, item, own) : item;
    if (!sent) return;
    let data;
    try {
      data = await readBase64(own.file);
    } catch {
      return patch(key, id, { state: 'failed', error: UNREADABLE });
    }
    if (held.get(id) !== own) return;
    if (isNewTopic(key)) {
      own.data = data;
      return patch(key, id, { state: 'ready' });
    }
    patch(key, id, { state: 'uploading' });
    const { ok, stale, value, error } = await session.request(() => api.uploadAttachment(key, { name: sent.name, mime: sent.mime, data_base64: data }));
    if (stale) return;
    if (error?.code === 'topic_not_found') {
      // 주제 삭제에는 이벤트가 없다. 지운 주제의 나머지는 올려도 모두 실패한다.
      drop(key, list(key));
      return tell(key, errorText(error));
    }
    if (!ok) return patch(key, id, { state: 'failed', error });
    own.file = null;
    patch(key, id, { state: 'ready', attachmentId: value.id, name: value.name, mime: value.mime, size: value.size, kind: value.kind });
  }

  /** HEIC를 JPEG로 바꾸고 바뀐 크기로 한도를 다시 본다. 이어서 보낼 수 없으면 null. */
  async function convert(key, item, own) {
    const isHeld = () => held.get(item.id) === own;
    let file;
    try {
      file = await decodeNext(() => (isHeld() ? toJpeg(own.file) : null));
    } catch {
      patch(key, item.id, { state: 'failed', error: UNSUPPORTED });
      return null;
    }
    if (!isHeld()) return null;
    const jpeg = { name: fileName(`${item.name.replace(HEIC_NAME, '')}.jpg`), mime: JPEG, size: file.size };
    const reason = refusalFor(key, jpeg, list(key).filter(({ id }) => id !== item.id));
    if (reason) {
      drop(key, [item]);
      tell(key, reason);
      return null;
    }
    own.file = file; // 다시 올릴 때 또 바꾸지 않는다
    patch(key, item.id, jpeg);
    return jpeg;
  }

  // ---- 그림 ----

  function decodeNext(job) {
    const result = decoding.then(job);
    decoding = result.catch(() => {});
    return result;
  }

  /** 긴 변을 `side` 안으로 줄인 그림. 풀 수 없는 형식이면 실패한다. */
  async function shrink(blob, side) {
    const full = await window.createImageBitmap(blob);
    const scale = side / Math.max(full.width, full.height);
    if (scale >= 1) return full;
    try {
      return await window.createImageBitmap(full, {
        resizeWidth: Math.max(1, Math.round(full.width * scale)), resizeHeight: Math.max(1, Math.round(full.height * scale)), resizeQuality: 'high',
      });
    } finally {
      full.close();
    }
  }

  /** 풀 때 사진의 방향이 적용되므로 그린 그대로가 바른 방향이다. 원본 크기로 그리지 못하면 줄여서 그린다. */
  async function toJpeg(file) {
    const bitmap = await window.createImageBitmap(file);
    const canvas = window.document.createElement('canvas');
    const full = bitmap.width * bitmap.height;
    try {
      for (const area of [full, CANVAS_AREA, CANVAS_AREA / 4]) {
        if (area > full) continue;
        const scale = Math.sqrt(area / full);
        canvas.width = Math.floor(bitmap.width * scale);
        canvas.height = Math.floor(bitmap.height * scale);
        const context = canvas.getContext('2d');
        if (!context) continue; // 메모리가 모자라다. 이대로 저장하면 까만 그림이 된다
        context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
        const blob = await new Promise((resolve) => { canvas.toBlob(resolve, JPEG, JPEG_QUALITY); });
        if (blob) return blob;
      }
      throw failure(UNSUPPORTED);
    } finally {
      bitmap.close();
      canvas.width = 0; // 사파리는 canvas의 메모리를 늦게 놓는다
      canvas.height = 0;
    }
  }

  /** 풀지 못하면 null. */
  const makePreview = (id, file) => decodeNext(() => (held.has(id) ? shrink(file, PREVIEW_SIDE) : null)).catch(() => null);

  /** 읽을 때와 같은 까닭으로 조각마다 쉰다. */
  async function toBytes(base64) {
    const parts = [];
    for (let at = 0; at < base64.length; at += DECODE_CHARS) {
      if (at) await new Promise((resolve) => { timers.set(resolve, 0); });
      const raw = atob(base64.slice(at, at + DECODE_CHARS));
      const bytes = new Uint8Array(raw.length);
      for (let i = 0; i < raw.length; i += 1) bytes[i] = raw.charCodeAt(i);
      parts.push(bytes);
    }
    return parts;
  }

  async function readPhoto(key, topicId, id) {
    const mine = photos;
    const { ok, stale, value, error } = await session.request(() => api.attachment(topicId, id));
    if (stale || !ok) throw failure(error ?? UNDECODABLE);
    let bitmap;
    try {
      const blob = new Blob(await toBytes(value.data_base64), { type: value.mime });
      bitmap = await decodeNext(() => shrink(blob, PHOTO_SIDE));
    } catch {
      throw failure(UNDECODABLE);
    }
    if (mine !== photos) {
      bitmap.close();
      throw failure(UNDECODABLE);
    }
    photos.set(key, bitmap);
    while (photos.size > PHOTOS) {
      const [oldest, old] = photos.entries().next().value;
      photos.delete(oldest);
      old.close();
    }
    return bitmap;
  }

  async function readFileImage({ id, version, mime }) {
    const { ok, stale, value, error } = await session.request(() => api.artifactFile(id, version));
    if (stale || !ok) throw failure(error ?? DAMAGED);
    const size = photoSize(value.bytes);
    if (!size) throw failure(DAMAGED);
    if (size.width * size.height > PHOTO_PIXELS) throw Object.assign(failure(TOO_LARGE), size);
    try {
      return await decodeNext(() => shrink(new Blob([value.bytes], { type: mime }), PHOTO_SIDE));
    } catch {
      throw failure(DAMAGED);
    }
  }

  session.onForget(() => {
    for (const { preview } of held.values()) preview?.then((bitmap) => bitmap?.close());
    for (const bitmap of photos.values()) bitmap.close();
    held = new Map();
    running = new Set();
    photos = new Map();
    loading = new Map();
    tell(null, '');
  });

  return {
    /** 주제 초안은 바로 올리고, 새 주제(`new:`)는 읽어만 둔다. 받지 못한 파일의 마지막 이유는 onRefuse로 알린다. */
    add(key, files) {
      if (isLocked(store.get(), key)) return;
      const added = [];
      let reason = '';
      for (const file of files) {
        const info = { name: fileName(file.name), mime: file.type || 'application/octet-stream', size: file.size };
        const refused = refusalFor(key, info, [...list(key), ...added]);
        if (refused) {
          reason = refused;
          continue;
        }
        const id = newId();
        const kind = kindOf(info);
        held.set(id, { file, data: null, preview: kind === 'image' ? makePreview(id, file) : null });
        added.push({ id, ...info, kind, state: 'reading', attachmentId: null, error: null });
      }
      if (added.length) setList(key, (items) => [...items, ...added]);
      tell(key, reason);
      pump(key);
    },

    remove(key, id) {
      if (isLocked(store.get(), key)) return;
      drop(key, list(key).filter((item) => item.id === id));
      tell(key, '');
    },

    /** 실패한 사이 다른 파일을 더 붙였을 수 있어 한도를 다시 본다. */
    retry(key, id) {
      const item = list(key).find((entry) => entry.id === id);
      if (item?.state !== 'failed' || isLocked(store.get(), key)) return;
      const reason = refusalFor(key, item, list(key));
      tell(key, reason);
      if (reason) return;
      patch(key, id, { state: 'reading', error: null });
      pump(key);
    },

    clear(key) {
      drop(key, list(key));
      tell(key, '');
    },

    /** 모두 보낼 수 있다. 첨부가 없어도 참이다. */
    ready: (key) => list(key).every((item) => item.state === 'ready'),

    /** 다 올린 첨부를 넘기고 칩을 비운다. 보내기에 실패해도 넘겨받은 쪽(outbox)이 갖고 있다. @returns {Attachment[]} */
    take(key) {
      const items = list(key).filter((item) => item.state === 'ready');
      drop(key, items);
      tell(key, '');
      return items.map(({ attachmentId, name, mime, size, kind }) => ({ id: attachmentId, name, mime, size, kind }));
    },

    /** 새 주제의 요청에 실을 첨부. 칩은 두므로 성공하면 부른 쪽이 clear한다. */
    async inline(key) {
      const items = list(key);
      if (!items.every((item) => item.state === 'ready')) throw failure(UNREADABLE);
      return items.map(({ id, name, mime }) => ({ name, mime, data_base64: held.get(id).data }));
    },

    /** 보낸 사진. 오래된 것은 close하므로 받은 쪽은 바로 그리고 간직하지 않는다. 실패는 {kind, code}를 가진 오류다. @returns {Promise<ImageBitmap>} */
    image(topicId, { id }) {
      const key = `${topicId}/${id}`;
      const known = photos.get(key);
      if (known) {
        photos.delete(key);
        photos.set(key, known);
        return Promise.resolve(known);
      }
      const mine = loading;
      if (!mine.has(key)) mine.set(key, readPhoto(key, topicId, id).finally(() => mine.delete(key)));
      return mine.get(key);
    },

    /**
     * 파일 결과물의 PNG·JPG 사진. 간직하지 않으므로 받은 쪽이 close한다. 실패는 image와 같다.
     * photo_damaged는 풀 수 없는 파일이고, photo_too_large는 풀지 않은 큰 사진이며 width와 height가 있다.
     * @param {{id: string, version: number, mime: string}} file @returns {Promise<ImageBitmap>}
     */
    fileImage: readFileImage,

    /** 고른 그림의 축소본. 그림이 아니거나 풀 수 없으면 null. @returns {Promise<ImageBitmap|null>} */
    preview: (id) => held.get(id)?.preview ?? Promise.resolve(null),

    /** 붙이지 못한 이유가 바뀔 때마다 fn(draftKey, 문구)을 부른다. 빈 글이면 지운다. */
    onRefuse(fn) {
      listeners.add(fn);
      return () => { listeners.delete(fn); };
    },
  };
}
