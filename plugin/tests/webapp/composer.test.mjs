import assert from 'node:assert/strict';
import { test } from 'node:test';
import { LIMITS } from '../../dashboard/webapp/js/contract.js';
import {
  blockReason, createTyping, isTypingMention, mentionsIn, pastTexts, pastedFiles, placeholderFor, recipientsOf, sendState,
} from '../../dashboard/webapp/js/views/composer.js';

const ATLAS = { profile: 'atlas', display_name: '아틀라스' };
const NOVA = { profile: 'nova', display_name: '노바' };
const NOVA2 = { profile: 'nova2', display_name: null };
const TOPIC = { id: 't1', project_id: 'p1', default_recipient: { profile: 'atlas' }, archived: false };
const NO_HEAD = { state: 'missing', projectId: null, profile: null };

const stateWith = (members) => ({ projects: [{ id: 'p1', members }] });
const receive = (text, { to = [], members = [ATLAS, NOVA, NOVA2], topic = TOPIC } = {}) => recipientsOf(stateWith(members), topic, { text, to });
const reasonFor = (text, { topic = TOPIC, head = NO_HEAD, owner, ...rest } = {}) => (
  blockReason({ text, topic, recipients: receive(text, { topic, ...rest }), head, owner }));

/** textarea 흉내. onBlur는 초점을 잃을 때 브라우저가 조합을 확정하는 방식이다. */
function fakeField(text = '', onBlur = () => {}) {
  return {
    value: text,
    selectionStart: text.length,
    isFocused: true,
    setSelectionRange(start) { this.selectionStart = start; },
    blur() {
      this.isFocused = false;
      onBlur(this);
    },
    focus() { this.isFocused = true; },
  };
}

// -- 보내기 버튼 --

test('쉬는 중에는 보내기만 서고, 보낼 글이 있어야 눌린다', () => {
  const idle = { isRunning: false, isBlocked: false, isReady: true, isCommand: false };
  assert.deepEqual(sendState({ ...idle, text: '' }), { canSend: false, showsSend: true, showsStop: false, mode: 'send' });
  assert.equal(sendState({ ...idle, text: ' \n ' }).canSend, false);
  assert.equal(sendState({ ...idle, text: '안녕' }).canSend, true);
  assert.equal(sendState({ ...idle, text: '안녕', isBlocked: true }).canSend, false);
  assert.equal(sendState({ ...idle, text: '안녕', isReady: false }).canSend, false, '첨부를 올리는 중');
});

test('답하는 중에는 정지가 서고, 보낼 글이 있을 때만 대기 보내기가 함께 선다', () => {
  const running = { isRunning: true, isBlocked: false, isReady: true, isCommand: false };
  assert.deepEqual(sendState({ ...running, text: '' }), { canSend: false, showsSend: false, showsStop: true, mode: 'queue' });
  assert.deepEqual(sendState({ ...running, text: '이어서' }), { canSend: true, showsSend: true, showsStop: true, mode: 'queue' });
  assert.equal(sendState({ ...running, text: '이어서', isReady: false }).showsSend, false);
});

test('명령은 받는 직원이나 첨부가 막아도 실행하고 대기로 보내지 않는다', () => {
  const state = sendState({ text: '/new', isRunning: true, isBlocked: true, isReady: false, isCommand: true });
  assert.deepEqual([state.canSend, state.mode], [true, 'send']);
});

// -- 조합과 범위 삽입 --

test('조합 중이 아니면 초점을 건드리지 않고 고른 범위만 바꾼다', () => {
  let blurs = 0;
  const field = fakeField('앞 @아 뒤', () => { blurs += 1; });
  createTyping(field).replace([2, 4], '@아틀라스');
  assert.deepEqual([field.value, field.selectionStart, blurs], ['앞 @아틀라스 뒤', 7, 0]);
});

test('조합 중에 고르면 글자를 확정하고 한 번만 바꾸며 초점을 돌려준다', () => {
  const field = fakeField('@아');
  const typing = createTyping(field);
  typing.start();
  typing.replace([0, 2], '@아틀라스 ');
  assert.deepEqual([field.value, field.selectionStart, field.isFocused], ['@아틀라스 ', 6, true]);
});

test('확정하면서 글자 수가 달라져도 범위 뒤의 글을 지키고 조각을 남기지 않는다', () => {
  const grown = fakeField('@ㅇ 뒤', (field) => { field.value = '@ㅇㅏ 뒤'; });
  const growing = createTyping(grown);
  growing.start();
  growing.replace([0, 2], '@노바');
  assert.equal(grown.value, '@노바 뒤');

  const shrunk = fakeField('@아ㅌ 뒤', (field) => { field.value = '@아 뒤'; });
  const shrinking = createTyping(shrunk);
  shrinking.start();
  shrinking.replace([0, 3], '@노바');
  assert.equal(shrunk.value, '@노바 뒤');
});

