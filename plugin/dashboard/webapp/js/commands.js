// 입력칸의 /명령, /스킬, @직원 찾기와 명령 실행. 찾는 차례와 바꿔 넣기는 맥 MentionQuery.swift와 같다.
import { LIMITS, errorText } from './contract.js';
import { copyConversation } from './copytext.js';

/** 명령 목록. id가 영어 이름이고, 글을 붙일 수 있는 명령만 takesText다. */
export const COMMANDS = Object.freeze([
  { id: 'new', name: '새주제', detail: '새 주제 카드' },
  { id: 'project', name: '프로젝트', detail: '프로젝트 창' },
  { id: 'model', name: '모델', detail: '모델 고르기' },
  { id: 'effort', name: '추론', detail: '추론 정도 고르기' },
  { id: 'permission', name: '권한', detail: '허용 정도 고르기' },
  { id: 'stop', name: '중지', detail: '쓰고 있는 답 멈추기' },
  { id: 'context', name: '사용량', detail: '대화가 찬 정도' },
  { id: 'compress', name: '압축', detail: '길어진 대화 압축' },
  { id: 'rename', name: '제목', detail: '주제 이름 바꾸기', takesText: true },
  { id: 'copy', name: '복사', detail: '대화 전체 복사' },
  { id: 'call', name: '통화', detail: '헤드와 통화' },
  { id: 'archive', name: '보관', detail: '확인 뒤 주제 보관' },
  { id: 'help', name: '도움말', detail: '명령 목록', alias: 'commands' },
  { id: 'skills', name: '스킬', detail: '켜진 스킬 골라 넣기', takesText: true },
]);

const NO_SKILLS = Object.freeze({ items: Object.freeze([]), loading: false, error: null });
const SKILLS_FRESH_MS = 60000;

/** Swift의 whitespacesAndNewlines. */
const SPACE = /[\p{Z}\t-\r\u0085]/u;

const fold = (text) => text.normalize('NFC').toLowerCase();
const namesOf = ({ name, id, alias }) => (alias ? [name, id, alias] : [name, id]);
const findCommand = (word) => COMMANDS.find((command) => namesOf(command).includes(fold(word)));

/** 맥 SkillRequestText.tryPhrase와 같은 문장. */
export const skillText = (name) => `${name} 스킬을 써서 도와줘`;

/** 글 전체가 명령일 때만 답한다. `/usr/local`이나 명령 뒤에 말이 이어지는 글은 평소 메시지다. @returns {{name: string, arg: string}|null} */
export function parseCommand(text) {
  const [, word, rest] = /^\/(\S+)(.*)$/u.exec(text.trimEnd()) || [];
  const command = word && findCommand(word);
  const arg = command ? rest.trim() : '';
  return command && (!arg || command.takesText) ? { name: command.id, arg } : null;
}

// ---- 한글 낱자 ----

const LEADS = [...'ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ'];
const VOWELS = 'ㅏ ㅐ ㅑ ㅒ ㅓ ㅔ ㅕ ㅖ ㅗ ㅗㅏ ㅗㅐ ㅗㅣ ㅛ ㅜ ㅜㅓ ㅜㅔ ㅜㅣ ㅠ ㅡ ㅡㅣ ㅣ'.split(' ');
const TAILS = ['', ...'ㄱ ㄲ ㄱㅅ ㄴ ㄴㅈ ㄴㅎ ㄷ ㄹ ㄹㄱ ㄹㅁ ㄹㅂ ㄹㅅ ㄹㅌ ㄹㅍ ㄹㅎ ㅁ ㅂ ㅂㅅ ㅅ ㅆ ㅇ ㅈ ㅊ ㅋ ㅌ ㅍ ㅎ'.split(' ')];
const PAIRS = TAILS.filter((tail) => tail.length === 2);
const CLUSTERS = new Map([...'ㄳㄵㄶㄺㄻㄼㄽㄾㄿㅀㅄ'].map((letter, index) => [letter, PAIRS[index]]));

function letters(text, ofSyllable) {
  return [...text].map((char) => {
    const code = char.charCodeAt(0) - 0xac00;
    if (code < 0 || code >= 11172) return CLUSTERS.get(char) ?? char;
    return ofSyllable(LEADS[Math.floor(code / 588)], VOWELS[Math.floor((code % 588) / 28)], TAILS[code % 28]);
  }).join('');
}

const spell = (text) => letters(text, (lead, vowel, tail) => lead + vowel + tail);
const initials = (text) => letters(text, (lead) => lead);

/**
 * 맥과 같이 앞이 같은 것, 글자가 들어 있는 것 차례다. 그다음에 낱자로 맞춘다. '새주제'를 치는 도중의 'ㅅ'과 '샞'에서
 * 목록이 사라졌다 다시 뜨지 않고, 초성만 쳐도 찾는다.
 */
function rank(list, query, names) {
  const needle = fold(query);
  if (!needle) return [...list];
  const spelled = spell(needle);
  const tests = [
    (name) => name.startsWith(needle),
    (name) => name.includes(needle),
    (name) => spell(name).startsWith(spelled) || initials(name).startsWith(spelled),
  ];
  const tiers = tests.map(() => []);
  for (const item of list) {
    const folded = names(item).filter(Boolean).map(fold);
    tiers[tests.findIndex((test) => folded.some(test))]?.push(item);
  }
  return tiers.flat();
}

