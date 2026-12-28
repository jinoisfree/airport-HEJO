import assert from 'node:assert/strict';
import { test } from 'node:test';
import { ApiError } from '../../dashboard/webapp/js/api.js';
import { createAttach, isLocked, photoSize } from '../../dashboard/webapp/js/attach.js';
import { LIMITS } from '../../dashboard/webapp/js/contract.js';
import { clearPrivate, createStore } from '../../dashboard/webapp/js/store.js';
import { createPhotoStage, follow, grip, mountStrip, sheets, sizeText } from '../../dashboard/webapp/js/views/attachments.js';

const MIB = 1024 * 1024;
const NEW = 'new:p1';
const settle = async () => { for (let i = 0; i < 30; i += 1) await new Promise((resolve) => { setImmediate(resolve); }); };

/** 자리마다 바이트가 다른 파일. 나누어 읽은 순서나 경계가 틀리면 드러난다. */
class FakeFile {
  constructor(name, type, size, from = 0) { Object.assign(this, { name, type, size, from }); }
  slice(start, end) { return new FakeFile(this.name, this.type, Math.min(end, this.size) - start, this.from + start); }
  base64() {
    const bytes = Buffer.alloc(this.size);
    for (let i = 0; i < bytes.length; i += 1) bytes[i] = (this.from + i) % 251;
    return bytes.toString('base64');
  }
}
const photo = (name, size = 10) => new FakeFile(name, 'image/png', size);
const paper = (name, size = 10) => new FakeFile(name, 'application/pdf', size);
const heic = (name, size = 10) => new FakeFile(name, 'image/heic', size);
const TEN = photo('', 10).base64();
const many = (count, make) => Array.from({ length: count }, (_, i) => make(`${i + 1}`));

const u16 = (value) => [value >> 8, value & 0xFF];
const u32 = (value) => [...u16(value >>> 16), ...u16(value & 0xFFFF)];
const pngFile = (width, height) => Uint8Array.from([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, ...u32(13), 0x49, 0x48, 0x44, 0x52, ...u32(width), ...u32(height), 8, 2, 0, 0, 0, ...u32(0)]);
/** JPEG의 구간 하나. 길이에는 길이를 적은 2바이트가 들어간다. */
const part = (kind, body) => [0xFF, kind, ...u16(body.length + 2), ...body];
/** 크기를 적은 구간(SOF). 세로가 먼저다. */
const frame = (kind, width, height) => part(kind, [8, ...u16(height), ...u16(width), 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1]);
const scan = [...part(0xDA, [3, 1, 0, 2, 0x11, 3, 0x11, 0, 63, 0]), 1, 2, 3, 0xFF, 0xD9];
const jpegFile = (...parts) => Uint8Array.from([0xFF, 0xD8, ...parts.flat(), ...scan]);
const jfif = part(0xE0, [0x4A, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0]);
/** 앞에 160×120의 작은 사진이 통째로 든 EXIF 구간 */
const exif = part(0xE1, [0x45, 0x78, 0x69, 0x66, 0, 0, ...jpegFile(jfif, frame(0xC0, 160, 120))]);

/** 올리기와 사진 읽기는 붙잡아 두고 시험이 ok·fail로 끝낸다. */
function setup() {
  const store = createStore();
  const uploads = [];
  const reads = [];
  const files = [];
  const bitmaps = [];
  const refusals = [];
  const forgetters = [];
  const held = (calls, call) => new Promise((resolve, reject) => {
    calls.push({
      ...call,
      ok: async (value) => { resolve(value); await settle(); },
      fail: async (kind, code = null) => { reject(new ApiError({ kind, code })); await settle(); },
    });
  });
  const env = {
    store, uploads, reads, files, bitmaps, refusals, unreadable: new Set(), undecodable: new Set(), size: [100, 50], pauses: 0,
    canvases: [], drawArea: Infinity, saveArea: Infinity, jpegSize: 10, saving: null, topics: [],
    chips: (key = 't1') => store.get().uploads[key] ?? [],
    states: (key = 't1') => env.chips(key).map((item) => `${item.name}:${item.state}`),
    open: () => bitmaps.filter((item) => !item.closed).length,
    async add(files, key = 't1') { env.attach.add(key, files); await settle(); },
    finish: (index, id = `att_${index}`) => {
      const { body } = uploads[index];
      return uploads[index].ok({ id, name: body.name, mime: body.mime, size: 10, kind: body.mime.startsWith('image/') ? 'image' : 'file' });
    },
    async logout() {
      for (const fn of forgetters) fn();
      store.update(clearPrivate);
      await settle();
    },
  };
  const session = {
    async request(call) {
      const { epoch } = store.get();
      const result = { ok: false, stale: false, value: null, error: null };
      try {
        result.value = await call();
        result.ok = true;
      } catch ({ kind, code }) {
        result.error = { kind, code };
      }
      result.stale = store.get().epoch !== epoch;
      return result;
    },
    onForget(fn) { forgetters.push(fn); return () => {}; },
    topicOf: (id) => env.topics.find((topic) => topic.id === id) ?? null,
  };
  const api = {
    uploadAttachment: (topicId, body) => held(uploads, { topicId, body }),
    attachment: (topicId, id) => held(reads, { topicId, id }),
    artifactFile: (id, version) => held(files, { id, version }),
  };
  class FileReader {
    readAsDataURL(file) {
      setImmediate(() => {
        if (env.unreadable.has(file.name)) return this.onerror();
        this.result = `data:${file.type};base64,${file.base64()}`;
        this.onload();
      });
    }
  }
  async function createImageBitmap(source, options) {
    if (env.undecodable.has(source.name)) throw new Error('풀 수 없음');
    const [width, height] = options ? [options.resizeWidth, options.resizeHeight] : env.size;
    const bitmap = { width, height, source, closed: false, close() { this.closed = true; } };
    bitmaps.push(bitmap);
    return bitmap;
  }
  /** `drawArea`보다 넓으면 그릴 수 없고 `saveArea`보다 넓으면 저장할 수 없다. `saving`이 배열이면 저장을 붙잡아 둔다. */
  function createElement(tag) {
    assert.equal(tag, 'canvas');
    const canvas = {
      width: 300, height: 150, drawn: [], saved: [],
      getContext: () => (canvas.width * canvas.height > env.drawArea ? null
        : { drawImage: (bitmap, x, y, width, height) => canvas.drawn.push([bitmap.closed, x, y, width, height]) }),
      toBlob(done, type, quality) {
        canvas.saved.push([canvas.width, canvas.height, type, quality]);
        const blob = canvas.width * canvas.height > env.saveArea ? null : new FakeFile('blob', type, env.jpegSize);
        if (env.saving) env.saving.push(() => done(blob));
        else setImmediate(done, blob);
      },
    };
    env.canvases.push(canvas);
    return canvas;
  }
  let id = 0;
  env.attach = createAttach({
    api, store, session, newId: () => `u${(id += 1)}`, window: { FileReader, createImageBitmap, document: { createElement } },
    timers: { set: (fn) => { env.pauses += 1; return setImmediate(fn); }, clear: clearImmediate },
  });
  env.attach.onRefuse((key, text) => refusals.push([key, text]));
  env.refused = () => refusals.at(-1);
  return env;
}

