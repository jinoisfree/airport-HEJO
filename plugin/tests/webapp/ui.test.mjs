import assert from 'node:assert/strict';
import { test } from 'node:test';
import { clearPrivate, createStore } from '../../dashboard/webapp/js/store.js';
import { createUi } from '../../dashboard/webapp/js/ui.js';

const settled = () => new Promise((resolve) => { setTimeout(resolve, 5); });

function setup() {
  const store = createStore();
  const timers = new Map();
  let id = 0;
  const ui = createUi({ store, setTimeout: (fn, ms) => { timers.set(++id, { fn, ms }); return id; }, clearTimeout: (key) => timers.delete(key) });
  return { store, ui, timers };
}

test('창은 한 번에 하나이고 바뀐 순간 등록한 차례로 알린다', () => {
  const { store, ui } = setup();
  const seen = [];
  ui.onChange((state) => seen.push(['가', state.sheet?.name ?? null]));
  const off = ui.onChange((state) => seen.push(['나', state.sheet?.name ?? null]));
  ui.open('topics');
  off();
  ui.open('model', { topicId: 't' });
  assert.deepEqual(store.get().sheet, { name: 'model', arg: { topicId: 't' } });
  ui.close();
  ui.close();
  assert.deepEqual(seen, [['가', 'topics'], ['나', 'topics'], ['가', 'model'], ['가', null]]);
});

test('안내는 저절로 사라지고, 새 안내의 시간을 앞 안내가 줄이지 않는다', () => {
  const { store, ui, timers } = setup();
  ui.toast('하나');
  const first = [...timers.values()][0].fn;
  ui.toast('둘', { tone: 'error' });
  assert.equal(timers.size, 1);
  first();
  assert.deepEqual([store.get().toast.text, store.get().toast.tone], ['둘', 'error']);
  [...timers.values()][0].fn();
  assert.equal(store.get().toast, null);
});

test('확인은 고른 답으로 끝나고 상태를 비운다', async () => {
  const { store, ui } = setup();
  const yes = ui.confirm({ title: '지울까요?', action: '지우기', danger: true });
  assert.deepEqual({ ...store.get().confirm, id: 0 }, { id: 0, title: '지울까요?', body: '', action: '지우기', danger: true });
  ui.answer(true);
  assert.equal(await yes, true);
  assert.equal(store.get().confirm, null);
});

test('새 확인이 뜨거나 로그아웃하면 앞의 확인은 아니요로 끝난다', async () => {
  const { store, ui } = setup();
  const first = ui.confirm({ title: '하나', action: '예' });
  const second = ui.confirm({ title: '둘', action: '예' });
  assert.equal(await first, false);
  assert.equal(store.get().confirm.title, '둘');
  store.update(clearPrivate);
  await settled();
  assert.equal(await second, false);
});

test('닫아도 되는지는 창 부품이 정한다', () => {
  const { ui } = setup();
  assert.equal(ui.canClose(), true);
  ui.setGuard(() => false);
  assert.equal(ui.canClose(), false);
});
