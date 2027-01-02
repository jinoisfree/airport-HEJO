import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createOwnershipModel } from './fixtures/devhub-ownership.mjs';
import { connected, items, settle, setup } from './fixtures/devhub-render.mjs';

const [first, second] = items.slice(1,3);
const a = 'demo/1', b = 'demo/2';
const page = connected([first, second]);
const unsupported = {state:'unsupported'};
const warning = /접수 불명 · 다시 보내면 중복될 수 있어요/;
const disconnected = /끊김 · 보내지 않음/;

function model() {
  const calls = [], replies = [];
  const hub = createOwnershipModel(body => {
    calls.push(body);
    return new Promise(resolve => replies.push(resolve));
  });
  return {
    ...hub, calls,
    list(next) { hub.applyList(hub.beginList(), next); },
    resolve(receipt, index = 0) { replies[index](receipt); },
  };
}

async function product(t) {
  const hub = setup(t,page);
  hub.detail({state:'connected',timeline:[],questions:[]});
  await settle();
  const input = hub.room.querySelector('textarea');
  const send = hub.room.querySelector('.composer-send');
  return {
    list: hub.list,
    async select(id) {
      hub.rows().find(row => row.dataset.key === id).click();
      await settle();
    },
    edit(text) { input.value = text; input.oninput(); },
    send: () => send.click(),
    resolve: hub.resolveMessage,
    view() {
      return {
        summary:hub.summary(),
        rows:hub.rows().map(row => ({ id:row.dataset.key, state:row.dataset.state })),
        selected:hub.rows().find(row => row.attributes['aria-pressed'] === 'true')?.dataset.key,
        draft:input.value,
        canSend:!send.disabled,
        log:hub.log().textContent,
      };
    },
    get calls() { return hub.calls.filter(body => body.command === 'hub_message'); },
  };
}

for (const target of [b, a]) {
  test('422 → 복구 → ' + (target === b ? '다른 대상' : '같은 대상') + ' → 이전 단절', async t => {
    const hub = await product(t);
    await hub.select(a);
    hub.edit('첫 대상 초안');
    const delivery = hub.send();
    await hub.list(422);
    assert.match(hub.view().summary,/미지원/);
    assert.equal(hub.view().rows.length,0);
    assert.equal(hub.view().canSend,false);
    await hub.list(page);
    await hub.select(target);
    if (target === b) hub.edit('둘째 대상 초안');
    assert.match(hub.view().summary,/개발 2편/);
    assert.equal(hub.view().canSend,target === b);
    hub.resolve({state:'disconnected'});
    await delivery;
    assert.deepEqual(hub.calls.map(({command,server_id,agent_id,text}) => [command,server_id,agent_id,text]),
      [['hub_message','demo','1','첫 대상 초안']]);
    assert.match(hub.view().summary,/개발 2편/);
    assert.deepEqual(hub.view().rows,[{id:a,state:'running'},{id:b,state:'running'}]);
    assert.equal(hub.view().selected,target);
    assert.equal(hub.view().canSend,true);
    if (target === b) {
      assert.equal(hub.view().draft,'둘째 대상 초안');
      assert.doesNotMatch(hub.view().log,disconnected);
      await hub.select(a);
    }
    assert.equal(hub.view().draft,'첫 대상 초안');
    assert.match(hub.view().log,disconnected);
    assert.equal(hub.view().canSend,true);
  });
}

test('같은 목록 세대의 단절은 원래 대상 보내기만 잠그고 동일한 목록 응답으로 해제한다', async t => {
  const hub = await product(t);
  await hub.select(a);
  hub.edit('단절 직전 초안');
  const delivery = hub.send();
  let replyList;
  const refresh = hub.list(new Promise(resolve => { replyList = resolve; }));
  hub.resolve({state:'disconnected'});
  await delivery;
  assert.deepEqual(hub.view().rows,[{id:a,state:'running'},{id:b,state:'running'}]);
  assert.match(hub.view().summary,/개발 2편.*진행 2.*끊김 0/);
  assert.equal(hub.view().canSend,false);
  hub.edit('잠긴 동안 고친 초안');
  assert.equal(hub.view().canSend,false);
  await hub.send();
  await hub.select(b);
  hub.edit('독립 초안');
  assert.equal(hub.view().canSend,true);
  await hub.select(a);
  assert.equal(hub.view().draft,'잠긴 동안 고친 초안');
  assert.equal(hub.view().canSend,false);
  replyList(page);
  await refresh;
  assert.equal(hub.view().canSend,true);
  assert.match(hub.view().log,disconnected);
  assert.equal(hub.calls.length,1);
});

test('동일한 정상 목록 응답 이후 도착한 단절은 보내기를 다시 잠그지 않는다', async t => {
  const hub = await product(t);
  await hub.select(a);
  hub.edit('동일한 목록을 받기 전 초안');
  const delivery = hub.send();
  await hub.list(page);
  assert.equal(hub.view().canSend,false);
  hub.resolve({state:'disconnected'});
  await delivery;
  assert.deepEqual(hub.view().rows,[{id:a,state:'running'},{id:b,state:'running'}]);
  assert.match(hub.view().summary,/개발 2편.*진행 2.*끊김 0/);
  assert.equal(hub.view().canSend,true);
  assert.equal(hub.view().draft,'동일한 목록을 받기 전 초안');
  assert.match(hub.view().log,disconnected);
  assert.equal(hub.calls.length,1);
});

