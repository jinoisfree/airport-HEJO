// renderMarkdown의 공개 결과(DOM 구조와 글자)를 확인한다. 전역 document·Node만 작은 대역으로 채운다.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

class FakeNode {
  static TEXT_NODE = 3;
  constructor() { this.childNodes = []; this.parent = null; }
  append(...nodes) {
    for (const node of nodes) {
      if (node instanceof FakeFragment) for (const child of node.childNodes.splice(0)) this.adopt(child);
      else this.adopt(node instanceof FakeNode ? node : new FakeText(node));
    }
  }
  adopt(node) { node.remove(); node.parent = this; this.childNodes.push(node); }
  remove() {
    if (this.parent) this.parent.childNodes.splice(this.parent.childNodes.indexOf(this), 1);
    this.parent = null;
  }
  replaceWith(node) {
    node.remove();
    this.parent.childNodes.splice(this.parent.childNodes.indexOf(this), 1, node);
    node.parent = this.parent;
    this.parent = null;
  }
  get textContent() { return this.childNodes.map((node) => node.textContent).join(''); }
  set textContent(value) { this.childNodes = []; this.append(new FakeText(value)); }
}
class FakeText extends FakeNode {
  constructor(value) { super(); this.value = String(value); this.nodeType = 3; this.nodeName = '#text'; }
  get textContent() { return this.value; }
  get data() { return this.value; }
  set data(value) { this.value = value; }
  appendData(value) { this.value += value; }
}
class FakeFragment extends FakeNode {}
class FakeElement extends FakeNode {
  constructor(tag) {
    super();
    this.tag = tag.toLowerCase(); this.nodeName = tag.toUpperCase(); this.nodeType = 1;
    this.attributes = {}; this.dataset = {}; this.className = '';
  }
  setAttribute(name, value) { this.attributes[name] = value; }
  getAttribute(name) { return name === 'class' ? this.className : this.attributes[name] ?? null; }
  getAttributeNames() { return [...(this.className ? ['class'] : []), ...Object.keys(this.attributes)]; }
  addEventListener() { throw new Error('본문에는 이벤트를 달지 않는다'); }
}
globalThis.Node = FakeNode;
globalThis.document = {
  createElement: (tag) => new FakeElement(tag),
  createTextNode: (value) => new FakeText(value),
  createDocumentFragment: () => new FakeFragment(),
};

const { markdownUpdater, renderMarkdown } = await import('../../dashboard/webapp/js/markdown.js');

const escape = (value) => value.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

/** 결과를 읽기 쉬운 글자로. class는 `.이름`, 글자 속 꺾쇠는 `&lt;`라 진짜 태그와 구별된다. */
function show(node) {
  if (node instanceof FakeText) return escape(node.value);
  const inner = node.childNodes.map(show).join('');
  if (node instanceof FakeFragment) return inner;
  const names = node.className ? `.${node.className.split(' ').join('.')}` : '';
  const attributes = Object.entries(node.attributes).map(([name, value]) => ` ${name}="${escape(String(value))}"`).join('');
  return `<${node.tag}${names}${attributes}>${inner}</${node.tag}>`;
}
const html = (text) => show(renderMarkdown(text));
/** 문단 하나의 안쪽. */
function line(text) {
  const match = /^<p\.md-p>(.*)<\/p>$/s.exec(html(text));
  assert.ok(match, `문단 하나가 아님: ${html(text)}`);
  return match[1];
}
function elements(node, found = []) {
  for (const child of node.childNodes) {
    if (child instanceof FakeElement) found.push(child);
    elements(child, found);
  }
  return found;
}
const link = (url, label) => `<a.md-link href="${url}" target="_blank" rel="noopener noreferrer">${label}</a>`;

test('1 제목: 1~3단계, 4단계 이상은 3으로, 공백이 없으면 글자', () => {
  assert.equal(html('# 가\n## 나\n### 다\n##### 라'),
    '<h3.md-h1>가</h3><h4.md-h2>나</h4><h5.md-h3>다</h5><h5.md-h3>라</h5>');
  assert.equal(line('#해시태그'), '#해시태그');
});

