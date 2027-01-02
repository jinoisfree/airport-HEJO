import assert from 'node:assert/strict';
import { test } from 'node:test';
import { connected, items, settle, setup } from './fixtures/devhub-render.mjs';

for (const [code, status] of [[401,'로그인 필요'],[403,'권한 없음']]) {
  test('V1 ' + code + ' 뒤 행·이름·상세·배지·조작이 사라지고 늦은 접수와 단절에도 복원되지 않는다', async t => {
    const hub = setup(t,connected(items));
    await settle();
    assert.equal(hub.rows().length,5);
    assert.match(hub.summary(), /개발 5편.*내 답 1/);
    const oldRow = hub.rows()[0];
    oldRow.click();
    await settle();
    const oldAnswer = hub.log().querySelector('.hub-answer');
    assert.ok(oldAnswer && !oldAnswer.disabled);
    assert.match(hub.log().textContent,/예전 상세 본문/);
    const input = hub.room.querySelector('textarea'), send = hub.room.querySelector('.composer-send');
    input.value = '이전 지시';
    input.oninput();
    const delivery = send.click();
    assert.deepEqual(hub.calls.filter(x => x.command === 'hub_message').map(x => x.agent_id),['0']);
    await hub.list(code);
    assert.equal(hub.rows().length,0);
    assert.match(hub.summary(),new RegExp(status));
    assert.doesNotMatch(hub.room.textContent,/예전 개발|예전 상세|예전 승인|내 답 1|G[1-5]|0편/);
    assert.equal(hub.log().children.length,0);
    assert.equal(input.value,'');
    assert.ok(input.disabled && send.disabled);
    assert.ok(hub.room.querySelector('.composer').hidden);
    const actions = hub.calls.filter(x => x.command !== 'hub_list').length;
    oldRow.click();
    oldAnswer.click();
    send.click();
    hub.resolveMessage({state:'accepted'});
    await delivery;
    await hub.list({state:'disconnected',items:[]});
    assert.equal(hub.calls.filter(x => x.command !== 'hub_list').length,actions);
    assert.equal(hub.rows().length,0);
    assert.doesNotMatch(hub.room.textContent,/예전 개발|예전 상세|예전 승인|이전 지시|0편/);
    hub.detail({state:'connected',timeline:[{kind:'assistant_message',text:'새 상세 본문'}],questions:[]});
    await hub.list(connected([{...items[0],name:'현재 개발'}]));
    assert.equal(hub.rows().length,1);
    assert.match(hub.rows()[0].textContent,/현재 개발/);
    assert.equal(hub.rows()[0].attributes['aria-pressed'],'false');
    hub.rows()[0].click();
    await settle();
    assert.equal(hub.room.querySelector('.composer').hidden,false);
    assert.match(hub.log().textContent,/새 상세 본문/);
    assert.doesNotMatch(hub.room.textContent,/예전 개발|예전 상세|예전 승인|이전 지시/);
  });
}

test('V1 앞면에서 거절되면 늦게 도착한 상세가 이전 이름이나 요청을 되살리지 않는다', async t => {
  const hub = setup(t,connected(items));
  await settle();
  let release;
  hub.detail(new Promise(resolve => { release = resolve; }));
  hub.rows()[0].click();
  hub.room.querySelector('.hub-nav').lastChild.click();
  assert.equal(hub.room.classList.contains('hub-dev'),false);
  await hub.list(403);
  release({state:'connected',timeline:[{kind:'assistant_message',text:'늦은 상세'}],questions:[]});
  await settle();
  assert.equal(hub.rows().length,0);
  assert.equal(hub.log().children.length,0);
  assert.ok(hub.room.querySelector('.composer').hidden);
  assert.doesNotMatch(hub.room.textContent,/예전 개발|늦은 상세|G1|내 답 1/);
});

