// 채팅 서식(계약 1.11절 11개)을 DOM 노드로 그린다. 해석은 맥 앱의 MarkdownParser·MarkdownInlineParser와 같다.
// 본문은 믿을 수 없는 글이다. 글자는 textContent로만 넣고, 속성은 확인을 통과한 링크 주소 하나만 넣는다.
import { LIMITS } from './contract.js';
import { h } from './dom.js';

const COLORS = { 빨강: 'red', 주황: 'orange', 초록: 'green', 파랑: 'blue', 보라: 'purple' };
const CALLOUTS = [['주의', '⚠ 주의', 'caution'], ['참고', 'ⓘ 참고', 'note'], ['완료', '✓ 완료', 'done']];
const ESCAPABLE = '\\`*_~[]()<>@#|!';
/** 이보다 깊은 겹침은 글자로 둔다(재귀와 DOM 깊이를 묶는다). */
const MAX_DEPTH = 24;
const MAX_URL = 2048;
const SCHEME = /https?:\/\//y;

const isLongText = (text) => text.length >= LIMITS.renderPlainChars;
const linesOf = (text) => text.replace(/\r\n?/g, '\n').split('\n');

/** 큰 글은 서식 없이 그린다. 글을 나눠 그리는 쪽은 합친 길이로 `plain`을 정해 준다. @returns {DocumentFragment} */
export function renderMarkdown(text, plain = isLongText(String(text ?? ''))) {
  const source = String(text ?? '');
  const out = document.createDocumentFragment();
  if (plain) out.append(h('p', { class: 'md-plain' }, source));
  else {
    const lines = linesOf(source);
    out.append(...findBlocks(lines).map((block) => block.build()));
  }
  return out;
}

/**
 * 답이 써지는 동안 `root` 안을 고쳐 그리는 함수를 준다. 결과는 renderMarkdown과 같고, 바뀐 덩어리의 바뀐 노드만 만진다.
 * 그래야 고른 글자와 표·코드의 가로 스크롤이 글 조각마다 풀리지 않는다.
 * @returns {(text: string, plain?: boolean) => void}
 */
export function markdownUpdater(root) {
  let shown = null;    // {text, plain}
  let blocks = [];     // {start, source, node}

  return function update(text, plain = isLongText(text)) {
    const isSameKind = shown?.plain === plain;
    if (isSameKind && shown.text === text) return;
    const isGrown = isSameKind && text.startsWith(shown.text);
    shown = { text, plain };
    const lines = plain ? [] : linesOf(text);
    // 뒤에 붙은 글이 바꿀 수 있는 것은 마지막 두 덩어리뿐이다(문단이 앞 목록의 항목이나 표의 머리 줄이 되는 때).
    const kept = isGrown ? blocks.slice(0, -2) : [];
    const found = plain
      ? [{ start: 0, source: text, build: () => h('p', { class: 'md-plain' }, text) }]
      : findBlocks(lines, isGrown ? blocks[kept.length]?.start : 0)
        .map(({ start, end, build }) => ({ start, source: lines.slice(start, end).join('\n'), build }));
    const next = found.map(({ start, source, build }, index) => {
      const old = blocks[kept.length + index];
      if (isSameKind && old?.source === source) return { start, source, node: old.node };
      const node = build();
      if (old) return { start, source, node: patch(old.node, node) };
      root.append(node);
      return { start, source, node };
    });
    for (const old of blocks.slice(kept.length + next.length)) old.node.remove();
    blocks = [...kept, ...next];
  };
}

/** `node`를 `next`와 같은 모양으로 고친다. 껍데기가 다르면 통째로 바꾼다. @returns {Node} 화면에 남은 노드 */
function patch(node, next) {
  if (node.nodeName !== next.nodeName || !hasSameAttributes(node, next)) {
    node.replaceWith(next);
    return next;
  }
  if (node.nodeType === Node.TEXT_NODE) {
    // 덧붙이기만 하면 이미 고른 글자가 풀리지 않는다.
    if (next.data.startsWith(node.data)) { if (next.data.length > node.data.length) node.appendData(next.data.slice(node.data.length)); }
    else node.data = next.data;
    return node;
  }
  const old = [...node.childNodes];
  const wanted = [...next.childNodes];
  wanted.forEach((child, index) => { if (old[index]) patch(old[index], child); else node.append(child); });
  for (const child of old.slice(wanted.length)) child.remove();
  return node;
}