test('2 굵게·기울임·취소선·밑줄과 겹침', () => {
  assert.equal(line('**굵게** *기울임* ~~취소~~ <u>밑줄</u>'), '<strong>굵게</strong> <em>기울임</em> <s>취소</s> <u>밑줄</u>');
  assert.equal(line('***둘다*** __굵게2__ _기울2_'), '<strong><em>둘다</em></strong> <strong>굵게2</strong> <em>기울2</em>');
  assert.equal(line('**가 *나* 다**'), '<strong>가 <em>나</em> 다</strong>');
  assert.equal(line('snake_case_name 그리고 2 * 3 * 4'), 'snake_case_name 그리고 2 * 3 * 4');
  assert.equal(line('\\*별\\*'), '*별*');
});

test('3 인라인 코드 안은 해석하지 않는다', () => {
  assert.equal(line('앞 `**x** <u>y</u> @a HJ001` 뒤'), '앞 <code.md-inline-code>**x** &lt;u&gt;y&lt;/u&gt; @a HJ001</code> 뒤');
  assert.equal(line('``a`b``'), '<code.md-inline-code>a`b</code>');
  assert.equal(line('**a `**` b**'), '<strong>a <code.md-inline-code>**</code> b</strong>');
});

test('4 목록: 표시, 두 단계까지의 깊이, 이어지는 줄', () => {
  const items = elements(renderMarkdown('- 가\n  - 나\n    - 다\n      - 라\n- 마\n  이어지는 줄\n\n1. 하나\n2) 둘'))
    .filter((node) => node.tag === 'li');
  assert.deepEqual(items.map((item) => [item.className, item.textContent]), [
    ['md-item md-depth-0', '• 가'], ['md-item md-depth-1', '• 나'], ['md-item md-depth-2', '• 다'], ['md-item md-depth-2', '• 라'],
    ['md-item md-depth-0', '• 마\n이어지는 줄'], ['md-item md-depth-0', '1. 하나'], ['md-item md-depth-0', '2. 둘']]);
  assert.equal(line('1.5배 빠르다'), '1.5배 빠르다');
});

test('5 인용: 누가 · 언제 머리 줄', () => {
  assert.equal(html('> 우리 · 12/11 08:17: 안녕하세요\n> 둘째 줄'),
    '<blockquote.md-quote><p.md-quote-meta>우리 · 12/11 08:17:</p><p.md-p>안녕하세요</p><p.md-p>둘째 줄</p></blockquote>');
  assert.equal(html('> 우리 (12/11 08:17): 본문'), '<blockquote.md-quote><p.md-quote-meta>우리 (12/11 08:17):</p><p.md-p>본문</p></blockquote>');
  assert.equal(html('> 그냥 인용: 문장'), '<blockquote.md-quote><p.md-p>그냥 인용: 문장</p></blockquote>');
});

test('6 체크: 글머리가 있든 없든', () => {
  const items = elements(renderMarkdown('[ ] 환불\n[x] 예약\n- [X] 대문자')).filter((node) => node.tag === 'li');
  assert.deepEqual(items.map((item) => item.textContent), ['☐ 환불', '☑ 예약', '☑ 대문자']);
});

test('7 표: 정렬, 모자란 칸과 넘치는 칸, 칸 안의 |', () => {
  assert.equal(html('| 고객 | 글 | 상태 |\n|:--|:-:|--:|\n| a |\n| `x|y` | **d** | e\\|f | g |'),
    '<div.md-table><table><thead><tr><th.md-cell-left>고객</th><th.md-cell-center>글</th><th.md-cell-right>상태</th></tr></thead>'
    + '<tbody><tr><td.md-cell-left>a</td><td colspan="2"></td></tr>'
    + '<tr><td.md-cell-left><code.md-inline-code>x|y</code></td><td.md-cell-center><strong>d</strong></td><td.md-cell-right>e|f</td></tr></tbody></table></div>');
  assert.equal(line('| a | b |\n| c | d |'), '| a | b |\n| c | d |');
});

