// 고객 카드의 판정. 기대값은 계약 5절과 예시, 맥 시험(CustomerChannelTests, InstagramReplyPreviewTests)에서 온다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { buttonState, instagramReplyText, layoutOf, needsFolding, sendIdOf, summaryOf } from '../../dashboard/webapp/js/customercard.js';
import { holdStreams, mergeMessagePage } from '../../dashboard/webapp/js/store.js';

const example = JSON.parse(readFileSync(new URL('../../../docs/api-examples/plugin/messages-list-card.json', import.meta.url), 'utf8')).response.items;
const PENDING = example[1];
const text = (value, role = 'body', tone = null) => ({ kind: 'text', role, text: value, tone });
const badge = (value, tone = null) => ({ kind: 'badge', text: value, tone });
const DIVIDER = { kind: 'divider' };
const composed = (...sections) => ({ type: 'composed', sections });
const cardOf = (sections, more = {}) => ({ cards: [composed(...sections)], next: [], markdown: '', ...more });
/** 맥 CustomerChannelTests의 draftCard. */
const DRAFT = cardOf([
  { layout: 'row', items: [badge('승인 대기', 'warning'), text('인스타그램 DM · 고객 A', 'caption')] },
  { items: [text('답장 초안', 'heading', 'accent'), DIVIDER, text('안녕하세요, 고객 A님.')] },
], { next: ['승인', '거절', '의견', '종결'], markdown: '승인 대기 · 고객 A' });

// ── 배치 ──

test('예시 카드를 위에서 아래로 그릴 구획으로 바꾼다', () => {
  assert.deepEqual(layoutOf(PENDING.card), {
    title: '인스타그램 DM · 고객 A',
    next: ['승인', '거절', '의견', '종결'],
    sections: [
      { isRow: true, items: [badge('승인 대기', 'warning'), text('인스타그램 DM · 고객 A', 'caption')] },
      { isRow: false, items: [text('고객 (1개)', 'caption'), text('배송은 언제 시작되나요?')] },
      { isRow: false, items: [DIVIDER, text('보낼 답장', 'caption'), text('안녕하세요, 고객 A님. 주문 확인 후 영업일 기준 2일 안에 발송해 드립니다.')] },
      { isRow: false, items: [text('근거: 배송 안내 문서 3항', 'caption')] },
    ],
  });
  assert.deepEqual(layoutOf(example[4].card).next, []);
});

test('제목은 첫 heading, 없으면 첫 글, 없으면 첫 배지다', () => {
  assert.equal(layoutOf(DRAFT).title, '답장 초안');
  assert.equal(layoutOf(cardOf([{ items: [badge('보냄'), text(''), text('본문')] }])).title, '본문');
  assert.equal(layoutOf(cardOf([{ items: [badge('보냄')] }])).title, '보냄');
  assert.equal(layoutOf(cardOf([{ items: [DIVIDER] }])).title, null);
});

test('카드가 둘 이상이면 사이에 구분선 구획을 하나 둔다', () => {
  const one = { items: [text('하나')] };
  const two = { items: [text('둘')] };
  const card = { cards: [composed(one), composed({ items: [] }), { type: 'gallery', sections: [one] }, composed(two)] };
  assert.deepEqual(layoutOf(card).sections, [
    { isRow: false, items: [text('하나')] }, { isRow: false, items: [DIVIDER] }, { isRow: false, items: [text('둘')] },
  ]);
});

test('모르는 항목은 건너뛰고, 모르는 role은 본문, 모르는 tone은 색 없음이다', () => {
  const card = cardOf([{ layout: 'grid', items: [
    { kind: 'image', url: 'x' }, { kind: 'text', role: 'giant', text: '크게', tone: 'rainbow' }, { kind: 'badge' }, { kind: 'text', text: 7 },
    null, 3, 'text', [text('x')], { kind: 'image', text: '글' }, { kind: 'divider', text: '글' }, { kind: 'badge', text: '배지', tone: { a: 1 } },
  ] }]);
  assert.deepEqual(layoutOf(card).sections, [{ isRow: false, items: [text('크게'), DIVIDER, badge('배지')] }]);
});

const BROKEN = [
  undefined, null, 'card', 7, true, [], {}, { cards: null }, { cards: {} }, { cards: 'x' }, { cards: [] }, { cards: [null, 1, 'a', []] },
  { cards: [{ type: 'gallery', sections: [{ items: [text('글')] }] }] }, { cards: [{ sections: [{ items: [text('글')] }] }] },
  { cards: [{ type: ['composed'], sections: [{ items: [text('글')] }] }] },
  ...[undefined, null, {}, 'x', 5, [], [null], [1], [[]], [{}], [{ items: {} }], [{ items: 'ab' }], [{ items: [null, {}, []] }]]
    .map((sections) => ({ cards: [{ type: 'composed', sections }], next: ['승인'], markdown: '글' })),
];

