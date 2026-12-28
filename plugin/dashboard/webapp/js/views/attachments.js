// 입력창과 새 주제 카드의 첨부 줄, 사진 보기(보낸 사진과 파일 결과물). 모양과 문구는 맥 AttachmentChipView·TopicStartCardView, 그림은 모두 canvas다.
import { isLocked, isNewTopic } from '../attach.js';
import { RETRYABLE_KINDS, errorText } from '../contract.js';
import { h, icon } from '../dom.js';

const MIB = 1024 * 1024;
const TAIL_CHARS = 8;
const MAX_ZOOM = 5;
const NONE = Object.freeze([]);
const OWN_TEXT = {
  file_unreadable: '파일을 읽지 못했어요.',
  photo_undecodable: '이 기기에서 볼 수 없는 그림이에요.',
  photo_unsupported: '보낼 수 없는 사진 형식이에요.',
};
/** 칩에는 다 들어가지 않아 첨부 줄 아래에 보인다. */
const UNSUPPORTED_GUIDE = '이 사진 형식은 보낼 수 없어요. 아이폰 설정 > 카메라 > 포맷에서 ‘높은 호환성’을 고르거나 다른 사진을 골라 주세요.';

const textOf = (error) => OWN_TEXT[error?.code] || errorText(error);

/** 칩에 보이는 크기. 1.2MB */
export function sizeText(bytes) {
  const short = (value) => String(Math.round(value * 10) / 10);
  if (bytes >= MIB) return `${short(bytes / MIB)}MB`;
  return bytes >= 1024 ? `${short(bytes / 1024)}KB` : `${bytes}B`;
}

/** 좁으면 가운데가 줄고 확장자가 남는다. */
function nameParts(name) {
  const chars = [...name.normalize('NFC')];
  const cut = chars.length > TAIL_CHARS * 2 ? chars.length - TAIL_CHARS : chars.length;
  return [
    h('span', { class: 'attach-name-head' }, chars.slice(0, cut).join('')),
    h('span', { class: 'attach-name-tail' }, chars.slice(cut).join('')),
  ];
}

function drawing(bitmap, props) {
  const canvas = h('canvas', { ...props, width: bitmap.width, height: bitmap.height });
  canvas.getContext('2d').drawImage(bitmap, 0, 0);
  return canvas;
}

function fileGlyph(name) {
  const extension = /\.([a-z0-9]{1,4})$/i.exec(name)?.[1].toUpperCase();
  return [icon('file'), extension && h('span', { class: 'attach-extension' }, extension)];
}

/** 풀 수 없는 그림은 파일처럼 보인다. 닫히는 중인 줄은 보이던 그대로 둔다. */
async function showPreview(box, { id, name }, attach, isMounted) {
  try {
    const bitmap = await attach.preview(id);
    if (isMounted()) box.replaceChildren(drawing(bitmap, { class: 'attach-thumb' }));
  } catch {
    box.dataset.kind = 'file';
    box.replaceChildren(...fileGlyph(name).filter(Boolean));
  }
}

function createChip(upload, key, attach, isMounted) {
  const { id, name, kind } = upload;
  const isSmall = isNewTopic(key);
  const picture = h('span', { class: 'attach-picture', data: { kind }, 'aria-hidden': 'true' },
    kind === 'image' ? icon('photo') : isSmall ? icon('file') : fileGlyph(name));
  if (kind === 'image' && !isSmall) showPreview(picture, upload, attach, isMounted);
  const title = h('span', { class: 'attach-name' });
  const detail = h('span', {});
  const retry = h('button', { class: 'attach-button press tap', type: 'button', testid: 'attach-retry', on: { click: () => attach.retry(key, id) } }, icon('retry'));
  const remove = h('button', { class: 'attach-button press tap', type: 'button', testid: 'attach-remove', on: { click: () => attach.remove(key, id) } }, icon('close'));
  const node = h('li', { class: 'attach-item', testid: 'attach-item' }, picture,
    h('span', { class: 'attach-text' }, title, h('span', { class: 'attach-detail' }, icon('warning'), detail)),
    retry, remove);
  let shownName = null;

  /** 이름은 JPEG로 바꾸거나 서버가 고치면 달라진다. */
  function rename(next) {
    if (next === shownName) return;
    shownName = next;
    title.replaceChildren(...nameParts(next));
    retry.setAttribute('aria-label', `다시 올리기 ${next}`);
    remove.setAttribute('aria-label', `첨부 빼기 ${next}`);
  }

  return {
    node,
    update({ name: now, state, size, error }, locked) {
      rename(now);
      node.dataset.state = state;
      detail.textContent = state === 'failed' ? textOf(error) : state === 'ready' ? sizeText(size) : isSmall ? '읽는 중…' : '올리는 중…';
      retry.hidden = state !== 'failed';
      retry.disabled = locked;
      remove.disabled = locked;
    },
  };
}

