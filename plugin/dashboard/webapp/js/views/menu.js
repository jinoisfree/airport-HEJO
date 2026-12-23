// 입력칸 위에 뜨는 @직원·/명령·/스킬 목록(맥 ComposerMentionList)과 도움말·스킬 창. 찾기와 실행은 commands.js가 한다.
import { COMMANDS, prepareSkills, suggest } from '../commands.js';
import { errorText } from '../contract.js';
import { h } from '../dom.js';

const GAP = 6;
const NAMES = Object.freeze({ mention: '직원 고르기', command: '명령 고르기', skill: '스킬 고르기' });

/** 맥 AvatarPalette의 다섯 색 가운데 하나(FNV-1a). 색 값은 menu.css에 있다. */
function avatarColor(profile) {
  let hash = 2166136261;
  for (const byte of new TextEncoder().encode(profile)) hash = Math.imul(hash ^ byte, 16777619) >>> 0;
  return hash % 5;
}

function rowContent(kind, { id, label, alias, detail }) {
  if (kind === 'mention') {
    return [
      h('span', { class: 'menu-avatar', data: { color: avatarColor(id) }, 'aria-hidden': 'true' }, [...label.trim()][0]?.toUpperCase() ?? '?'),
      h('span', { class: 'menu-label' }, label), h('span', { class: 'menu-mono' }, detail),
    ];
  }
  return [h('span', { class: 'menu-label' }, label), alias && h('span', { class: 'menu-mono' }, alias), detail && h('span', { class: 'menu-detail' }, detail)];
}

/**
 * @param {HTMLElement} anchor 목록을 바로 위에 띄울 입력 상자
 * @param {{read: () => {text: string, caret: number, members: object[], skills: object[], topicId: string|null, profile: string|null, commands: boolean},
 *   replace: (range: [number, number], text: string) => void, run: (name: string, arg: string) => void}} options
 *   글·커서·상태가 바뀔 때마다 update()를 부른다. handleKey가 참이면 그 키는 목록이 썼다.
 */
export function createMenu(anchor, { read, replace, run }) {
  const app = document.getElementById('app');
  const list = h('div', { class: 'menu', testid: 'menu', role: 'group' });
  const observer = new ResizeObserver(place);
  let shown = null;      // 지금 보이는 suggest()의 답
  let rows = [];
  let drawn = '';        // 줄을 다시 만들지 정하는 열쇠
  let typed = '';        // 고른 줄을 맨 위로 되돌릴지 정하는 열쇠
  let index = 0;
  let dismissed = null;  // Esc로 닫은 자리 {text, start}. 글이 바뀌면 풀린다

  /**
   * 새 주제 카드처럼 안에서 스크롤하는 창에서도 잘리지 않게 화면에 고정해 띄운다. 처음 보일 때와 입력 상자·화면의
   * 크기가 바뀔 때만, 배치가 끝난 뒤 그리기 전에 불린다.
   */
  function place() {
    const box = anchor.getBoundingClientRect();
    list.style.setProperty('left', `${box.left}px`);
    list.style.setProperty('top', `${box.top - GAP}px`);
    list.style.setProperty('--menu-room', `${box.top - app.getBoundingClientRect().top - GAP}px`);
    list.style.setProperty('--menu-width', `${box.width}px`);
  }

  const onScroll = (event) => { if (event.target.contains(anchor)) place(); };
  const onPress = (event) => { if (!anchor.contains(event.target)) close(); };

  function open() {
    anchor.append(list);
    observer.observe(anchor);
    observer.observe(app);
    document.addEventListener('scroll', onScroll, { capture: true, passive: true });
    document.addEventListener('pointerdown', onPress, true);
  }

  function close() {
    if (!shown) return;
    shown = null;
    list.remove();
    observer.disconnect();
    document.removeEventListener('scroll', onScroll, true);
    document.removeEventListener('pointerdown', onPress, true);
  }

  function mark(next) {
    rows[index]?.removeAttribute('aria-current');
    index = next;
    rows[index].setAttribute('aria-current', 'true');
  }

  function update() {
    const now = read();
    if (now.commands && now.text[0] === '/') prepareSkills(now.profile);
    if (dismissed && dismissed.text !== now.text) dismissed = null;
    const found = suggest(now.text, now.caret, now);
    if (!found || dismissed?.start === found.range[0]) return close();

    const wasOpen = shown !== null;
    shown = found;
    const { kind, items } = found;
    const content = JSON.stringify([kind, items]);
    const query = `${kind} ${now.text.slice(...found.range)}`;
    const isSame = wasOpen && query === typed && index < items.length;
    if (content !== drawn) {
      drawn = content;
      list.dataset.kind = kind;
      list.setAttribute('aria-label', NAMES[kind]);
      rows = items.map((item, at) => h('button', {
        class: 'menu-item press-row', type: 'button', testid: 'menu-item', data: { kind, id: item.id }, tabindex: '-1',
        'aria-label': kind === 'mention' ? `멘션 ${item.label}` : null, on: { click: () => accept(at) },
      }, rowContent(kind, item)));
      list.replaceChildren(...rows);
    }
    typed = query;
    mark(isSame ? index : 0);
    if (!isSame) list.scrollTop = 0;
    if (!wasOpen) open();
  }

  /** 누르기 직전에 글이나 커서가 바뀌었을 수 있어(한글 조합 확정) 지금 글에서 자리를 다시 찾는다. */
  function accept(at) {
    const old = { range: shown.range, item: shown.items[at] };
    const now = read();
    const fresh = suggest(now.text, now.caret, now);
    const same = fresh?.items.find((item) => item.id === old.item.id);
    const { range, item } = same ? { range: fresh.range, item: same } : old;
    close();
    replace(range, item.insert ?? '');
    if (item.run) run(item.run, '');
  }

  function move(step) {
    mark((index + step + rows.length) % rows.length);
    const { offsetTop: top, offsetHeight: height } = rows[index];
    if (top < list.scrollTop) list.scrollTop = top - GAP;
    else if (top + height > list.scrollTop + list.clientHeight) list.scrollTop = top + height + GAP - list.clientHeight;
  }

  /** 규칙은 맥 ComposerKeyPolicy와 같다. 조합 중인 키와 ⌘Return 같은 조합키는 입력칸의 것이다. */
  function handleKey(event) {
    if (event.isComposing || event.keyCode === 229) return false;
    if (shown) update();
    if (!shown) return false;
    const { key } = event;
    if (key === 'Escape') {
      dismissed = { text: read().text, start: shown.range[0] };
      close();
    } else if (event.shiftKey || event.altKey || event.metaKey || event.ctrlKey) return false;
    else if (key === 'ArrowDown') move(1);
    else if (key === 'ArrowUp') move(-1);
    else if (key === 'Enter' || key === 'Tab') accept(index);
    else return false;
    event.preventDefault();
    return true;
  }

  // 눌러도 입력칸의 초점과 키보드를 유지한다.
  const keepFocus = (event) => event.preventDefault();
  list.addEventListener('pointerdown', keepFocus);
  list.addEventListener('mousedown', keepFocus);

  return { update, handleKey, close, destroy: close };
}