test('깨진 모양은 던지지 않고 그릴 수 없는 카드가 된다', () => {
  for (const card of BROKEN) {
    const name = JSON.stringify(card);
    assert.equal(layoutOf(card), null, name);
    assert.equal(summaryOf(card), '', name);
    assert.equal(needsFolding(card), false, name);
    assert.equal(instagramReplyText(card), null, name);
    assert.equal(stateOf({}, { message: { ...PENDING, card } }).visible, false, name);
  }
});

test('버튼 글자는 빈 것, 겹치는 것, 글자가 아닌 것만 빼고 원문을 쓴다', () => {
  const next = (value) => layoutOf({ ...DRAFT, next: value }).next;
  assert.deepEqual(next(['종결', ' ', '종결', '의견', '', null, 3, ['승인'], ' 승인 ']), ['종결', '의견', ' 승인 ']);
  for (const value of [undefined, null, '승인', {}, 3]) assert.deepEqual(next(value), []);
});

test('화면 낭독기의 한 줄은 제목 뒤에 다음 항목 셋까지다', () => {
  assert.equal(summaryOf(DRAFT), '고객 카드, 답장 초안, 승인 대기, 인스타그램 DM · 고객 A, 안녕하세요, 고객 A님.');
  const long = cardOf([{ items: [text('가'.repeat(41), 'heading'), text('나'.repeat(30)), text('다\n'.repeat(16)), text('라'), text('마')] }]);
  assert.equal(summaryOf(long), `고객 카드, ${'가'.repeat(39)}…, ${'나'.repeat(30)}, ${'다 '.repeat(14)}다…, 라`);
});

// ── 접기 ──

test('추정 줄 수가 10을 넘어야 접는다. 28자를 한 줄로 센다', () => {
  const folds = (...sections) => needsFolding(cardOf(sections));
  const lines = (count, line = '가') => Array(count).fill(line).join('\n');
  assert.equal(folds({ items: [text(lines(10))] }), false, '10줄');
  assert.equal(folds({ items: [text(lines(11))] }), true, '11줄');
  assert.equal(folds({ items: [text(lines(11, ''))] }), true, '빈 줄도 한 줄');
  assert.equal(folds({ items: [text(lines(10, '가'.repeat(28)))] }), false, '28자는 한 줄');
  assert.equal(folds({ items: [text(`${lines(9)}\n${'가'.repeat(29)}`)] }), true, '29자는 두 줄');
  assert.equal(folds({ items: [text(lines(10, '😀'.repeat(28)))] }), false, '글자로 센다');
  assert.equal(folds({ items: [text(lines(8)), DIVIDER, badge('배지')] }), false, '세로는 합');
  assert.equal(folds({ items: [text(lines(9)), DIVIDER, badge('배지')] }), true, '세로는 합');
  assert.equal(folds({ layout: 'row', items: [text(lines(9)), text(lines(9))] }, { items: [text('가')] }), false, '가로는 최댓값');
  assert.equal(folds({ layout: 'row', items: [text(lines(10)), text('가')] }, { items: [text('가')] }), true, '가로는 최댓값');
  assert.equal(needsFolding(DRAFT), false);
});

// ── 답장 원문(맥 InstagramReplyPreviewTests) ──

/** 카드를 만드는 쪽이 500자씩 나누며 공백과 보이지 않는 문자를 잃는 것을 되풀이한다. 기대값은 나누기 전 원문이다. */
function chunks(source) {
  const isSpace = (char) => /\p{White_Space}/u.test(char);
  let rest = [...source].filter((char) => !/[\u200b\u2060\ufeff\u202a-\u202e\u2066-\u2069]/u.test(char)).map((char) => (char < ' ' ? ' ' : char));
  const result = [];
  while (rest.length) {
    const window = rest.slice(0, 500);
    const space = rest.length > 500 ? window.findLastIndex(isSpace) : -1;
    const end = space === -1 ? window.length : space;
    const piece = rest.slice(0, end).join('').trim();
    if (piece) result.push(piece);
    rest = rest.slice(end);
    while (rest.length && isSpace(rest[0])) rest.shift();
  }
  return result;
}

