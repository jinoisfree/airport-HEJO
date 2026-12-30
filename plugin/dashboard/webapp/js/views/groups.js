// 주제 묶음의 창: 넘친 탭의 메뉴, 주제 옮기기, 묶음 편집(이름·순서·새 묶음·지난 주제 분류). 읽고 보내는 일은 groups.js가 한다.
import { LIMITS, errorText } from '../contract.js';
import { h, icon } from '../dom.js';
import { UNGROUPED, UNGROUPED_NAME, nameProblem, tabsOf } from '../groups.js';

export const sheets = {
  topicgroups: { kind: 'popover', head: false, mount: mountTabs },
  movetopics: { title: '주제 옮기기', kind: 'sheet', mount: mountMove },
  editgroups: { title: '묶음 편집', kind: 'sheet', mount: mountEdit },
};

const tint = () => h('span', { class: 'drawer-tint', 'aria-hidden': 'true' });
const groupingOf = (store, projectId) => { const { grouping } = store.get(); return grouping?.projectId === projectId ? grouping : null; };
const CLASSIFY_TEXT = Object.freeze({ conflict: '지금은 분류할 수 없어요. 이미 분류하고 있거나 헤드가 정리를 쉬고 있어요.' });

function mountTabs(body, { projectId, tabs, selected, pick }, { ui }) {
  const row = ({ id, name, color, count }) => h('button', {
    class: 'groups-row press-row', type: 'button', testid: 'group-menu-item', data: { group: id ?? 'all', tint: color ?? 'none' }, 'aria-pressed': String(id === selected),
    on: { click: () => { ui.close(); pick(id); } },
  }, tint(), h('span', { class: 'groups-name' }, name), h('span', { class: 'groups-count' }, count === null ? '' : `${count}개`));
  body.append(h('div', { class: 'groups-rows' }, tabs.map(row)),
    h('button', { class: 'groups-row groups-edit press-row', type: 'button', testid: 'group-edit', on: { click: () => ui.open('editgroups', { projectId }) } }, icon('pencil'), '묶음 편집'));
}

/** 읽는 중이거나 읽지 못했을 때의 안내. 묶음을 쓸 수 있으면 null이다. */
function waitingNote(grouping, reload) {
  if (grouping?.supported) return null;
  if (grouping?.supported === false) return h('p', { class: 'groups-note' }, '이 서버나 프로젝트에서는 묶음을 쓸 수 없어요.');
  if (!grouping?.error) return h('p', { class: 'groups-note', role: 'status' }, '묶음을 읽고 있어요…');
  return h('div', { class: 'groups-note', role: 'alert' }, h('p', {}, errorText(grouping.error)),
    h('button', { class: 'btn press', type: 'button', testid: 'group-reload', on: { click: reload } }, '다시 읽기'));
}

function mountMove(body, { projectId, topicIds, done }, { store, session, groups, ui }) {
  const content = h('div', { class: 'groups-page' });
  let busy = false;
  let problem = '';
  let isClosed = false;
  let drawn = '';

  async function move(id, name) {
    if (busy) return;
    busy = true;
    problem = '';
    render();
    const { ok, error } = await groups.move(projectId, topicIds, id === UNGROUPED ? null : id);
    busy = false;
    if (ok) {
      ui.toast(`‘${name}’ 묶음으로 옮겼어요.`);
      done?.();
      if (!isClosed) ui.close();
      return;
    }
    problem = error ? errorText(error) : '';
    if (isClosed) return problem && ui.toast(problem, { tone: 'error' });
    render();
  }

  function render() {
    const grouping = groupingOf(store, projectId);
    const topics = topicIds.map((id) => session.topicOf(id)).filter(Boolean);
    const at = topics.length && topics.every((topic) => topic.group_id === topics[0].group_id) ? topics[0].group_id ?? UNGROUPED : null;
    const items = grouping?.supported ? tabsOf(grouping) : [];
    const key = JSON.stringify([items, at, busy, problem, grouping?.supported, grouping?.error, topics.map((topic) => topic.title)]);
    if (key === drawn) return;
    drawn = key;
    const what = topics.length === 1 ? `${topics[0].flight_code} · ${topics[0].title || '제목 없음'}` : `고른 주제 ${topicIds.length}개`;
    const focused = content.contains(document.activeElement) ? document.activeElement.dataset.group : null;
    content.replaceChildren(...[
      h('p', { class: 'groups-what' }, what),
      waitingNote(grouping, () => groups.open(projectId)),
      h('div', { class: 'groups-rows', role: 'group', 'aria-label': '옮길 묶음' }, items.map(({ id, name, color }) => h('button', {
        class: 'groups-row press-row', type: 'button', testid: 'move-target', data: { group: id, tint: color ?? 'none' }, 'aria-pressed': String(id === at), disabled: busy,
        on: { click: () => move(id, name) },
      }, tint(), h('span', { class: 'groups-name' }, name), id === at && h('span', { class: 'groups-here' }, '지금 묶음', icon('check'))))),
      h('p', { class: 'error-text', testid: 'move-error', role: 'alert', hidden: !problem }, problem),
      h('p', { class: 'groups-note' }, '직접 옮긴 주제는 자동으로 다시 분류하지 않아요. 고정과 작업 상태도 그대로예요.'),
    ].filter(Boolean));
    if (focused) [...content.querySelectorAll('button')].find((node) => node.dataset.group === focused)?.focus({ preventScroll: true });
  }

  body.append(content);
  if (!groupingOf(store, projectId)?.supported) groups.open(projectId);
  render();
  const off = store.subscribe(render);
  return () => { isClosed = true; off(); };
}