// ---- 한도 ----

test('파일 하나는 16 MiB까지이고 빈 파일은 받지 않는다', async () => {
  const env = setup();
  await env.add([paper('꼭 맞음.pdf', LIMITS.attachBytes)]);
  assert.deepEqual(env.refused(), ['t1', '']);
  await env.add([paper('넘음.pdf', LIMITS.attachBytes + 1)]);
  assert.deepEqual(env.refused(), ['t1', '넘음.pdf: 파일 하나는 16MB까지 올릴 수 있어요.']);
  await env.add([paper('빔.pdf', 0)]);
  assert.deepEqual(env.refused(), ['t1', '빔.pdf: 빈 파일은 올릴 수 없어요.']);
  assert.deepEqual(env.chips().map((item) => item.name), ['꼭 맞음.pdf']);
});

test('이미지는 10장, 모두 합쳐 20개까지이고 넘은 것만 빠진다', async () => {
  const env = setup();
  await env.add([...many(11, photo), paper('a.pdf')]);
  assert.deepEqual(env.refused(), ['t1', '이미지는 한 메시지에 10개까지 붙일 수 있어요.']);
  assert.deepEqual(env.chips().map((item) => item.name), ['1', '2', '3', '4', '5', '6', '7', '8', '9', '10', 'a.pdf']);
  await env.add(many(9, paper));
  assert.equal(env.chips().length, 20);
  assert.deepEqual(env.refused(), ['t1', '']);
  await env.add([paper('b.pdf')]);
  assert.equal(env.chips().length, 20);
  assert.deepEqual(env.refused(), ['t1', '첨부는 한 메시지에 20개까지 붙일 수 있어요.']);
});

test('이미지는 서버처럼 mime의 앞부분으로 가른다. 형식을 모르면 일반 파일이다', async () => {
  const env = setup();
  await env.add([new FakeFile('a.png', 'IMAGE/PNG', 1), new FakeFile('b.xyz', '', 1)]);
  assert.deepEqual(env.chips().map(({ kind, mime }) => [kind, mime]), [['image', 'IMAGE/PNG'], ['file', 'application/octet-stream']]);
});

test('합계 16 MiB는 한 요청에 모두 싣는 새 주제에서만 본다', async () => {
  const env = setup();
  await env.add([paper('a', 10 * MIB), paper('b', 6 * MIB)], NEW);
  assert.deepEqual(env.states(NEW), ['a:ready', 'b:ready']);
  await env.add([paper('c', 1)], NEW);
  assert.deepEqual(env.refused(), [NEW, 'c: 한 번에 보내는 첨부는 모두 합쳐 16MB까지예요.']);
  assert.equal(env.chips(NEW).length, 2);
  await env.add([paper('a', 10 * MIB), paper('b', 10 * MIB)]);
  assert.equal(env.chips().length, 2);
});

test('이름은 1~255자로 맞추고 확장자를 남긴다', async () => {
  const env = setup();
  await env.add([photo(`${'가'.repeat(300)}.jpeg`), photo('  '), photo('나'.repeat(255))]);
  const names = env.chips().map((item) => item.name);
  assert.deepEqual(names, [`${'가'.repeat(250)}.jpeg`, '첨부', '나'.repeat(255)]);
});

// ---- 올리기 ----

test('고른 차례로 하나씩 올리고 계약의 본문만 보낸다', async () => {
  const env = setup();
  await env.add([photo('a.png'), paper('b.pdf')]);
  await env.add([paper('c.pdf')]);
  assert.deepEqual(env.states(), ['a.png:uploading', 'b.pdf:reading', 'c.pdf:reading']);
  assert.deepEqual(env.uploads.map(({ topicId, body }) => [topicId, body]), [['t1', { name: 'a.png', mime: 'image/png', data_base64: TEN }]]);
  assert.equal(env.attach.ready('t1'), false);
  await env.finish(0);
  assert.deepEqual(env.states(), ['a.png:ready', 'b.pdf:uploading', 'c.pdf:reading']);
  await env.finish(1);
  await env.finish(2);
  assert.deepEqual(env.uploads.map((call) => call.body.name), ['a.png', 'b.pdf', 'c.pdf']);
  assert.equal(env.attach.ready('t1'), true);
});

test('큰 파일은 나누어 읽어도 한 번에 바꾼 것과 같다', async () => {
  const env = setup();
  const file = paper('큰.pdf', 5 * MIB + 1);
  await env.add([file]);
  assert.ok(env.uploads[0].body.data_base64 === file.base64());
});

test('실패해도 다음 파일은 올라가고, 다시 올리면 같은 파일을 보낸다', async () => {
  const env = setup();
  await env.add([photo('a.png'), photo('b.png')]);
  await env.uploads[0].fail('network', 'timeout');
  assert.deepEqual(env.chips()[0].error, { kind: 'network', code: 'timeout' });
  assert.deepEqual(env.states(), ['a.png:failed', 'b.png:uploading']);
  await env.finish(1);
  assert.equal(env.attach.ready('t1'), false);
  env.attach.retry('t1', env.chips()[1].id); // 실패하지 않은 것은 다시 올리지 않는다
  env.attach.retry('t1', env.chips()[0].id);
  env.attach.retry('t1', env.chips()[0].id);
  await settle();
  assert.deepEqual(env.uploads.map((call) => call.body.name), ['a.png', 'b.png', 'a.png']);
  assert.equal(env.chips()[0].error, null);
  await env.finish(2);
  assert.deepEqual(env.attach.take('t1').map((item) => item.id), ['att_2', 'att_1']);
});

