import { choiceCards, optionsFor } from './choicecards.js';
import { createHubDetails, visible, messageRow, refused } from './hubdetail.js';
import { draftKey, countChars } from './newtopic.js';
import { h, icon, setText, shortTime } from './dom.js';
import { isAnswerableIn } from './store.js';
import { createOfficePlayer } from './office/player.js';
import { nameOf } from './views/chatrow.js';

const key = item => item.server_id + '/' + item.agent_id;
const waiting = item => item.state === 'waiting';
const needsAnswer = item => waiting(item) && (item.permissions > 0 || item.questions > 0);
const status = item => needsAnswer(item) ? '허락 ' + item.permissions + ' · 질문 ' + item.questions :
  ({ waiting:'대기 중', running:'진행', finished:'현재 차례 끝남', error:'오류', disconnected:'끊김' })[item.state] || '상태 미확인';
const button = (text, click) => h('button', { type:'button', text, on:{ click } });
const listConnected = page => page?.state === 'connected' && Array.isArray(page.items);
const deniedState = error => ({401:'unauthorized',403:'forbidden'})[error?.status];

export function totals(items) {
  const counts = {waiting:0,running:0,finished:0,disconnected:0,error:0};
  for (const item of items) counts[item.state]++;
  return counts;
}

export function monitors(page, old) {
  if (unavailable(page)) return [];
  if (!listConnected(page)) {
    return old.map(item => ({ ...item, state:'disconnected' }));
  }
  const unique = new Map();
  for (const item of page.items) unique.set(item.server_id && item.agent_id ? key(item) : item, item);
  return [...unique.values()].sort((a,b) => Number(needsAnswer(b)) - Number(needsAnswer(a)) || Number(waiting(b)) - Number(waiting(a)));
}

const accessDenied = page => ['unauthorized','forbidden'].includes(page?.state);
const unavailable = page => accessDenied(page) || page?.state === 'unsupported';

function clearAccess(work) {
  work.history = new Map();
  work.locked = new Set();
}

// 검증된 전체 응답에만 편수를 붙인다. 기존 행과 조작은 원래 목록을 따른다.
export function listStatus(page) {
  if (page === undefined) return { title:'조회 중', detail:'개발 목록 조회 중' };
  if (page?.state === 'forbidden') {
    return { title:'권한 없음', detail:'관리자 로그인과 연결 설정을 확인하세요' };
  }
  if (page?.state === 'unauthorized') return { title:'로그인 필요', detail:'다시 로그인해 주세요' };
  if (page?.state === 'unsupported') return { title:'미지원', detail:'이 서버는 개발 목록을 제공하지 않아요' };
  if (!listConnected(page)) {
    return { title:'연결 끊김', detail:'연결 끊김' };
  }
  return page.skipped ? { title:'일부만 조회됨', detail:'읽지 못한 개발 ' + page.skipped } : null;
}

export function instruction(item, text, id) {
  if (!item || !['running','waiting','finished','error'].includes(item.state) ||
      !text.trim() || countChars(text) > 32768) return null;
  return { command:'hub_message', request_id:id, server_id:item.server_id, agent_id:item.agent_id, text };
}

export function mountDevHub(room, deps) {
  const { store } = deps;
  // 일반 주제 초안처럼 로그인 동안 메모리에만 보관한다.
  let hub, work;
  const close = () => { hub?.destroy(); hub = null; };
  function available(s) {
    return s.phase === 'ready' && !s.expired && s.head.state === 'ready' && s.projectId === s.head.projectId;
  }
  function sync() {
    const s = store.get();
    if (work && s.expired) clearAccess(work);
    if (hub && (!available(s) || hub.epoch !== s.epoch)) close();
    // 만료되면 접수 기록을 폐기하고 초안은 같은 사용자의 재로그인을 위해 둔다.
    if (s.phase === 'login' || work?.epoch !== s.epoch) work = null;
    hub?.follow(s);
  }
  const unsubscribe = store.subscribe(sync);
  return {
    available,
    open() {
      if (hub || !available(store.get())) return;
      work ??= {epoch:store.get().epoch, drafts:new Map(), pending:new Map(), history:new Map(),
        answers:new Map(), locked:new Set()};
      hub = openHub(room, deps, close, work);
    },
    destroy() { unsubscribe(); close(); },
  };
}