test('늦게 다시 들어온 확정 글자는 버리고 바꾼 글로 되돌린다', () => {
  const field = fakeField('안녕');
  const typing = createTyping(field);
  typing.start();
  typing.commit();
  assert.equal(field.value, '안녕', '보낼 글에는 조합 중이던 글자가 들어 있다');
  typing.write('');
  for (const inputType of ['insertFromComposition', 'insertCompositionText']) {
    field.value = '녕';
    typing.input(inputType);
    assert.equal(field.value, '', inputType);
  }
});

test('보낸 뒤 새로 시작한 조합과 보통 입력은 되돌리지 않는다', () => {
  const field = fakeField('안녕');
  const typing = createTyping(field);
  typing.start();
  typing.commit();
  typing.write('');
  typing.start();
  field.value = '다';
  typing.input('insertCompositionText');
  assert.equal(field.value, '다');

  typing.commit();
  typing.write('');
  field.value = 'a';
  typing.input('insertText');
  field.value = 'a나';
  typing.input('insertCompositionText');
  assert.equal(field.value, 'a나', '보통 입력이 오면 되돌리기를 그친다');
});

test('조합이 끝난 뒤의 확정은 아무것도 하지 않고, 주제를 옮길 때는 초점을 돌려주지 않는다', () => {
  let blurs = 0;
  const field = fakeField('안녕', () => { blurs += 1; });
  const typing = createTyping(field);
  typing.start();
  typing.end();
  typing.commit();
  assert.equal(blurs, 0);
  typing.start();
  typing.commit({ keepsFocus: false });
  assert.deepEqual([blurs, field.isFocused], [1, false]);
});

// -- 받는 직원 --

test('본문의 @직원은 이름과 표시 이름으로 찾고 조사가 붙어도 알아본다', () => {
  const members = [ATLAS, NOVA, NOVA2];
  assert.deepEqual(mentionsIn('@아틀라스에게 그리고 @NOVA, 확인', members), { profiles: ['atlas', 'nova'], unknown: [] });
  assert.deepEqual(mentionsIn('@nova2 먼저', members).profiles, ['nova2'], '더 긴 이름이 먼저다');
  assert.deepEqual(mentionsIn('@novax @atlas @atlas', members), { profiles: ['atlas'], unknown: ['novax'] });
  assert.deepEqual(mentionsIn('메일 me@atlas (@atlas)', members), { profiles: [], unknown: [] }, '공백 뒤의 @만 부르는 말이다');
});

test('고른 직원과 본문의 @직원을 합치고, 없으면 기본 받는 직원에게 맡긴다', () => {
  const picked = receive('@노바 봐 줘', { to: ['atlas', 'gone'] });
  assert.deepEqual([picked.to, picked.title, picked.profile], [['atlas', 'nova'], '아틀라스, 노바', 'atlas']);
  const plain = receive('안녕');
  assert.deepEqual([plain.to, plain.title, plain.profile, plain.missing], [[], '아틀라스', 'atlas', false]);
});

test('기본 받는 직원이 없으면 하나뿐인 직원에게 가고, 여럿이면 고르게 한다', () => {
  const topic = { ...TOPIC, default_recipient: null };
  assert.deepEqual(receive('안녕', { topic, members: [NOVA] }).to, ['nova']);
  const many = receive('안녕', { topic });
  assert.deepEqual([many.to, many.missing, many.profile], [[], true, null]);
});

test('목록에 없는 주제는 고른 대로 보내고 서버 규칙에 맡긴다', () => {
  const found = recipientsOf({ projects: [] }, TOPIC, { text: '@모름', to: ['nova'] });
  assert.deepEqual([found.known, found.to, found.unknown, found.missing], [false, ['nova'], [], false]);
  assert.equal(blockReason({ text: '@모름', topic: null, recipients: found, head: NO_HEAD }), '');
});

test('안내 글은 받는 직원을 부르고, 보관된 주제와 받을 직원이 없는 때를 알린다', () => {
  assert.equal(placeholderFor(TOPIC, receive(''), NO_HEAD), '아틀라스에게 메시지 · @직원, /commands, /skills');
  assert.equal(placeholderFor(null, recipientsOf({ projects: [] }, null, { text: '', to: [] }), NO_HEAD), '메시지 · @직원, /commands, /skills');
  assert.equal(placeholderFor({ ...TOPIC, archived: true }, receive(''), NO_HEAD), '보관된 주제예요');
  assert.equal(placeholderFor(TOPIC, receive('', { topic: { ...TOPIC, default_recipient: null } }), NO_HEAD), '받을 직원이 없어요 · @직원으로 지정하세요');
});