test('표 안의 인라인 코드는 여는 백틱과 같은 수로 닫힐 때까지 한 칸에 남는다', () => {
  const table = renderMarkdown('| 코드 | 뒤 |\n|---|---|\n| ``a|b`` | 1 |\n| ``a`|b`` | 2 |');
  const cells = elements(table).filter((node) => node.tag === 'td');
  assert.deepEqual(cells.map((node) => node.textContent), ['a|b', '1', 'a`|b', '2']);
});

test('닫히지 않은 백틱은 다음 표 열을 가리지 않는다', () => {
  const table = renderMarkdown('| 코드 | 뒤 |\n|---|---|\n| ``a | 1 |\n| `b | 2 |');
  const cells = elements(table).filter((node) => node.tag === 'td');
  assert.deepEqual(cells.map((node) => node.textContent), ['``a', '1', '`b', '2']);
});

test('8 글자 색 다섯 가지만', () => {
  assert.equal(line('<span color="빨강">가</span><span color=\'주황\'>나</span><span color="초록">다</span><span color="파랑">라</span><span color="보라">**마**</span>'),
    '<span.md-color-red>가</span><span.md-color-orange>나</span><span.md-color-green>다</span><span.md-color-blue>라</span><span.md-color-purple><strong>마</strong></span>');
  assert.equal(line('<span color="핑크">x</span>'), '&lt;span color=&quot;핑크&quot;&gt;x&lt;/span&gt;');
  assert.equal(line('<span color="constructor">x</span>'), '&lt;span color=&quot;constructor&quot;&gt;x&lt;/span&gt;');
});

test('9 코드 블록: 언어, 원문 그대로, 닫히지 않으면 끝까지 코드', () => {
  assert.equal(html('```swift\nlet a = 1\n    **x**\n```\n뒤'),
    '<div.md-code><div.md-code-lang>swift</div><pre><code>let a = 1\n    **x**</code></pre></div><p.md-p>뒤</p>');
  assert.equal(html('앞\n```\n# x\n\n<u>y</u>'),
    '<p.md-p>앞</p><div.md-code><pre><code># x\n\n&lt;u&gt;y&lt;/u&gt;</code></pre></div>');
});

test('9 코드 블록: 여는 백틱 수 이상이어야 닫힌다(아티팩트 울타리 안의 ``` 줄은 내용)', () => {
  assert.equal(html('````hejo-artifact id="plan" type="document" title="일정"\n앞\n```\n코드\n```\n뒤\n````\n끝'),
    '<div.md-code><div.md-code-lang>hejo-artifact</div><pre><code>앞\n```\n코드\n```\n뒤</code></pre></div><p.md-p>끝</p>');
  assert.equal(html('```\nx\n`````\n끝'), '<div.md-code><pre><code>x</code></pre></div><p.md-p>끝</p>');
});

test('10 안내 상자 세 가지, 모르는 종류는 인용', () => {
  assert.equal(html('> [!주의] 본문\n> 둘째'),
    '<div.md-callout.md-callout-caution><p.md-callout-title>⚠ 주의</p><p.md-p>본문</p><p.md-p>둘째</p></div>');
  assert.equal(html('> [!참고]\n> 다음'), '<div.md-callout.md-callout-note><p.md-callout-title>ⓘ 참고</p><p.md-p>다음</p></div>');
  assert.equal(html('> [!완료] 끝'), '<div.md-callout.md-callout-done><p.md-callout-title>✓ 완료</p><p.md-p>끝</p></div>');
  assert.equal(html('> [!위험] 모름'), '<blockquote.md-quote><p.md-p>[!위험] 모름</p></blockquote>');
});

