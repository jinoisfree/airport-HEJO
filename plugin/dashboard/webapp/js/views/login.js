// 로그인 화면. 로그인 전이거나 세션이 만료됐을 때만 보인다. 비밀번호는 입력칸 밖에 두지 않는다.
import { errorText } from '../contract.js';
import { h } from '../dom.js';

export function mountLogin(root, { store, session }) {
  let view = null;

  const render = () => {
    const state = store.get();
    if (state.phase !== 'login' && !state.expired) {
      if (view) view.password.value = '';
      view = null;
      root.replaceChildren();
      return;
    }
    // 입력칸은 보이는 동안 한 번만 만든다. 다시 만들면 쓰던 글자와 한글 조합이 끊긴다.
    if (!view) {
      view = createView(session);
      root.replaceChildren(view.node);
    }
    view.update(state);
  };

  render();
  const unsubscribe = store.subscribe(render);
  return () => {
    unsubscribe();
    if (view) view.password.value = '';
    view = null;
    root.replaceChildren();
  };
}

function createView(session) {
  let busy = false;

  const field = (label, props) => {
    const input = h('input', { class: 'login-input', required: true, autocapitalize: 'none', autocorrect: 'off', spellcheck: 'false', ...props });
    return { input, node: h('label', { class: 'login-field' }, h('span', {}, label), input) };
  };
  const username = field('아이디', { testid: 'login-username', type: 'text', name: 'username', autocomplete: 'username', enterkeyhint: 'next' });
  const password = field('비밀번호', { testid: 'login-password', type: 'password', name: 'password', autocomplete: 'current-password', enterkeyhint: 'go' });
  const error = h('p', { class: 'login-error error-text', testid: 'login-error', role: 'alert', hidden: true });
  const submit = h('button', { class: 'btn btn-primary login-submit', type: 'submit', testid: 'login-submit' }, '로그인');
  const lead = h('p', { class: 'login-lead', role: 'status' });
  const retry = h('button', { class: 'btn', type: 'button', testid: 'logout-retry', on: { click: retryLogout } }, '다시 시도');
  const unconfirmed = h('div', { class: 'login-unconfirmed', role: 'status', hidden: true },
    h('p', {}, '서버에서 로그아웃됐는지 확인하지 못했어요.'), retry);

  const form = h('form', { class: 'login-form', testid: 'login-form', method: 'post', on: { submit: onSubmit } },
    username.node, password.node, error, submit);
  const node = h('section', { class: 'login-screen', 'aria-label': '로그인' },
    h('div', { class: 'login-box' },
      h('h1', { class: 'login-brand' }, 'HEJO'), lead, unconfirmed, form));

  function setBusy(value) {
    busy = value;
    // disabled로 잠그면 초점이 빠져 키보드가 닫힌다.
    username.input.readOnly = value;
    password.input.readOnly = value;
    submit.disabled = value;
    retry.disabled = value;
    form.setAttribute('aria-busy', String(value));
  }

  function showError(text) {
    error.textContent = text;
    error.hidden = !text;
  }

  async function onSubmit(event) {
    event.preventDefault();
    if (busy) return;
    setBusy(true);
    submit.textContent = '로그인 중…';
    showError('');
    let failure = null;
    try {
      await session.login({ username: username.input.value.trim(), password: password.input.value });
    } catch (caught) {
      failure = caught;
    }
    password.input.value = '';
    submit.textContent = '로그인';
    setBusy(false);
    if (failure) {
      showError(errorText(failure));
      if (failure.code === 'invalid_credentials') password.input.focus();
    }
  }

  async function retryLogout() {
    if (busy) return;
    setBusy(true);
    try {
      await session.logout();
    } finally {
      setBusy(false);
    }
  }

  return {
    node,
    password: password.input,
    update(state) {
      const text = state.expired ? '로그인이 만료됐어요. 쓰던 글은 그대로 있어요' : 'Hermes 계정으로 로그인해 주세요.';
      if (lead.textContent !== text) lead.textContent = text;
      lead.classList.toggle('login-expired', state.expired);
      unconfirmed.hidden = !state.logoutUnconfirmed;
    },
  };
}
