// 직원 답에서 결과물(아티팩트)을 찾아 채팅 조각으로 나누고, 표 결과물(CSV)을 읽는다. 화면은 views/artifact.js가 그린다.
// 찾는 규칙은 플러그인의 artifacts/fence.py와 같다(계약 6절 **아티팩트**의 펜스). 공통 사례: docs/artifact-fence-cases.json
// 본문은 믿을 수 없는 글이다. 줄마다 한 번만 보고, 실패할 때 뒤를 되풀이해 훑는 정규식은 쓰지 않는다.
import { ARTIFACT_KIND, LIMITS } from './contract.js';
import { sha256Hex } from './sha256.js';

const MARK = 'hejo-artifact';
const ATTRIBUTE = /[ \t]+([A-Za-z0-9_-]+)="([^"]*)"/y;
const SLUG = /^[a-z0-9-]{1,64}$/;
const TITLE_OPEN = /<title(?:[ \t\n\r\f\v][^<>]*)?>/i;
const TITLE_CLOSE = /<\/title[ \t\n\r\f\v]*>/i;
/** 언어 → 종류, 내용의 시작, 제목이 없을 때의 제목 */
const UNMARKED = new Map([
  ['html', { kind: 'web', heads: ['<!doctype html', '<html'], fallback: '웹페이지' }],
  ['svg', { kind: 'image', heads: ['<svg'], fallback: '그림' }],
]);
// 파이썬이 공백으로 보는 글자. 자바스크립트의 \s와 몇 글자가 다르다.
const SPACES = '\t\n\v\f\r\x1c\x1d\x1e\x1f \x85\xa0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000';
const SPACE_RUN = new RegExp(`[${SPACES}]+`);

/** 양 끝에서 `chars`의 글자를 뗀다. */
function strip(text, chars = SPACES) {
  let start = 0;
  let end = text.length;
  while (start < end && chars.includes(text[start])) start += 1;
  while (end > start && chars.includes(text[end - 1])) end -= 1;
  return text.slice(start, end);
}

/** 서버(파이썬 len)처럼 코드포인트로 센 글자 수가 `max` 이하인가. */
const fits = (text, max) => text.length <= max || (text.length <= max * 2 && [...text].length <= max);
const contentOk = (content) => fits(content, LIMITS.artifactChars) && strip(content) !== '';

/**
 * 직원 답 하나를 채팅에 그릴 조각으로 나눈다. 저장되지 않은 것은 원문 코드로 남는다.
 * @param {import('./contract.js').MessageArtifact[]|undefined} artifacts `Message.artifacts`
 * @returns {({text: string, chip?: undefined} | {text?: undefined, chip: import('./contract.js').ArtifactChip})[]}
 */
export function chatPieces(text, artifacts, streaming) {
  if (!text.includes(MARK) && !artifacts?.length) return [{ text }];
  const saved = new Map((artifacts || []).map((item) => [item.slug, item]));
  // 표시 없는 것은 저장된 뒤에만 칩이 되므로, 저장된 것이 없으면 찾지 않는다.
  const { found, pending } = findArtifacts(text, { unmarked: !streaming && saved.size > 0 });
  const chips = [];
  for (const { slug, kind, title, start, end } of found) {
    const item = saved.get(slug);
    if (streaming) chips.push({ start, end, chip: { state: 'making', kind, title } });
    else if (item) chips.push({ start, end, chip: { state: 'saved', id: item.artifact_id, version: item.version, kind: item.kind, title: item.title } });
    else if (kind === 'file') chips.push({ start, end, chip: { state: 'missing', kind, title } });
  }
  if (streaming && pending) chips.push({ start: pending.start, end: text.length, chip: { state: 'making', kind: pending.kind, title: pending.title } });
  if (!chips.length) return [{ text }];

  const pieces = [];
  const addText = (part) => { if (strip(part) !== '') pieces.push({ text: strip(part, '\r\n') }); };
  let position = 0;
  for (const { start, end, chip } of chips) {
    addText(text.slice(position, start));
    pieces.push({ chip });
    position = end;
  }
  addText(text.slice(position));
  return pieces;
}