function mountEdit(body, { projectId }, { store, groups, ui }) {
  const content = h('div', { class: 'groups-page' });
  let page = { name: 'list' };   // list | name(groupId: 바꿀 묶음, null은 새 묶음) | classify
  let busy = false;
  let problem = '';
  let isClosed = false;
  let drawn = '';

  function go(next) {
    page = next;
    problem = '';
    drawn = '';
    render();
  }

  /** 보내는 동안 단추를 잠그고, 실패하면 이유를 이 화면에 둔다. */
  async function send(run, texts = {}) {
    if (busy) return false;
    busy = true;
    problem = '';
    render();
    const { ok, error } = await run();
    busy = false;
    problem = ok || !error ? '' : texts[error.code] ?? errorText(error);
    if (isClosed && problem) ui.toast(problem, { tone: 'error' });
    if (!isClosed) render();
    return ok;
  }

  const button = (props, text, click) => h('button', { class: 'btn press', type: 'button', disabled: busy, on: { click }, ...props }, text);
  const failure = () => h('p', { class: 'error-text', testid: 'group-error', role: 'alert', hidden: !problem }, problem);

  function step(items, at, by) {
    const ids = items.map(({ id }) => id);
    [ids[at], ids[at + by]] = [ids[at + by], ids[at]];
    return send(() => groups.reorder(projectId, ids));
  }

  function drawList(grouping) {
    const all = tabsOf(grouping);
    const items = all.slice(0, -1);
    const tool = (props, node, label, click, disabled, id) => h('button', {
      class: 'groups-tool press', type: 'button', data: { group: id }, 'aria-label': label, title: label, disabled: disabled || busy, on: { click }, ...props }, node);
    return [
      h('p', { class: 'groups-note' }, '헤드가 나눈 묶음의 이름과 순서를 바꿀 수 있어요. 처음부터 있던 묶음은 이름을 바꿔도 뜻과 담긴 주제가 그대로예요. 다른 뜻으로 쓰려면 새 묶음을 만드세요.'),
      h('div', { class: 'groups-rows' }, items.map(({ id, name, color, count }, at) => h('div', { class: 'groups-line', testid: 'group-line', data: { tint: color } },
        tint(), h('span', { class: 'groups-name' }, name), h('span', { class: 'groups-count' }, `${count}개`),
        tool({ testid: 'group-up' }, icon('chevron-up'), `${name}, 위로 옮기기`, () => step(items, at, -1), at === 0, id),
        tool({ testid: 'group-down' }, icon('chevron-down'), `${name}, 아래로 옮기기`, () => step(items, at, 1), at === items.length - 1, id),
        tool({ testid: 'group-rename' }, icon('pencil'), `${name}, 이름 바꾸기`, () => go({ name: 'name', groupId: id }), false, id))),
      h('div', { class: 'groups-line', data: { tint: 'none' } }, tint(), h('span', { class: 'groups-name' }, UNGROUPED_NAME), h('span', { class: 'groups-count' }, `${all.at(-1).count}개`))),
      failure(),
      jobText(grouping.job) && h('p', { class: 'groups-note', role: 'status', testid: 'group-job' }, jobText(grouping.job)),
      button({ testid: 'group-add' }, '＋ 새 묶음', () => go({ name: 'name', groupId: null })),
      button({ testid: 'group-classify' }, '기존 주제 분류', () => go({ name: 'classify' })),
      button({ testid: 'group-done', class: 'btn btn-primary press' }, '완료', () => ui.close()),
    ];
  }

  function drawName(grouping) {
    const known = grouping.groups.find(({ id }) => id === page.groupId);
    const input = h('input', { class: 'groups-input', type: 'text', testid: 'group-name', 'aria-label': '묶음 이름', placeholder: '예: 다음 호 준비', autocomplete: 'off', enterkeyhint: 'done',
      value: page.text ?? known?.name ?? '', on: { input: () => { page.text = input.value; } } });
    const submit = async (event) => {
      event.preventDefault();
      const { groupId } = page;
      problem = nameProblem(input.value, groupingOf(store, projectId)?.groups ?? [], groupId);
      page.text = input.value;
      if (problem) return render();
      const name = input.value.normalize('NFC').trim();
      const ok = await send(() => (groupId === null ? groups.create(projectId, name) : groups.rename(projectId, groupId, name)), { invalid_request: '쓸 수 없는 이름이에요. 다른 이름을 입력하세요.' });
      if (!ok) return;
      ui.toast(groupId === null ? '새 묶음을 만들었어요.' : '묶음 이름을 바꿨어요.');
      if (!isClosed) go({ name: 'list' });
    };
    return [
      h('h3', { class: 'groups-title' }, page.groupId === null ? '새 묶음' : '묶음 이름 바꾸기'),
      h('p', { class: 'groups-note' }, `직접 정한 이름과 순서는 유지해요. ${LIMITS.groupNameChars}자까지 쓸 수 있어요.`),
      h('form', { class: 'groups-page', method: 'post', on: { submit } }, input, failure(),
        h('div', { class: 'groups-actions' }, button({ testid: 'group-back' }, '취소', () => go({ name: 'list' })),
          button({ testid: 'group-save', class: 'btn btn-primary press', type: 'submit', on: {} }, page.groupId === null ? '만들기' : '저장'))),
    ];
  }

  function drawClassify(grouping) {
    const { eligible, job } = grouping;
    const excluded = Math.max(0, tabsOf(grouping).at(-1).count - eligible);
    const isRunning = job?.state === 'running';
    const project = store.get().projects.find(({ id }) => id === projectId)?.name ?? '';
    const line = (name, value) => h('div', {}, h('dt', {}, name), h('dd', {}, value));
    return [
      h('h3', { class: 'groups-title' }, '기존 주제 분류'),
      h('dl', { class: 'groups-facts', testid: 'classify-facts' }, line('프로젝트', project), line('분류할 주제', `${eligible}개`), line('제외하는 미분류 주제', `${excluded}개`),
        line('예상 요청', `${Math.ceil(eligible / LIMITS.groupBatch)}번`)),
      h('p', { class: 'groups-note' }, '누르면 위 주제들의 제목이 헤드의 정리 담당 모델에 전달돼요. 본문과 첨부는 보내지 않아요. 직접 옮긴 주제, 시크릿·고객 주제와 헤드가 관리하지 않는 대화는 빼요. 요청 수는 모델 사정에 따라 늘 수 있어요.'),
      jobText(job) && h('p', { class: 'groups-note', role: 'status', testid: 'group-job' }, jobText(job)),
      failure(),
      h('div', { class: 'groups-actions' }, button({ testid: 'group-back' }, '뒤로', () => go({ name: 'list' })),
        button({ testid: 'classify-start', class: 'btn btn-primary press', disabled: busy || isRunning || !eligible }, isRunning ? '분류하는 중' : '분류 시작', () => send(() => groups.classify(projectId), CLASSIFY_TEXT))),
    ];
  }

  function render() {
    const grouping = groupingOf(store, projectId);
    const { groups: items, ungrouped, eligible, job, supported, error } = grouping ?? {};
    // 이름을 쓰는 동안에는 뒤에서 온 변경으로 입력칸을 다시 만들지 않는다(한글 조합이 끊긴다).
    const shown = page.name === 'name' ? [supported] : [items, ungrouped, eligible, job, supported, error, supported && tabsOf(grouping)];
    const key = JSON.stringify([page.name, page.groupId, busy, problem, shown]);
    if (key === drawn) return;
    drawn = key;
    const active = content.contains(document.activeElement) ? { ...document.activeElement.dataset } : null;
    const nodes = supported ? { list: drawList, name: drawName, classify: drawClassify }[page.name](grouping) : [waitingNote(grouping, () => groups.open(projectId))];
    content.replaceChildren(...nodes.filter(Boolean));
    const buttons = [...content.querySelectorAll('button')];
    const next = page.name === 'name' ? content.querySelector('input')
      : active && buttons.find((node) => !node.disabled && node.dataset.testid === active.testid && node.dataset.group === active.group);
    next?.focus({ preventScroll: true });
  }

  body.append(content);
  groups.open(projectId);
  render();
  const off = store.subscribe(render);
  return () => { isClosed = true; off(); };
}

function jobText(job) {
  if (!job) return '';
  const { state, total, processed, assigned, failed } = job;
  if (state === 'running') return `지난 주제를 분류하고 있어요. ${total}개 중 ${processed}개를 봤어요.`;
  const result = `${total}개 중 ${assigned}개를 묶었어요.${failed ? ` ${failed}개는 분류하지 못했어요.` : ''}`;
  return state === 'done' ? `지난 분류를 마쳤어요. ${result}` : `지난 분류가 중간에 멈췄어요. ${result} 이어서 하려면 다시 시작하세요.`;
}
