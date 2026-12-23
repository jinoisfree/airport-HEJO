// 결과물 찾기(플러그인·맥 앱과 같은 사례), 채팅 조각, CSV, SHA-256.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { chatPieces, findArtifacts, parseCsv } from '../../dashboard/webapp/js/artifacts.js';
import { sha256Hex } from '../../dashboard/webapp/js/sha256.js';

const { cases } = JSON.parse(readFileSync(new URL('../../../docs/artifact-fence-cases.json', import.meta.url), 'utf8'));
const fence = (attributes, body = '안') => `\`\`\`\`hejo-artifact ${attributes}\n${body}\n\`\`\`\``;
const doc = (id, body) => fence(`id="${id}" type="document" title="제목 ${id}"`, body);
const saved = (slug, extra = {}) => ({ artifact_id: `art_${slug}`, version: 1, slug, kind: 'document', title: `제목 ${slug}`, ...extra });
const chip = (state, title, extra = {}) => ({ chip: { state, kind: 'document', title, ...extra } });
const opens = (slug, extra = {}) => chip('saved', `제목 ${slug}`, { id: `art_${slug}`, version: 1, ...extra });

/** 결과물의 줄을 모두 뺀 나머지 줄(공통 사례의 `outside`). */
function outside(text, found) {
  const lines = [];
  let position = 0;
  for (const line of text.split('\n')) {
    if (!found.some(({ start, end }) => position >= start && position <= end)) lines.push(line.replace(/\r$/, ''));
    position += line.length + 1;
  }
  return lines.join('\n');
}

test('공통 사례: 플러그인·맥 앱과 같은 결과', () => {
  assert.ok(cases.length >= 40);
  for (const { name, text, expected, outside: rest, repeat } of cases) {
    const fill = (value) => (repeat && typeof value === 'string' ? value.replaceAll(repeat.token, repeat.char.repeat(repeat.count)) : value);
    const source = fill(text);
    const { found } = findArtifacts(source);
    assert.deepEqual(found.map(({ start, end, ...item }) => item), expected.map((item) => ({ ...item, content: fill(item.content) })), name);
    assert.equal(outside(source, found), fill(rest), name);
  }
});

test('sha256Hex는 표준 구현과 같다', () => {
  for (let length = 0; length < 200; length += 1) {
    const text = '가a😀é'.repeat(60).slice(0, length).toWellFormed();
    assert.equal(sha256Hex(text), createHash('sha256').update(text, 'utf8').digest('hex'), String(length));
  }
  const long = '긴 글 '.repeat(30000);
  assert.equal(sha256Hex(long), createHash('sha256').update(long, 'utf8').digest('hex'));
});

test('칩: 저장됨은 서버의 제목·종류·판으로, 앞뒤 글은 그대로 남는다', () => {
  const text = `정리했어요.\n\n${doc('plan')}\n\n더 필요하면 말해 주세요.\n`;
  assert.deepEqual(chatPieces(text, [saved('plan', { version: 3, title: '바꾼 이름' })], false), [
    { text: '정리했어요.' }, opens('plan', { version: 3, title: '바꾼 이름' }), { text: '더 필요하면 말해 주세요.' }]);
  assert.deepEqual(chatPieces(doc('plan'), [saved('plan')], false), [opens('plan')]);
  assert.deepEqual(chatPieces(text.replaceAll('\n', '\r\n'), [saved('plan')], false), [
    { text: '정리했어요.' }, opens('plan'), { text: '더 필요하면 말해 주세요.' }]);
});

test('칩: 순서가 달라도, 같은 내용이라 뒤에 붙었어도 id로 잇는다', () => {
  const text = `${doc('a')}\n${doc('b')}\n${doc('c')}`;
  assert.deepEqual(chatPieces(text, [saved('c'), saved('a', { version: 2 })], false), [
    opens('a', { version: 2 }), { text: doc('b') }, opens('c')]);
});

test('칩: 만드는 중은 표시한 펜스만, 닫히지 않은 것도', () => {
  const html = '```html\n<html></html>\n```';
  assert.deepEqual(chatPieces(`앞\n${doc('a')}\n${html}\n${doc('b').slice(0, -5)}`, undefined, true), [
    { text: '앞' }, chip('making', '제목 a'), { text: html }, chip('making', '제목 b')]);
  const making = (text) => chatPieces(text, undefined, true);
  assert.deepEqual(making('````hejo-artifact'), [chip('making', '새 결과물')]);
  assert.deepEqual(making('````hejo-artifact id="a" type="table" title="절반'), [chip('making', '새 결과물', { kind: 'table' })]);
  assert.deepEqual(making('````hejo-artifact id="a" type="table" title="표"'), [chip('making', '표', { kind: 'table' })]);
  // 다 온 여는 줄이 틀렸거나 앞에 나온 id면 결과물이 되지 않는다.
  for (const text of ['````hejo-artifact id="A" type="table" title="표"\n안', `${html}\n\`\`\`\`\`x\n${doc('a')}`, '````hejo-art']) {
    assert.deepEqual(making(text), [{ text }]);
  }
  assert.deepEqual(making(`${doc('a')}\n${doc('a').slice(0, -5)}`), [chip('making', '제목 a'), { text: doc('a').slice(0, -5) }]);
});