function hasSameAttributes(a, b) {
  if (a.nodeType === Node.TEXT_NODE) return true;
  const names = b.getAttributeNames();
  return a.getAttributeNames().length === names.length && names.every((name) => a.getAttribute(name) === b.getAttribute(name));
}

// ── 블록 ──────────────────────────────────────────────

/**
 * `from`번째 줄부터 덩어리로 가른다. 가르기는 줄만 보고, 글 안쪽 해석과 노드 만들기는 `build()`가 한다.
 * 덩어리의 모양은 제 줄(`start`부터 `end` 앞까지)만으로 정해진다.
 */
function findBlocks(lines, from = 0) {
  const blocks = [];
  let start = from;
  while (start < lines.length) {
    if (!lines[start].trim()) { start += 1; continue; }
    const block = blockAt(lines, start);
    blocks.push({ start, ...block });
    start = block.end;
  }
  return blocks;
}

function blockAt(lines, start) {
  const line = lines[start];
  const trimmed = line.trim();
  if (isFence(trimmed)) {
    // 여는 백틱 수 이상이어야 닫힌다(더 긴 울타리 안의 ``` 줄은 내용이다).
    const ticks = /^`+/.exec(trimmed)[0];
    const closes = (text) => text.startsWith(ticks) && /^`+$/.test(text);
    let close = start + 1;
    while (close < lines.length && !closes(lines[close].trim())) close += 1;
    const language = trimmed.slice(ticks.length).trim().split(/\s/)[0];
    return {
      end: Math.min(close + 1, lines.length),
      build: () => h('div', { class: 'md-code' },
        language && h('div', { class: 'md-code-lang' }, language),
        h('pre', {}, h('code', {}, lines.slice(start + 1, close).join('\n')))),
    };
  }
  const columns = tableColumns(lines, start);
  if (columns) {
    let end = start + 2;
    while (end < lines.length && lines[end].includes('|')) end += 1;
    return { end, build: () => renderTable(lines.slice(start, end), columns) };
  }
  const heading = parseHeading(trimmed);
  if (heading) return { end: start + 1, build: () => h(`h${heading.level + 2}`, { class: `md-h${heading.level}` }, inline(heading.text)) };
  if (isRule(trimmed)) return { end: start + 1, build: () => h('hr', { class: 'md-rule' }) };
  if (isQuote(line)) {
    let end = start + 1;
    while (end < lines.length && isQuote(lines[end])) end += 1;
    return { end, build: () => renderQuote(lines.slice(start, end).map((text) => text.replace(/^ *> ?/, ''))) };
  }
  if (parseListLine(line)) {
    const { items, end } = parseList(lines, start);
    return { end, build: () => renderList(items) };
  }
  let end = start + 1;
  while (end < lines.length && lines[end].trim() && !startsBlock(lines, end)) end += 1;
  return { end, build: () => h('p', { class: 'md-p' }, inline(lines.slice(start, end).join('\n'))) };
}

function startsBlock(lines, i) {
  const trimmed = lines[i].trim();
  return isFence(trimmed) || parseHeading(trimmed) !== null || isRule(trimmed) || isQuote(lines[i])
    || parseListLine(lines[i]) !== null || tableColumns(lines, i) !== null;
}