test('V2 목록 렌더에서 구버전·단절·일부 조회·정상 0편과 복구를 구분한다', async t => {
  const hub = setup(t,422);
  await settle();
  assert.equal(hub.rows().length,0);
  assert.match(hub.summary(),/미지원/);
  assert.doesNotMatch(hub.summary(),/0편|연결 끊김/);
  for (const code of [400,404]) {
    await hub.list(code);
    assert.match(hub.summary(),/미지원/);
    assert.equal(hub.rows().length,0);
  }
  await hub.list(connected(items));
  assert.equal(hub.rows().length,5);
  hub.rows()[0].click();
  await settle();
  const input = hub.room.querySelector('textarea');
  input.value = '전환 중 초안';
  input.oninput();
  await hub.list({state:'disconnected',items:[]});
  assert.equal(hub.rows().length,5);
  assert.match(hub.summary(),/연결 끊김/);
  assert.match(hub.rows()[0].textContent,/예전 개발 0.*끊김/);
  assert.equal(input.value,'전환 중 초안');
  assert.ok(hub.room.querySelector('.composer-send').disabled);
  await hub.list(connected([items[0]],{skipped:2}));
  assert.equal(hub.rows().length,1);
  assert.equal(hub.rows()[0].attributes['aria-pressed'],'true');
  assert.equal(input.value,'전환 중 초안');
  assert.match(hub.summary(),/일부만 조회됨/);
  assert.doesNotMatch(hub.summary(),/1편/);
  await hub.list(connected([]));
  assert.match(hub.summary(),/개발 0편/);
  assert.equal(hub.rows().length,0);
  assert.equal(hub.log().children.length,0);
  await hub.list(connected(items));
  assert.match(hub.summary(),/개발 5편/);
});

for (const timing of ['before', 'during', 'after']) {
  test('V2 422 복구에서 접수 불명과 초안이 원래 대상에만 남는다 · ' + timing, async t => {
    const first = {...items[1], name:'같은 개발'};
    const other = {...first, server_id:'other'};
    const list = connected([first,other]);
    const hub = setup(t,list);
    const row = item => hub.rows().find(node => node.dataset.key === item.server_id + '/' + item.agent_id);
    const messageCalls = () => hub.calls.filter(body => body.command === 'hub_message');
    const warning = /접수 불명 · 다시 보내면 중복될 수 있어요/;
    const originalDraft = '먼저 보낸 지시';
    const otherDraft = '동명 개발의 별도 초안';
    await settle();
    row(first).click();
    await settle();
    const input = hub.room.querySelector('textarea'), send = hub.room.querySelector('.composer-send');
    input.value = originalDraft;
    input.oninput();
    const delivery = send.click();
    const receiveUnknown = async () => {
      hub.resolveMessage({state:'unknown'});
      await delivery;
    };
    if (timing === 'before') {
      await receiveUnknown();
      assert.match(hub.log().textContent,warning);
    }

    await hub.list(422);
    assert.match(hub.summary(),/미지원/);
    assert.equal(hub.rows().length,0);
    assert.ok(hub.room.querySelector('.composer').hidden && send.disabled);
    assert.doesNotMatch(hub.room.textContent,warning);
    if (timing === 'during') {
      await receiveUnknown();
      assert.match(hub.summary(),/미지원/);
      assert.doesNotMatch(hub.room.textContent,warning);
    }

    await hub.list({state:'disconnected',items:[]});
    assert.match(hub.summary(),/연결 끊김/);
    assert.equal(hub.rows().length,0);
    assert.doesNotMatch(hub.room.textContent,warning);
    await hub.list(list);
    assert.ok(hub.rows().every(node => node.attributes['aria-pressed'] === 'false'));
    row(other).click();
    await settle();
    input.value = otherDraft;
    input.oninput();
    if (timing === 'after') await receiveUnknown();
    assert.equal(input.value,otherDraft);
    assert.equal(send.disabled,false);
    assert.doesNotMatch(hub.log().textContent,warning);
    assert.doesNotMatch(row(other).textContent,warning);

    row(first).click();
    await settle();
    assert.equal(input.value,originalDraft);
    assert.equal(send.disabled,false);
    assert.match(hub.log().textContent,warning);
    assert.deepEqual(messageCalls(),[{
      command:'hub_message',request_id:'one',server_id:first.server_id,agent_id:first.agent_id,text:originalDraft,
    }]);
  });
}

test('V2 미지원 표시 중 송신 전 단절 결과가 도착해도 목록 상태를 바꾸지 않는다', async t => {
  const list = connected([items[1]]);
  const hub = setup(t,list);
  await settle();
  hub.rows()[0].click();
  await settle();
  const input = hub.room.querySelector('textarea');
  input.value = '연결 전 보낸 지시';
  input.oninput();
  const delivery = hub.room.querySelector('.composer-send').click();
  await hub.list(422);
  hub.resolveMessage({state:'disconnected'});
  await delivery;
  assert.match(hub.summary(),/미지원/);
  assert.equal(hub.rows().length,0);
  assert.doesNotMatch(hub.room.textContent,/보내지 않음/);
  await hub.list(list);
  hub.rows()[0].click();
  await settle();
  assert.equal(input.value,'연결 전 보낸 지시');
  assert.match(hub.log().textContent,/끊김 · 보내지 않음/);
  assert.equal(hub.calls.filter(body => body.command === 'hub_message').length,1);
});