test('미지원 중 단절은 숨겨지고 복구 뒤 원 대상 기록에만 나타난다', async () => {
  const hub = model();
  hub.list(page);
  hub.select(a);
  hub.edit('복구 전 초안');
  const delivery = hub.send();
  hub.list(unsupported);
  hub.resolve({state:'disconnected'});
  await delivery;
  assert.equal(hub.view().summary,'미지원');
  assert.equal(hub.view().log,'');
  hub.list(page);
  hub.select(a);
  assert.equal(hub.view().draft,'복구 전 초안');
  assert.match(hub.view().log,disconnected);
  assert.equal(hub.view().canSend,true);
  assert.equal(hub.calls.length,1);
});

for (const timing of ['복구 전', '미지원 중', '복구 후']) {
  test('접수 불명과 초안은 원래 대상에 남는다 · ' + timing, async () => {
    const hub = model();
    const sibling = {...first, server_id:'other'};
    const list = connected([first, sibling]);
    hub.list(list);
    hub.select(a);
    hub.edit('접수 불명 초안');
    const delivery = hub.send();
    async function receive() {
      hub.resolve({state:'unknown',prior_unknown:true});
      await delivery;
    }
    if (timing === '복구 전') {
      await receive();
      assert.match(hub.view().log,warning);
    }
    hub.list(unsupported);
    if (timing === '미지원 중') await receive();
    assert.equal(hub.view().log,'');
    assert.equal(hub.view().draft,'');
    hub.list(list);
    hub.select('other/1');
    hub.edit('동명 대상 초안');
    if (timing === '복구 후') await receive();
    assert.equal(hub.view().log,'');
    assert.equal(hub.view().draft,'동명 대상 초안');
    hub.select(a);
    assert.equal(hub.view().draft,'접수 불명 초안');
    assert.match(hub.view().log,warning);
    assert.match(hub.view().log,/앞서 보낸 같은 글도 전달됐을 수 있어요/);
    assert.deepEqual(hub.calls.map(body => body.server_id),['demo']);
  });
}

for (const [code, status] of [[401,'로그인 필요'],[403,'권한 없음']]) {
  test('권한 세대 변경 뒤 예전 경고와 늦은 접수는 노출되지 않는다 · ' + code, async t => {
    const hub = await product(t);
    await hub.select(a);
    hub.edit('기존 경고 초안');
    const unknown = hub.send();
    hub.resolve({state:'unknown'});
    await unknown;
    assert.match(hub.view().log,warning);
    await hub.select(b);
    hub.edit('늦은 접수 초안');
    const accepted = hub.send();
    await hub.list(422);
    await hub.list(code);
    assert.deepEqual(hub.view(), {
      summary:'TWR  ' + status + '개발 목록 ' + status,
      rows:[],selected:undefined,draft:'',canSend:false,log:'',
    });
    await hub.send();
    await hub.list(page);
    await hub.select(b);
    assert.equal(hub.view().draft,'늦은 접수 초안');
    assert.equal(hub.view().log,'아직 대화가 없어요.');
    hub.resolve({state:'accepted'});
    await accepted;
    assert.equal(hub.view().draft,'늦은 접수 초안');
    assert.equal(hub.view().log,'아직 대화가 없어요.');
    assert.equal(hub.view().canSend,true);
    await hub.select(a);
    assert.equal(hub.view().draft,'기존 경고 초안');
    assert.equal(hub.view().log,'아직 대화가 없어요.');
    assert.deepEqual(hub.calls.map(body => body.agent_id),['1','2']);
  });
}

test('더 늦게 도착한 구 목록 응답이 복구된 목록과 권한을 바꾸지 않는다', () => {
  const hub = model();
  const oldDenied = hub.beginList();
  hub.list(page);
  hub.select(a);
  hub.edit('현재 초안');
  hub.applyList(oldDenied,{state:'forbidden'});
  assert.equal(hub.view().summary,'개발 2편');
  assert.equal(hub.view().draft,'현재 초안');
  const oldConnected = hub.beginList();
  hub.list({state:'forbidden'});
  hub.applyList(oldConnected,page);
  assert.equal(hub.view().summary,'권한 없음');
  assert.equal(hub.view().rows.length,0);
  assert.deepEqual(hub.calls,[]);
});

test('두 대상 전송의 역순 응답은 각 초안과 전송 결과에만 적용한다', async () => {
  const hub = model();
  hub.list(page);
  hub.select(a);
  hub.edit('첫 지시');
  const firstDelivery = hub.send();
  hub.select(b);
  hub.edit('둘째 지시');
  const secondDelivery = hub.send();
  hub.resolve({state:'accepted'}, 1);
  await secondDelivery;
  assert.match(hub.view().log,/둘째 지시\n접수됨/);
  assert.equal(hub.view().draft,'');
  hub.edit('새 초안');
  hub.resolve({state:'unknown'});
  await firstDelivery;
  assert.equal(hub.view().draft,'새 초안');
  assert.doesNotMatch(hub.view().log,warning);
  hub.select(a);
  assert.equal(hub.view().draft,'첫 지시');
  assert.match(hub.view().log,warning);
  assert.deepEqual(hub.calls.map(body => [body.request_id,body.agent_id]),[['1','1'],['2','2']]);
});