function board(reply, { label = '보낼 답장', question = '언제 오나요?', reason = null } = {}) {
  const isPending = label === '보낼 답장';
  const status = isPending ? '승인 대기' : '보냄';
  const channel = '인스타그램 DM · 고객 A';
  const sections = [{ layout: 'row', items: [badge(status, isPending ? 'warning' : 'good'), text(channel, 'caption')] }];
  const add = (items) => { for (let at = 0; at < items.length; at += 6) sections.push({ items: items.slice(at, at + 6) }); };
  let markdown = `${status} · ${channel}`;
  if (isPending) {
    markdown += `\n\n고객 (1개)\n\n${question}`;
    add([text('고객 (1개)', 'caption'), ...chunks(question).map((piece) => text(piece))]);
  }
  markdown += `\n\n${label}\n${reply}`;
  add([DIVIDER, text(label, 'caption'), ...chunks(reply).map((piece) => text(piece))]);
  if (reason !== null) {
    markdown += `\n\n근거: ${reason}`;
    add(chunks(`근거: ${reason}`).map((piece) => text(piece, 'caption')));
  }
  return cardOf(sections, { next: isPending ? ['승인', '거절', '의견', '종결'] : [], markdown });
}

test('예시 카드의 답장 원문을 뽑는다', () => {
  const reply = '안녕하세요, 고객 A님. 주문 확인 후 영업일 기준 2일 안에 발송해 드립니다.';
  assert.equal(instagramReplyText(PENDING.card), reply);
  assert.equal(instagramReplyText(example[4].card), reply);
});

test('여러 칸으로 나뉜 답장도 글자 하나 잃지 않는다', () => {
  for (const count of [499, 500, 501, 3501]) {
    const reply = `${'가'.repeat(count - 2)}e\u0301`;
    const card = board(reply);
    if (count === 3501) assert.deepEqual(card.cards[0].sections.slice(-2).map(({ items }) => items.length), [6, 4]);
    assert.equal(instagramReplyText(card), reply, String(count));
  }
  const spaced = `${'가'.repeat(497)} \u2003\u00a0  ${'나'.repeat(300)}`;
  assert.deepEqual(chunks(spaced), ['가'.repeat(497), '나'.repeat(300)]);
  assert.equal(instagramReplyText(board(spaced)), spaced);
});

test('문단, 들여쓰기, 기호와 보이지 않는 문자를 원문대로 둔다', () => {
  const reply = '**반갑습니다** 👩🏽‍💻\n\n\n    # [안내] _본문_\t글\n\n근거: 답장 속 문장\u0001\u200b\u2060\ufeff\u202a\u202e\u2066\u2069끝';
  const question = '질문\n\n보낼 답장\n고객이 적은 내용';
  for (const card of [board(reply, { question }), board(reply, { question, reason: '배송 규정' }), board(reply, { label: '보낸 답장' })]) {
    assert.equal(instagramReplyText(card), reply);
  }
  const quoting = '앞\n\n보낼 답장\n뒤';
  assert.equal(instagramReplyText(board(quoting)), quoting, '답장 속의 같은 표지');
});

test('나뉜 근거 전체가 맞아야 한다', () => {
  const reply = '내일\n\n출발합니다.';
  const card = board(reply, { reason: `${'가'.repeat(3100)}끝` });
  assert.equal(instagramReplyText(card), reply);
  assert.equal(instagramReplyText({ ...card, markdown: `${card.markdown.slice(0, -1)}오류` }), null);
});

test('확실하지 않은 답장은 뽑지 않는다', () => {
  const card = board('출발합니다.');
  const none = (value, name) => assert.equal(instagramReplyText(value), null, name);
  none(board('출발합니다.', { label: '직접 보낸 답장' }), '모르는 표지');
  none(board('\u200b\n '), '빈 답장');
  none({ ...card, cards: [...card.cards, ...card.cards] }, '표지가 둘');
  none({ ...card, cards: [] }, '카드 없음');
  for (const markdown of ['', undefined, 5, '직접 보낼 답장\n출발합니다.']) none({ ...card, markdown }, String(markdown));
  const overflow = board('가'.repeat(800));
  overflow.cards[0].sections[2].items[3] = text('나머지 내용은 생략되었습니다.');
  none(overflow, '생략된 답장');
  const row = board('출발합니다.');
  row.cards[0].sections[2].layout = 'row';
  none(row, '가로 구획의 표지');
});

// ── 버튼 ──

const TOPIC = { id: PENDING.topic_id, archived: false };
const send = (state, topicId = TOPIC.id) => ({ id: 'x', topicId, state });

function stateOf(change, { topic = TOPIC, message = PENDING } = {}) {
  const base = initialState();
  const chat = { ...base.chat, topicId: TOPIC.id, items: [example[0], message], ...change.chat };
  return buttonState({ ...base, sentSeq: {}, stream: 'live', ...change, chat }, topic, message);
}