/**
 * 결과물을 답에 나온 순서로 찾는다. `start`·`end`는 여는 줄의 처음과 닫는 줄의 끝(줄바꿈 제외)이다.
 * `pending`은 닫히면 결과물이 될, 글 끝까지 열린 펜스다. `unmarked`가 거짓이면 표시 없는 html·svg는 찾지 않는다.
 */
export function findArtifacts(text, { unmarked = true } = {}) {
  const { closed, open } = codeBlocks(text);
  const found = [];
  const used = new Set();
  const hasRoom = () => found.length < LIMITS.artifactsPerReply;
  const add = (item) => {
    if (!item || used.has(item.slug)) return;  // 같은 id가 다시 나오면 뒤의 것이 잘못된 펜스다
    used.add(item.slug);
    found.push(item);
  };
  // 표시한 것이 먼저 자리를 차지하고, 표시 없는 것이 남은 자리를 앞에서부터 쓴다.
  for (const block of closed) if (block.marked && hasRoom()) add(readMarked(block));
  const pending = open?.marked && hasRoom() ? readPending(open, used) : null;
  if (unmarked) for (const block of closed) if (!block.marked && hasRoom()) add(readUnmarked(block, used));
  return { found: found.sort((a, b) => a.start - b.start), pending };
}

/** 닫힌 코드 블록들과 끝까지 닫히지 않은 블록. 아티팩트 펜스도 같은 방법으로 닫힌다. */
function codeBlocks(text) {
  const closed = [];
  let open = null;
  for (let start = 0, next; start <= text.length; start = next) {
    const newline = text.indexOf('\n', start);
    next = newline < 0 ? text.length + 1 : newline + 1;
    let at = start;
    while (at < start + 3 && text[at] === ' ') at += 1;
    const indent = at - start;
    while (text[at] === '`') at += 1;
    const ticks = at - start - indent;
    if (ticks < 3) continue;

    let end = newline < 0 ? text.length : newline;
    if (newline >= 0 && text[end - 1] === '\r') end -= 1;
    const info = text.slice(at, end);
    if (open) {
      if (ticks < open.ticks || strip(info, ' \t') !== '') continue;
      const content = text.slice(open.body, start).replaceAll('\r\n', '\n');
      closed.push({ ...open, content: content.endsWith('\n') ? content.slice(0, -1) : content, end });
      open = null;
      continue;
    }
    const marked = indent === 0 && ticks >= 4 && info.startsWith(MARK) && [undefined, ' ', '\t'].includes(info[MARK.length]);
    // 뒤에 백틱이 또 있으면 한 줄짜리 인라인 코드다. 아티팩트 펜스의 값에는 백틱이 올 수 있다.
    if (marked || !info.includes('`')) open = { marked, ticks, info, start, body: next, headerEnded: newline >= 0 };
  }
  return { closed, open };
}

function readMarked(block) {
  const { values, valid } = readAttributes(block.info);
  const head = valid ? readHeader(values) : null;
  if (!head || (head.kind !== 'file' && !contentOk(block.content))) return null;
  return { ...head, content: head.kind === 'file' ? '' : block.content, detected: false, start: block.start, end: block.end };
}

/** 여는 줄이 아직 오는 중이면 읽힌 데까지로 정한다. */
function readPending(block, used) {
  const { values, valid } = readAttributes(block.info);
  if (!block.headerEnded) {
    const kind = values.get('type');
    return { kind: Object.hasOwn(ARTIFACT_KIND, kind) ? kind : 'document', title: strip(values.get('title') || '') || '새 결과물', start: block.start };
  }
  const head = valid ? readHeader(values) : null;
  return head && !used.has(head.slug) ? { kind: head.kind, title: head.title, start: block.start } : null;
}