test('실패한 칩은 개수에 세지 않지만, 그 자리를 채운 뒤에는 다시 올릴 수 없다', async () => {
  const env = setup();
  await env.add(many(10, photo));
  await env.uploads[0].fail('server');
  await env.add([photo('더.png')]);
  assert.equal(env.chips().length, 11);
  env.attach.retry('t1', env.chips()[0].id);
  assert.equal(env.chips()[0].state, 'failed');
  assert.deepEqual(env.refused(), ['t1', '이미지는 한 메시지에 10개까지 붙일 수 있어요.']);
  env.attach.remove('t1', env.chips()[10].id);
  env.attach.retry('t1', env.chips()[0].id);
  assert.equal(env.chips()[0].state, 'reading');
});

test('읽지 못한 파일은 보내지 않고 실패로 남는다', async () => {
  const env = setup();
  env.unreadable.add('a.pdf');
  await env.add([paper('a.pdf'), paper('b.pdf')]);
  assert.deepEqual(env.states(), ['a.pdf:failed', 'b.pdf:uploading']);
  assert.equal(env.chips()[0].error.code, 'file_unreadable');
  assert.deepEqual(env.uploads.map((call) => call.body.name), ['b.pdf']);
});

test('올리는 중 지우면 늦은 응답은 버리고 다음 것을 올린다', async () => {
  const env = setup();
  await env.add([photo('a.png'), photo('b.png')]);
  env.attach.remove('t1', env.chips()[0].id);
  await env.finish(0);
  assert.deepEqual(env.states(), ['b.png:uploading']);
  await env.finish(1);
  assert.deepEqual(env.attach.take('t1'), [{ id: 'att_1', name: 'b.png', mime: 'image/png', size: 10, kind: 'image' }]);
});

test('올리는 중 주제를 바꿔도 고른 초안에만 남고, 두 주제는 서로 기다리지 않는다', async () => {
  const env = setup();
  await env.add([photo('a.png')]);
  env.store.update((state) => ({ ...state, topicId: 't2' }));
  await env.add([photo('b.png')], 't2');
  await env.finish(1);
  await env.finish(0);
  assert.deepEqual([env.states('t1'), env.states('t2')], [['a.png:ready'], ['b.png:ready']]);
});

test('take는 다 올린 것만 넘기고 칩과 축소본을 비운다', async () => {
  const env = setup();
  await env.add([photo('a.png'), photo('b.png')]);
  await env.finish(0);
  assert.equal(env.open(), 2);
  assert.deepEqual(env.attach.take('t1').map((item) => item.name), ['a.png']);
  await settle();
  assert.deepEqual([env.states(), env.open()], [['b.png:uploading'], 1]);
  env.attach.clear('t1');
  await settle();
  assert.deepEqual([env.store.get().uploads, env.open()], [{}, 0]);
  assert.deepEqual(env.attach.take('t1'), []);
});

test('지워진 주제라는 답을 받으면 그 주제의 첨부만 모두 비우고 더 올리지 않는다', async () => {
  const env = setup();
  await env.add([photo('a.png'), photo('b.png'), paper('c.pdf')]);
  await env.add([photo('d.png')], 't2');
  await env.uploads[0].fail('not_found', 'topic_not_found');
  assert.deepEqual([env.states('t1'), env.states('t2'), env.open()], [[], ['d.png:uploading'], 1]);
  assert.deepEqual(env.refused(), ['t1', '대상을 찾지 못했어요. 지워졌을 수 있어요.']);
  assert.deepEqual(env.uploads.map((call) => call.body.name), ['a.png', 'd.png']);
});

test('올리는 중 clear하면 남은 파일을 올리지 않고 늦은 응답을 버린다', async () => {
  const env = setup();
  await env.add([photo('a.png'), photo('b.png')]);
  env.attach.clear('t1');
  await env.finish(0);
  assert.deepEqual([env.store.get().uploads, env.uploads.length, env.open()], [{}, 1, 0]);
});

// ---- HEIC ----

test('HEIC는 원본 크기의 JPEG로 바꿔 올리고 그림과 canvas를 바로 놓는다', async () => {
  const env = setup();
  env.size = [4032, 3024];
  env.jpegSize = 20;
  await env.add([heic('IMG_1.HEIC'), new FakeFile('b.heif', '', 10), new FakeFile('c', 'image/heic-sequence', 10), new FakeFile(`${'가'.repeat(255)}`, 'IMAGE/HEIF', 10)]);
  assert.deepEqual(env.chips().map((item) => item.kind), ['image', 'image', 'image', 'image']);
  assert.deepEqual(env.uploads[0].body, { name: 'IMG_1.jpg', mime: 'image/jpeg', data_base64: photo('', 20).base64() });
  const [canvas] = env.canvases;
  assert.deepEqual([canvas.drawn, canvas.saved], [[[false, 0, 0, 4032, 3024]], [[4032, 3024, 'image/jpeg', .92]]]);
  assert.deepEqual([canvas.width, canvas.height, env.open()], [0, 0, 4], '칩의 축소본만 남는다');
  const { name, mime, size } = env.chips()[0];
  assert.deepEqual([name, mime, size], ['IMG_1.jpg', 'image/jpeg', 20]);
  await env.uploads[0].fail('network');
  for (const index of [1, 2, 3]) await env.finish(index);
  assert.deepEqual(env.uploads.map((call) => call.body.name), ['IMG_1.jpg', 'b.jpg', 'c.jpg', `${'가'.repeat(251)}.jpg`]);
  env.attach.retry('t1', env.chips()[0].id);
  await settle();
  assert.deepEqual([env.uploads[4].body, env.canvases.length], [env.uploads[0].body, 4], '다시 올릴 때 또 바꾸지 않는다');
});

test('canvas가 담지 못할 만큼 큰 HEIC는 비율대로 줄인다', async () => {
  const sizes = async (limits) => {
    const env = setup();
    Object.assign(env, { size: [8064, 6048], ...limits });
    await env.add([heic('a.heic')]);
    return { drawn: env.canvases[0].drawn.map((call) => call.slice(3)), state: env.states(), open: env.open() };
  };
  const first = [8064, 6048];
  const second = [4729, 3547];
  const third = [2364, 1773];
  assert.deepEqual(await sizes({ saveArea: 4096 * 4096 }), { drawn: [first, second], state: ['a.jpg:uploading'], open: 1 });
  assert.deepEqual(await sizes({ drawArea: 4096 * 1024 }), { drawn: [third], state: ['a.jpg:uploading'], open: 1 });
  assert.deepEqual(await sizes({ saveArea: 0 }), { drawn: [first, second, third], state: ['a.heic:failed'], open: 1 });
  assert.deepEqual(await sizes({ drawArea: 0 }), { drawn: [], state: ['a.heic:failed'], open: 1 }, '까만 그림을 보내지 않는다');
});