test('V1 422 뒤 권한이 거절되면 기존 접수 불명과 늦은 접수 불명이 복구 후에도 보이지 않는다', async t => {
  const list = connected(items.slice(0,2));
  const hub = setup(t,list);
  await settle();
  const input = hub.room.querySelector('textarea'), send = hub.room.querySelector('.composer-send');
  async function prepare(index, draft) {
    hub.rows()[index].click();
    await settle();
    input.value = draft;
    input.oninput();
  }
  await prepare(0,'이미 결과를 받은 지시');
  const first = send.click();
  hub.resolveMessage({state:'unknown'});
  await first;
  assert.match(hub.log().textContent,/접수 불명/);
  await prepare(1,'결과가 늦는 지시');
  const pending = send.click();
  await hub.list(422);
  await hub.list(403);
  hub.resolveMessage({state:'unknown'});
  await pending;
  assert.equal(hub.rows().length,0);
  assert.doesNotMatch(hub.room.textContent,/접수 불명|예전 개발|예전 상세|예전 승인/);
  await hub.list(list);
  for (const index of [0,1]) {
    hub.rows()[index].click();
    await settle();
    assert.doesNotMatch(hub.log().textContent,/접수 불명|이미 결과를 받은 지시|결과가 늦는 지시/);
  }
  assert.equal(hub.calls.filter(body => body.command === 'hub_message').length,2);
});

test('T20-8 선택 주제의 짝은 공개 요약만 표시하고 기타 목록의 동명 세션을 그대로 연다', async t => {
  const [first, second] = items.slice(1,3).map(item => ({...item,name:'사진 정리'}));
  const hub = setup(t,connected([first,first,second]));
  const topic = {id:'topic',project_id:'head',dev_link:{job_id:'job-a',topic_id:'lead-a',
    lead:'lead',title:'사진 정리',flight:'HJ101',status:'paging'}};
  hub.selectTopic(topic);
  await settle();
  const pair = hub.room.querySelector('.hub-paired');
  const row = pair.querySelector('button');
  assert.match(pair.textContent,/이 주제의 개발.*사진 정리.*팀장 이름.*HJ101.*PAGING/);
  assert.equal(hub.rows().length,2);
  assert.match(hub.summary(),/개발 2편/);
  row.click();
  assert.equal(row.attributes['aria-pressed'],'true');
  assert.ok(hub.room.querySelector('.composer').hidden);
  assert.match(hub.room.querySelector('.hub-pair-info').textContent,/macOS 앱/);
  assert.deepEqual(hub.calls,[{command:'hub_list'}]);

  hub.selectTopic({id:'next',project_id:'head',dev_link:{...topic.dev_link,job_id:'job-b',title:'다른 짝'}});
  assert.match(pair.textContent,/다른 짝/);
  assert.doesNotMatch(pair.textContent,/사진 정리/);
  assert.equal(row.attributes['aria-pressed'],'false');
  assert.equal(hub.room.classList.contains('hub-dev'),false);
  hub.rows()[1].click();
  await settle();
  assert.deepEqual(hub.calls.filter(body => body.command !== 'hub_list'),[
    {command:'hub_detail',server_id:second.server_id,agent_id:second.agent_id},
  ]);
  await hub.list(403);
  assert.ok(pair.hidden);
  assert.doesNotMatch(hub.room.textContent,/다른 짝|팀장 이름|HJ101|PAGING/);
  row.click();
  assert.equal(hub.calls.filter(body => body.command !== 'hub_list').length,1);
});

test('T20-6 상세는 한 번에 하나만 읽으며 늦은 A가 B의 상세를 바꾸지 않는다', async t => {
  const hub = setup(t,connected(items.slice(1,3)));
  let release;
  hub.detail(body => body.agent_id === '1' ? new Promise(resolve => { release = resolve; }) :
    {state:'connected',timeline:[{kind:'assistant_message',text:'둘째 대화'}],questions:[]});
  await settle();
  hub.rows()[0].click();
  await settle();
  hub.rows()[1].click();
  await settle();
  assert.deepEqual(hub.calls.filter(body => body.command === 'hub_detail').map(body => body.agent_id),['1']);
  release({state:'connected',timeline:[{kind:'assistant_message',text:'늦은 첫째 대화'}],questions:[]});
  await settle();
  assert.deepEqual(hub.calls.filter(body => body.command === 'hub_detail').map(body => body.agent_id),['1','2']);
  assert.match(hub.log().textContent,/둘째 대화/);
  assert.doesNotMatch(hub.log().textContent,/늦은 첫째 대화/);
});