test('11 칩과 링크', () => {
  assert.equal(line('@흑우 HJ001 [링크](https://example.com/a)'),
    `<span.md-chip>@흑우</span> <span.md-chip>HJ001</span> ${link('https://example.com/a', '링크')}`);
  assert.equal(line('(https://example.com/b).'), `(${link('https://example.com/b', 'https://example.com/b')}).`);
  assert.equal(line('user@example.com xHJ001 HJ12 hj001 @'), 'user@example.com xHJ001 HJ12 hj001 @');
  assert.equal(line('[@흑우 **굵게**](http://example.com)'), link('http://example.com/', '@흑우 <strong>굵게</strong>'));
});

test('가로줄과 CRLF', () => {
  assert.equal(html('가\r\n\r\n---\r\n나'), '<p.md-p>가</p><hr.md-rule></hr><p.md-p>나</p>');
});

test('잘못 닫힌 서식은 원문 글자로 남는다', () => {
  for (const source of ['**굵게 안 닫힘', '*기울임', '~~취소', '`코드 안 닫힘', '<u>밑줄 안 닫힘', '<span color="빨강">안 닫힘',
    '[링크](https://example.com', '[링크 닫힘 없음', '</u> 닫기만', '** **', '~ 한 개 ~', '`` ``']) {
    assert.equal(renderMarkdown(source).textContent, source);
    assert.deepEqual(elements(renderMarkdown(source)).filter((node) => !['p', 'a'].includes(node.tag)), [], source);
  }
  assert.equal(line('**닫힘** 그리고 **열림'), '<strong>닫힘</strong> 그리고 **열림');
});

test('HTML과 스크립트는 글자로 남는다', () => {
  for (const source of [
    '<script>alert(1)</script>', '<img src=x onerror=alert(1)>', '<svg onload=alert(1)>', '<svg/onload=alert(1)>',
    '<iframe srcdoc="x"></iframe>', '<style>body{display:none}</style>', '<b>굵게?</b>', '<a href="javascript:alert(1)">x</a>',
    '<span onclick="x()" color="빨강">x</span>', '<span color="빨강" onclick="x()">x</span>', '<span style="color:red">x</span>',
    '<span color="빨강"onmouseover=x>x</span>', '<u onclick=x>x</u>', '&lt;script&gt;',
  ]) {
    const result = renderMarkdown(source);
    assert.equal(result.textContent, source);
    assert.deepEqual(elements(result).map((node) => node.tag), ['p'], source);
  }
  assert.equal(line('<u><script>x</script></u>'), '<u>&lt;script&gt;x&lt;/script&gt;</u>');
  assert.equal(html('```html\n<script>x</script>\n```').includes('<script'), false);
});

test('http·https가 아닌 링크는 원문 글자로 남는다', () => {
  for (const target of [
    'javascript:alert(1)', 'JaVaScRiPt:alert(1)', ' javascript:alert(1)', 'java\tscript:alert(1)', '\u0001javascript:alert(1)',
    'java\u0000script:alert(1)', '<javascript:alert(1)>', 'data:text/html,<script>x</script>', 'DATA:text/html;base64,eA==',
    'vbscript:x', 'file:///etc/hosts', 'mailto:user@example.com', 'blob:https://example.com/x', '//example.com', '/auth/logout',
    'https:///nohost', 'https:example.com', 'https:\\\\example.com', 'https://exa\u0001mple.com', 'https://',
  ]) {
    const source = `[눌러](${target})`;
    const result = renderMarkdown(source);
    assert.equal(result.textContent, source);
    assert.equal(elements(result).some((node) => node.tag === 'a'), false, JSON.stringify(target));
  }
  assert.equal(line('javascript:alert(1) data:text/html,x'), 'javascript:alert(1) data:text/html,x');
});

