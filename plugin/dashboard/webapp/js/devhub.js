import { choiceCards, optionsFor } from './choicecards.js';
import { createHubDetails } from './hubdetail.js';
import { draftKey, countChars } from './newtopic.js';
import { h, shortTime } from './dom.js';
import { isAnswerableIn } from './store.js';
import { createOfficePlayer } from './office/player.js';

const key = item => item.server_id + '/' + item.agent_id;
const waiting = item => item.state === 'waiting';
const status = item => waiting(item) ? '허락 ' + item.permissions + ' · 질문 ' + item.questions :
  ({ running:'작동 중', finished:'끝남', error:'오류', disconnected:'끊김' })[item.state] || '상태 미확인';
const button = (text, click) => h('button', { type:'button', text, on:{ click } });

export function totals(items) {
  const counts = {waiting:0,running:0,finished:0,disconnected:0,error:0};
  for (const item of items) counts[item.state]++;
  return counts;
}

export function monitors(page, old) {
  if (page?.state !== 'connected' || !Array.isArray(page.items)) {
    return old.map(item => ({ ...item, state:'disconnected' }));
  }
  return [...page.items].sort((a,b) => Number(waiting(b)) - Number(waiting(a)));
}

export function instruction(item, text, id) {
  if (!item || !['running','waiting','finished','error'].includes(item.state) ||
      !text.trim() || countChars(text) > 32768) return null;
  return { command:'hub_message', request_id:id, server_id:item.server_id, agent_id:item.agent_id, text };
}

export function mountDevHub(room, deps) {
  const { store } = deps;
  let hub;
  const close = () => { hub?.destroy(); hub = null; };
  const entry = button('개발실', () => {
    if (!hub) hub = openHub(room, deps, close);
  });
  entry.className = 'hub-entry';
  room.querySelector('#headtools').prepend(entry);
  function sync() {
    const s = store.get();
    entry.hidden = s.phase !== 'ready' || s.expired || s.head.state !== 'ready' || s.projectId !== s.head.projectId;
    if (entry.hidden || hub && hub.epoch !== s.epoch) close();
    hub?.follow(s);
  }
  const unsubscribe = store.subscribe(sync);
  sync();
  return () => { unsubscribe(); close(); entry.remove(); };
}