test('칩: 끝났는데 저장되지 않았으면 파일만 실패를 알리고 나머지는 원문이다', () => {
  const file = fence('id="f" type="file" title="보고서" path="a.pdf"', '');
  assert.deepEqual(chatPieces(`${doc('a')}\n${file}`, undefined, false), [{ text: doc('a') }, chip('missing', '보고서', { kind: 'file' })]);
  for (const text of [doc('a'), doc('a').slice(0, -5), '```html\n<html></html>\n```', '그냥 글', '']) {
    assert.deepEqual(chatPieces(text, undefined, false), [{ text }]);
    assert.deepEqual(chatPieces(text, [saved('other')], false), [{ text }]);
  }
});

test('칩: 표시 없는 html·svg는 내용이 맞는 것에만 붙는다', () => {
  const svg = (body) => `\`\`\`svg\n<svg>${body}</svg>\n\`\`\``;
  const slug = (body) => `image-${createHash('sha256').update(`<svg>${body}</svg>`).digest('hex').slice(0, 8)}`;
  const text = `${svg('하나')}\n${svg('둘')}\n${svg('하나')}`;
  const image = (name, extra) => saved(name, { kind: 'image', title: '그림', ...extra });
  assert.deepEqual(chatPieces(text, [image(slug('둘')), image(`${slug('하나')}-2`, { version: 4 })], false), [
    { text: svg('하나') },
    opens(slug('둘'), { kind: 'image', title: '그림' }),
    opens(`${slug('하나')}-2`, { kind: 'image', title: '그림', version: 4 })]);
});

test('CSV: 따옴표, 줄바꿈, 빈 줄, 닫히지 않은 따옴표', () => {
  const table = {
    'a,b\n1,2': [['a', 'b'], ['1', '2']],
    '\ufeffa,b\r\n1,2\r\n': [['a', 'b'], ['1', '2']],
    'a\rb': [['a'], ['b']],
    '"a,1","줄\n바꿈","""따옴표"""\n': [['a,1', '줄\n바꿈', '"따옴표"']],
    'a,\n\n,b': [['a', ''], [''], ['', 'b']],
    '"가"나,다': [['가나', '다']],
    '글 "안" 따옴표,x': [['글 "안" 따옴표', 'x']],
    '"안 닫힘,b\nc,d': [['"안 닫힘', 'b'], ['c', 'd']],
    'a,"안 ""닫힘,b\nc': [['a', '"안 ""닫힘', 'b'], ['c']],
    '""\n"",': [[''], ['', '']],
    '': [],
  };
  for (const [text, rows] of Object.entries(table)) assert.deepEqual(parseCsv(text), rows, JSON.stringify(text));
});

test('악성 글도 짧은 시간 안에 끝난다', () => {
  const size = 1000000;
  const fill = (part) => part.repeat(Math.floor(size / part.length));
  const cases = {
    '백틱': fill('`'), '백틱 줄': fill('`\n'), '울타리 줄': fill('```\n'), '긴 울타리': fill('`````````\n'), '점점 긴 울타리': Array.from({ length: 1400 }, (_, i) => '`'.repeat(i)).join('\n'),
    '줄바꿈': fill('\n'), '빈칸': fill(' '), '빈칸 줄': fill('   \n'), '긴 줄': fill('가'), 'CR': fill('\r'), 'CRLF': fill('\r\n'),
    '여는 줄 반복': fill('````hejo-artifact\n'), '속성 공백': `\`\`\`\`hejo-artifact${fill(' ')}x`, '속성 이름': `\`\`\`\`hejo-artifact ${fill('a')}`,
    '속성 반복': `\`\`\`\`hejo-artifact${Array.from({ length: 50000 }, (_, i) => ` a${i}="b"`).join('')}\n안\n\`\`\`\``,
    '제목 공백': fence(`id="a" type="document" title="${fill(' ')}가"`), '닫는 줄 공백': `${doc('a')}${fill(' ')}`,
    '펜스 반복': fill(`${doc('a')}\n`), '펜스 사이 줄바꿈': `${doc('a')}${fill('\n')}끝`, '언어 공백': `\`\`\`${fill(' ')}html\n<html>\n\`\`\``,
  };
  const inside = (kind, body) => `\`\`\`${kind}\n${body.slice(0, 99000)}\n\`\`\`\n`.repeat(10);
  for (const part of ['<title ', '<title>', '</title ', '</title>', ' ', '\n', '<title>\u3000']) cases[`html ${JSON.stringify(part)}`] = inside('html', `<html>${fill(part)}`);
  cases['svg 서로 다름'] = Array.from({ length: 5000 }, (_, i) => `\`\`\`svg\n<svg>${i}</svg>\n\`\`\``).join('\n');
  for (const [name, source] of Object.entries(cases)) {
    for (const streaming of [true, false]) {
      const started = performance.now();
      chatPieces(`${source}\nhejo-artifact`, [saved('a')], streaming);
      const took = performance.now() - started;
      assert.ok(took < 500, `${name}: ${took.toFixed(0)}ms`);
    }
  }
  for (const part of ['"', '""', '",', ',"', ',', '\n', '"\n', 'a"', '"a""']) {
    const started = performance.now();
    parseCsv(fill(part));
    const took = performance.now() - started;
    assert.ok(took < 800, `CSV ${JSON.stringify(part)}: ${took.toFixed(0)}ms`);
  }
});
