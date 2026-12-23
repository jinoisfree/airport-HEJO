// 이벤트 스트림 전용 요청. fetch와 같은 모양(Response)을 주지만 안에서는 XMLHttpRequest로 받는다.
// 사파리 엔진의 fetch 스트림은 작은 조각이 연달아 오면 마지막 조각을 다음 바이트가 올 때까지 넘기지 않을 때가 있다.
// 그러면 승인 카드나 끝난 답이 연결 유지 신호(15초)까지 늦게 보인다. XMLHttpRequest에는 그 문제가 없다.

/** 받은 글은 요청이 끝날 때까지 메모리에 남는다. 이만큼 받으면 끝내고, events.js가 마지막 위치부터 다시 잇는다. */
export const MAX_STREAM_CHARS = 4 * 1024 * 1024;

const aborted = () => new DOMException('취소됨', 'AbortError');

/** @returns {Promise<Response>} 헤더가 오면 끝난다. 본문은 도착하는 대로 이어진다. */
export function xhrFetch(url, { headers = {}, signal } = {}) {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(aborted());
      return;
    }
    const xhr = new XMLHttpRequest();
    const encoder = new TextEncoder();
    let taken = 0;
    let output = null; // 본문 스트림의 controller
    let over = false;

    const stop = () => xhr.abort();
    function finish(error) {
      if (over) return;
      over = true;
      signal?.removeEventListener('abort', stop);
      if (error) {
        reject(error); // 헤더가 온 뒤라면 아무 일도 하지 않는다
        output?.error(error);
      } else {
        output?.close();
      }
    }
    function take() {
      if (over || !output) return;
      const text = xhr.responseText.slice(taken);
      if (!text) return;
      taken += text.length;
      output.enqueue(encoder.encode(text));
      if (taken < MAX_STREAM_CHARS) return;
      finish(null);
      xhr.abort();
    }

    xhr.open('GET', url);
    for (const [name, value] of Object.entries(headers)) xhr.setRequestHeader(name, value);
    xhr.setRequestHeader('Cache-Control', 'no-cache'); // 같은 주소의 앞 요청을 기다리거나 저장된 응답을 쓰지 않는다
    xhr.onreadystatechange = () => {
      if (xhr.readyState !== 2 || over || output) return;
      const body = new ReadableStream({
        start(controller) { output = controller; },
        cancel() {
          over = true;
          signal?.removeEventListener('abort', stop);
          xhr.abort();
        },
      });
      try {
        resolve(new Response(body, { status: xhr.status, headers: { 'Content-Type': xhr.getResponseHeader('Content-Type') || '' } }));
      } catch (error) { // 본문을 가질 수 없는 상태(204 등)
        finish(error);
        xhr.abort();
      }
    };
    xhr.onprogress = take;
    xhr.onload = () => { take(); finish(null); };
    xhr.onerror = () => finish(new TypeError('연결 실패'));
    xhr.onabort = () => finish(aborted());
    signal?.addEventListener('abort', stop, { once: true });
    xhr.send();
  });
}