/**
 * 첨부 줄과 숨은 파일 고르기 칸.
 * @param {() => string|null} readKey 지금 쓰는 draftKey. 상태가 바뀔 때마다 다시 읽는다
 * @returns {{pick: () => void, destroy: () => void}} pick은 누름 처리 안에서 불러야 고르는 창이 열린다
 */
export function mountStrip(root, { attach, store }, readKey) {
  let chips = new Map();                   // 칩 id → {node, update}
  let shown = { key: null, uploads: NONE, locked: false };
  let refused = { key: null, text: '' };
  let mounted = true;
  let picked = null;                       // 고르는 창을 연 때의 초안. 고르는 사이 주제가 바뀌어도 그 초안에 붙인다
  const input = h('input', { class: 'attach-input', type: 'file', multiple: true, testid: 'attach-input', tabindex: '-1', 'aria-hidden': 'true', on: { change: takeFiles } });
  const list = h('ul', { class: 'attach-list', role: 'list', 'aria-label': '첨부' });
  const notice = h('p', { class: 'attach-notice error-text', testid: 'attach-error', role: 'alert' });
  const node = h('div', { class: 'attach-strip' }, list, notice, input);

  const current = () => ({ key: readKey(), epoch: store.get().epoch });

  function takeFiles() {
    const files = [...input.files];
    input.value = ''; // 같은 파일을 다시 골라도 change가 온다
    const { key, epoch } = picked ?? current();
    picked = null;
    if (files.length && key && epoch === store.get().epoch) attach.add(key, files);
  }

  function render() {
    const state = store.get();
    const key = readKey();
    const uploads = state.uploads[key] ?? NONE;
    const locked = isLocked(state, key);
    showNotice(key, uploads);
    if (key === shown.key && uploads === shown.uploads && locked === shown.locked) return;
    if (key !== shown.key) {
      chips = new Map();
      list.replaceChildren();
    }
    const before = key === shown.key && locked === shown.locked ? new Set(shown.uploads) : new Set();
    shown = { key, uploads, locked };
    const ids = new Set(uploads.map((item) => item.id));
    for (const [id, chip] of chips) {
      if (ids.has(id)) continue;
      chip.node.remove();
      chips.delete(id);
    }
    for (const upload of uploads) {
      if (before.has(upload)) continue;
      let chip = chips.get(upload.id);
      if (!chip) {
        chip = createChip(upload, key, attach, () => mounted);
        chips.set(upload.id, chip);
        list.append(chip.node); // 새 첨부는 언제나 끝에 붙는다
      }
      chip.update(upload, locked);
    }
    list.dataset.layout = isNewTopic(key) ? 'small' : uploads.some((item) => item.kind === 'file') ? 'column' : 'row';
  }

  function showNotice(key, uploads) {
    const guide = uploads.some((item) => item.error?.code === 'photo_unsupported') ? UNSUPPORTED_GUIDE : '';
    const text = (refused.key === key && refused.text) || guide;
    if (notice.textContent !== text) notice.textContent = text;
    notice.hidden = !text;
    list.hidden = !uploads.length;
    node.classList.toggle('attach-empty', !text && !uploads.length);
  }

  render();
  root.append(node);
  const offs = [
    store.subscribe(render),
    attach.onRefuse((key, text) => {
      refused = { key, text };
      render();
    }),
  ];
  return {
    pick() {
      picked = current();
      input.click();
    },
    /** 노드는 부모가 없앤다. 여기서 지우면 창이 닫히는 움직임보다 칩이 먼저 사라진다. */
    destroy() {
      mounted = false;
      for (const off of offs) off();
    },
  };
}

// ---- 사진 보기 ----

const clamp = (value, low, high) => Math.min(Math.max(value, low), high);

/** 손가락들의 가운데와 벌어진 거리. 하나면 거리는 0이다. */
export function grip(points) {
  const [a, b = a] = points;
  return { mid: { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }, spread: Math.hypot(a.x - b.x, a.y - b.y) };
}

/**
 * 손가락이 `start`에서 `now`로 움직인 뒤의 자리. 손가락 아래의 그림이 손가락을 따라오고, 그림 끝이 칸 안쪽으로 들어오지 않는다.
 * 좌표는 칸의 가운데에서 잰다. `box`는 확대하지 않은 그림(width, height)과 칸(roomWidth, roomHeight)의 크기다.
 */