/** ```` ```글``` ````처럼 한 줄에서 닫히면 인라인 코드다. */
function isFence(trimmed) {
  return trimmed.startsWith('```') && !trimmed.replace(/^`+/, '').includes('`');
}

function parseHeading(trimmed) {
  const match = /^(#{1,6})[ \t](.*)$/s.exec(trimmed);
  const text = match ? match[2].trim() : '';
  return text ? { level: Math.min(match[1].length, 3), text } : null;
}

function isRule(trimmed) { return /^(?:-{3,}|\*{3,}|_{3,})$/.test(trimmed); }

function isQuote(line) { return /^ *>/.test(line); }

function parseListLine(line) {
  const match = /^([ \t]*)(?:([-*+•])[ \t]|(\d{1,9})[.)][ \t]|(?=\[))(.*)$/s.exec(line);
  if (!match) return null;
  let indent = 0;
  for (const c of match[1]) indent += c === '\t' ? 4 : 1;
  const body = match[4].trimStart();
  const check = /^\[([ xX])\][ \t](.*)$/s.exec(body);
  const bare = !match[2] && !match[3];
  if (bare && !check) return null;
  const text = (check ? check[2] : body).trim();
  if (!text) return null;
  if (check) return { indent, kind: 'check', marker: check[1] === ' ' ? '☐' : '☑', text };
  return match[3] ? { indent, kind: 'number', marker: `${Number(match[3])}.`, text } : { indent, kind: 'bullet', marker: '•', text };
}

function parseList(lines, start) {
  const items = [];
  const indents = [];
  let i = start;
  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) {
      // 빈 줄 뒤에 목록 줄이 이어지면 같은 목록이다.
      let next = i + 1;
      while (next < lines.length && !lines[next].trim()) next += 1;
      if (next < lines.length && parseListLine(lines[next])) { i = next; continue; }
      break;
    }
    const item = parseListLine(line);
    if (item) {
      while (indents.length && indents.at(-1) > item.indent) indents.pop();
      if (indents.at(-1) !== item.indent) indents.push(item.indent);
      items.push({ ...item, depth: Math.min(indents.length - 1, 2), text: [item.text] });
    } else if (/^[ \t]/.test(line) && !isFence(line.trim()) && !parseHeading(line.trim()) && !isQuote(line)) {
      items.at(-1).text.push(line.trim());
    } else break;
    i += 1;
  }
  return { items, end: i };
}

function renderList(items) {
  return h('ul', { class: 'md-list', role: 'list' }, items.map((item) => h('li', { class: `md-item md-depth-${item.depth}` },
    h('span', { class: `md-marker md-marker-${item.marker === '☑' ? 'done' : item.kind}` }, item.marker), ' ',
    h('span', { class: 'md-item-text' }, inline(item.text.join('\n'))))));
}

function renderQuote(lines) {
  const first = lines[0].trim();
  const line = (text) => h('p', { class: 'md-p' }, inline(text));
  for (const [name, title, tone] of CALLOUTS) {
    const tag = `[!${name}]`;
    if (!first.startsWith(tag)) continue;
    const rest = first.slice(tag.length).trim();
    const body = rest ? [rest, ...lines.slice(1)] : lines.slice(1);
    return h('div', { class: `md-callout md-callout-${tone}` }, h('p', { class: 'md-callout-title' }, title), body.map(line));
  }
  const body = [...lines];
  while (body.length && !body.at(-1).trim()) body.pop();
  const meta = body.length ? splitQuoteMeta(body[0]) : null;
  if (meta) body.splice(0, 1, ...(meta.rest ? [meta.rest] : []));
  return h('blockquote', { class: 'md-quote' }, meta && h('p', { class: 'md-quote-meta' }, inline(meta.head)), body.map(line));
}