test('바꾸지 못한 HEIC는 올리지 않고 실패로 남으며, 다시 누르면 다시 바꾼다', async () => {
  const env = setup();
  env.undecodable.add('a.heic');
  await env.add([heic('a.heic'), photo('b.png')]);
  assert.deepEqual(env.states(), ['a.heic:failed', 'b.png:uploading']);
  assert.deepEqual(env.chips()[0].error, { kind: 'invalid', code: 'photo_unsupported' });
  await env.finish(0);
  env.undecodable.clear();
  env.attach.retry('t1', env.chips()[0].id);
  await settle();
  assert.deepEqual(env.uploads.map((call) => call.body.name), ['b.png', 'a.jpg']);
});

test('HEIC의 크기 한도는 바뀐 크기로, 개수 한도는 고를 때 본다', async () => {
  const env = setup();
  env.jpegSize = 4 * MIB;
  await env.add([heic('a.heic', 20 * MIB)]);
  assert.deepEqual(env.states(), ['a.jpg:uploading']);
  await env.finish(0);
  env.jpegSize = LIMITS.attachBytes + 1;
  await env.add([heic('b.heic', 1)]);
  assert.deepEqual([env.states(), env.refused()], [['a.jpg:ready'], ['t1', 'b.jpg: 파일 하나는 16MB까지 올릴 수 있어요.']]);
  env.jpegSize = 4 * MIB;
  await env.add([paper('c.pdf', 10 * MIB), heic('d.heic', 8 * MIB), heic('e.heic', 1)], NEW);
  assert.deepEqual(env.states(NEW), ['c.pdf:ready', 'd.jpg:ready']);
  assert.deepEqual(env.refused(), [NEW, 'e.jpg: 한 번에 보내는 첨부는 모두 합쳐 16MB까지예요.']);
  assert.deepEqual((await env.attach.inline(NEW)).map(({ name, mime }) => [name, mime]), [['c.pdf', 'application/pdf'], ['d.jpg', 'image/jpeg']]);
  await env.add([...many(10, photo), heic('넘음.heic'), heic('빔.heic', 0)], 't3');
  assert.equal(env.chips('t3').length, 10);
  assert.deepEqual(env.refused(), ['t3', '빔.heic: 빈 파일은 올릴 수 없어요.']);
});

test('새 주제의 첨부 합계에 변환 대기 중인 HEIC 원본 크기를 더하지 않는다', async () => {
  const env = setup();
  env.jpegSize = 4 * MIB;
  await env.add([heic('a.heic', 14 * MIB), heic('b.heic', 14 * MIB), paper('c.pdf', 8 * MIB)], NEW);
  assert.deepEqual(env.states(NEW), ['a.jpg:ready', 'b.jpg:ready', 'c.pdf:ready']);
  assert.deepEqual(env.refused(), [NEW, '']);
  await env.add([paper('d.pdf', 1)], NEW);
  assert.equal(env.chips(NEW).length, 3);
  assert.deepEqual(env.refused(), [NEW, 'd.pdf: 한 번에 보내는 첨부는 모두 합쳐 16MB까지예요.']);
});

test('HEIC를 바꾸는 사이 지우거나 로그아웃하면 결과를 버린다', async () => {
  const env = setup();
  env.saving = [];
  env.jpegSize = LIMITS.attachBytes + 1; // 버리지 않으면 지운 사진의 한도 안내가 뜬다
  await env.add([heic('a.heic'), heic('b.heic')]);
  env.attach.remove('t1', env.chips()[0].id);
  env.saving.shift()();
  await settle();
  assert.deepEqual([env.states(), env.uploads.length, env.canvases.length, env.refused()], [['b.heic:reading'], 0, 2, ['t1', '']]);
  await env.logout();
  await env.add([photo('새.png')]);
  env.saving.shift()();
  await settle();
  assert.deepEqual([env.states(), env.uploads.map((call) => call.body.name)], [['새.png:uploading'], ['새.png']]);
  assert.deepEqual([env.open(), env.refused()], [1, ['t1', '']]);
  assert.ok(env.canvases.every((canvas) => canvas.width === 0 && canvas.height === 0));
});

test('HEIC를 바꿀 차례가 오기 전에 지우면 바꾸지 않고 다음 것을 올린다', async () => {
  const env = setup();
  env.attach.add('t1', [heic('a.heic'), photo('b.png')]);
  env.attach.remove('t1', env.chips()[0].id);
  await settle();
  assert.deepEqual([env.states(), env.canvases.length], [['b.png:uploading'], 0]);
});

// ---- 새 주제 ----

test('새 주제는 읽기만 하고 inline이 요청에 실을 모양으로 준다', async () => {
  const env = setup();
  await env.add([photo('a.png'), paper('b.pdf')], NEW);
  assert.deepEqual([env.states(NEW), env.uploads.length], [['a.png:ready', 'b.pdf:ready'], 0]);
  const expected = [{ name: 'a.png', mime: 'image/png', data_base64: TEN }, { name: 'b.pdf', mime: 'application/pdf', data_base64: TEN }];
  assert.deepEqual(await env.attach.inline(NEW), expected);
  assert.equal(env.chips(NEW).length, 2, '거절되면 고쳐 쓸 수 있게 칩을 둔다');
  env.unreadable.add('c.pdf');
  await env.add([paper('c.pdf')], NEW);
  await assert.rejects(env.attach.inline(NEW), { code: 'file_unreadable' });
  assert.deepEqual(await env.attach.inline('new:p2'), []);
});