export function follow(start, now, box) {
  const scale = start.spread && now.spread ? clamp(start.scale * now.spread / start.spread, 1, MAX_ZOOM) : start.scale;
  const along = (at, from, to, size, room) => {
    const reach = Math.max(0, (size * scale - room) / 2);
    return clamp(to - (from - at) * (scale / start.scale), -reach, reach);
  };
  return {
    scale,
    x: along(start.x, start.mid.x, now.mid.x, box.width, box.roomWidth),
    y: along(start.y, start.mid.y, now.mid.y, box.height, box.roomHeight),
  };
}

function bindZoom(stage, canvas) {
  const points = new Map();
  let view = { scale: 1, x: 0, y: 0 };
  let start = null;
  let box = null;

  const place = (event) => { points.set(event.pointerId, { x: event.clientX - box.centerX, y: event.clientY - box.centerY }); };
  const restart = () => { start = { ...view, ...grip([...points.values()]) }; };

  stage.addEventListener('pointerdown', (event) => {
    if (event.button !== 0 || points.size === 2) return;
    if (!points.size) {
      const room = stage.getBoundingClientRect();
      box = {
        centerX: room.left + room.width / 2, centerY: room.top + room.height / 2,
        roomWidth: room.width, roomHeight: room.height, width: canvas.offsetWidth, height: canvas.offsetHeight,
      };
    }
    stage.setPointerCapture(event.pointerId);
    place(event);
    restart();
  });
  stage.addEventListener('pointermove', (event) => {
    if (!points.has(event.pointerId)) return;
    place(event);
    view = follow(start, grip([...points.values()]), box);
    canvas.style.setProperty('transform', `translate(${view.x}px, ${view.y}px) scale(${view.scale})`);
  });
  const release = (event) => { if (points.delete(event.pointerId) && points.size) restart(); };
  stage.addEventListener('pointerup', release);
  stage.addEventListener('pointercancel', release);
}

/**
 * 사진 하나를 불러와 확대하고 옮겨 보는 칸. 만들면 바로 불러온다.
 * @param {{load: () => Promise<ImageBitmap>, label: string, explain?: (error: Error) => [string, string]|null, ownsBitmap?: boolean}} options
 *   explain은 오류의 제목과 설명이다. null이면 여기의 문구를 쓴다.
 *   ownsBitmap은 받은 그림이 이 칸의 것인지다. 캐시의 그림을 닫으면 다시 열 때 그릴 수 없다.
 */
export function createPhotoStage({ load, label, explain = () => null, ownsBitmap = false }) {
  let isOpen = true;
  let canvas = null;
  const node = h('div', { class: 'attach-stage', testid: 'photo-view', tabindex: '-1' });
  show();

  /** 누른 단추가 사라지기 전에 초점을 칸으로 옮긴다. 초점이 화면 밖으로 나가면 Esc로 닫히지 않는다. */
  function reload() {
    node.focus({ preventScroll: true });
    show();
  }

  async function show() {
    node.replaceChildren(h('p', { class: 'attach-message', role: 'status' }, '사진을 불러오는 중…'));
    let bitmap;
    try {
      bitmap = await load();
      if (!isOpen) return;
      canvas = drawing(bitmap, { class: 'attach-photo', role: 'img', 'aria-label': label });
      node.replaceChildren(canvas);
      bindZoom(node, canvas);
    } catch (error) {
      if (!isOpen) return;
      const [title, detail] = explain(error) ?? ['사진을 불러오지 못했어요', textOf(error)];
      node.replaceChildren(h('div', { class: 'attach-message', testid: 'photo-error', role: 'alert' },
        h('p', {}, title), h('p', { class: 'dim-text' }, detail),
        RETRYABLE_KINDS.includes(error.kind) && h('button', { class: 'btn press attach-reload', type: 'button', testid: 'photo-retry', on: { click: reload } }, '다시 불러오기')));
    } finally {
      if (ownsBitmap) bitmap?.close();
    }
  }

  return {
    node,
    /** 늦게 온 사진은 그리지 않는다. */
    destroy() {
      isOpen = false;
      if (!ownsBitmap || !canvas) return;
      canvas.width = 0; // 사파리는 canvas의 메모리를 늦게 놓는다
      canvas.height = 0;
    },
  };
}

function mountPhoto(body, { topicId, attachment }, { attach }) {
  const { node, destroy } = createPhotoStage({ load: () => attach.image(topicId, attachment), label: `보낸 사진 ${attachment.name}` });
  body.append(node);
  return destroy;
}

export const sheets = {
  photo: { title: ({ attachment }) => attachment.name, kind: 'full', mount: mountPhoto },
};
