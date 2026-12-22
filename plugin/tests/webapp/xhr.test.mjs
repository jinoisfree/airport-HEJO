import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';
import { ApiError, createApi } from '../../dashboard/webapp/js/api.js';
import { MAX_STREAM_CHARS, xhrFetch } from '../../dashboard/webapp/js/xhr.js';

/** 브라우저의 XMLHttpRequest 중 xhr.js가 쓰는 부분. 시험이 서버 쪽 일을 직접 일으킨다. */
class FakeXhr {
  static last = null;
  constructor() { FakeXhr.last = this; this.readyState = 0; this.status = 0; this.responseText = ''; this.sent = {}; this.aborts = 0; }
  open(method, url) { this.method = method; this.url = url; this.readyState = 1; }
  setRequestHeader(name, value) { this.sent[name] = value; }
  getResponseHeader() { return this.type; }
  send() { this.running = true; }
  abort() { this.aborts += 1; if (!this.running) return; this.running = false; this.onabort(); }
  head(status = 200, type = 'text/event-stream; charset=utf-8') { this.status = status; this.type = type; this.readyState = 2; this.onreadystatechange(); }
  bytes(text) { this.responseText += text; this.readyState = 3; this.onreadystatechange(); this.onprogress(); }
  end() { this.running = false; this.readyState = 4; this.onreadystatechange(); this.onload(); }
  fail() { this.running = false; this.onerror(); }
}

beforeEach(() => { globalThis.XMLHttpRequest = FakeXhr; });
const decode = ({ value }) => new TextDecoder().decode(value);

test('헤더에서 응답을 주고 도착한 글을 빠짐없이 한 번씩 넘긴다', async () => {
  const opening = xhrFetch('/events', { headers: { Accept: 'text/event-stream' } });
  const xhr = FakeXhr.last;
  assert.deepEqual([xhr.method, xhr.url, xhr.sent.Accept], ['GET', '/events', 'text/event-stream']);
  xhr.head();
  const response = await opening;
  assert.equal(response.status, 200);
  assert.match(response.headers.get('Content-Type'), /^text\/event-stream/);
  const reader = response.body.getReader();
  xhr.bytes('하나');
  assert.equal(decode(await reader.read()), '하나');
  xhr.bytes('둘🙂');
  xhr.onprogress(); // 새 글이 없는 알림
  assert.equal(decode(await reader.read()), '둘🙂');
  xhr.responseText += '끝';
  xhr.end();
  assert.equal(decode(await reader.read()), '끝');
  assert.equal((await reader.read()).done, true);
});

test('취소하면 요청을 끊고 AbortError를 준다', async () => {
  const controller = new AbortController();
  const waiting = xhrFetch('/events', { signal: controller.signal });
  controller.abort();
  await assert.rejects(waiting, { name: 'AbortError' });
  assert.equal(FakeXhr.last.aborts, 1);
  await assert.rejects(xhrFetch('/events', { signal: controller.signal }), { name: 'AbortError' });

  const next = new AbortController();
  const opening = xhrFetch('/events', { signal: next.signal });
  FakeXhr.last.head();
  const reader = (await opening).body.getReader();
  const reading = reader.read();
  next.abort();
  await assert.rejects(reading, { name: 'AbortError' });
});

test('읽는 쪽이 그만두면 요청을 끊는다', async () => {
  const opening = xhrFetch('/events');
  const xhr = FakeXhr.last;
  xhr.head();
  await (await opening).body.cancel();
  assert.equal(xhr.aborts, 1);
});

test('연결이 끊기면 오류로 끝난다', async () => {
  const refused = xhrFetch('/events');
  FakeXhr.last.fail();
  await assert.rejects(refused, TypeError);

  const opening = xhrFetch('/events');
  const xhr = FakeXhr.last;
  xhr.head();
  const reader = (await opening).body.getReader();
  xhr.fail();
  await assert.rejects(reader.read(), TypeError);
});

test('많이 받으면 받은 것까지 넘기고 끝낸다', async () => {
  const opening = xhrFetch('/events');
  const xhr = FakeXhr.last;
  xhr.head();
  const reader = (await opening).body.getReader();
  xhr.bytes('a'.repeat(MAX_STREAM_CHARS));
  assert.equal((await reader.read()).value.length, MAX_STREAM_CHARS);
  assert.equal((await reader.read()).done, true);
  assert.equal(xhr.aborts, 1);
});

test('api는 이벤트만 이 길로 열고 오류를 그대로 분류한다', async () => {
  const api = createApi({ fetch: () => assert.fail('fetch로 열면 안 된다'), openStream: xhrFetch, base: 'https://example.com' });
  const opening = api.openEvents({ since: 'ab-1' });
  const xhr = FakeXhr.last;
  assert.equal(xhr.url, 'https://example.com/api/plugins/hejo_app/events?since=ab-1');
  xhr.head(410, 'application/json');
  xhr.bytes('{"error":{"code":"cursor_expired"}}');
  xhr.end();
  await assert.rejects(opening, (error) => error instanceof ApiError && error.kind === 'expired' && error.code === 'cursor_expired');
});
