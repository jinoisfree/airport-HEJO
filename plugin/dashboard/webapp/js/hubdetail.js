import { h } from './dom.js';

const key = item => item.server_id + '/' + item.agent_id;
const stamp = item => JSON.stringify([item.updated_at,item.state,item.permissions,item.questions]);
const button = (text,click) => h('button',{type:'button',text,on:{click}});
const result = {
  accepted:'답변을 전달했어요', resolved:'이미 답한 요청이에요', changed:'내용이 바뀌었어요. 다시 확인하세요',
  disconnected:'연결 끊김 · 보내지 않음', rejected:'답변이 거절됐어요', unknown:'전달 결과 모름 · 자동으로 다시 보내지 않아요',
};

// 표시에만 적용한다. 질문 키와 지문은 응답 원문을 쓴다.
export const visible = text => text.replace(/[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/g,
  ch => '[U+' + ch.charCodeAt(0).toString(16).toUpperCase().padStart(4,'0') + ']');

function describe(raw) {
  let data;
  try { data = JSON.parse(raw); } catch { return { full:visible(raw) }; }
  const fields = new Set(['command','cmd','file_path','filepath','path','url','uri','question','prompt','address']);
  const values = [], queue = [data];
  for (const object of queue) {
    if (!object || typeof object !== 'object') continue;
    for (const [name,value] of Object.entries(object)) {
      if (value && typeof value === 'object') queue.push(value);
      else if (typeof value === 'string' && value.trim() && fields.has(name.toLowerCase())) values.push(value);
    }
  }
  const summary = values.join('\n') || (typeof data === 'string' ? data : data?.detail);
  // JSON에서 실제 줄바꿈과 역슬래시 뒤의 문자 n을 구별한다.
  const full = raw.replace(/\\(?:\\|n|r|u[0-9a-f]{4})/gi, escape => {
    if (escape === '\\n') return '\n';
    if (escape === '\\r') return '\r';
    if (escape.startsWith('\\u')) {
      const ch = String.fromCharCode(parseInt(escape.slice(2),16));
      if (visible(ch) !== ch) return visible(ch);
    }
    return escape;
  });
  return { summary:typeof summary === 'string' ? visible(summary) : '', full:visible(full) };
}

export function messageRow(mine,label,text) {
  return h('div',{class:'chatrow ' + (mine ? 'chatrow-mine' : 'chatrow-agent')},
    h('small',{text:visible(label)}), h('div',{class:'chatrow-bubble chatrow-text',text:visible(text)}));
}

export const refused = error => [400,401,403,404,409,413,422,429].includes(error?.status);

// 모니터와 채팅이 한 번의 읽기를 공유한다. 항목이 달라지면 이전 응답을 버린다.
export function createHubDetails(api,newId,refresh,now = () => performance.now(), work = {}, revoke = () => {}) {
  const pages = new Map(), notices = new Map(), timelines = new Map();
  const { answers = new Map(), locked = new Set() } = work;
  const answerKey = card => JSON.stringify([card.id, card.fingerprint]);
  let dead = false, unsupported = false;
  let answering, settleUntil = 0, timer;
  const guardPlacement = () => { settleUntil = now() + 1000; };
  const blocked = () => !!answering || now() < settleUntil;
  work.reload = id => read(pages.get(id)?.item, true);
  function page(item) {
    const id = key(item), record = pages.get(id);
    if (!record || (record.stamp !== stamp(item) && answering !== id)) return null;
    return record.data;
  }
  function read(item, force = false) {
    if (!item || dead || unsupported || item.state === 'disconnected') return;
    const id = key(item), old = pages.get(id);
    if (!force && (answering === id || (old?.stamp === stamp(item) && now() < old.retryAt))) return;
    old?.controller.abort();
    const record = { item, retryAt:Infinity, stamp:stamp(item), controller:new AbortController() };
    pages.set(id,record);
    const previous = work.detailRead;
    const next = (previous || Promise.resolve()).then(() => fetchPage(record), () => fetchPage(record));
    work.detailRead = next;
    return next;
  }
  async function fetchPage(record) {
    const { item, controller } = record;
    const id = key(item);
    if (dead || controller.signal.aborted || pages.get(id) !== record) return;
    if (unsupported || (typeof document !== 'undefined' && document.hidden)) {
      pages.delete(id);
      return;
    }
    try {
      record.data = await api.devHub({command:'hub_detail',server_id:item.server_id,agent_id:item.agent_id},controller.signal);
    } catch (error) {
      if (dead || controller.signal.aborted) return;
      if ([401,403].includes(error?.status)) {
        revoke(error);
        return;
      }
      if (error?.status === 404) timelines.delete(id);
      if ([400,422].includes(error?.status)) unsupported = true;
      record.data = {state:error?.status === 404 || unsupported ? 'unsupported' : 'disconnected'};
    }
    if (record.data?.state === 'disconnected') record.retryAt = now() + 1500;
    if (dead || pages.get(id) !== record) return;
    if (record.data?.state === 'connected') timelines.set(id,record.data.timeline);
    else if (record.data?.state === 'disconnected') {
      record.data = {state:'disconnected',timeline:timelines.get(id) || [],questions:[]};
    }
    const drafts = answers.get(id);
    if (drafts && record.data?.state === 'connected') {
      const active = new Set(record.data.questions.map(answerKey));
      for (const k of drafts.keys()) if (!active.has(k)) drafts.delete(k);
    }
    refresh(id);
  }
  async function answer(item,card,choice,box) {
    const id = key(item), token = card.fingerprint;
    const active = pages.get(id)?.data?.questions?.some(q => q.id === card.id && q.fingerprint === token);
    if (dead || blocked() || locked.has(token) || !active || !box.isConnected) return;
    const history = work.history;
    answering = id;
    locked.add(token);
    box.disabled = true;
    const receiptLine = h('div',{role:'status',text:'전달 중'});
    box.append(receiptLine);
    let state;
    try {
      const receipt = await api.devHub({command:'hub_answer',server_id:item.server_id,agent_id:item.agent_id,
        request_id:newId(),question_id:card.id,fingerprint:token,...choice});
      state = receipt.state;
    } catch (error) {
      if (history === work.history && [401,403].includes(error?.status)) (work.revoke || revoke)(error);
      state = refused(error) ? 'rejected' : 'unknown';
    }
    if (history !== work.history) return;
    if (state === 'disconnected' || state === 'rejected') locked.delete(token);
    if (['accepted','changed','resolved'].includes(state)) answers.get(id)?.delete(answerKey(card));
    if (dead) { work.reload?.(id); return; }
    receiptLine.textContent = result[state] || result.unknown;
    // 결과를 읽는 동안 자리를 유지하고, 새 카드 배치 뒤부터 다시 시간을 잰다.
    timer = setTimeout(async () => {
      notices.set(id,receiptLine.textContent);
      try {
        const current = pages.get(id)?.item;
        if (current && !document.hidden) await read(current,true);
        else pages.delete(id);
      } finally {
        answering = null;
        guardPlacement();
      }
    },1300);
  }
  function form(item,card) {
    const token = card.fingerprint;
    const box = h('fieldset',{class:'hub-request',disabled:locked.has(token)},
      h('legend',{text:card.kind === 'question' ? '질문' : '허락 요청'}),h('b',{text:visible(card.title)}));
    if (card.blocked) box.append(h('p',{text:visible(card.blocked)}));
    if (card.masked) box.append(h('small',{text:'비밀 값 모양을 가렸어요'}));
    const {summary,full} = describe(card.detail);
    const detail = h('details',{},h('summary',{text:'전체 내용 펼치기'}),h('pre',{text:full}));
    if (card.kind !== 'question' || card.blocked) {
      if (summary) box.append(h('div',{class:'hub-purpose',text:summary}));
      box.append(detail);
      if (!card.blocked && card.detail.length <= 600) detail.open = true;
    }
    if (card.kind === 'question' && !card.blocked) {
      const id = key(item), k = answerKey(card);
      const drafts = answers.get(id) || new Map();
      answers.set(id,drafts);
      const values = drafts.get(k) || Object.create(null);
      drafts.set(k,values);
      const submit = button('답 보내기',() => answer(item,card,{answers:{...values}},box));
      submit.className = 'hub-answer';
      const validate = () => { submit.disabled = !card.questions.length || card.questions.some(q => !values[q.question]?.trim()); };
      for (const q of card.questions) {
        const input = h('input',{'aria-label':visible(q.question),placeholder:'직접 답하기',value:values[q.question] || ''});
        const group = h('div',{class:'hub-options',role:'group','aria-label':visible(q.question)});
        const picks = q.options.map(option => {
          const pick = button('',() => {
            const set = new Set(input.value.split(', ').filter(Boolean));
            if (set.has(option.label)) set.delete(option.label); else set.add(option.label);
            input.value = q.multi_select ? [...set].join(', ') : option.label;
            input.oninput();
          });
          pick.append(h('strong',{text:visible(option.label)}));
          if (option.description) pick.append(h('small',{text:visible(option.description)}));
          group.append(pick);
          return [option.label,pick];
        });
        input.oninput = () => {
          values[q.question] = input.value;
          const selected = new Set(q.multi_select ? input.value.split(', ') : [input.value]);
          for (const [label,pick] of picks) pick.setAttribute('aria-pressed',String(selected.has(label)));
          validate();
        };
        box.append(h('p',{text:visible(q.question)}));
        if (picks.length) box.append(group);
        box.append(input);
        input.oninput();
      }
      validate();
      box.append(submit);
    }
    for (const action of card.actions) {
      const send = button(visible(action.label),() => answer(item,card,{action_id:action.id},box));
      send.className = 'hub-answer';
      if (action.behavior === 'allow') {
        send.disabled = !detail.open || !!card.blocked || card.masked;
        detail.addEventListener('toggle',() => { send.disabled = !detail.open || !!card.blocked || card.masked; });
      }
      box.append(send);
    }
    return box;
  }
  function render(item,existing) {
    if (!item) return [];
    const data = page(item), note = notices.get(key(item));
    const output = note ? [h('p',{role:'status',text:note})] : [];
    if (unsupported || data?.state === 'unsupported') return [...output,'상세 내용을 제공하지 않는 서버예요.'];
    if (!data) return [...output,item.state === 'disconnected' ? '개발 대화 연결 끊김' : '개발 대화 확인 중'];
    for (const line of data.timeline) {
      const label = (line.kind === 'user_message' ? '나' : item.name) + (line.masked ? ' · 일부 가림' : '') +
        (line.truncated ? ' · 일부 생략' : '');
      output.push(messageRow(line.kind === 'user_message',label,line.text));
    }
    if (data.state === 'disconnected') {
      output.push('개발 대화 연결 끊김',button('다시 읽기',() => read(item,true)));
    } else if (!data.timeline.length && !data.questions.length) output.push('아직 대화가 없어요.');
    if (note) output.push(output.shift());
    for (const card of data.questions) {
      const previous = existing.get(answerKey(card));
      if (previous && !previous.disabled) output.push(previous);
      else {
        const box = form(item,card);
        box.dataset.request = answerKey(card);
        output.push(box);
      }
    }
    return output;
  }
  function preview(item) {
    const data = page(item);
    const card = data?.questions?.[0];
    if (!card) return visible(data?.timeline?.at(-1)?.text || '');
    const {summary,full} = describe(card.detail);
    return visible(card.questions[0]?.question || summary || full || card.title);
  }
  return { read, render, preview, blocked, guardPlacement,
    version(item) { return item && page(item); },
    editing(item) {
      return item && page(item)?.questions?.some(q => Object.values(answers.get(key(item))?.get(answerKey(q)) || {}).some(Boolean));
    },
    retain(items) {
      const next = new Map(items.map(item => [key(item),stamp(item)]));
      for (const id of timelines.keys()) if (!next.has(id)) timelines.delete(id);
      const pending = items.find(item => key(item) === answering);
      if (pending && pages.has(answering)) pages.get(answering).item = pending;
      for (const [id,record] of pages) if (record.stamp !== next.get(id)) {
        if (id === answering && pending && pending.state !== 'disconnected') continue;
        record.controller.abort();
        pages.delete(id);
      }
    },
    destroy() {
      dead = true;
      work.reload = null;
      clearTimeout(timer);
      for (const record of pages.values()) record.controller.abort();
      timelines.clear();
      pages.clear();
    },
  };
}
