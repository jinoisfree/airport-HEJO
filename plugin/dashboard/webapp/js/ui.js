// 창(state.sheet), 짧은 안내(state.toast), 확인(state.confirm)을 여닫는다. 그리기는 views/sheet.js와 views/notify.js가 맡는다.

const TOAST_MS = { info: 4000, error: 6000 };

/** @param {{store: object, setTimeout?: Function, clearTimeout?: Function}} options */
export function createUi({ store, setTimeout = globalThis.setTimeout, clearTimeout = globalThis.clearTimeout }) {
  const listeners = new Set();
  let nextId = 1;
  let asking = null;      // {id, resolve}. 답을 기다리는 확인 하나
  let toastTimer = null;
  let guard = () => true;

  /** store의 알림은 다음 프레임에 온다. 창과 뒤 화면 막기는 누른 그 순간에 바뀌어야 초점이 새지 않는다. */
  function apply(change) {
    const before = store.get();
    store.update(change);
    const now = store.get();
    if (now.sheet !== before.sheet || now.confirm !== before.confirm) for (const fn of [...listeners]) fn(now);
  }

  function settle(value) {
    const { resolve } = asking;
    asking = null;
    resolve(value);
  }

  // 로그아웃처럼 상태가 통째로 바뀌어 확인 창이 사라지면 '아니요'로 끝낸다.
  store.subscribe((state) => { if (asking && state.confirm?.id !== asking.id) settle(false); });

  return {
    open: (name, arg = null) => apply((state) => ({ ...state, sheet: { name, arg } })),
    close: () => apply((state) => (state.sheet ? { ...state, sheet: null } : state)),

    toast(text, { tone = 'info' } = {}) {
      const id = nextId++;
      clearTimeout(toastTimer);
      store.update((state) => ({ ...state, toast: { id, text, tone } }));
      toastTimer = setTimeout(() => store.update((state) => (state.toast?.id === id ? { ...state, toast: null } : state)), TOAST_MS[tone]);
    },

    /** 확인 창. 누르지 않고 닫히면 false다. @returns {Promise<boolean>} */
    confirm({ title, body = '', action, danger = false }) {
      if (asking) settle(false);
      const id = nextId++;
      return new Promise((resolve) => {
        asking = { id, resolve };
        apply((state) => ({ ...state, confirm: { id, title, body, action, danger } }));
      });
    },
    /** 확인 창의 두 버튼이 부른다. */
    answer(value) {
      const waiting = asking;
      asking = null;
      apply((state) => (state.confirm ? { ...state, confirm: null } : state));
      waiting?.resolve(value);
    },

    /** 지금 창을 닫아도 되는가. 새 주제를 보내는 중처럼 결과를 기다릴 때는 false다. */
    canClose: () => guard(),
    setGuard(fn) { guard = fn; },
    /** 창이나 확인이 바뀐 직후 동기로 부른다. 먼저 등록한 것이 먼저 불린다. */
    onChange(fn) {
      listeners.add(fn);
      return () => { listeners.delete(fn); };
    },
  };
}
