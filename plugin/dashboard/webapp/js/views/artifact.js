// 채팅 속 결과물 칩과, 칩을 누르면 화면을 덮는 보기.
// 결과물은 믿을 수 없는 입력이다. 웹페이지와 SVG 그림도 실행하거나 그리지 않고 원문 글자로 보인다. PNG·JPG 파일은 canvas에만 그린다(계약 1.13절).
import { parseCsv } from '../artifacts.js';
import { ARTIFACT_KIND, LIMITS, errorText } from '../contract.js';
import { h } from '../dom.js';
import { renderMarkdown } from '../markdown.js';
import { waitingCount } from '../store.js';
import { createPhotoStage } from './attachments.js';

const FORMAT = { xlsx: 'Excel', docx: 'Word', md: '마크다운', txt: '글' };
const PHOTO_MIMES = ['image/png', 'image/jpeg'];

/** 제목 아래 한 줄. 문구는 맥 앱과 같고 판은 2판부터 붙인다. @param {import('../contract.js').ArtifactChip} chip */
export function artifactDetail({ state, kind, version }) {
  if (state === 'making') return '만드는 중';
  if (state === 'missing') return '파일을 가져오지 못했어요';
  const name = ARTIFACT_KIND[kind] || '결과물';
  return version > 1 ? `${name}, ${version}판` : name;
}

/** 저장된 것만 누를 수 있다. @param {(chip: import('../contract.js').ArtifactChip, button: HTMLElement) => void} open */
export function artifactChip(chip, open) {
  const detail = artifactDetail(chip);
  const saved = chip.state === 'saved';
  return h(saved ? 'button' : 'div', {
    class: 'artifact-chip', type: saved && 'button', testid: 'artifact-chip', data: { state: chip.state, kind: chip.kind },
    'aria-label': saved && `${chip.title}, ${detail}, 열기`, on: saved && { click: (event) => open(chip, event.currentTarget) },
  },
  h('span', { class: 'artifact-glyph', 'aria-hidden': 'true' }),
  h('span', { class: 'artifact-chip-text' },
    h('span', { class: 'artifact-chip-title' }, chip.title), h('span', { class: 'artifact-chip-detail' }, detail)));
}

export function mountArtifact(root, { store, session, ui, attach }) {
  let view = null;

  const render = () => {
    const { artifact } = store.get();
    if (view && view.run !== artifact?.run) {
      view.discard();
      view = null;
      root.replaceChildren();
    }
    if (!artifact) return;
    if (!view) {
      view = createView(artifact, session, ui, attach);
      root.replaceChildren(view.node);
      view.node.focus({ preventScroll: true });
    }
    view.update(artifact, waitingCount(store.get()));
  };

  render();
  const unsubscribe = store.subscribe(render);
  return () => {
    unsubscribe();
    view?.discard();
    root.replaceChildren();
  };
}

function createView(artifact, session, ui, attach) {
  let shown;         // 지금 그린 내용이나 오류. 읽는 중이면 null
  let url = null;    // 저장하는 파일의 임시 주소. 다시 저장하거나 보기를 닫을 때 버린다
  let photo = null;  // 사진 파일의 칸. 보기를 닫을 때만 정리한다
  const close = () => session.closeArtifact();
  const save = h('button', { class: 'btn', type: 'button', testid: 'artifact-save', on: { click: saveFile } });
  const saveError = h('p', { class: 'error-text', testid: 'artifact-save-error', role: 'alert' });
  const body = h('div', { class: 'artifact-body', testid: 'artifact-body' });
  // 이 보기가 승인 카드를 덮으므로 기다리는 것이 있으면 여기에 알린다. 누르면 답할 수 있는 화면으로 간다.
  let isElsewhere = false;
  const waitingValue = h('span', { class: 'waiting-count-value' });
  const waiting = h('button', { class: 'waiting-count waiting-count-elsewhere', type: 'button', testid: 'artifact-pending', hidden: true, on: { click: answer } },
    h('span', {}, '내 답 필요'), waitingValue);
  const node = h('section', {
    class: 'layer', testid: 'artifact-view', role: 'dialog', 'aria-modal': 'true', 'aria-label': artifact.title, tabindex: '-1',
    on: { keydown: (event) => { if (event.key === 'Escape') close(); } },
  },
  h('div', { class: 'layer-head' },
    h('div', { class: 'artifact-heading' }, h('h1', {}, artifact.title), h('p', { class: 'dim-text' }, artifactDetail(artifact))),
    h('div', { role: 'status' }, waiting),
    h('button', { class: 'btn btn-icon btn-close', type: 'button', testid: 'artifact-close', 'aria-label': '결과물 닫기', on: { click: close } })),
  body);

  function answer() {
    close();
    if (isElsewhere) ui.open('waiting');
  }

  function dropUrl() {
    if (url) URL.revokeObjectURL(url);
    url = null;
  }

  function discard() {
    dropUrl();
    photo?.destroy();
  }

  function photoNodes({ file }) {
    photo = createPhotoStage({
      load: () => attach.fileImage({ id: artifact.id, version: artifact.version, mime: file.mime }),
      label: `사진 ${file.name}`, explain: explainPhoto, ownsBitmap: true,
    });
    return [fileInfo(file, [save, saveError]), photo.node];
  }

  /** 브라우저가 열지 않고 저장만 하도록 형식을 알 수 없는 파일로 넘긴다. */
  async function saveFile() {
    const file = await session.readArtifactFile();
    if (!file) return;
    dropUrl();
    url = URL.createObjectURL(new Blob([file.bytes], { type: 'application/octet-stream' }));
    h('a', { href: url, download: file.name }).click();
  }

  function failure(error) {
    return [h('div', { class: 'artifact-message', role: 'alert' }, h('p', {}, '결과물을 열지 못했어요'), h('p', { class: 'error-text' }, errorText(error))),
      h('button', { class: 'btn artifact-retry', type: 'button', testid: 'artifact-retry', on: { click: () => session.openArtifact(artifact) } }, '다시 시도')];
  }

  return {
    run: artifact.run, node, discard,
    update({ content, error, saving, saveError: failed }, { count, isHere }) {
      isElsewhere = !isHere;
      waiting.hidden = count === 0;
      const value = String(count);
      if (waitingValue.textContent !== value) waitingValue.textContent = value;
      const next = error || content;
      if (next !== shown) {
        shown = next;
        if (error) body.replaceChildren(...failure(error));
        else if (PHOTO_MIMES.includes(content?.file?.mime)) body.replaceChildren(...photoNodes(content));
        else if (content) body.replaceChildren(...contentNodes(content, [save, saveError]));
        else body.replaceChildren(h('p', { class: 'artifact-message', role: 'status' }, '여는 중이에요'));
      }
      save.disabled = saving;
      save.textContent = saving ? '받는 중…' : '원본 저장';
      saveError.textContent = errorText(failed);
      saveError.hidden = !failed;
    },
  };
}