test('새 주제의 결과를 모르는 동안은 첨부를 바꾸지 못한다', async () => {
  const env = setup();
  await env.add([photo('a.png')], NEW);
  const [{ id }] = env.chips(NEW);
  const setStart = (state) => env.store.update((s) => ({ ...s, starts: state ? { p1: { state } } : {} }));
  for (const state of ['sending', 'unknown', 'expired']) {
    setStart(state);
    env.attach.remove(NEW, id);
    await env.add([photo('b.png')], NEW);
    assert.deepEqual(env.states(NEW), ['a.png:ready'], state);
    assert.equal(isLocked(env.store.get(), 'new:p2'), false);
    assert.equal(isLocked(env.store.get(), 'p1'), false);
  }
  setStart('failed');
  env.attach.remove(NEW, id);
  assert.deepEqual(env.states(NEW), []);
});

// ---- 로그아웃 ----

test('로그아웃하면 칩·그림·안내를 버리고 늦은 응답을 섞지 않는다', async () => {
  const env = setup();
  await env.add([photo('a.png'), photo('b.png'), photo('빔.png', 0)]);
  await env.add([photo('c.png')], NEW);
  await env.logout();
  assert.deepEqual([env.store.get().uploads, env.open(), env.refused()], [{}, 0, [null, '']]);
  // 다음 사용자가 같은 주제에서 바로 올려도 앞 사용자의 요청을 기다리지 않는다.
  await env.add([photo('새.png')]);
  assert.deepEqual(env.uploads.map((call) => call.body.name), ['a.png', '새.png']);
  await env.finish(0);
  assert.deepEqual(env.states(), ['새.png:uploading']);
  await env.finish(1, 'att_new');
  assert.deepEqual(env.attach.take('t1').map((item) => item.id), ['att_new']);
  assert.equal(env.uploads.length, 2);
});

test('파일을 읽는 사이 로그아웃하면 보내지 않는다', async () => {
  const env = setup();
  env.attach.add('t1', [photo('a.png')]);
  await env.logout();
  assert.deepEqual([env.uploads.length, env.store.get().uploads, env.open()], [0, {}, 0]);
});

// ---- 그림 ----

test('축소본은 그림에만 만들고, 풀 수 없으면 null이며 올리기를 막지 않는다', async () => {
  const env = setup();
  env.size = [4000, 1000];
  env.undecodable.add('b.tiff');
  await env.add([photo('a.png'), new FakeFile('b.tiff', 'image/tiff', 1), paper('c.pdf')]);
  const [a, b, c] = await Promise.all(env.chips().map((item) => env.attach.preview(item.id)));
  assert.deepEqual([a.width, a.height, b, c], [168, 42, null, null]);
  assert.equal(env.open(), 1, '줄이기 전의 큰 그림은 바로 버린다');
  await env.finish(0);
  assert.equal(env.uploads[1].body.name, 'b.tiff');
});

test('보낸 사진은 한 번만 받아 원본 바이트 그대로 풀고 크면 줄인다', async () => {
  const env = setup();
  env.size = [4096, 1024];
  const bytes = Uint8Array.from({ length: 900_000 }, (_, i) => (i * 31) % 256);
  const both = [env.attach.image('t1', { id: 'att_1' }), env.attach.image('t1', { id: 'att_1' })];
  await settle();
  assert.deepEqual(env.reads.map(({ topicId, id }) => [topicId, id]), [['t1', 'att_1']]);
  await env.reads[0].ok({ mime: 'image/jpeg', data_base64: Buffer.from(bytes).toString('base64') });
  const [first, second] = await Promise.all(both);
  assert.equal(first, second);
  assert.deepEqual([first.width, first.height], [2048, 512]);
  assert.deepEqual(new Uint8Array(await env.bitmaps[0].source.arrayBuffer()), bytes);
  assert.ok(env.pauses >= 2, '긴 변환은 나누어 한다');
  assert.equal(await env.attach.image('t1', { id: 'att_1' }), first);
  assert.equal(env.reads.length, 1);
});

test('보낸 사진은 최근에 본 8장만 둔다', async () => {
  const env = setup();
  const view = async (id) => {
    const wait = env.attach.image('t1', { id });
    await settle();
    const call = env.reads.at(-1);
    if (call.id === id) await call.ok({ mime: 'image/png', data_base64: 'AAAA' });
    return wait;
  };
  const first = await view('1');
  const second = await view('2');
  for (const id of ['3', '4', '5', '6', '7', '8']) await view(id);
  await view('1');
  assert.equal(env.reads.length, 8);
  await view('9');
  assert.deepEqual([first.closed, second.closed, env.open()], [false, true, 8]);
  await view('2');
  assert.equal(env.reads.length, 10);
});

test('사진을 받지 못한 이유를 알리고 다음에 다시 받는다', async () => {
  const env = setup();
  const lost = assert.rejects(env.attach.image('t1', { id: 'a' }), { kind: 'not_found', code: 'attachment_not_found' });
  await settle();
  await env.reads[0].fail('not_found', 'attachment_not_found');
  await lost;
  const broken = assert.rejects(env.attach.image('t1', { id: 'a' }), { code: 'photo_undecodable' });
  await settle();
  await env.reads[1].ok({ mime: 'image/png', data_base64: '***' });
  await broken;
  assert.equal(env.reads.length, 2);
});

test('사진을 받는 사이 로그아웃하면 그림을 남기지 않는다', async () => {
  const env = setup();
  const kept = env.attach.image('t1', { id: 'a' });
  await settle();
  await env.reads[0].ok({ mime: 'image/png', data_base64: 'AAAA' });
  await kept;
  const late = assert.rejects(env.attach.image('t1', { id: 'b' }));
  await settle();
  await env.logout();
  await env.reads[1].ok({ mime: 'image/png', data_base64: 'AAAA' });
  await late;
  assert.equal(env.open(), 0);
  env.attach.image('t1', { id: 'a' }).catch(() => {});
  await settle();
  assert.equal(env.reads.length, 3, '앞 사용자가 본 사진을 다시 쓰지 않는다');
});

// ---- 파일 결과물의 사진 ----