function openHub(room, { store, api, newId }, close) {
  const card = room.querySelector('#card');
  const header = room.querySelector('#header');
  const canvas = h('canvas', { width:432, height:309 });
  const label = h('span'), summary = h('div'), count = h('strong'), alert = h('div', { role:'status' });
  const wall = h('div', { class:'hub-wall' });
  const board = h('section', { class:'hub-board' },
    h('div', { class:'hub-summary' }, h('div', { class:'hub-tower' }, canvas, label), summary),
    h('div', { class:'hub-line' }, '개발 모니터', alert), wall);
  const input = h('textarea', { placeholder:'추가 지시', rows:3, 'aria-label':'추가 지시' });
  const recipient = h('strong'), info = h('p'), log = h('div', { class:'hub-log', role:'log' });
  const send = button('보내기', submit);
  const back = h('section', { class:'hub-back' }, info, log, recipient, input, send);
  const list = button('관제실', () => show(false));
  const chat = button('채팅 · 헤드', () => show(true));
  const flip = button('헤드', () => { returning = false; turn(!dev); });
  const nav = h('nav', { class:'hub-nav' }, button('‹ 개발실', close), list, chat, flip);
  const shell = h('div', { class:'hub-shell' }, nav, board, back);
  room.append(shell);
  const tower = createOfficePlayer({
    canvas, base:new URL('../office/', import.meta.url).href, now:() => performance.now(),
    date:Date.now, random:Math.random, seed:1, onFrame() {},
  });

  room.classList.add('hub-open');
  let items = [], selected, dev = false, returning = false, seen = new Set(), fresh = new Set();
  let timer, request, dead = false, lastPage;
  const gates = new Map(), drafts = new Map(), history = new Map(), pending = new Set();
  const current = () => items.find(item => key(item) === selected);
  const gate = item => gates.get(key(item));
  const details = createHubDetails(api,newId,id => {
    const el = [...wall.children].find(node => node.dataset.key === id);
    const item = items.find(x => key(x) === id);
    if (item && el && details.preview(item)) el.querySelector('b').textContent = details.preview(item);
    if (dev && selected === id) { renderChat(); follow(store.get()); }
  });
  const observer = new IntersectionObserver(entries => {
    for (const entry of entries) {
      entry.target.classList.toggle('in-view', entry.isIntersecting);
      if (entry.intersectionRatio >= 0.1 && !document.hidden && entry.target.isConnected) {
        details.read(items.find(item => key(item) === entry.target.dataset.key));
      }
    }
  }, { root:wall, threshold:[0,0.1] });
  const phone = matchMedia('(max-width: 760px)');
  function show(talk) {
    room.classList.toggle('hub-talk', talk);
    const hidden = phone.matches && !talk;
    header.inert = card.inert = hidden || dev;
    tower.setActive(!document.hidden && !(phone.matches && talk));
  }
  function resize() { show(room.classList.contains('hub-talk')); }
  function turn(next) {
    dev = next;
    room.classList.toggle('hub-dev', dev);
    show(true);
    renderChat();
    if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
      (dev ? back : card).animate([{ transform:'rotateY(-90deg)' }, { transform:'rotateY(0)' }], { duration:260 });
    }
  }
  function follow(s) {
    const asked = new Set(s.pending.filter(p => isAnswerableIn(p,s.topicId)).map(p => p.id));
    if (s.chat.topicId === s.topicId) {
      for (const message of s.chat.items) {
        for (const card of choiceCards(message)) if (optionsFor(card).length) asked.add('choice-' + card.id);
      }
    }
    for (const p of s.secure.items) if (p.topic_id === s.topicId) asked.add(p.id);
    flip.textContent = dev ? (asked.size ? '헤드 · 내 답 ' + asked.size : '헤드') : '개발로';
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
  function renderChat() {
    const item = current();
    flip.hidden = !selected;
    flip.textContent = dev ? '헤드' : '개발로';
    chat.textContent = dev ? '채팅 · ' + (item ? gate(item) : '끊김') : '채팅 · 헤드';
    for (const el of wall.children) el.setAttribute('aria-pressed', String(dev && el.dataset.key === selected));
    if (!dev) return;
    const text = drafts.get(selected) || '';
    if (input.value !== text) input.value = text;
    recipient.textContent = item ? '받는 곳  ' + gate(item) + ' · ' + item.name : '목록에서 찾을 수 없는 개발';
    info.textContent = item ? status(item) + ' · 일반 지시는 허락이나 질문 답변이 아니에요.' : '연결 끊김';
    details.read(item);
    input.disabled = pending.has(selected);
    send.disabled = input.disabled || !instruction(item,text,'check');
    log.replaceChildren(...details.render(item), ...(history.get(selected) || []).map(text => h('p',{ text })));
    const first = log.querySelector('fieldset');
    log.scrollTop = first ? Math.min(first.offsetTop,log.scrollHeight-log.clientHeight) : log.scrollHeight;
  }
  input.oninput = () => {
    drafts.set(selected, input.value);
    send.disabled = !instruction(current(),input.value,'check');
    follow(store.get());
  };
  async function submit() {
    const id = selected, body = instruction(current(),input.value,newId());
    if (!body || pending.has(id) || !dev) return;
    pending.add(id);
    renderChat();
    let receipt;
    try { receipt = await api.devHub(body); } catch { /* 응답이 없어도 재전송하지 않는다. */ }
    if (dead) return;
    pending.delete(id);
    const result = ({ accepted:'접수됨', rejected:'거절됨', disconnected:'끊김 · 보내지 않음' })[receipt?.state] ||
      '접수 불명 · 다시 보내면 중복될 수 있어요';
    if (receipt?.state === 'accepted') drafts.delete(id);
    if (receipt?.state === 'disconnected') {
      items = items.map(item => key(item) === id ? {...item,state:'disconnected'} : item);
      lastPage = null;
      draw();
    }
    const prior = receipt?.prior_unknown ? ' · 앞서 보낸 같은 글도 전달됐을 수 있어요' : '';
    history.set(id, [...(history.get(id) || []), body.text + '\n' + result + prior].slice(-30));
    const preview = [...wall.children].find(node => node.dataset.key === id)?.querySelector('b');
    if (preview) preview.textContent = history.get(id).at(-1);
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
    alert.replaceChildren(next ? button('새로 답할 것 · ' + gate(next), () => reveal(next)) :
      lastPage?.state === 'forbidden' ? '관리자 로그인과 연결 설정을 확인하세요' :
      lastPage?.state !== 'connected' ? '연결 끊김' : lastPage.skipped ? '읽지 못한 개발 ' + lastPage.skipped : '');
  }
  function draw() {
    observer.disconnect();
    details.retain(items);
    wall.replaceChildren(...items.map(item => {
      const id = key(item);
      if (!gates.has(id)) gates.set(id, 'G' + (gates.size + 1));
      const el = button('', () => {
        selected = id;
        returning = false;
        fresh.delete(id);
        notices();
        turn(true);
        follow(store.get());
      });
      el.dataset.key = id;
      el.dataset.state = item.state;
      el.append(h('span', { class:'hub-screen' }, 'Paseo', h('b',{text:details.preview(item) || history.get(id)?.at(-1) || (waiting(item) ? '요청 내용은 제공되지 않아요' : status(item))}),
        h('small',{text:'최근 갱신  ' + shortTime(item.updated_at)})),
        h('strong',{text:gate(item) + '  ' + item.name}), h('span',{text:status(item)}));
      observer.observe(el);
      return el;
    }));
    const asks = items.filter(waiting);
    const counts = totals(items);
    const total = state => counts[state];
    const running = total('running');
    tower.setSignals({ asked:false, awaitingReply:!!asks.length, working:!!running });
    label.textContent = 'TWR  ' + (asks.length ? '답 기다리는 중' : running ? '작업 중' : '쉬는 중');
    list.textContent = '관제실 · ' + items.length + '편';
    count.textContent = '개발 ' + items.length + '편';
    summary.replaceChildren(count, h('p',{text:'진행 ' + running + '　완료 ' + total('finished') + '　끊김 ' + total('disconnected') + '　오류 ' + total('error')}),
      '내 답 ' + asks.length, ...asks.slice(0,3).map(item => button(gate(item), () => reveal(item))));
    notices();
    renderChat();
    follow(store.get());
  }
  async function poll() {
    clearTimeout(timer);
    request?.abort();
    resize();
    if (document.hidden || dead) return;
    const controller = request = new AbortController();
    let page;
    try { page = await api.devHub({command:'hub_list'}, controller.signal); } catch (err) { page = err.status === 403 ? {state:'forbidden'} : null; }
    if (controller.signal.aborted || dead) return;
    if (JSON.stringify(page) !== JSON.stringify(lastPage)) {
      const old = new Set(items.filter(waiting).map(key));
      items = monitors(page,items);
      fresh = new Set(items.filter(waiting).map(key).filter(id => fresh.has(id) || gates.size && !old.has(id)));
      lastPage = page;
      draw();
    }
    if (page?.state !== 'forbidden') timer = setTimeout(poll,8000);
  }
  flip.hidden = true;
  follow(store.get());
  phone.addEventListener('change', resize);
  document.addEventListener('visibilitychange',poll);
  poll();
  return { epoch:store.get().epoch, follow, destroy() {
    dead = true;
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
