// DOM 표시 도우미. 문자열은 항상 글자(textContent)로 들어가고 HTML로 해석되지 않는다.

export function setText(node, text) {
  if (node.textContent !== text) node.textContent = text;
}

/** 사파리는 터치도 click에서 mouse로 알릴 수 있다(WebKit 282988). 자판 클릭에는 앞의 터치를 잇지 않는다. */
export function bindSend(button, submit) {
  let touched = false;
  button.addEventListener('pointerdown', (event) => { touched = event.pointerType === 'touch'; });
  button.addEventListener('pointercancel', () => { touched = false; });
  button.addEventListener('click', (event) => {
    const touch = event.pointerType === 'touch' || (touched && event.detail > 0);
    touched = false;
    submit(touch);
  });
}

/** 맥 AvatarPalette와 같은 다섯 색의 번호(FNV-1a 32비트). 색은 base.css의 data-color에 있다. */
export function avatarColor(profile) {
  let hash = 2166136261;
  for (const byte of new TextEncoder().encode(profile)) hash = Math.imul(hash ^ byte, 16777619) >>> 0;
  return hash % 5;
}

/**
 * h('button', {class: 'btn', testid: 'composer-send', on: {click: fn}, type: 'button'}, '보내기')
 * - class, testid, data(객체), on(객체), text는 특별한 키다. 값이 null·undefined·false인 속성은 넣지 않는다.
 * - style과 on* 속성은 받지 않는다(CSP). 이벤트는 `on`으로만 단다.
 */
export function h(tag, props, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props || {})) {
    if (value === null || value === undefined || value === false) continue;
    if (key === 'class') node.className = value;
    else if (key === 'testid') node.dataset.testid = value;
    else if (key === 'text') node.textContent = value;
    else if (key === 'data') for (const [name, item] of Object.entries(value)) node.dataset[name] = item;
    else if (key === 'on') for (const [name, fn] of Object.entries(value)) node.addEventListener(name, fn);
    else if (key === 'value' || key === 'checked' || key === 'disabled') node[key] = value;
    else if (key === 'style' || /^on/i.test(key)) throw new Error(`h(): ${key} 속성은 쓰지 않는다`);
    else node.setAttribute(key, value === true ? '' : String(value));
  }
  append(node, children);
  return node;
}

export function append(node, children) {
  for (const child of [children].flat(Infinity)) {
    if (child === null || child === undefined || child === false) continue;
    node.append(child instanceof Node ? child : document.createTextNode(String(child)));
  }
  return node;
}

/** 'YYYY-MM-DDTHH:MM:SSZ' → 이 기기 시각의 짧은 글자. 오늘이면 시각만, 아니면 날짜와 시각. */
export function shortTime(value, now = new Date()) {
  const date = new Date(value);
  if (!value || Number.isNaN(date.getTime())) return '';
  const time = `${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}`;
  return date.toDateString() === now.toDateString() ? time : `${date.getMonth() + 1}월 ${date.getDate()}일 ${time}`;
}

/** index.html의 #icons 템플릿에서 그림 하나를 복제한다. 크기는 글자 크기를 따르고 색은 글자색이다. @returns {SVGElement} */
export function icon(name) {
  const source = document.getElementById('icons')?.content.querySelector(`[data-icon="${name}"]`);
  if (!source) throw new Error(`icon(): ${name} 그림이 없다`);
  const node = document.importNode(source, true);
  node.setAttribute('aria-hidden', 'true');
  return node;
}