test('가로와 세로를 파일 머리에서 읽는다. JPEG는 구간의 길이를 따라 건너뛴다', () => {
  const read = (bytes) => { const size = photoSize(bytes); return size && [size.width, size.height]; };
  assert.deepEqual(read(pngFile(9000, 6000)), [9000, 6000]);
  assert.deepEqual(read(pngFile(3_000_000_000, 1)), [3_000_000_000, 1]);
  const baseline = jpegFile(jfif, part(0xDB, Array(65).fill(1)), frame(0xC0, 4032, 3024));
  assert.deepEqual(read(baseline), [4032, 3024]);
  assert.deepEqual(read(jpegFile(jfif, frame(0xC2, 1200, 800))), [1200, 800], '점진식');
  assert.deepEqual(read(jpegFile(exif, jfif, frame(0xC0, 4032, 3024))), [4032, 3024], 'EXIF 안의 작은 사진이 아니다');
  const tables = [0xC4, 0xC8, 0xCC].map((kind) => frame(kind, 1, 1));
  assert.deepEqual(read(jpegFile(...tables, [0xFF, 0xFF], frame(0xCF, 640, 480))), [640, 480], '크기가 아닌 C4·C8·CC와 채움 FF');
  const inside = Uint8Array.from([1, 2, 3, ...pngFile(60, 40)]);
  assert.deepEqual(read(inside.subarray(3)), [60, 40]);

  const unreadable = {
    '빈 파일': [], '서명뿐인 PNG': [...pngFile(1, 1).slice(0, 8), ...Array(2000).fill(0)], '잘린 PNG': pngFile(60, 40).slice(0, 23),
    '크기가 0인 PNG': pngFile(60, 0), '크기가 0인 JPEG': jpegFile(frame(0xC0, 0, 40)), '크기 앞에서 잘린 JPEG': jpegFile(exif, jfif).slice(0, exif.length + 10),
    '크기 도중에 잘린 JPEG': baseline.slice(0, baseline.length - scan.length - 12), '크기 없이 그림이 온 JPEG': jpegFile(jfif),
    '크기가 그림 뒤에 있는 JPEG': [...jpegFile(jfif), ...frame(0xC0, 60, 40)], '길이가 틀린 JPEG': [0xFF, 0xD8, 0xFF, 0xE0, 0, 0, ...frame(0xC0, 60, 40)],
    'PDF': [0x25, 0x50, 0x44, 0x46, 0x2D, ...Array(40).fill(0x31)],
  };
  for (const [name, bytes] of Object.entries(unreadable)) assert.equal(photoSize(Uint8Array.from(bytes)), null, name);
});

/** 결과물의 사진을 `bytes`로 받는다. */
async function openFile(env, bytes, mime = 'image/png') {
  const image = env.attach.fileImage({ id: 'art_1', version: 2, mime });
  image.catch(() => {});
  await settle();
  await env.files.at(-1).ok({ name: '현장.png', bytes });
  return image;
}

test('파일 결과물의 사진은 받은 바이트 그대로 풀고 줄이며, 간직하지 않는다', async () => {
  const env = setup();
  env.size = [4032, 3024];
  const bytes = jpegFile(jfif, frame(0xC0, 4032, 3024));
  const first = await openFile(env, bytes, 'image/jpeg');
  assert.deepEqual([env.files[0].id, env.files[0].version, first.width, first.height], ['art_1', 2, 2048, 1536]);
  const { source } = env.bitmaps[0];
  assert.deepEqual([source.type, new Uint8Array(await source.arrayBuffer())], ['image/jpeg', bytes]);
  assert.equal(env.open(), 1, '줄이기 전의 큰 그림은 바로 버린다');
  assert.notEqual(await openFile(env, bytes), first);
  assert.equal(env.files.length, 2);
});

test('5,000만 화소를 넘는 사진은 풀지 않고 크기를 알린다', async () => {
  const env = setup();
  for (const bytes of [pngFile(10_000, 5000), jpegFile(frame(0xC0, 8064, 6048))]) await openFile(env, bytes);
  assert.equal(env.bitmaps.length, 2, '한도까지와 아이폰의 4,800만 화소 사진은 연다');
  env.bitmaps.length = 0;
  for (const [bytes, width, height] of [[pngFile(10_000, 5001), 10_000, 5001], [jpegFile(exif, frame(0xC2, 9000, 6000)), 9000, 6000]]) {
    await assert.rejects(openFile(env, bytes), { kind: 'invalid', code: 'photo_too_large', width, height });
  }
  assert.equal(env.bitmaps.length, 0);
});

test('크기를 읽을 수 없으면 풀지 않고, 풀 수 없으면 깨진 파일이다. 받지 못한 이유는 그대로 알린다', async () => {
  const env = setup();
  await assert.rejects(openFile(env, pngFile(60, 40).slice(0, 20)), { kind: 'invalid', code: 'photo_damaged' });
  assert.equal(env.bitmaps.length, 0);
  env.undecodable.add(undefined); // 받은 사진에는 이름이 없다
  await assert.rejects(openFile(env, pngFile(60, 40)), { kind: 'invalid', code: 'photo_damaged' });
  env.undecodable.clear();
  const lost = assert.rejects(env.attach.fileImage({ id: 'art_1', version: 1, mime: 'image/png' }), { kind: 'network', code: null });
  await settle();
  await env.files.at(-1).fail('network');
  await lost;
  assert.equal((await openFile(env, pngFile(60, 40))).closed, false, '앞의 실패가 다음 사진을 막지 않는다');
  const late = assert.rejects(env.attach.fileImage({ id: 'art_1', version: 1, mime: 'image/png' }));
  await settle();
  await env.logout();
  await env.files.at(-1).ok({ name: '현장.png', bytes: pngFile(60, 40) });
  await late;
  assert.equal(env.bitmaps.length, 1, '받는 사이 로그아웃하면 풀지 않는다');
});

// ---- 화면 ----

/** 화면 모듈이 쓰는 만큼만 흉내 낸 노드. */
class FakeNode {
  constructor(tag, text = '') { Object.assign(this, { tag, text, children: [], parent: null, dataset: {}, attributes: {}, on: {}, classList: { toggle() {} } }); }
  get textContent() { return this.text + this.children.map((child) => child.textContent).join(''); }
  set textContent(text) { this.children = []; this.text = text; }
  append(...nodes) { for (const node of nodes) { node.remove(); node.parent = this; this.children.push(node); } }
  replaceChildren(...nodes) { this.textContent = ''; this.append(...nodes); }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter((child) => child !== this); this.parent = null; }
  setAttribute(name, value) { this.attributes[name] = value; }
  addEventListener(type, fn) { this.on[type] = fn; }
  focus() {}
  getContext() { return { drawImage(bitmap) { if (bitmap.closed) throw new Error('닫힌 그림'); } }; }
  find(match) { return [...(match(this) ? [this] : []), ...this.children.flatMap((child) => child.find(match))]; }
  ids(testid) { return this.find((node) => node.dataset.testid === testid); }
}
globalThis.Node = FakeNode;
globalThis.document = {
  createElement: (tag) => new FakeNode(tag),
  createTextNode: (text) => new FakeNode('#text', text),
  importNode: (node) => node,
  getElementById: () => ({ content: { querySelector: (selector) => new FakeNode(`svg${selector}`) } }),
};