// ---- 창 ----

export const sheets = {
  help: { title: '명령', kind: 'sheet', mount: mountHelp },
  skills: { title: '스킬', kind: 'sheet', mount: mountSkills },
};

function mountHelp(body, arg, { store, ui, commands }) {
  const press = (id) => () => {
    const { sheet } = store.get();
    commands.run(id, '', arg);
    // 다른 창을 여는 명령이면 이미 바뀌었다. 복사와 통화는 누른 순간에 시작해야 해서 닫기보다 먼저 부른다.
    if (store.get().sheet === sheet) ui.close();
  };
  const row = ({ id, name, detail }) => {
    const content = rowContent('command', { id, label: `/${name}`, alias: `/${id}`, detail });
    // 지금 보고 있는 창이라 누를 것이 없다.
    if (id === 'help') return h('div', { class: 'menu-row', testid: 'help-item', data: { id } }, content);
    return h('button', { class: 'menu-row press-row', type: 'button', testid: 'help-item', data: { id }, on: { click: press(id) } }, content);
  };
  body.append(
    h('p', { class: 'menu-note' }, '입력칸에 /를 치면 명령을, @를 치면 직원을 고를 수 있어요.'),
    h('div', { class: 'menu-rows' }, COMMANDS.map(row)));
}

function mountSkills(body, { profile }, { store, ui, commands }) {
  const { projects } = store.get();
  const member = projects.flatMap((project) => project.members || []).find((item) => item.profile === profile);
  const content = h('div', { class: 'menu-rows' });
  let last;

  const choose = (name) => () => {
    ui.close();
    commands.insertSkill(name);
  };
  const row = ({ name, description }) => h('button', {
    class: 'menu-row menu-skill press-row', type: 'button', testid: 'skill-item', data: { id: name }, on: { click: choose(name) },
  }, h('span', { class: 'menu-label' }, name), description && h('span', { class: 'menu-about' }, description));

  function nodes({ items, loading, error }) {
    if (items.length) return items.map(row);
    if (loading) return [h('p', { class: 'menu-empty', role: 'status' }, '스킬을 읽고 있어요…')];
    if (!error) return [h('p', { class: 'menu-empty', testid: 'skill-empty' }, '켜진 스킬이 없어요. 맥 앱 설정에서 켤 수 있어요.')];
    return [h('div', { class: 'menu-empty', role: 'alert' }, h('p', {}, errorText(error)),
      h('button', { class: 'btn press', type: 'button', on: { click: () => commands.loadSkills(profile, { again: true }) } }, '다시 읽기'))];
  }

  function render() {
    const { items = [], loading = true, error = null } = store.get().skills[profile] || {};
    // 뒤에서 다시 읽어도 같은 목록이면 누르고 있는 줄을 바꾸지 않는다.
    const next = JSON.stringify(items.length ? items : [loading, error]);
    if (next === last) return;
    last = next;
    content.replaceChildren(...nodes({ items, loading, error }));
  }

  body.append(h('p', { class: 'menu-note' }, `${member?.display_name || profile}의 켜진 스킬이에요. 고르면 입력칸에 문장으로 들어가요.`), content);
  render();
  commands.loadSkills(profile, { again: true });
  return store.subscribe(render);
}
