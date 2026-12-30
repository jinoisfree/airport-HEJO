// 아이폰 알림을 표시하고 누름을 앱에 전한다. 그 밖의 일은 하지 않는다(계약 1.13절 4번, 6절 아이폰 알림).
const ANSWER_MS = 1500;
const UNREADABLE = 'HEJO · 확인할 것이 있어요';

self.addEventListener('install', () => { self.skipWaiting(); });
self.addEventListener('activate', (event) => { event.waitUntil(self.clients.claim()); });

self.addEventListener('push', (event) => {
  const { id, title, body, topic_id: topicId, badge } = read(event.data);
  event.waitUntil(Promise.all([show({ id, title, body, topicId }), mark(badge)]));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil(open(event.notification.data?.topicId ?? null));
});

function read(data) {
  try {
    const value = data.json();
    return value !== null && typeof value === 'object' ? value : {};
  } catch {
    return {};
  }
}

const isText = (value) => typeof value === 'string' && value !== '';

/** 표시하지 않는 푸시를 받으면 iOS가 권한을 거둘 수 있다. 본문을 읽지 못해도 언제나 하나를 표시한다. */
async function show({ id, title, body, topicId }) {
  if (!isText(title)) return self.registration.showNotification(UNREADABLE);
  const options = { body: isText(body) ? body : '', data: { topicId: isText(topicId) ? topicId : null } };
  if (isText(id)) options.tag = id;
  try {
    await self.registration.showNotification(title, options);
  } catch {
    await self.registration.showNotification(UNREADABLE);
  }
  // 복귀 전에 알림을 지워도 열린 웹앱이 같은 카드를 배너로 또 표시하지 않게 한다.
  if (isText(id) && (id.startsWith('card:') || id.startsWith('choice:'))) {
    for (const app of await appWindows()) {
      try {
        app.postMessage({ type: 'cardShown', id });
      } catch {
        // 목록을 읽은 사이 창이 닫혀도 남은 창에 전한다.
      }
    }
  }
}

/** 앱 아이콘의 숫자. 바꾸지 못해도 알림은 그대로 표시한다. */
async function mark(count) {
  if (!Number.isInteger(count) || count < 0) return;
  try {
    if (count) await self.navigator.setAppBadge(count);
    else await self.navigator.clearAppBadge();
  } catch {
    // 숫자를 지원하지 않는 기기
  }
}

async function appWindows() {
  const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
  return all.filter((item) => item.url.startsWith(self.registration.scope));
}

async function open(topicId) {
  const windows = await appWindows();
  const app = windows.find((item) => item.focused) ?? windows.find((item) => item.visibilityState === 'visible') ?? windows[0];
  if (app) {
    bring(app); // 뒤에 있던 앱은 앞으로 와야 답할 수 있으므로 끝나기를 기다리지 않는다.
    if (await tell(app, topicId)) return;
  }
  await self.clients.openWindow(topicId ? `./index.html#topic=${encodeURIComponent(topicId)}` : './index.html');
}

async function bring(app) {
  try {
    await app.focus();
  } catch {
    // 앞으로 가져오지 못해도 주제는 전한다.
  }
}

/** 앱이 받았다고 답하면 true. 새로 고침 없이 그 대화를 열게 하려고 주소 대신 글로 전한다. */
function tell(app, topicId) {
  return new Promise((resolve) => {
    const { port1, port2 } = new MessageChannel();
    const finish = (isAnswered) => {
      clearTimeout(timer);
      port1.close();
      resolve(isAnswered);
    };
    const timer = setTimeout(finish, ANSWER_MS, false);
    port1.onmessage = () => finish(true);
    app.postMessage({ type: 'open', topicId }, [port2]);
  });
}