test('버튼은 마지막 글이 next가 있는 카드일 때만 보인다', () => {
  const labels = ['승인', '거절', '의견', '종결'];
  assert.deepEqual(stateOf({}), { visible: true, enabled: true, labels });
  const hidden = { visible: false, enabled: false, labels: [] };
  assert.deepEqual(stateOf({ chat: { items: example.slice(0, 3) } }), hidden, '뒤에 새 글이 왔다');
  assert.deepEqual(stateOf({ chat: { items: [] } }), hidden, '글이 없다');
  assert.deepEqual(stateOf({}, { message: example[4] }), hidden, 'next가 비었다');
  assert.deepEqual(stateOf({}, { message: example[0] }), hidden, '카드가 없다');
});

test('보이는 버튼이 켜지는 조건', () => {
  const { seq } = PENDING;
  const table = [
    ['보내는 중', { sends: [send('sending')] }, {}, false],
    ['실패한 글이 남음', { sends: [send('failed')] }, {}, false],
    ['다른 주제의 전송', { sends: [send('sending', 'other')] }, {}, true],
    ['보냈지만 새 글이 아직 안 옴', { sentSeq: { [TOPIC.id]: seq + 1 } }, {}, false],
    ['카드보다 먼저 보낸 글', { sentSeq: { [TOPIC.id]: seq - 1 } }, {}, true],
    ['카드와 같은 순번', { sentSeq: { [TOPIC.id]: seq } }, {}, true],
    ['다른 주제에 보낸 글', { sentSeq: { other: seq + 9 } }, {}, true],
    ['연결 중', { stream: 'connecting' }, {}, false],
    ['다시 연결 중', { stream: 'reconnecting' }, {}, false],
    ['멈춤', { stream: 'stopped' }, {}, false],
    ['읽는 중', { chat: { loading: true } }, {}, false],
    ['보관된 주제', {}, { topic: { ...TOPIC, archived: true } }, false],
    ['주제를 모름', {}, { topic: null }, false],
    ['다른 주제', {}, { topic: { ...TOPIC, id: 'other' } }, false],
  ];
  for (const [name, change, more, enabled] of table) {
    assert.deepEqual(stateOf(change, more), { visible: true, enabled, labels: ['승인', '거절', '의견', '종결'] }, name);
  }
});

test('최신 조회를 실패한 캐시의 종결 버튼은 새 카드가 확인될 때까지 잠근다', () => {
  const closed = { ...PENDING, id: 'closed', seq: PENDING.seq + 1, card: { ...DRAFT, next: [] } };
  const fresh = { ...PENDING, id: 'fresh', seq: PENDING.seq + 2, card: DRAFT };
  const cached = { topicId: TOPIC.id, items: [PENDING], error: '최신 글을 읽지 못했어요' };
  assert.equal(stateOf({ chat: cached }).enabled, false);
  assert.equal(stateOf({ chat: { items: [PENDING, closed, fresh] } }).visible, false);
  assert.equal(stateOf({ chat: { items: [PENDING, closed, fresh] } }, { message: fresh }).enabled, true);
});

for (const [name, rows] of [
  ['빈 응답', []],
  ['이전 순번 응답', [{ ...example[0], seq: 1 }]],
  ['같은 글의 이전 순번 응답', [{ ...PENDING, seq: 1 }]],
]) {
  test(`재연결 뒤 ${name}만 받으면 종결 버튼을 계속 잠근다`, () => {
    const card = { ...PENDING, seq: 2 };
    const base = initialState();
    const held = { ...base, stream: 'live', chat: holdStreams({ ...base.chat, topicId: TOPIC.id, items: [card] }) };
    const merge = (state, items) => mergeMessagePage(state, TOPIC.id, { items, page: { limit: 30, before: null, after: null } }, 'latest');

    const reconnected = merge(held, rows);
    const cached = reconnected.chat.items.at(-1);
    assert.equal(cached.id, card.id);
    assert.equal(cached.seq, 2);
    assert.deepEqual(buttonState(reconnected, TOPIC, cached), {
      visible: true, enabled: false, labels: ['승인', '거절', '의견', '종결'],
    });

    const confirmed = merge(reconnected, [card]);
    assert.equal(buttonState(confirmed, TOPIC, confirmed.chat.items.at(-1)).enabled, true);
  });
}

test('전송 번호는 카드와 버튼으로 정해지고 서버의 64자 안이다', () => {
  const ids = PENDING.card.next.map((label) => sendIdOf(PENDING, label));
  assert.deepEqual(ids, ['card-msg_example_42-0', 'card-msg_example_42-1', 'card-msg_example_42-2', 'card-msg_example_42-3']);
  assert.equal(sendIdOf(structuredClone(PENDING), '승인'), ids[0], '다시 받은 같은 카드');
  assert.ok(ids.every((id) => id.length <= 64));
  assert.equal(sendIdOf({ ...PENDING, card: { ...PENDING.card, next: ['', '종결', '종결', '의견'] } }, '의견'), 'card-msg_example_42-1', '걸러 낸 뒤의 자리');
});