test('링크 주소로 속성을 벗어나지 못하고 이미지는 부르지 않는다', () => {
  const result = renderMarkdown('[x](https://example.com/"onmouseover="alert(1)) ![그림](https://example.com/a.png)');
  const links = elements(result).filter((node) => node.tag === 'a');
  assert.equal(links.length, 2);
  for (const node of links) {
    assert.deepEqual(Object.keys(node.attributes).sort(), ['href', 'rel', 'target']);
    assert.match(node.attributes.href, /^https:\/\/example\.com\/[^"<>\s]*$/);
  }
  assert.equal(elements(result).some((node) => node.tag === 'img'), false);
});

test('20000자 이상은 서식 없는 글', () => {
  const big = '**굵게** '.repeat(3000);
  const result = renderMarkdown(big);
  assert.equal(result.textContent, big);
  assert.deepEqual(elements(result).map((node) => node.tag), ['p']);
  assert.equal(elements(renderMarkdown(`**굵게** ${'가'.repeat(19000)}`))[1].tag, 'strong');
  // 부르는 쪽이 정하면 길이와 상관없이 따른다(나눠 그리는 채팅 조각, 문서 결과물).
  assert.deepEqual(elements(renderMarkdown('**굵게**', true)).map((node) => node.tag), ['p']);
  assert.equal(elements(renderMarkdown(big, false))[1].tag, 'strong');
});

test('표의 칸이 너무 많으면 글자로 둔다', () => {
  const table = (columns) => `|${'a|'.repeat(columns)}\n|${'-|'.repeat(columns)}\n|b|`;
  assert.equal(elements(renderMarkdown(table(200)))[1].tag, 'table');
  assert.deepEqual(elements(renderMarkdown(table(201))).map((node) => node.tag), ['p']);
  assert.equal(renderMarkdown(table(201)).textContent, table(201));
});

// ── 이어 그리기 ──

/** 이어 그린 것이 처음부터 그린 것과 같은지 본다. */
function assertSame(root, text, plain) {
  const once = new FakeElement('div');
  once.append(renderMarkdown(text, plain));
  assert.equal(show(root), show(once), JSON.stringify(text));
}

test('이어 그리기: 줄 모양을 마구 섞어도 한 번에 그린 것과 같다', () => {
  const parts = ['\n', '\n', '\n\n', '- 가', '  - 나', '1. 다', '가|나', '-|-', '|', '|---|---|', '```', '````', '> 말', '# 제목', '---', '-', '글', ' ', '  이어', '**', '[x] ', '`', '\r\n'];
  let seed = 7;
  const random = (count) => { seed = (seed * 1103515245 + 12345) % 2147483648; return Math.floor((seed / 2147483648) * count); };
  for (let round = 0; round < 400; round += 1) {
    const root = new FakeElement('div');
    const update = markdownUpdater(root);
    let text = '';
    for (let step = 0; step < 25; step += 1) {
      text += parts[random(parts.length)];
      update(text);
      assertSame(root, text);
    }
  }
});

test('이어 그리기: 어디서 끊겨도 한 번에 그린 것과 같다', () => {
  const samples = [
    '# 제목\n첫 줄\n둘째 **굵게** 줄\n\n- 가\n- 나\n\n  이어짐\n\n끝 `코드`',
    '- 가\n- 나\n\n1. 하나\n\n글\n- 다',                 // 빈 줄 뒤의 글이 앞 목록에 붙는다
    '앞\n가|나\n---|---\n1|2\n3|4\n뒤\n표|아님\n끝',      // 문단의 마지막 줄이 표의 머리가 된다
    '```js\nlet a = 1;\n\nlet b;\n```\n\n뒤\n> 인용\n> 둘\n\n> [!주의] 조심\n---\n끝',
    '앞\r\n둘째\r\n\r\n[링크](https://example.com/a) 와 https://example.com/b 그리고 @흑우 HJ001',
    '<u>밑줄</u> <span color="빨강">색</span> ~~취소~~ ***둘***\n\n\n### 셋째\n[ ] 할 일\n[x] 한 일',
  ];
  for (const source of samples) for (const size of [1, 2, 3, 7]) {
    const root = new FakeElement('div');
    const update = markdownUpdater(root);
    for (let end = size; end < source.length + size; end += size) {
      const text = source.slice(0, end);
      update(text);
      assertSame(root, text);
    }
  }
});

test('이어 그리기: 앞 덩어리의 노드는 그대로이고 마지막 덩어리도 바뀐 노드만 바뀐다', () => {
  const root = new FakeElement('div');
  const update = markdownUpdater(root);
  update('# 제목\n\n앞 문단\n\n| 가 | 나 |\n|---|---|\n| 1 | 2');
  const before = [...root.childNodes];
  const cells = elements(root).filter((node) => node.tag === 'td');
  update('# 제목\n\n앞 문단\n\n| 가 | 나 |\n|---|---|\n| 1 | 23 |\n| 4 |');
  assert.equal(root.childNodes.length, 3);
  root.childNodes.forEach((node, index) => assert.equal(node, before[index]));
  const after = elements(root).filter((node) => node.tag === 'td');
  assert.equal(after[0], cells[0]);
  assert.equal(after[1], cells[1]);
  assert.equal(after[1].textContent, '23');

  // 코드 상자의 글 노드는 새로 만들지 않고 뒤에 붙인다(가로 스크롤과 고른 글자가 남는다).
  update('```\n첫 줄');
  const [box] = root.childNodes;
  const code = elements(box).find((node) => node.tag === 'code').childNodes[0];
  update('```\n첫 줄\n둘째 줄');
  assert.equal(root.childNodes[0], box);
  assert.equal(elements(box).find((node) => node.tag === 'code').childNodes[0], code);
  assert.equal(code.data, '첫 줄\n둘째 줄');
});

test('이어 그리기: 앞이 바뀌거나 짧아지거나 서식을 버리는 때', () => {
  const root = new FakeElement('div');
  const update = markdownUpdater(root);
  const same = (text, plain) => {
    update(text, plain);
    assertSame(root, text, plain);
  };
  same('가\n\n나\n\n다');
  same('라\n\n나');
  same('');
  same('**굵게** [주소](https://example.com/a)');
  same('**굵게** [주소](https://example.com/b)');
  same('**굵게** 글', true);
  same('**굵게** 글과 더', true);
  assert.equal(root.childNodes.length, 1);
  same('**굵게** 글과 더', false);
  const big = '**굵게** '.repeat(3000);
  same(big.slice(0, 19990));
  same(big);
  assert.deepEqual(elements(root).map((node) => node.className), ['md-plain']);
});

test('이어 그리기도 긴 글에서 빠르다', () => {
  const root = new FakeElement('div');
  const update = markdownUpdater(root);
  const text = '문장 하나와 **굵은 글자**와 `코드`가 있다.\n\n'.repeat(700).slice(0, 19000);
  const started = performance.now();
  for (let end = 1000; end <= text.length; end += 20) update(text.slice(0, end));
  const took = performance.now() - started;
  assert.ok(took < 900, `900번에 ${took.toFixed(0)}ms`);
});

// 채팅은 20000자부터 서식을 버리지만 문서 결과물은 100000자까지 서식으로 그린다.
for (const scale of [1, 5]) test(`악성 글도 짧은 시간 안에 끝난다(${scale * 20000}자)`, () => {
  const fill = (part, size = 19900) => part.repeat(Math.floor((size * scale) / part.length));
  const half = (part) => fill(part, 9900);
  const cases = {
    '별 짝': fill('** '), '별 여닫기': fill('**a '), '별 섞기': fill('*a **b ***c '), '밑줄': fill('_a __b '), '물결': fill('~~a '),
    '별 한 줄': fill('*'), '백틱': Array.from({ length: 190 }, (_, i) => '`'.repeat(i + 1)).join(' '), '백틱 흩기': fill('`a``b'),
    '여는 대괄호': fill('['), '대괄호 겹침': half('[') + half(']'), '여는 괄호': fill('[a]('), '괄호 겹침': `[a]${half('(')}${half(')')}`,
    '링크 겹침': half('[') + fill('](https://example.com)', 9900), '주소 반복': fill('http://['), '주소 괄호': `https://example.com/${fill(')', 19000)}`,
    '태그 열기': fill('<u>'), '태그 겹침': fill('<u>', 8000) + fill('</u>', 11000), '색 겹침': fill('<span color="빨강">', 14000) + fill('</span>', 5000),
    '태그 공백': `<span${fill(' ')}`, '꺾쇠': fill('<'), '깊은 인용': fill('>'), '인용 줄': fill('> \n'), '인용 겹침': fill('> > '),
    '깊은 목록': Array.from({ length: 190 }, (_, i) => `${' '.repeat(i)}- a`).join('\n'), '목록 줄': fill('- a\n'), '목록 공백': `- ${fill(' ')}`,
    '목록 빈 줄': `- a${fill('\n')}b`, '표 구분': `|${half('a|')}\n|${half('-|')}`, '표 넓고 길게': `|${fill('a|', 6000)}\n|${fill('-|', 6000)}\n${fill('|\n', 7000)}`,
    '표 200칸': `|${'a|'.repeat(200)}\n|${'-|'.repeat(200)}\n${fill('|\n', 18000)}`, '표 머리 반복': fill('a|b\n'),'코드 울타리': fill('```a`\n'), '제목': `#${fill(' ')}`, '가로줄': `${fill('-')}x`, '편명': fill('HJ'), '숫자': `HJ${fill('1')}가`,
    '멘션': fill('@'), '역슬래시': fill('\\'), '이모지': fill('**😀'),
  };
  for (const [name, source] of Object.entries(cases)) {
    assert.ok(source.length < 20000 * scale, `${name}: ${source.length}자`);
    const started = performance.now();
    renderMarkdown(source, false);
    const took = performance.now() - started;
    assert.ok(took < 500, `${name}: ${took.toFixed(0)}ms`);
  }
});

test('푸시 안내의 브랜치 이름은 서버가 쓴 글에서 글자 그대로 보인다(계약 6절 말로 한 푸시)', () => {
  // 서버 시험이 실제 출력과 글자까지 같은지 지키는 표본이다.
  const { texts, branches } = JSON.parse(readFileSync(new URL('../studio/fixtures/push_notices.json', import.meta.url), 'utf8'));
  assert.ok(Object.keys(texts).length === 3 && Object.keys(branches).length > 20);
  const shown = (kind, name) => renderMarkdown(texts[kind].replaceAll('{branch}', name)).textContent;
  for (const kind of Object.keys(texts)) {
    for (const [branch, written] of Object.entries(branches)) {
      assert.equal(shown(kind, written), shown(kind, 'BRANCH').replaceAll('BRANCH', branch), `${kind}: ${branch}`);
    }
  }
  // 같은 줄 앞에 있는 개발 제목의 닫히지 않은 서식이 이름까지 번지지 않는다.
  for (const [branch, written] of Object.entries(branches)) {
    const text = texts.started.replace('설정 창', '_가 *나 `다 ~~라 [마 <u>바').replaceAll('{branch}', written);
    assert.ok(renderMarkdown(text).textContent.endsWith(`의 커밋 bbbbbbb를 ${branch}에 푸시합니다.`), branch);
  }
});

test('깊은 겹침도 글자를 잃지 않는다', () => {
  const result = renderMarkdown(`${'<u>'.repeat(1000)}속${'</u>'.repeat(1000)}`);
  assert.match(result.textContent, /속/);
  assert.equal(result.textContent.replaceAll('<u>', '').replaceAll('</u>', ''), '속');
  assert.ok(elements(result).filter((node) => node.tag === 'u').length < 100);
});
