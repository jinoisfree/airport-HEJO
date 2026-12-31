// 창(state.sheet), 서랍(state.drawer), 짧은 안내(state.toast), 확인(state.confirm)을 여닫는다. 그리기는 views/의 sheet.js, drawer.js, notify.js가 맡는다.

const TOAST_MS = { info: 4000, error: 6000 };

/** @param {{store: object, setTimeout?: Function, clearTimeout?: Function}} options */
export function createUi({ store, setTimeout = globalThis.setTimeout, clearTimeout = globalThis.clearTimeout }) {
  const listeners = new Set();
  let nextId = 1;
  let asking = null;      // {id, resolve, answer, keepOpen}. 답을 기다리는 확인 하나
  let toastTimer = null;
  let guard = () => true;

  /** store의 알림은 다음 프레임에 온다. 창과 뒤 화면 막기는 누른 그 순간에 바뀌어야 초점이 새지 않는다. */
  function apply(change) {
    const before = store.get();
    store.update(change);
    const now = store.get();
    if (['sheet', 'confirm', 'drawer'].some((key) => now[key] !== before[key])) for (const fn of [...listeners]) fn(now);
  }

  const canDraw = ({ phase, sheet, confirm, artifact }) => phase === 'ready' && !sheet && !confirm && !artifact;

  function settle(value) {
    const { resolve } = asking;
    asking = null;
    resolve(value);
  }

  // 로그아웃처럼 상태가 통째로 바뀌어 확인 창이 사라지면 '아니요'로 끝낸다.
  store.subscribe((state) => { if (asking && state.confirm?.id !== asking.id) settle(false); });

  return {
    open: (name, arg = null) => apply((state) => ({ ...state, sheet: { name, arg } })),
    close: ({ all = false } = {}) => apply((state) => (
      state.sheet ? { ...state, sheet: all ? null : state.sheet.arg?.returnTo ?? null } : state)),

    /**
     * 서랍. 'left'는 최근 대화와 프로젝트, 'right'는 지금 프로젝트의 주제라 열린 프로젝트가 없으면 열리지 않는다.
     * 창·확인·결과물이 덮고 있거나 로그인 전에도 열리지 않는다. 열린 서랍 위에 창을 여는 것은 된다.
     */
    openDrawer: (side = 'left') => apply((state) => (
      !state.drawer && canDraw(state) && (side === 'left' || state.projectId !== null) ? { ...state, drawer: side } : state)),
    closeDrawer: () => apply((state) => (state.drawer ? { ...state, drawer: false } : state)),

    toast(text, { tone = 'info' } = {}) {
      const id = nextId++;
      clearTimeout(toastTimer);
      store.update((state) => ({ ...state, toast: { id, text, tone } }));
      toastTimer = setTimeout(() => store.update((state) => (state.toast?.id === id ? { ...state, toast: null } : state)), TOAST_MS[tone]);
    },

    /** 쓰던 글 복구처럼 직접 답해야 하는 창은 다른 확인과 서로 밀어내지 않는다. 같은 종류의 갱신은 허용한다. */
    async confirm({ title, body = '', action, danger = false, keepOpen = false }) {
      const { epoch } = store.get();
      while (asking && asking.keepOpen !== keepOpen) {
        await asking.answer;
        if (store.get().epoch !== epoch) return false;
      }
      if (asking) settle(false);
      const id = nextId++;
      let resolve;
      const answer = new Promise((done) => { resolve = done; });
      asking = { id, resolve, answer, keepOpen };
      apply((state) => ({ ...state, confirm: { id, title, body, action, danger } }));
      return answer;
    },
    /** 확인 창의 두 버튼이 부른다. */
    answer(value) {
      const waiting = asking;
      asking = null;
      apply((state) => (state.confirm ? { ...state, confirm: null } : state));
      waiting?.resolve(value);
    },

    /** 알림을 열 때 직접 답해야 하는 확인이나 처리 중인 창을 닫지 않는다. */
    canClose: () => !asking?.keepOpen && guard(),
    setGuard(fn) { guard = fn; },
    /** 창이나 확인, 서랍이 바뀐 직후 동기로 부른다. 먼저 등록한 것이 먼저 불린다. */
    onChange(fn) {
      listeners.add(fn);
      return () => { listeners.delete(fn); };
    },
  };
}