/** 상태가 화면에 알려질 때까지. 프레임이 없으면 store는 타이머로 알린다. */
const painted = async () => { await settle(); await new Promise((resolve) => { setTimeout(resolve, 5); }); };

function strip(env, key = 't1') {
  const root = new FakeNode('div');
  const { destroy } = mountStrip(root, { attach: env.attach, store: env.store }, () => key);
  return {
    root, destroy,
    names: () => root.ids('attach-item').map((node) => node.find((child) => child.attributes['aria-label'] || child.className === 'attach-name').map((child) => child.attributes['aria-label'] ?? child.textContent)),
    pictures: () => root.find((node) => node.className === 'attach-picture').map((node) => node.children[0].tag),
    notice: () => root.ids('attach-error')[0].textContent,
  };
}

test('줄을 정리해도 칩은 부모가 없앨 때까지 보이던 그대로 남는다', async () => {
  const env = setup();
  const view = strip(env);
  await env.add([photo('a.png'), photo('b.png')]);
  assert.deepEqual(view.pictures(), ['canvas', 'canvas']);
  let release;
  const { preview } = env.attach;
  env.attach.preview = async (id) => { await new Promise((resolve) => { release = resolve; }); return preview(id); };
  await env.add([photo('늦음.png')]);
  const icon = view.pictures()[2];
  assert.match(icon, /photo/);
  view.destroy();
  env.attach.clear('t1');
  release();
  await painted();
  assert.deepEqual(view.pictures(), ['canvas', 'canvas', icon], '늦게 온 축소본이 파일 그림으로 바꾸지 않는다');
  assert.deepEqual(view.names().map(([name]) => name), ['a.png', 'b.png', '늦음.png']);
  await env.add([photo('c.png'), photo('빔.png', 0)]);
  await painted();
  assert.deepEqual([view.root.ids('attach-item').length, view.notice()], [3, ''], '더는 상태를 따라가지 않는다');
});

test('칩의 이름은 JPEG로 바뀐 뒤를 따르고, 바꾸지 못하면 고칠 방법을 알린다', async () => {
  const env = setup();
  const view = strip(env);
  env.undecodable.add('b.heic');
  await env.add([heic('a.heic'), heic('b.heic')]);
  await env.finish(0);
  await painted();
  assert.deepEqual(view.names(), [['a.jpg', '다시 올리기 a.jpg', '첨부 빼기 a.jpg'], ['b.heic', '다시 올리기 b.heic', '첨부 빼기 b.heic']]);
  assert.match(view.root.ids('attach-item')[1].textContent, /보낼 수 없는 사진 형식이에요\.$/);
  const guide = '이 사진 형식은 보낼 수 없어요. 아이폰 설정 > 카메라 > 포맷에서 ‘높은 호환성’을 고르거나 다른 사진을 골라 주세요.';
  assert.equal(view.notice(), guide);
  await env.add([paper('빔.pdf', 0)]);
  assert.equal(view.notice(), '빔.pdf: 빈 파일은 올릴 수 없어요.');
  await env.add([]);
  assert.equal(view.notice(), guide);
  env.attach.remove('t1', env.chips()[1].id);
  await painted();
  assert.equal(view.notice(), '');
});

const SECRET = '시크릿 대화에는 파일과 사진을 붙일 수 없어요.';

test('시크릿 주제에서 고르거나 붙여 넣은 파일과 사진은 칩도 올리기도 없이 이유가 보인다 (AC-7.5)', async () => {
  const env = setup();
  env.topics = [{ id: 't1', secret: true }, { id: 't2' }];
  const view = strip(env);
  const [input] = view.root.ids('attach-input');
  input.files = [photo('a.png'), heic('b.heic'), paper('c.pdf')];
  input.on.change();
  await painted();
  assert.deepEqual([env.chips(), env.uploads.length, env.bitmaps.length, view.notice()], [[], 0, 0, SECRET], '고르기');
  await env.add([photo('붙여 넣음.png')]);
  assert.deepEqual([env.chips(), env.uploads.length, view.notice()], [[], 0, SECRET], '붙여 넣기');

  await env.add([paper('일반.pdf')], 't2');
  assert.deepEqual([env.refused(), env.uploads.map(({ topicId }) => topicId)], [['t2', ''], ['t2']], '일반 주제는 그대로 올린다');
  await env.add([paper('새 주제.pdf')], NEW);
  assert.deepEqual([env.refused(), env.states(NEW)], [[NEW, ''], ['새 주제.pdf:ready']], '새 주제 카드는 여기서 막지 않는다');
});

test('시크릿인 줄 모를 때 붙여 실패한 파일은 알게 된 뒤 다시 올리지 않는다 (AC-7.5)', async () => {
  const env = setup();
  await env.add([paper('a.pdf')]);
  await env.uploads[0].fail('invalid', 'invalid_request');
  env.topics = [{ id: 't1', secret: true }];
  env.attach.retry('t1', env.chips()[0].id);
  await settle();
  assert.deepEqual([env.refused(), env.uploads.length], [['t1', SECRET], 1]);
});

test('파일 고르기 칸은 종류를 정하지 않는다. HEIC를 달라고 하면 아이폰이 JPEG로 바꿔 주지 않는다', () => {
  const [input] = strip(setup()).root.ids('attach-input');
  assert.deepEqual([input.attributes.type, input.attributes.multiple, 'accept' in input.attributes], ['file', '', false]);
});

test('사진을 불러오지 못하면 버튼으로 다시 불러온다. 다시 해도 안 되는 오류에는 버튼이 없다', async () => {
  const env = setup();
  const body = new FakeNode('div');
  const close = sheets.photo.mount(body, { topicId: 't1', attachment: { id: 'att_1', name: '바다.png' } }, { attach: env.attach });
  await settle();
  await env.reads[0].fail('network');
  assert.match(body.ids('photo-error')[0].textContent, /^사진을 불러오지 못했어요서버에 연결하지 못했어요/);
  const [retry] = body.ids('photo-retry');
  assert.equal(retry.textContent, '다시 불러오기');
  retry.on.click();
  assert.deepEqual([body.textContent, body.ids('photo-error').length], ['사진을 불러오는 중…', 0]);
  await settle();
  await env.reads[1].ok({ mime: 'image/png', data_base64: 'AAAA' });
  assert.deepEqual(body.ids('photo-view')[0].children.map((node) => node.tag), ['canvas']);
  close();
  sheets.photo.mount(body, { topicId: 't1', attachment: { id: 'att_2', name: '산.png' } }, { attach: env.attach });
  await settle();
  await env.reads[2].fail('not_found', 'attachment_not_found');
  assert.deepEqual([body.ids('photo-error').length, body.ids('photo-retry').length], [1, 0]);
});

