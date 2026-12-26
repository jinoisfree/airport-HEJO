// 아이폰 사파리는 키보드가 열려도 레이아웃 높이를 줄이지 않는다. 실제로 보이는 영역을 CSS 변수로 알린다.

// 하드웨어 자판의 도구 막대나 사파리 주소 막대의 변화는 키보드로 보지 않는다.
const KEYBOARD_MIN_PX = 120;
const ZOOMED_SCALE = 1.01;

/**
 * iOS가 홈 화면 앱의 화면을 상태 막대 높이만큼 짧게 주고 맨 아래를 비워 두는가(WebKit 313800). 그 띠에는 무엇을 그려도 보이지 않는다.
 * 상태 막대 자리까지 쓰던 때(black-translucent)에 추가한 아이콘에서만 생기고, 그때만 화면 위에 안전 영역이 있다.
 */
function hasDeadStrip(window, root) {
  const top = parseFloat(window.getComputedStyle(root).getPropertyValue('--safe-top')) || 0;
  return top > 0 && window.screen.height - window.innerHeight >= top - 1;
}

export function bindViewport({ window, root }) {
  const viewport = window.visualViewport;
  if (!viewport) return () => {}; // base.css의 기본값(100dvh)을 그대로 쓴다.

  const reset = () => {
    root.style.removeProperty('--app-height');
    root.style.removeProperty('--app-top');
    delete root.dataset.keyboard;
    delete root.dataset.strip;
  };

  const apply = () => {
    // 사용자가 확대한 동안의 높이는 키보드와 무관하므로 마지막 값을 둔다.
    if (viewport.scale > ZOOMED_SCALE) return;
    // 입력칸에 초점이 가면 사파리가 문서를 밀어 올린다. 화면은 이미 보이는 영역에 맞춰져 있다.
    if (window.scrollX || window.scrollY) window.scrollTo(0, 0);

    const covered = Math.max(0, window.innerHeight - viewport.height);
    // 키보드가 닫힌 뒤에도 offsetTop이 남는 사파리가 있어 가려진 높이를 넘지 않게 한다.
    const top = Math.min(Math.max(0, viewport.offsetTop), covered);
    root.style.setProperty('--app-height', `${viewport.height}px`);
    root.style.setProperty('--app-top', `${top}px`);
    if (covered >= KEYBOARD_MIN_PX) root.dataset.keyboard = 'open';
    else delete root.dataset.keyboard;
    if (hasDeadStrip(window, root)) root.dataset.strip = 'bottom';
    else delete root.dataset.strip;
  };

  const rotate = () => {
    if (viewport.scale > ZOOMED_SCALE) reset(); // 회전 전 높이는 더 맞지 않는다.
    else apply();
  };

  const listeners = [
    [viewport, 'resize', apply], [viewport, 'scroll', apply],
    [window, 'resize', apply], [window, 'scroll', apply], [window, 'orientationchange', rotate],
  ];
  for (const [target, type, fn] of listeners) target.addEventListener(type, fn);
  apply();

  return () => {
    for (const [target, type, fn] of listeners) target.removeEventListener(type, fn);
    reset();
  };
}

/**
 * 자판으로 옮겨 다니는 동안만 `data-keys`를 둔다. 서랍이나 창을 닫으며 초점을 돌려주면 사파리는 손으로 닫았어도 초점 테두리를 그린다.
 */
export function bindKeys({ document, root }) {
  const onKey = (event) => { if (event.key === 'Tab') root.dataset.keys = ''; };
  const onPress = () => { delete root.dataset.keys; };
  document.addEventListener('keydown', onKey, true);
  document.addEventListener('pointerdown', onPress, true);
  return () => {
    document.removeEventListener('keydown', onKey, true);
    document.removeEventListener('pointerdown', onPress, true);
  };
}