test('헤드를 해제해 남은 관제실은 읽기 전용이다', () => {
  const head = { state: 'missing', projectId: 'p1', profile: null };
  assert.equal(placeholderFor(TOPIC, receive('', { members: [] }), head), '헤드가 지정되지 않아 보낼 수 없어요 · 지난 대화는 볼 수 있어요');
  assert.equal(reasonFor('안녕', { head, members: [] }), '헤드가 없어 관제실은 읽기 전용이에요');
  assert.equal(reasonFor('안녕', { head: { ...head, projectId: 'p2' } }), '', '다른 프로젝트에는 보낼 수 있다');
  assert.equal(reasonFor('안녕', { head: { ...head, state: 'loading' } }), '', '아직 읽지 못한 헤드로 막지 않는다');
});

test('직원 이름을 쓰는 중에는 모르는 직원으로 치지 않는다', () => {
  const members = [ATLAS, NOVA];
  assert.equal(isTypingMention('봐 @아틀', 5, members), true);
  assert.equal(isTypingMention('@AT', 3, members), true);
  assert.equal(isTypingMention('@없는', 3, members), false);
  assert.equal(isTypingMention('@아틀 봐', 5, members), false, '커서가 이름을 벗어났다');
  assert.equal(isTypingMention('@', 1, members), false);
});

// -- 보낼 수 없는 이유 --

test('보낼 수 있는 글에는 이유가 없고, 막힌 글에는 이유가 있다', () => {
  assert.equal(reasonFor('안녕'), '');
  assert.equal(reasonFor('/usr/local'), '');
  assert.equal(reasonFor('@없음 봐'), '멤버가 아님');
  assert.equal(reasonFor('안녕', { members: [] }), '받는 직원 없음');
  assert.equal(reasonFor('안녕', { topic: { ...TOPIC, default_recipient: null } }), '받는 직원 없음');
  const archived = { ...TOPIC, archived: true };
  assert.deepEqual([reasonFor('', { topic: archived }), reasonFor('글', { topic: archived })], ['', '보관된 주제에는 보낼 수 없어요.']);
});

test('글자 수는 서버처럼 코드 포인트로 센다', () => {
  const limit = LIMITS.sendTextChars;
  assert.equal(reasonFor('😀'.repeat(limit)), '');
  assert.match(reasonFor('가'.repeat(limit + 1)), new RegExp(`지금 ${(limit + 1).toLocaleString('ko')}자예요`));
});

test('초안을 쓰는 사이 헤드가 바뀌면 새 헤드를 직접 골라야 보낸다', () => {
  const head = { projectId: 'p1', profile: 'nova' };
  assert.match(reasonFor('안녕', { head, owner: 'atlas' }), /헤드가 바뀌었어요.*@nova/);
  assert.match(reasonFor('안녕', { head, owner: 'atlas', to: ['atlas'] }), /헤드가 바뀌었어요/);
  assert.equal(reasonFor('안녕', { head, owner: 'atlas', to: ['nova'] }), '');
  assert.equal(reasonFor('안녕', { head, owner: 'nova' }), '');
  assert.equal(reasonFor('안녕', { head: { ...head, projectId: 'p2' }, owner: 'atlas' }), '', '다른 프로젝트의 헤드');
});

// -- 지난 글과 붙여넣기 --

test('지난 글은 내가 쓴 것만, 이어진 같은 글은 하나로, 최근 50개까지', () => {
  const mine = (text) => ({ author_kind: 'user', text });
  assert.deepEqual(pastTexts([mine('가'), mine(' 가 '), { author_kind: 'agent', text: '답' }, mine(''), mine('나'), mine('가')]), ['가', '나', '가']);
  const many = pastTexts(Array.from({ length: 60 }, (_, index) => mine(`글 ${index}`)));
  assert.deepEqual([many.length, many[0], many.at(-1)], [50, '글 10', '글 59']);
});

test('붙여넣은 파일은 첨부하고, 글과 함께 온 그림은 글로 둔다', () => {
  const clipboard = (files, text = '') => ({ files, getData: () => text });
  const image = new File(['x'], 'image.png', { type: 'image/png' });
  const pdf = new File(['x'], '회의록.pdf', { type: 'application/pdf' });
  assert.deepEqual(pastedFiles(clipboard([image])).map(({ name, type }) => [name, type]), [['붙여넣은 이미지.png', 'image/png']]);
  assert.deepEqual(pastedFiles(clipboard([image], '표의 글')), []);
  assert.deepEqual(pastedFiles(clipboard([pdf], '회의록.pdf')), [pdf]);
  assert.deepEqual([pastedFiles(clipboard([], '글')), pastedFiles(null)], [[], []]);
});