test('T20-7 역순 전송 결과는 각 대상에만 남고 전송의 403은 모든 접근 표시를 폐기한다', async t => {
  const list = connected(items.slice(1,3));
  const hub = setup(t,list);
  const input = hub.room.querySelector('textarea'), send = hub.room.querySelector('.composer-send');
  async function edit(index,text) {
    hub.rows()[index].click();
    await settle();
    input.value = text;
    input.oninput();
  }
  await settle();
  await edit(0,'첫째 지시');
  const first = send.click();
  await edit(1,'둘째 지시');
  const second = send.click();
  hub.resolveMessage({state:'accepted'},1);
  await second;
  assert.match(hub.log().textContent,/둘째 지시\n접수됨/);
  assert.equal(input.value,'');
  hub.rejectMessage(403);
  await first;
  assert.equal(hub.rows().length,0);
  assert.match(hub.summary(),/권한 없음/);
  assert.doesNotMatch(hub.room.textContent,/둘째 지시|예전 상세|접수됨/);
  await hub.list(list);
  hub.rows()[0].click();
  await settle();
  assert.equal(input.value,'첫째 지시');
  assert.deepEqual(hub.calls.filter(body => body.command === 'hub_message').map(body => [body.request_id,body.agent_id,body.text]),[
    ['one','1','첫째 지시'],['two','2','둘째 지시'],
  ]);
});

test('T20-8 완료된 목록에서 대상이 빠지면 늦은 접수가 같은 대상의 복구 초안을 지우지 않는다', async t => {
  const list = connected([items[1]]);
  const hub = setup(t,list);
  await settle();
  hub.rows()[0].click();
  await settle();
  const input = hub.room.querySelector('textarea');
  input.value = '목록에 있을 때 쓴 지시';
  input.oninput();
  const delivery = hub.room.querySelector('.composer-send').click();
  await hub.list(connected([]));
  await hub.list(list);
  hub.resolveMessage({state:'accepted'});
  await delivery;
  assert.equal(input.value,'목록에 있을 때 쓴 지시');
  assert.doesNotMatch(hub.log().textContent,/접수됨/);
  assert.equal(hub.calls.filter(body => body.command === 'hub_message').length,1);
});

test('T20-7 개발실을 닫은 동안 만료되면 같은 사용자의 재로그인 뒤 예전 접수를 버린다', async t => {
  const hub = setup(t,connected([items[1]]));
  await settle();
  hub.rows()[0].click();
  await settle();
  const draft = '이전 로그인에서 보낸 지시';
  const input = hub.room.querySelector('textarea');
  input.value = draft;
  input.oninput();
  const pending = hub.room.querySelector('.composer-send').click();
  hub.room.querySelector('.hub-nav').children[0].click();
  assert.equal(hub.room.querySelector('.hub-shell'),null);

  hub.setExpired(true);
  hub.open();
  assert.equal(hub.room.querySelector('.hub-shell'),null);
  hub.setExpired(false);
  hub.open();
  await settle();
  hub.rows()[0].click();
  await settle();
  const reopened = hub.room.querySelector('textarea');
  assert.equal(reopened.value,draft);
  hub.resolveMessage({state:'accepted'});
  await pending;
  assert.equal(reopened.value,draft);
  assert.doesNotMatch(hub.log().textContent,/접수됨/);
  assert.equal(hub.room.querySelector('.composer-send').disabled,false);
  assert.equal(hub.calls.filter(body => body.command === 'hub_message').length,1);
});

test('대기 0/0인 개발은 답할 요청으로 집계되거나 강조되지 않는다', async t => {
  const queued = {...items[1],name:'차례 대기',state:'waiting'};
  const decision = {...items[0],name:'허락 대기'};
  const hub = setup(t,connected([queued,decision]));
  await settle();
  const [first,second] = hub.rows();
  assert.match(first.textContent,/허락 대기.*허락 1 · 질문 0/);
  assert.match(second.textContent,/차례 대기.*대기 중/);
  assert.ok(first.classList.contains('hub-needs-answer'));
  assert.ok(!second.classList.contains('hub-needs-answer'));
  assert.match(hub.summary(),/대기 1.*내 답 1허락 대기/);
  assert.doesNotMatch(hub.summary(),/차례 대기/);
  await hub.list(connected([queued,{...decision,permissions:0}]));
  assert.match(hub.summary(),/TWR  대기 중.*대기 2.*내 답 0/);
  assert.doesNotMatch(hub.summary(),/허락 대기/);
});