// ---- 목록 ----

const commandItem = ({ id, name, detail }) => ({ id, label: `/${name}`, alias: `/${id}`, detail, run: id });
const skillItem = ({ name, description }) => ({ id: name, label: name, detail: description, insert: skillText(name) });

/** 커서 바로 앞이 @로 시작하는 단어이면 그 자리. 이메일처럼 단어 가운데의 @는 아니다. */
function mentionStart(text, end) {
  for (let at = end - 1; at >= 0 && !SPACE.test(text[at]); at -= 1) {
    if (text[at] === '@') return at === 0 || SPACE.test(text[at - 1]) ? at : -1;
  }
  return -1;
}

/**
 * 커서 자리에 띄울 목록. range를 고른 것의 insert로 바꾸고, run이 있으면 지우고 실행한다.
 * @typedef {{id: string, label: string, detail: string, alias?: string, insert?: string, run?: string}} MenuItem
 * @param {string} text
 * @param {number} caret UTF-16 위치
 * @param {{members?: import('./contract.js').Member[], skills?: {name: string, description: string}[], commands?: boolean}} [options]
 * @returns {{kind: 'command'|'skill'|'mention', range: [number, number], items: MenuItem[]}|null}
 */
export function suggest(text, caret, { members = [], skills = [], commands = true } = {}) {
  const end = Math.min(Math.max(caret, 0), text.length);
  const found = (kind, range, items) => (items.length ? { kind, range, items } : null);

  const start = mentionStart(text, end);
  if (start >= 0) {
    // 뒤에 이미 빈칸이 있으면 그것까지 바꿔 커서가 빈칸 뒤로 간다(맥과 같다).
    const gap = end < text.length && SPACE.test(text[end]) ? text[end] : '';
    return found('mention', [start, end + gap.length], rank(members, text.slice(start + 1, end), (member) => [member.profile, member.display_name])
      .map(({ profile, display_name: name }) => ({ id: profile, label: name || profile, detail: `@${profile}`, insert: `@${profile}${gap || ' '}` })));
  }

  if (!commands || end === 0 || text[0] !== '/') return null;
  const before = text.slice(1, end);
  if (!SPACE.test(before)) {
    const [word] = /^\S*/u.exec(text.slice(1));
    // 다 친 명령의 가운데에 커서가 있으면 남은 글자까지 지운다. 다른 글이 붙어 있으면 그 글은 남긴다.
    return found('command', [0, findCommand(word) ? word.length + 1 : end], rank(COMMANDS, before, namesOf).map(commandItem));
  }
  const [, word, query] = /^(\S+)[^\S\n]+(.*)$/u.exec(before) || [];
  if (!word || findCommand(word)?.id !== 'skills') return null;
  return found('skill', [0, end], rank(skills, query.trim(), (skill) => [skill.name]).map(skillItem));
}

// ---- 실행 ----

/** 직원 답을 쓰는 중인가(맥 TerminalModel.isRunning). 대화를 아직 읽지 못했으면 목록의 상태로 안다. */
function isAnswering({ chat, topics }, topicId) {
  if (chat.topicId === topicId && chat.items.some((message) => message.author_kind === 'agent' && message.state === 'streaming')) return true;
  return topics.items.find((topic) => topic.id === topicId)?.status === 'BOARDING';
}

let load = null;

/** 입력칸에 /를 치면 스킬을 미리 읽는다. 목록(views/menu.js)은 deps를 받지 않아 여기로 부른다. */
export const prepareSkills = (profile) => { load?.(profile); };