test('채팅 사진은 닫았다 다시 열어도 보이고, 풀 수 없으면 이유를 알린다', async () => {
  const env = setup();
  const open = (id) => {
    const body = new FakeNode('div');
    return { body, close: sheets.photo.mount(body, { topicId: 't1', attachment: { id, name: '바다.png' } }, { attach: env.attach }) };
  };
  const drawn = ({ body }) => body.ids('photo-view')[0].children.map((node) => node.tag);
  const first = open('att_1');
  await settle();
  await env.reads[0].ok({ mime: 'image/png', data_base64: 'AAAA' });
  assert.deepEqual(drawn(first), ['canvas']);
  first.close();
  const second = open('att_1');
  await settle();
  assert.deepEqual([drawn(second), env.reads.length, env.open()], [['canvas'], 1, 1]);
  second.close();

  const late = open('att_2');
  await settle();
  late.close();
  await env.reads[1].ok({ mime: 'image/png', data_base64: 'AAAA' });
  assert.deepEqual(drawn(late), ['p'], '닫은 뒤 온 사진은 그리지 않는다');
  const again = open('att_2');
  await settle();
  assert.deepEqual([drawn(again), env.reads.length], [['canvas'], 2], '늦게 온 사진도 다음에 열 때 쓴다');

  const broken = open('att_3');
  await settle();
  await env.reads[2].ok({ mime: 'image/png', data_base64: '***' });
  assert.equal(broken.body.ids('photo-error')[0].textContent, '사진을 불러오지 못했어요이 기기에서 볼 수 없는 그림이에요.');
  assert.equal(broken.body.ids('photo-retry').length, 0);
});

test('결과물 사진은 그린 뒤에도, 늦게 와서 버린 뒤에도 그림을 남기지 않는다', async () => {
  const env = setup();
  const open = () => {
    const { node, destroy } = createPhotoStage({ load: () => env.attach.fileImage({ id: 'art_1', version: 1, mime: 'image/png' }), label: '사진 현장.png', ownsBitmap: true });
    return { node, destroy, tags: () => node.children.map((child) => child.tag) };
  };
  const photo = open();
  await settle();
  await env.files[0].fail('network');
  photo.node.ids('photo-retry')[0].on.click();
  await settle();
  await env.files[1].ok({ name: '현장.png', bytes: pngFile(100, 50) });
  assert.deepEqual([photo.tags(), env.bitmaps.length, env.open()], [['canvas'], 1, 0]);
  const [canvas] = photo.node.children;
  assert.equal(canvas.attributes['aria-label'], '사진 현장.png');
  photo.destroy();
  assert.deepEqual([canvas.width, canvas.height], [0, 0]);

  const late = open();
  await settle();
  late.destroy();
  await env.files[2].ok({ name: '현장.png', bytes: pngFile(100, 50) });
  assert.deepEqual([late.tags(), env.bitmaps.length, env.open()], [['p'], 2, 0]);
});

test('사진 칸은 설명할 오류만 제 문구로 바꾼다', async () => {
  const errors = [{ kind: 'invalid', code: 'photo_damaged' }, { kind: 'network', code: null }];
  const { node } = createPhotoStage({
    load: async () => { throw errors.shift(); }, label: '사진',
    explain: ({ code }) => (code === 'photo_damaged' ? ['제목', '설명'] : null),
  });
  await settle();
  assert.deepEqual([node.ids('photo-error')[0].textContent, node.ids('photo-retry').length], ['제목설명', 0]);
  const other = createPhotoStage({ load: async () => { throw errors.shift(); }, label: '사진', explain: () => null });
  await settle();
  assert.match(other.node.ids('photo-error')[0].textContent, /^사진을 불러오지 못했어요서버에 연결하지 못했어요/);
  assert.equal(other.node.ids('photo-retry').length, 1);
});

// ---- 화면의 계산 ----

test('크기 글자는 맥과 같다', () => {
  assert.deepEqual([999, 1024, 1536, MIB, 1.25 * MIB, 16 * MIB].map(sizeText), ['999B', '1KB', '1.5KB', '1MB', '1.3MB', '16MB']);
});

test('두 손가락 사이의 점이 그 자리에 머물고, 그림 끝이 칸 안으로 들어오지 않는다', () => {
  const box = { width: 300, height: 400, roomWidth: 300, roomHeight: 600 };
  const move = (view, from, to) => {
    const { scale, x, y } = follow({ ...view, ...grip(from) }, grip(to), box);
    return { scale, x: x + 0, y: y + 0 }; // -0과 0을 같게 본다
  };
  const rest = { scale: 1, x: 0, y: 0 };
  const zoomed = move(rest, [{ x: 40, y: 50 }, { x: 60, y: 50 }], [{ x: 20, y: 50 }, { x: 80, y: 50 }]);
  assert.deepEqual(zoomed, { scale: 3, x: -100, y: -100 });
  assert.equal(move(rest, [{ x: 40, y: 0 }, { x: 60, y: 0 }], [{ x: -900, y: 0 }, { x: 900, y: 0 }]).scale, 5);
  assert.deepEqual(move(zoomed, [{ x: 0, y: 0 }, { x: 60, y: 0 }], [{ x: 0, y: 0 }, { x: 1, y: 0 }]), rest);
  // 한 손가락은 옮기기만 한다. 칸보다 작은 방향으로는 움직이지 않는다.
  const drag = (view, x, y) => move(view, [{ x: 0, y: 0 }], [{ x, y }]);
  assert.deepEqual(drag(rest, 50, 50), rest);
  assert.deepEqual(drag(zoomed, 30, 10), { scale: 3, x: -70, y: -90 });
  assert.deepEqual(drag(zoomed, 9000, -9000), { scale: 3, x: 300, y: -300 });
});