function openHub(room, { store, api, newId, session }, close, work) {
  const card = room.querySelector('#card');
  const header = room.querySelector('#header');
  const canvas = h('canvas', { width:432, height:309 });
  const label = h('span'), summary = h('div'), count = h('strong');
  const alert = h('div', { role:'status', text:listStatus(undefined).detail });
  const pairRow = button('', () => {
    if (!pair || pairRow.hidden) return;
    finishComposition();
    pairedSelected = true;
    chooseSide(true);
  });
  const pairTitle = h('strong'), pairLead = h('span'), pairStatus = h('span');
  pairRow.append(pairTitle, pairLead, pairStatus);
  const pairGroup = h('section', { class:'hub-paired', 'aria-labelledby':'hub-paired-label' },
    h('h2', { id:'hub-paired-label', text:'이 주제의 개발' }), pairRow);
  pairGroup.hidden = true;
  const wall = h('div', { class:'hub-wall' });
  const monitorsScroll = h('div', { class:'hub-monitors' }, pairGroup,
    h('section', { 'aria-labelledby':'hub-other-label' }, h('h2', { id:'hub-other-label', text:'기타 개발' }), wall));
  const board = h('section', { class:'hub-board' },
    h('div', { class:'hub-summary' }, h('div', { class:'hub-tower' }, canvas, label), summary),
    h('div', { class:'hub-line' }, h('h2', { text:'개발 모니터' }), alert), monitorsScroll);
  const input = h('textarea', { class:'composer-input', placeholder:'추가 지시', rows:1, 'aria-label':'추가 지시' });
  const recipient = h('strong',{class:'header-title',tabindex:'-1'}), info = h('span',{class:'header-status'});
  const place = h('span',{class:'chathead-code'});
  const log = h('div', { class:'hub-log', role:'log' });
  const pairInfo = h('p', { class:'hub-pair-info', hidden:true,
    text:'이 주제와 연결된 개발의 요약입니다. 팀장 대화와 세션 탭은 macOS 앱의 개발실에서 열 수 있어요.' });
  const send = h('button',{class:'composer-round composer-send press tap',type:'button','aria-label':'보내기',
    on:{click:submit}},icon('send'));
  const field = h('div',{class:'composer-field'},input);
  const composer = h('div',{class:'composer',data:{side:'chat'},hidden:true},h('div',{class:'composer-card'},
    h('div',{class:'composer-face'},field,h('div',{class:'composer-row'},
      h('small',{text:'허락과 답변은 위 카드에서 해 주세요.'}),send))));
  const back = h('section', { class:'hub-back' },
    h('div',{class:'hub-ticket'},h('div',{class:'header-line'},h('div',{class:'header-name'},recipient),info),place), log, pairInfo, composer);
  const list = button('관제실', () => {
    finishComposition();
    keepScroll();
    show(false);
  });
  const chat = button('채팅 · 헤드', () => {
    show(true);
    if (dev) renderChat();
  });
  const flip = button('헤드', () => chooseSide(!dev));
  const nav = h('nav', { class:'hub-nav', 'aria-label':'개발실' }, button('‹ 개발실', () => {
    close();
    room.querySelector('[data-testid="chathead-menu"]')?.focus({preventScroll:true});
  }), list, chat, flip);
  const shell = h('div', { class:'hub-shell' }, nav, board, back);
  room.append(shell);
  const tower = createOfficePlayer({
    canvas, base:new URL('../office/', import.meta.url).href, now:() => performance.now(),
    date:Date.now, random:Math.random, seed:1, onFrame() {},
  });

  room.classList.add('hub-open');
  let items = [], selected, pair, pairTopic, pairedSelected = false;
  let dev = false, returning = false, seen = new Set(), fresh = new Set();
  let timer, request, dead = false, lastPage;
  let listGeneration = 0;
  const sendLocks = new Set();
  const scrolls = new Map();
  const { drafts, pending } = work;
  const sendBlocked = id => pending.has(id) || sendLocks.has(id);
  work.refresh = renderChat;
  const current = () => !pairedSelected && items.find(item => key(item) === selected);
  // 첫 한글이 초안에 반영되기 전에도 현재 면과 입력기를 유지한다.
  let composing = null, headLabel = '헤드';
  function startComposition(event) { composing = event.target; }
  function endComposition(event) {
    if (composing !== event.target) return;
    composing = null;
    if (event.target === input && current()) drafts.set(selected, input.value);
    queueMicrotask(() => { if (!dead) follow(store.get()); });
  }
  function finishComposition() {
    if (!composing) return;
    const target = composing;
    target.blur();
    endComposition({target});
  }
  room.addEventListener('compositionstart', startComposition, true);
  room.addEventListener('compositionend', endComposition, true);
  const makeDetails = () => createHubDetails(api,newId,id => {
    const el = [...wall.children].find(node => node.dataset.key === id);
    const item = items.find(x => key(x) === id);
    if (item && el) updatePreview(el,item);
    if (dev && selected === id) { renderChat(); follow(store.get()); }
  }, undefined, work, revoke);
  let details = makeDetails();
  // 누르기 시작한 시점에 잠겨 있었다면 손을 뗄 때 생기는 클릭도 버린다.
  let held = false;
  log.addEventListener('pointerdown', () => { held = details.blocked(); }, true);
  log.addEventListener('keydown', event => {
    if (event.key !== 'Enter' && event.key !== ' ') return;
    if (event.isComposing && event.target.closest('.hub-options button')) {
      event.preventDefault();
      return;
    }
    if (!event.target.closest('.hub-answer')) return;
    held = event.isComposing || event.repeat || details.blocked();
    if (held) event.preventDefault();
  }, true);
  log.addEventListener('click', event => {
    if (event.target.closest('.hub-answer') && (held || details.blocked())) {
      event.preventDefault();
      event.stopPropagation();
    }
    held = false;
  }, true);
  const observer = new IntersectionObserver(entries => {
    for (const entry of entries) {
      entry.target.classList.toggle('in-view', entry.intersectionRatio >= 0.1);
      if (entry.intersectionRatio >= 0.1 && !document.hidden && entry.target.isConnected) {
        details.read(items.find(item => key(item) === entry.target.dataset.key));
      }
    }
  }, { root:monitorsScroll, threshold:[0,0.1] });
  const phone = matchMedia('(max-width: 760px)');
  function show(talk) {
    room.classList.toggle('hub-talk', talk);
    list.ariaCurrent = phone.matches && !talk ? 'page' : null;
    chat.ariaCurrent = phone.matches && talk ? 'page' : null;
    const hidden = phone.matches && !talk;
    header.inert = card.inert = hidden || dev;
    tower.setActive(!document.hidden && !(phone.matches && talk));
  }
  function resize() { show(room.classList.contains('hub-talk')); }
  // 읽던 자리는 대화 기록이 보일 때만 읽힌다. 숨기기 전에 남기고, 아직 대화를 읽지 못한 화면의 자리는 남기지 않는다.
  function keepScroll() {
    if (shown && version && !unavailable(lastPage) && log.getClientRects().length) scrolls.set(shown, log.scrollTop);
  }
  function turn(next) {
    keepScroll();
    dev = next;
    room.classList.toggle('hub-dev', dev);
    show(true);
    renderChat();
  }
  function chooseSide(next) {
    finishComposition();
    returning = false;
    turn(next);
    follow(store.get(), true);
    if (next && phone.matches && board.contains(document.activeElement)) recipient.focus({preventScroll:true});
  }
  function syncPair(state) {
    const topic = session?.topicOf(state.topicId);
    const link = topic?.dev_link;
    const available = listConnected(lastPage) && state.stream === 'live' && !state.chat.error &&
      topic?.id === state.topicId && topic?.project_id === state.projectId && !topic.archived && !topic.secret;
    const next = available && link?.job_id ? link : null;
    const changedTopic = pairTopic !== state.topicId;
    const changedPair = pair?.job_id !== next?.job_id;
    pairTopic = state.topicId;
    pair = next;
    if ((changedPair && pairedSelected) || changedTopic) {
      const wasDev = dev;
      pairedSelected = false;
      returning = false;
      if (changedTopic) selected = undefined;
      if (wasDev) turn(false);
    } else if (dev && pairedSelected && pair) {
      renderChat();
    }
    pairGroup.hidden = pairRow.hidden = !pair;
    setText(pairTitle, pair ? visible(pair.title) : '');
    setText(pairLead, pair ? visible(nameOf(pair.lead, state)) : '');
    setText(pairStatus, pair ? [pair.flight, pair.status.toUpperCase()].join(' · ') : '');
    pairRow.dataset.state = pair?.status || '';
    pairRow.setAttribute('aria-pressed', String(Boolean(pair && dev && pairedSelected)));
  }
  function follow(s, manual = false) {
    syncPair(s);
    const asked = new Set(s.pending.filter(p => isAnswerableIn(p,s.topicId)).map(p => p.id));
    if (s.chat.topicId === s.topicId) {
      for (const message of s.chat.items) {
        for (const card of choiceCards(message)) if (optionsFor(card).length) asked.add('choice-' + card.id);
      }
    }
    for (const p of s.secure.items) if (p.topic_id === s.topicId) asked.add(p.id);
    headLabel = asked.size ? '헤드 · 내 답 ' + asked.size : '헤드';
    flip.textContent = dev ? headLabel : pairedSelected ? '팀장 요약' : '개발로';
    flip.hidden = !dev && !current() && !(pairedSelected && pair);
    // 앞면에서 보인 요청과 직접 면을 고른 시점의 요청은 다음 갱신 때 새 요청이 아니다.
    if (!dev || manual) seen = asked;
    if (composing && (dev ? back : card).contains(composing)) return;
    if (s.sheet || s.confirm || s.artifact || (dev ? input.value || details.editing(current()) : s.drafts[s.topicId]?.text || s.drafts[draftKey(s.projectId)]?.text)) return;
    if (dev && [...asked].some(id => !seen.has(id))) {
      returning = true;
      turn(false);
    } else if (!dev && returning && !asked.size) {
      returning = false;
      turn(true);
    }
    seen = asked;
  }
  let shown, version, messages, lastRequests;
  function renderChat() {
    const item = current();
    const paired = dev && pairedSelected && pair;
    if (!item || shown !== selected) keepScroll();
    // 조합 중인 칸을 치우면 compositionend가 오지 않을 수 있다. 치우기 전에 끝낸다.
    if (!item && back.contains(composing)) finishComposition();
    composer.hidden = !item;
    pairInfo.hidden = !paired;
    log.hidden = Boolean(paired);
    chat.textContent = paired ? '팀장 요약' : dev ? '채팅 · 개발' : '채팅 · 헤드';
    for (const el of wall.children) el.setAttribute('aria-pressed', String(Boolean(dev && item && el.dataset.key === selected)));
    if (!item) {
      setText(place,paired ? pair.flight : '');
      setText(recipient,paired ? visible(nameOf(pair.lead, store.get())) : '개발 모니터');
      setText(info,paired ? pair.status.toUpperCase() : listStatus(lastPage)?.title || '목록에서 찾을 수 없는 개발');
      info.dataset.tone = '';
      input.value = field.dataset.text = '';
      input.disabled = send.disabled = true;
      log.replaceChildren();
      shown = version = messages = lastRequests = undefined;
      return;
    }
    if (!dev) return;
    const text = drafts.get(selected) || '';
    if (composing !== input && input.value !== text) input.value = text;
    if (field.dataset.text !== input.value) field.dataset.text = input.value;
    setText(place,'');
    setText(recipient,item ? visible(item.name) : '목록에서 찾을 수 없는 개발');
    setText(info,item ? status(item) : '연결 끊김');
    info.dataset.tone = item?.state === 'running' ? 'working' : item?.state || '';
    if (!document.hidden && back.getClientRects().length) details.read(item);
    input.disabled = pending.has(selected);
    send.disabled = sendBlocked(selected) || !instruction(item,text,'check');
    const next = details.version(item), sent = work.history.get(selected);
    if (shown === selected && version === next && messages === sent) return;
    if (shown === selected && item && item.state !== 'disconnected' && !next && version) return;
    const initial = shown !== selected || version?.state !== 'connected';
    const top = log.scrollTop;
    const existing = new Map();
    if (!initial) {
      for (const box of log.querySelectorAll('.hub-request')) existing.set(box.dataset.request,box);
    }
    const rows = [...details.render(item,existing), ...(sent || []).map(text => messageRow(true,'나',text))];
    // 같은 질문은 DOM에서 떼지 않아야 조합 중인 글과 펼침이 유지된다.
    const keep = new Set(rows);
    for (const child of [...log.childNodes]) if (!keep.has(child)) child.remove();
    rows.forEach((row,i) => {
      const here = log.childNodes[i];
      if (row !== here) {
        if (here) here.before(row);
        else log.append(row);
      }
    });
    const first = log.querySelector('fieldset');
    if (initial) log.scrollTop = scrolls.get(selected) ?? (first ? first.offsetTop : log.scrollHeight);
    else if (messages !== sent && !first) log.scrollTop = log.scrollHeight;
    else log.scrollTop = top;
    // 잠깐 비어 있는 동안에는 직전 목록을 유지한다. 대화 갱신은 잠금을 연장하지 않는다.
    if (first) {
      const requests = JSON.stringify([selected, ...Array.from(log.querySelectorAll('.hub-request'), box => box.dataset.request)]);
      if (lastRequests && requests !== lastRequests) details.guardPlacement();
      lastRequests = requests;
    }
    shown = selected;
    version = next;
    messages = sent;
  }
  input.oninput = () => {
    if (!current()) return;
    field.dataset.text = input.value;
    drafts.set(selected, input.value);
    send.disabled = sendBlocked(selected) || !instruction(current(),input.value,'check');
    follow(store.get());
  };
  async function submit() {
    const id = selected, item = current();
    // 이 칸이 조합 중일 때만 막는다. 조합하던 질문 카드가 사라지면 compositionend가 오지 않는다.
    if (!dev || composing === input || sendBlocked(id) || !instruction(item,input.value,'check')) return;
    const body = instruction(item,input.value,newId());
    const history = work.history, generation = listGeneration;
    const delivery = {active:true};
    pending.set(id,delivery);
    renderChat();
    let receipt;
    try { receipt = await api.devHub(body); } catch (error) {
      if (history === work.history && deniedState(error)) (work.revoke || revoke)(error);
      if (refused(error)) receipt = {state:'rejected'};
    }
    pending.delete(id);
    // 권한 거절 전에 보낸 지시는 복구된 초안과 기록에 반영하지 않는다.
    if (!delivery.active || history !== work.history) { work.refresh?.(); return; }
    const result = ({ accepted:'접수됨', rejected:'거절됨', disconnected:'끊김 · 보내지 않음' })[receipt?.state] ||
      '접수 불명 · 다시 보내면 중복될 수 있어요';
    if (receipt?.state === 'accepted' && drafts.get(id) === body.text) drafts.delete(id);
    if (!dead && receipt?.state === 'disconnected' && generation === listGeneration) {
      sendLocks.add(id);
    }
    const prior = receipt?.prior_unknown ? ' · 앞서 보낸 같은 글도 전달됐을 수 있어요' : '';
    history.set(id, [...(history.get(id) || []), body.text + '\n' + result + prior].slice(-30));
    if (dead) { work.refresh?.(); return; }
    renderChat();
    follow(store.get());
  }
  function reveal(item) {
    const el = [...wall.children].find(node => node.dataset.key === key(item));
    el?.scrollIntoView({ block:'nearest' });
    el?.focus({ preventScroll:true });
    fresh.delete(key(item));
    notices();
  }
  function notices() {
    const next = items.find(item => fresh.has(key(item)));
    alert.replaceChildren(next ? button('새 요청 · ' + visible(next.name), () => reveal(next)) :
      listStatus(lastPage)?.detail || '');
  }
  function updatePreview(el,item) {
    const text = details.preview(item) || visible(work.history.get(key(item))?.at(-1) || '');
    setText(el.querySelector('b'),text || (needsAnswer(item) ? '요청 내용은 제공되지 않아요' : status(item)));
  }
  let summaryKey;
  function draw() {
    details.retain(items);
    const prior = new Map([...wall.children].map(node => [node.dataset.key,node]));
    items.forEach((item,index) => {
      const id = key(item);
      let el = prior.get(id);
      prior.delete(id);
      if (!el) {
        el = button('', () => {
          if (!el.isConnected || !items.some(item => key(item) === id)) return;
          finishComposition();
          selected = id;
          pairedSelected = false;
          fresh.delete(id);
          notices();
          chooseSide(true);
        });
        el.dataset.key = id;
        el.append(h('span', { class:'hub-screen' }, h('b'), h('small')),h('strong'),h('span'));
        observer.observe(el);
      }
      if (wall.children[index] !== el) wall.insertBefore(el,wall.children[index] || null);
      el.dataset.state = item.state;
      el.classList.toggle('hub-needs-answer', needsAnswer(item));
      el.setAttribute('aria-label', visible(item.name) + ' · ' + status(item));
      updatePreview(el,item);
      setText(el.querySelector('small'),'최근 갱신  ' + shortTime(item.updated_at));
      setText(el.querySelector('strong'),visible(item.name));
      setText(el.lastChild,status(item));
    });
    for (const node of prior.values()) {
      observer.unobserve(node);
      node.remove();
    }
    const asks = items.filter(needsAnswer);
    const counts = totals(items);
    const notice = listStatus(lastPage)?.title;
    const nextSummary = JSON.stringify([notice,counts,asks.slice(0,3).map(item => [key(item),item.name])]);
    if (summaryKey !== nextSummary) {
      summaryKey = nextSummary;
      updateSummary(counts,asks,notice);
    }
    notices();
    renderChat();
    follow(store.get());
  }
  function updateSummary(counts,asks,notice) {
    const total = state => counts[state];
    const running = total('running');
    const queued = total('waiting') - asks.length;
    tower.setSignals({ asked:false, awaitingReply:!!asks.length, working:!!running });
    const answerGates = asks.slice(0,3).map(item => button(visible(item.name), () => reveal(item)));
    if (notice) {
      label.textContent = 'TWR  ' + notice;
      list.textContent = '관제실 · ' + notice;
      count.textContent = '개발 목록 ' + notice;
      summary.replaceChildren(count, ...answerGates);
      return;
    }
    label.textContent = 'TWR  ' + (asks.length ? '답 기다리는 중' : running ? '진행 중' : queued ? '대기 중' : '쉬는 중');
    list.textContent = '관제실 · ' + items.length + '편';
    count.textContent = '개발 ' + items.length + '편';
    summary.replaceChildren(count, h('p',{text:'진행 ' + running + '　대기 ' + queued + '　완료 ' + total('finished') + '　끊김 ' + total('disconnected') + '　오류 ' + total('error')}),
      '내 답 ' + asks.length, ...answerGates);
  }
  function applyPage(page) {
    // 같은 정상 응답도 원래 대상의 송신 전 단절 잠금을 푼다.
    const unlocked = listConnected(page) && sendLocks.size > 0;
    if (listConnected(page)) {
      listGeneration++;
      sendLocks.clear();
      if (!page.skipped) {
        const allowed = new Set(page.items.map(key));
        for (const [id, delivery] of pending) if (!allowed.has(id)) delivery.active = false;
        for (const id of work.history.keys()) if (!allowed.has(id)) work.history.delete(id);
      }
    }
    if (JSON.stringify(page) === JSON.stringify(lastPage)) {
      if (unlocked) renderChat();
      return;
    }
    if (unavailable(page)) {
      selected = undefined;
      returning = false;
      if (composing && back.contains(composing)) composing = null;
      if (accessDenied(page)) {
        clearAccess(work);
        scrolls.clear();
      }
      details.destroy();
      details = makeDetails();
    }
    const old = new Set(items.filter(needsAnswer).map(key));
    items = monitors(page,items);
    fresh = new Set(items.filter(needsAnswer).map(key).filter(id => fresh.has(id) || listConnected(lastPage) && !old.has(id)));
    lastPage = page;
    syncPair(store.get());
    draw();
  }
  function revoke(error) {
    const state = deniedState(error);
    if (!state) return;
    if (dead) { clearAccess(work); return; }
    request?.abort();
    applyPage({state});
    clearTimeout(timer);
    timer = setTimeout(poll,8000);
  }
  work.revoke = revoke;
  async function poll() {
    clearTimeout(timer);
    request?.abort();
    resize();
    if (document.hidden || dead) return;
    const controller = request = new AbortController();
    let page;
    try {
      page = await api.devHub({command:'hub_list'}, controller.signal);
    } catch (err) {
      const state = deniedState(err) || ([400,404,422].includes(err?.status) ? 'unsupported' : null);
      page = state ? {state} : null;
    }
    if (controller.signal.aborted || dead || document.hidden) return;
    applyPage(page);
    for (const el of wall.querySelectorAll('.in-view')) {
      if (el.getClientRects().length) details.read(items.find(item => key(item) === el.dataset.key));
    }
    if (dev && back.getClientRects().length) details.read(current());
    if (!controller.signal.aborted) timer = setTimeout(poll,8000);
  }
  flip.hidden = true;
  follow(store.get());
  phone.addEventListener('change', resize);
  document.addEventListener('visibilitychange',poll);
  poll();
  return { epoch:store.get().epoch, follow, destroy() {
    dead = true;
    work.refresh = null;
    work.revoke = null;
    room.removeEventListener('compositionstart', startComposition, true);
    room.removeEventListener('compositionend', endComposition, true);
    clearTimeout(timer);
    request?.abort();
    observer.disconnect();
    details.destroy();
    tower.destroy();
    document.removeEventListener('visibilitychange',poll);
    phone.removeEventListener('change',resize);
    header.inert = card.inert = false;
    room.classList.remove('hub-open','hub-talk','hub-dev');
    shell.remove();
  }};
}
