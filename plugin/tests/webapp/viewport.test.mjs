import test from 'node:test';
import assert from 'node:assert/strict';
import { bindViewport } from '../../dashboard/webapp/js/viewport.js';

function target(values) {
  const listeners = new Map();
  return Object.assign({
    addEventListener(type, fn) { listeners.set(type, [...(listeners.get(type) || []), fn]); },
    removeEventListener(type, fn) { listeners.set(type, (listeners.get(type) || []).filter((item) => item !== fn)); },
    fire(type) { for (const fn of listeners.get(type) || []) fn(); },
    count: () => [...listeners.values()].flat().length,
  }, values);
}

function setup(viewport = { height: 852, offsetTop: 0, scale: 1 }, { innerHeight = 852, safeTop = '59px' } = {}) {
  const props = {};
  const root = {
    dataset: {},
    style: { setProperty(name, value) { props[name] = value; }, removeProperty(name) { delete props[name]; } },
  };
  const window = target({ innerHeight, scrollX: 0, scrollY: 0, screen: { height: 852 }, getComputedStyle: () => ({ getPropertyValue: () => safeTop }) });
  window.scrollTo = (x, y) => { window.scrollX = x; window.scrollY = y; };
  if (viewport) window.visualViewport = target(viewport);
  return { props, root, window, vv: window.visualViewport, unbind: bindViewport({ window, root }) };
}

test('처음에 보이는 높이를 넣고 키보드는 닫힌 것으로 본다', () => {
  const { props, root } = setup();
  assert.deepEqual(props, { '--app-height': '852px', '--app-top': '0px' });
  assert.equal('keyboard' in root.dataset, false);
});

test('키보드가 열리면 줄어든 높이와 위치를 따르고 닫히면 되돌린다', () => {
  const { props, root, vv } = setup();
  Object.assign(vv, { height: 516, offsetTop: 40 });
  vv.fire('resize');
  assert.deepEqual(props, { '--app-height': '516px', '--app-top': '40px' });
  assert.equal(root.dataset.keyboard, 'open');

  vv.offsetTop = 90;
  vv.fire('scroll');
  assert.equal(props['--app-top'], '90px');

  // 닫힌 뒤 offsetTop이 남아도 화면이 아래로 밀리지 않는다.
  Object.assign(vv, { height: 852, offsetTop: 24 });
  vv.fire('resize');
  assert.deepEqual(props, { '--app-height': '852px', '--app-top': '0px' });
  assert.equal('keyboard' in root.dataset, false);
});

test('도구 막대만큼만 줄면 높이는 따르되 키보드로 보지 않는다', () => {
  const { props, root, vv } = setup();
  vv.height = 792;
  vv.fire('resize');
  assert.equal(props['--app-height'], '792px');
  assert.equal('keyboard' in root.dataset, false);
});

test('iOS가 맨 아래를 비워 둔 화면에서만 홈 막대 여백을 뺀다', () => {
  const short = { height: 793, offsetTop: 0, scale: 1 };
  const old = setup(short, { innerHeight: 793 });
  assert.equal(old.root.dataset.strip, 'bottom');
  assert.equal(old.props['--app-height'], '793px'); // 띠에는 그려지지 않으므로 늘리지 않는다.
  Object.assign(old.window, { innerHeight: 852 });
  old.vv.height = 852;
  old.vv.fire('resize');
  assert.equal('strip' in old.root.dataset, false);

  // 상태 막대 아래에서 시작하는 새 아이콘과 사파리 탭은 화면 바닥까지 닿거나 위 안전 영역이 없다.
  assert.equal('strip' in setup(short, { innerHeight: 793, safeTop: '0px' }).root.dataset, false);
  assert.equal('strip' in setup(short, { innerHeight: 793, safeTop: '' }).root.dataset, false);
  assert.equal('strip' in setup().root.dataset, false);
});

test('사용자가 확대하면 레이아웃을 줄이지도 스크롤을 되돌리지도 않는다', () => {
  const { props, root, window, vv } = setup();
  Object.assign(vv, { height: 426, offsetTop: 100, scale: 2 });
  window.scrollY = 30;
  vv.fire('resize');
  vv.fire('scroll');
  assert.deepEqual(props, { '--app-height': '852px', '--app-top': '0px' });
  assert.equal('keyboard' in root.dataset, false);
  assert.equal(window.scrollY, 30);
});

test('화면을 돌리면 새 높이를 쓰고, 확대 중이면 기본값으로 돌린다', () => {
  const { props, window, vv } = setup();
  window.innerHeight = 393;
  vv.height = 393;
  window.fire('orientationchange');
  assert.equal(props['--app-height'], '393px');
  vv.scale = 2;
  window.fire('orientationchange');
  assert.deepEqual(props, {});
});

test('사파리가 밀어 올린 문서를 되돌린다', () => {
  const { window } = setup();
  window.scrollY = 120;
  window.fire('scroll');
  assert.equal(window.scrollY, 0);
});

test('해제하면 이벤트와 값을 모두 치운다', () => {
  const { props, root, window, vv, unbind } = setup();
  vv.height = 500;
  vv.fire('resize');
  unbind();
  assert.equal(window.count() + vv.count(), 0);
  assert.deepEqual(props, {});
  assert.deepEqual(root.dataset, {});
});

test('visualViewport가 없으면 CSS 기본값을 둔다', () => {
  const { props, window, unbind } = setup(null);
  assert.deepEqual(props, {});
  assert.equal(window.count(), 0);
  unbind();
});