/** @param {{deps: object}} options 화면과 같은 `deps`. composer는 나중에 채워지므로 쓸 때 읽는다. */
export function createCommands({ deps }) {
  const { api, store, session, ui, now } = deps;
  let reads = new Map(); // 직원 → {at, done}

  session.onForget(() => { reads = new Map(); });

  const warn = (text) => ui.toast(text, { tone: 'error' });
  const report = ({ ok, error }) => { if (!ok && error) warn(errorText(error)); };

  // ---- 스킬 ----

  function putSkills(profile, values) {
    store.update((state) => ({ ...state, skills: { ...state.skills, [profile]: { ...(state.skills[profile] || NO_SKILLS), ...values } } }));
  }

  /** 켜진 것은 직원 설정만 안다. 헤드의 스킬 목록에는 꺼진 것도 섞여 있어 설명만 가져온다(계약 6절). */
  async function readSkills(profile) {
    putSkills(profile, { loading: true, error: null });
    const isHead = store.get().head.profile === profile;
    const [config, guide] = await Promise.all([
      session.request(() => api.agentConfig(profile)),
      isHead ? session.request(() => api.headSkills()) : null,
    ]);
    // 로그아웃 전에 끝난 답은 stale이 아니므로 둘 다 본다.
    if (config.stale || guide?.stale) return;
    if (!config.ok) return putSkills(profile, { loading: false, error: config.error });
    const details = new Map(guide?.ok ? guide.value.items.map((item) => [item.name, item.description]) : []);
    const items = config.value.skills.filter((skill) => skill.enabled).map(({ name }) => ({ name, description: details.get(name) || '' }));
    putSkills(profile, { items, loading: false });
  }

  /** 읽는 중이면 그것을 기다린다. 실패한 것도 잠시 두어, 칠 때마다 불려도 요청이 되풀이되지 않는다. `again`은 바로 다시 읽는다. */
  function loadSkills(profile, { again = false } = {}) {
    if (!profile) return Promise.resolve();
    const last = reads.get(profile);
    if (last && (store.get().skills[profile]?.loading || (!again && now() - last.at < SKILLS_FRESH_MS))) return last.done;
    const read = { at: now(), done: readSkills(profile) };
    reads.set(profile, read);
    return read.done;
  }
  load = loadSkills;

  /** 고른 스킬을 입력칸에 문장으로 넣는다. 쓰던 글이 있으면 뒤에 잇는다. */
  function insertSkill(name) {
    const { composer } = deps;
    const text = composer.text();
    if (text.trim()) composer.insert([text.length, text.length], `${SPACE.test(text.at(-1)) ? '' : ' '}${skillText(name)}`);
    else composer.setText(skillText(name));
    composer.focus();
  }

  async function skills(name, where) {
    if (!where.profile) return warn(errorText({ code: 'no_recipient' }));
    const known = store.get().skills[where.profile]?.items.find((skill) => name && fold(skill.name) === fold(name));
    if (!known) return ui.open('skills', where);
    await null; // 명령을 보낸 입력칸이 먼저 비워진 뒤에 넣는다.
    insertSkill(known.name);
  }

  // ---- 주제 ----

  async function stop(_, { topicId }) {
    if (!isAnswering(store.get(), topicId)) return ui.toast('지금 쓰고 있는 답이 없어요.');
    report(await session.interrupt(topicId));
  }

  /** 실패와 압축할 것이 없는 경우는 settings.js가 알린다. */
  async function compress(_, { topicId, profile }) {
    ui.toast('대화를 압축하고 있어요…');
    const { ok, value } = await deps.settings.compress(topicId, profile);
    if (ok && value.compressed) ui.toast('대화를 압축했어요.');
  }

  async function rename(title, { topicId }) {
    if (!title) return ui.open('rename', { topicId });
    if ([...title].length > LIMITS.topicTitleChars) return warn(`제목은 ${LIMITS.topicTitleChars}자까지 쓸 수 있어요.`);
    const result = await session.renameTopic(topicId, title);
    // 키보드가 열려 있으면 헤더의 제목이 보이지 않아 따로 알린다.
    if (result.ok) ui.toast('제목을 바꿨어요.');
    else report(result);
  }

  async function archive(_, { topicId }) {
    const topic = session.topicOf(topicId);
    const agreed = await ui.confirm({
      title: '이 주제를 보관할까요?',
      body: `${topic ? `${topic.flight_code} · ${topic.title}\n\n` : ''}목록에서 빠지고 대화는 지우지 않아요. 맥 앱 설정의 ‘보관한 주제’에서 복원할 수 있어요.`,
      action: '보관',
    });
    if (agreed) report(await session.archiveTopic(topicId));
  }

  function call() {
    if (['idle', 'needsSetup', 'failed'].includes(store.get().voice.phase)) return deps.voice.start();
    return ui.toast('이미 통화하고 있어요.');
  }

  /** 열린 주제가 있어야 하는 명령. */
  const inTopic = (action) => (arg, where) => (where.topicId ? action(arg, where) : warn('주제를 먼저 열어 주세요.'));
  /** 주제와 받는 직원이 모두 있어야 하는 명령. */
  const withAgent = (action) => inTopic((arg, where) => (where.profile ? action(arg, where) : warn(errorText({ code: 'no_recipient' }))));
  const openWindow = (name, more) => withAgent((_, where) => ui.open(name, { ...where, ...more }));

  const actions = {
    new: () => ui.open('newtopic', { projectId: store.get().projectId }),
    project: () => ui.openDrawer(),
    model: openWindow('agent', { page: 'models' }),
    effort: openWindow('agent'),
    permission: openWindow('agent'),
    stop: inTopic(stop),
    context: openWindow('context'),
    compress: withAgent(compress),
    rename: inTopic(rename),
    copy: inTopic((_, { topicId }) => copyConversation(deps, topicId)), // 결과는 header.js가 짧은 안내로 보인다.
    call,
    archive: inTopic(archive),
    help: (_, where) => ui.open('help', where),
    skills,
  };

  return {
    parseCommand, suggest, loadSkills, insertSkill,
    /** 복사와 통화는 누른 그 순간에 시작해야 하므로, 누름 처리 안에서 다른 것을 기다리지 않고 부른다. @returns {Promise<void>} */
    async run(name, arg = '', { topicId = null, profile = null } = {}) {
      await actions[name](arg, { topicId, profile });
    },
  };
}