/** 첫 줄이 `누가 · 언제:`나 `누가 (언제):` 꼴이면 머리 줄과 나머지로 가른다. */
function splitQuoteMeta(line) {
  let depth = 0;
  let colon = -1;
  for (let i = 0; i < line.length && colon < 0; i += 1) {
    if (line[i] === '(') depth += 1;
    else if (line[i] === ')') depth = Math.max(0, depth - 1);
    else if (line[i] === ':' && depth === 0 && (i + 1 === line.length || isSpace(line[i + 1]))) colon = i;
  }
  if (colon < 0) return null;
  const who = line.slice(0, colon).trim();
  if (!who || who.length > 40 || who.includes('http') || /[`*]/.test(who)) return null;
  if (!who.includes(' · ') && !(who.endsWith(')') && who.includes('(') && /\p{N}/u.test(who))) return null;
  return { head: `${who}:`, rest: line.slice(colon + 1).trim() };
}

/** 표의 머리 줄이면 칸별 정렬, 아니면 null. 칸이 너무 많으면 글자로 둔다(LIMITS.tableColumns). */
function tableColumns(lines, i) {
  if (i + 1 >= lines.length || !lines[i].includes('|') || !lines[i + 1].includes('-')) return null;
  const columns = [];
  for (const cell of splitCells(lines[i + 1])) {
    if (!/^:*-+:*$/.test(cell)) return null;
    columns.push(cell.endsWith(':') ? (cell.startsWith(':') ? 'center' : 'right') : 'left');
  }
  return columns.length && columns.length <= LIMITS.tableColumns && columns.length === splitCells(lines[i]).length ? columns : null;
}

function renderTable([header, , ...body], columns) {
  const cell = (tag, text, index) => h(tag, { class: `md-cell-${columns[index]}` }, inline(text));
  const rows = body.map((line) => {
    const cells = splitCells(line).slice(0, columns.length);
    const missing = columns.length - cells.length;
    // 모자란 칸은 하나로 합쳐 채운다. 칸마다 만들면 짧은 글로 수백만 칸을 만들 수 있다.
    return h('tr', {}, cells.map((text, index) => cell('td', text, index)), missing > 0 && h('td', { colspan: missing }));
  });
  const head = h('thead', {}, h('tr', {}, splitCells(header).map((text, index) => cell('th', text, index))));
  return h('div', { class: 'md-table' }, h('table', {}, head, h('tbody', {}, rows)));
}

/** `|`로 칸을 가른다. `\|`와 백틱 안의 `|`는 경계가 아니다. */
function splitCells(line) {
  const text = line.trim();
  const cells = [];
  let current = '';
  const codeAt = text.includes('`') ? indexCode(text) : null;
  let codeEnd = 0;
  for (let i = 0; i < text.length; i += 1) {
    const c = text[i];
    if (c === '\\' && text[i + 1] === '|') { current += '|'; i += 1; continue; }
    if (c === '`' && i >= codeEnd) {
      const end = runEnd(text, i);
      codeEnd = codeAt(i)?.next ?? end;
      current += text.slice(i, end);
      i = end - 1;
      continue;
    }
    if (c === '|' && i >= codeEnd) { cells.push(current.trim()); current = ''; } else current += c;
  }
  cells.push(current.trim());
  if (text.startsWith('|')) cells.shift();
  if (text.endsWith('|') && cells.length && !cells.at(-1)) cells.pop();
  return cells;
}

// ── 인라인 ────────────────────────────────────────────

function isSpace(c) { return /\s/.test(c); }
function isWord(c) { return c !== undefined && /[\p{L}\p{N}\p{M}]/u.test(c); }

function runEnd(text, i) {
  let end = i + 1;
  while (end < text.length && text[end] === text[i]) end += 1;
  return end;
}

/** 오름차순 배열에서 min 이상인 첫 값. */
function firstFrom(list, min) {
  let low = 0;
  let high = list ? list.length : 0;
  while (low < high) {
    const middle = (low + high) >> 1;
    if (list[middle] < min) low = middle + 1; else high = middle;
  }
  return list ? list[low] : undefined;
}

function listOf(map, key) {
  if (!map.has(key)) map.set(key, []);
  return map.get(key);
}

// 표와 본문 모두 같은 길이의 닫는 백틱이 있을 때만 인라인 코드로 읽는다.
function indexCode(text) {
  const ticks = new Map();
  const newlines = [];
  for (let i = 0; i < text.length;) {
    if (text[i] === '\n') newlines.push(i);
    if (text[i] !== '`') { i += 1; continue; }
    const end = runEnd(text, i);
    listOf(ticks, end - i).push(i);
    i = end;
  }
  return (i) => {
    const start = runEnd(text, i);
    const size = start - i;
    const close = firstFrom(ticks.get(size), start);
    if (close === undefined || close > (firstFrom(newlines, start) ?? text.length)) return null;
    return text.slice(start, close).trim() ? { start, close, next: close + size } : null;
  };
}

/**
 * 짝을 한 번 훑어 미리 찾는다. 여는 표시마다 뒤를 다시 뒤지면 악성 글에서 길이의 제곱으로 느려진다.
 * - closers: `**` 같은 구분자 → 닫을 수 있는 자리들, pairs: `[`·`(` → 닫는 자리, tags: 여는 태그 자리 → 짝
 */
function indexPairs(text) {
  const codeAt = indexCode(text);
  const closers = new Map();
  const pairs = new Map();
  const tags = new Map();
  let open = { '[': [], '(': [] };
  const openTags = { u: [], span: [] };
  for (let i = 0; i < text.length;) {
    const c = text[i];
    if (c === '\\' && i + 1 < text.length && ESCAPABLE.includes(text[i + 1])) { i += 2; continue; }
    if (c === '`') { i = codeAt(i)?.next ?? runEnd(text, i); continue; }
    if (c === '*' || c === '_' || c === '~') {
      const end = runEnd(text, i);
      if (i > 0 && !isSpace(text[i - 1]) && !(c === '_' && isWord(text[end]))) listOf(closers, text.slice(i, Math.min(end, i + 4))).push(i);
      i = end; continue;
    }
    if (c === '\n') open = { '[': [], '(': [] };
    else if (c === '[' || c === '(') open[c].push(i);
    else if (c === ']' || c === ')') {
      const start = open[c === ']' ? '[' : '('].pop();
      if (start !== undefined) pairs.set(start, i);
    } else if (c === '<') {
      const tag = tagAt(text, i);
      if (tag) {
        if (!tag.closing) openTags[tag.name].push({ ...tag, at: i });
        else {
          const start = openTags[tag.name].pop();
          if (start) tags.set(start.at, { color: start.color, start: start.next, close: i, next: tag.next });
        }
        i = tag.next; continue;
      }
    }
    i += 1;
  }
  return { codeAt, closers, pairs, tags };
}

/** `<u>`·`<span color="다섯 색">`과 그 닫는 태그만 태그다. 속성이 더 있으면 글자다. */
function tagAt(text, i) {
  const match = /^<(?:(u)|span\s+color\s*=\s*(?:"([^"<>]*)"|'([^'<>]*)')\s*|\/(u|span))>/i.exec(text.slice(i, i + 42));
  if (!match) return null;
  const next = i + match[0].length;
  if (match[4]) return { closing: true, name: match[4].toLowerCase(), next };
  if (match[1]) return { name: 'u', next };
  const name = match[2] ?? match[3];
  return Object.hasOwn(COLORS, name) ? { name: 'span', color: COLORS[name], next } : null;
}

/** 한 덩어리 글을 노드 배열로. */
function inline(text) {
  const { codeAt, closers, pairs, tags } = indexPairs(text);

  function emphasis(i, end) {
    const mark = text[i];
    if (mark === '_' && isWord(text[i - 1])) return null;
    const size = runEnd(text, i) - i;
    for (let count = mark === '~' ? 2 : Math.min(size, mark === '_' ? 2 : 3); count >= (mark === '~' ? 2 : 1); count -= 1) {
      if (count > size) return null;
      const start = i + count;
      if (start >= end || isSpace(text[start])) continue;
      const close = firstFrom(closers.get(mark.repeat(count)), start + 1);
      if (close !== undefined && close + count <= end) return { count, start, close, next: close + count };
    }
    return null;
  }

  function linkAt(i, end) {
    const bracket = pairs.get(i);
    if (bracket === undefined || text[bracket + 1] !== '(') return null;
    const paren = pairs.get(bracket + 1);
    if (paren === undefined || paren >= end) return null;
    const inside = text.slice(bracket + 2, paren).trim();
    const target = inside.startsWith('<') && inside.includes('>') ? inside.slice(1, inside.indexOf('>')) : inside.split(/\s/, 1)[0];
    return { start: i + 1, close: bracket, url: webUrl(target), next: paren + 1 };
  }

  function parse(from, end, depth, inLink) {
    const nodes = [];
    let buffer = '';
    let urlFrom = from;
    const push = (node) => {
      if (buffer) { nodes.push(document.createTextNode(buffer)); buffer = ''; }
      nodes.push(node);
    };
    const boundary = (i) => i === 0 || !(isWord(text[i - 1]) || text[i - 1] === '_' || text[i - 1] === '@');
    const nest = depth < MAX_DEPTH;
    let i = from;
    while (i < end) {
      const c = text[i];
      if (c === '\\' && i + 1 < end && ESCAPABLE.includes(text[i + 1])) {
        buffer += text[i + 1]; i += 2; continue;
      }
      if (c === '`') {
        const code = codeAt(i);
        if (code && code.next <= end) {
          const content = text.slice(code.start, code.close);
          push(h('code', { class: 'md-inline-code' }, /^ .+ $/s.test(content) ? content.slice(1, -1) : content));
          i = code.next;
        } else { const stop = Math.min(runEnd(text, i), end); buffer += text.slice(i, stop); i = stop; }
        continue;
      }
      if (c === '<' && nest) {
        const tag = tags.get(i);
        if (tag && tag.next <= end) {
          push(h(tag.color ? 'span' : 'u', { class: tag.color && `md-color-${tag.color}` }, parse(tag.start, tag.close, depth + 1, inLink)));
          i = tag.next; continue;
        }
      }
      if (c === '*' || c === '_' || c === '~') {
        const found = nest ? emphasis(i, end) : null;
        if (found) {
          const body = parse(found.start, found.close, depth + 1, inLink);
          if (c === '~') push(h('s', {}, body));
          else if (found.count === 1) push(h('em', {}, body));
          else push(h('strong', {}, found.count === 3 ? h('em', {}, body) : body));
          i = found.next;
        } else { const stop = Math.min(runEnd(text, i), end); buffer += text.slice(i, stop); i = stop; }
        continue;
      }
      if (!inLink) {
        const link = c === '[' ? linkAt(i, end) : null;
        if (link) {
          if (link.url) push(anchor(link.url, link.close > link.start ? parse(link.start, link.close, depth + 1, true) : link.url));
          else buffer += text.slice(i, link.next);
          i = link.next; continue;
        }
        if (c === 'h' && i >= urlFrom && boundary(i)) {
          const bare = bareUrl(text, i, end);
          if (bare?.url) { push(anchor(bare.url, text.slice(i, bare.next))); i = bare.next; continue; }
          // 틀린 주소 안에서 다시 찾지 않는다. 틀린 주소가 이어지면 매번 긴 주소를 해석하게 된다.
          if (bare) urlFrom = bare.next;
        }
        const chip = (c === '@' || c === 'H') && boundary(i) ? chipEnd(text, i, end) : 0;
        if (chip) { push(h('span', { class: 'md-chip' }, text.slice(i, chip))); i = chip; continue; }
      }
      buffer += c;
      i += 1;
    }
    if (buffer) nodes.push(document.createTextNode(buffer));
    return nodes;
  }

  return parse(0, text.length, 0, false);
}

/** `@직원`이나 `HJ001` 칩의 끝. 칩이 아니면 0. */
function chipEnd(text, i, end) {
  if (text[i] === '@') {
    let j = i + 1;
    while (j < end && (isWord(text[j]) || text[j] === '_' || text[j] === '-')) j += 1;
    return j > i + 1 ? j : 0;
  }
  if (text[i + 1] !== 'J') return 0;
  let j = i + 2;
  while (j < end && text[j] >= '0' && text[j] <= '9') j += 1;
  return j - i >= 5 && !(j < end && (isWord(text[j]) || text[j] === '_')) ? j : 0;
}

/** http(s)이고 호스트가 있는 주소만 정규화해 돌려준다. URL 해석기가 고쳐 읽는 꼴(`https:x`, 제어문자)은 거절한다. */
function webUrl(target) {
  if (target.length > MAX_URL || !/^https?:\/\/[^/\\?#]/i.test(target) || /[\s\p{Cc}]/u.test(target)) return null;
  let url;
  try { url = new URL(target); } catch { return null; }
  return (url.protocol === 'http:' || url.protocol === 'https:') && url.hostname ? url.href : null;
}

function bareUrl(text, i, end) {
  SCHEME.lastIndex = i;
  if (!SCHEME.test(text)) return null;
  const extra = { ')': 0, ']': 0 };
  let next = i;
  while (next < end && next - i <= MAX_URL && !isSpace(text[next]) && !'<>"`'.includes(text[next])) {
    const c = text[next];
    if (c === '(') extra[')'] -= 1; else if (c === '[') extra[']'] -= 1; else if (c in extra) extra[c] += 1;
    next += 1;
  }
  // 문장 부호와 짝 없는 닫는 괄호는 주소에 넣지 않는다.
  while (next > i) {
    const last = text[next - 1];
    if (extra[last] > 0) extra[last] -= 1;
    else if (!".,;:!?'*_~".includes(last)) break;
    next -= 1;
  }
  return { url: webUrl(text.slice(i, next)), next };
}

function anchor(url, children) {
  return h('a', { class: 'md-link', href: url, target: '_blank', rel: 'noopener noreferrer' }, children);
}
