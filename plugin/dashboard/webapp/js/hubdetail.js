import { h } from './dom.js';

const key = item => item.server_id + '/' + item.agent_id;
const stamp = item => JSON.stringify([item.updated_at,item.state,item.permissions,item.questions]);
const button = (text,click) => h('button',{type:'button',text,on:{click}});
const result = {
  accepted:'답변을 전달했어요', resolved:'이미 답한 요청이에요', changed:'내용이 바뀌었어요. 다시 확인하세요',
  disconnected:'연결 끊김 · 보내지 않음', rejected:'답변이 거절됐어요', unknown:'전달 결과 모름 · 자동으로 다시 보내지 않아요',
};

// 모니터와 채팅이 한 번의 읽기를 공유한다. 항목이 달라지면 이전 응답을 버린다.
export function createHubDetails(api,newId,refresh) {
  const pages = new Map(), drafts = new Map(), notices = new Map(), locked = new Set();
  let dead = false, unsupported = false;
  function page(item) {
    const record = pages.get(key(item));
    return record?.stamp === stamp(item) ? record.data : null;
  }
  async function read(item, force = false) {
    if (!item || dead || unsupported || item.state === 'disconnected') return;
    const id = key(item), old = pages.get(id);
    if (!force && old?.stamp === stamp(item)) return;
    old?.controller.abort();
    const record = { stamp:stamp(item), controller:new AbortController() };
    pages.set(id,record);
    try {
      record.data = await api.devHub({command:'hub_detail',server_id:item.server_id,agent_id:item.agent_id},record.controller.signal);
    } catch (error) {
      if (dead || record.controller.signal.aborted) return;
      if ([400,422].includes(error.status)) unsupported = true;
      record.data = {state:error.status === 404 || unsupported ? 'unsupported' : 'disconnected'};
    }
    if (!dead && pages.get(id) === record) refresh(id);
  }
  async function answer(item,card,choice) {
    const id = key(item), token = card.fingerprint;
    if (dead || locked.has(token) || !page(item)?.questions.includes(card)) return;
    locked.add(token);
    notices.set(id,'전달 중');
    refresh(id);
    let state;
    try {
      const receipt = await api.devHub({command:'hub_answer',server_id:item.server_id,agent_id:item.agent_id,
        request_id:newId(),question_id:card.id,fingerprint:token,...choice});
      state = receipt.state;
    } catch { state = 'unknown'; }
    if (dead) return;
    if (state === 'disconnected') locked.delete(token);
    notices.set(id,result[state] || result.unknown);
    await read(item,true);
  }
  function form(item,card) {
    const token = card.fingerprint;
    const box = h('fieldset',{class:'hub-request',disabled:locked.has(token)},
      h('legend',{text:card.kind === 'question' ? '질문' : '허락 요청'}),h('b',{text:card.title}));
    if (card.blocked) box.append(h('p',{text:card.blocked}));
    if (card.masked) box.append(h('small',{text:'비밀 값 모양을 가렸어요'}));
    const detail = h('details',{},h('summary',{text:'전체 내용 펼치기'}),h('pre',{text:card.detail}));
    if (card.kind !== 'question' || card.blocked) {
      box.append(detail);
      if (!card.blocked && card.detail.length <= 600) detail.open = true;
    }
    if (card.kind === 'question' && !card.blocked) {
      const values = drafts.get(token) || Object.create(null);
      drafts.set(token,values);
      const submit = button('답 보내기',() => answer(item,card,{answers:{...values}}));
      const validate = () => { submit.disabled = !card.questions.length || card.questions.some(q => !values[q.question]?.trim()); };
      for (const q of card.questions) {
        const input = h('input',{'aria-label':q.question,placeholder:'직접 답하기',value:values[q.question] || ''});
        input.oninput = () => { values[q.question] = input.value; validate(); };
        box.append(h('p',{text:q.question}));
        for (const option of q.options) {
          const pick = button(option.label,() => {
            const set = new Set(input.value.split(', ').filter(Boolean));
            if (set.has(option.label)) set.delete(option.label); else set.add(option.label);
            input.value = q.multi_select ? [...set].join(', ') : option.label;
            input.oninput();
          });
          box.append(pick);
          if (option.description) box.append(h('small',{text:option.description}));
        }
        box.append(input);
      }
      validate();
      box.append(submit);
    }
    for (const action of card.actions) {
      const send = button(action.label,() => answer(item,card,{action_id:action.id}));
      if (action.behavior === 'allow') {
        send.disabled = !detail.open || !!card.blocked || card.masked;
        detail.addEventListener('toggle',() => { send.disabled = !detail.open || !!card.blocked || card.masked; });
      }
      box.append(send);
    }
    return box;
  }
  function render(item) {
    if (!item) return [];
    const data = page(item), note = notices.get(key(item));
    const output = note ? [h('p',{role:'status',text:note})] : [];
    if (unsupported || data?.state === 'unsupported') return [...output,'상세 내용을 제공하지 않는 서버예요.'];
    if (data?.state !== 'connected') return [...output,data || item.state === 'disconnected' ? '개발 대화 연결 끊김' : '개발 대화 확인 중'];
    for (const line of data.timeline) {
      const label = (line.kind === 'user_message' ? '나' : item.name) + (line.masked ? ' · 일부 가림' : '') +
        (line.truncated ? ' · 일부 생략' : '');
      output.push(h('small',{text:label}),h('p',{text:line.text}));
    }
    if (note) output.push(output.shift());
    for (const card of data.questions) output.push(form(item,card));
    return output;
  }
  function preview(item) {
    const data = page(item);
    const card = data?.questions?.[0];
    return card ? card.questions[0]?.question || card.title + '\n' + card.detail : data?.timeline?.at(-1)?.text;
  }
  return { read, render, preview,
    editing(item) {
      return item && page(item)?.questions?.some(q => Object.values(drafts.get(q.fingerprint) || {}).some(Boolean));
    },
    retain(items) {
      const next = new Map(items.map(item => [key(item),stamp(item)]));
      for (const [id,record] of pages) if (record.stamp !== next.get(id)) {
        record.controller.abort();
        pages.delete(id);
      }
    },
    destroy() {
      dead = true;
      for (const record of pages.values()) record.controller.abort();
      pages.clear();
    },
  };
}