/** @param {import('../contract.js').ArtifactContent} content */
function contentNodes({ kind, content, file, file_preview: preview }, saving) {
  // 한 번만 그리므로 긴 문서도 서식으로 보인다(맥 앱과 같다).
  if (kind === 'document') return [paper(renderMarkdown(content, false))];
  if (kind === 'table') return tableNodes(parseCsv(content), true);
  if (kind === 'file') return [fileInfo(file, saving), ...previewNodes(preview)];
  return [note('여기서는 원문만 보여요. 맥 앱에서 열면 화면으로 볼 수 있어요.'),
    h('div', { class: 'md-code' }, h('pre', {}, h('code', {}, content)))];
}

/** 다시 받아도 같은 두 가지만 여기서 설명한다. */
function explainPhoto({ code, width, height }) {
  if (code === 'photo_damaged') return ['사진을 열 수 없어요', "'원본 저장'을 누르면 파일을 그대로 받을 수 있어요."];
  if (code === 'photo_too_large') return ['사진이 커서 여기서는 열 수 없어요', `가로 ${width}, 세로 ${height}픽셀이에요. '원본 저장'을 누르면 열어 볼 수 있어요.`];
  return null;
}

const paper = (...children) => h('div', { class: 'artifact-paper md' }, children);
const note = (text) => h('p', { class: 'dim-text artifact-note', testid: 'artifact-note' }, text);

function fileInfo({ name, size }, saving) {
  const extension = /\.([^.]+)$/.exec(name)?.[1].toLowerCase();
  const format = extension ? `${FORMAT[extension] || extension.toUpperCase()} 파일` : '파일';
  return h('div', { class: 'artifact-file' },
    h('div', { class: 'artifact-file-name' }, h('p', {}, name), h('p', { class: 'dim-text' }, `${format}, ${sizeText(size)}`)), saving);
}

function sizeText(bytes) {
  if (bytes < 1000) return `${bytes}바이트`;
  return bytes < 1000000 ? `${Math.round(bytes / 1000)}KB` : `${(bytes / 1000000).toFixed(1)}MB`;
}

function previewNodes(preview) {
  if (!preview) return [h('p', { class: 'artifact-message' }, "미리 볼 수 없는 파일이에요. '원본 저장'을 누르면 열어 볼 수 있어요.")];
  const nodes = preview.rows ? tableNodes(preview.rows, false) : [paper(preview.paragraphs.map((text) => h('p', { class: 'md-p' }, text)))];
  return [note('미리보기예요. 긴 파일은 앞부분만 보여요.'), ...nodes];
}

/** 모자란 칸은 하나로 합쳐 채운다. 칸마다 만들면 짧은 글로 수백만 칸을 만들 수 있다. */
function tableNodes(rows, hasHead) {
  const width = Math.min(LIMITS.tableColumns, rows.reduce((most, row) => Math.max(most, row.length), 1));
  const shown = rows.slice(0, Math.floor(LIMITS.tableCells / width));
  const isCut = shown.length < rows.length || shown.some((row) => row.length > width);
  const line = (tag, row) => h('tr', {}, row.slice(0, width).map((text) => h(tag, {}, text)), row.length < width && h('td', { colspan: width - row.length }));
  const head = hasHead ? shown.slice(0, 1) : [];
  return [isCut && note('표가 커서 앞부분만 보여요. 맥 앱에서 열면 모두 볼 수 있어요.'),
    paper(h('div', { class: 'md-table' }, h('table', {},
      h('thead', {}, head.map((row) => line('th', row))), h('tbody', {}, shown.slice(head.length).map((row) => line('td', row))))))].filter(Boolean);
}