/** `hejo-artifact` 뒤의 `이름="값"`들. 모양이 어긋나거나 같은 이름이 두 번이면 거기까지 읽고 `valid`가 거짓이다. */
function readAttributes(info) {
  const values = new Map();
  let end = info.length;
  while (end > MARK.length && ' \t'.includes(info[end - 1])) end -= 1;
  for (let position = MARK.length; position < end; position = ATTRIBUTE.lastIndex) {
    ATTRIBUTE.lastIndex = position;
    const pair = ATTRIBUTE.exec(info);
    if (!pair || values.has(pair[1])) return { values, valid: false };
    values.set(pair[1], pair[2]);
  }
  return { values, valid: true };
}

function readHeader(values) {
  const slug = values.get('id') || '';
  const kind = values.get('type');
  const title = strip(values.get('title') || '');
  const note = values.get('note') || '';
  if (!SLUG.test(slug) || !Object.hasOwn(ARTIFACT_KIND, kind)) return null;
  if (!title || !fits(title, LIMITS.artifactTitleChars) || !fits(note, LIMITS.artifactNoteChars)) return null;
  const path = kind === 'file' ? values.get('path') || '' : null;
  return path !== null && strip(path) === '' ? null : { slug, kind, title, note, path };
}

function readUnmarked(block, used) {
  const rule = UNMARKED.get(strip(block.info).split(SPACE_RUN, 1)[0].toLowerCase());
  if (!rule || !contentOk(block.content)) return null;
  const { content, start, end } = block;
  let first = 0;
  while (SPACES.includes(content[first])) first += 1;
  const head = content.slice(first, first + 20).toLowerCase();
  if (!rule.heads.some((item) => head.startsWith(item))) return null;
  const title = readTitle(content);
  // 제목이 없는 것끼리는 서로 다른 결과물일 수 있어 내용으로 가른다.
  const base = `${rule.kind}-${sha256Hex(title || content).slice(0, 8)}`;
  let slug = base;
  for (let number = 2; used.has(slug); number += 1) slug = `${base}-${number}`;
  return { slug, kind: rule.kind, title: title || rule.fallback, note: '', path: null, content, detected: true, start, end };
}

/** 첫 `<title>`의 글. 공백을 하나로 줄이고 제목 한도까지만. */
function readTitle(content) {
  const opened = TITLE_OPEN.exec(content);
  if (!opened) return '';
  const rest = content.slice(opened.index + opened[0].length);
  const closed = TITLE_CLOSE.exec(rest);
  if (!closed) return '';
  const title = strip(rest.slice(0, closed.index)).split(SPACE_RUN).join(' ');
  return fits(title, LIMITS.artifactTitleChars) ? title : [...title].slice(0, LIMITS.artifactTitleChars).join('');
}

/**
 * CSV(RFC 4180)를 줄마다의 칸으로. 맥 앱의 ArtifactTableSource처럼 읽는다: 빈 줄은 빈 칸 하나인 줄이고,
 * 닫히지 않은 따옴표는 글자이며, 닫는 따옴표 뒤에 남은 글자는 그 칸에 붙인다.
 * @returns {string[][]}
 */
export function parseCsv(text) {
  let at = text.startsWith('\ufeff') ? 1 : 0;

  function plain() {
    const start = at;
    while (at < text.length && !',\r\n'.includes(text[at])) at += 1;
    return text.slice(start, at);
  }
  function cell() {
    if (text[at] !== '"') return plain();
    let value = '';
    let from = at + 1;
    for (let quote = text.indexOf('"', from); quote >= 0; quote = text.indexOf('"', from)) {
      value += text.slice(from, quote);
      if (text[quote + 1] !== '"') {
        at = quote + 1;
        return value + plain();
      }
      value += '"';
      from = quote + 2;
    }
    return plain();
  }

  const rows = [];
  while (at < text.length) {
    const cells = [cell()];
    while (text[at] === ',') { at += 1; cells.push(cell()); }
    if (at < text.length) at += text.startsWith('\r\n', at) ? 2 : 1;
    rows.push(cells);
  }
  return rows;
}
