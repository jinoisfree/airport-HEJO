import assert from 'node:assert/strict';
import { test } from 'node:test';
import { monitors, listStatus, instruction } from '../../dashboard/webapp/js/devhub.js';

test('답 대기 우선, 연결 실패 때 이전 목록을 끊김으로 표시', () => {
  const items = [{state:'running'}, {state:'waiting'}];
  const sorted = monitors({state:'connected', items}, []);
  assert.equal(sorted[0].state, 'waiting');
  assert.deepEqual(monitors(null, sorted).map(x => x.state), ['disconnected','disconnected']);
  assert.equal(items[0].state, 'running');
});

test('정상 빈 목록만 0편이며 조회 중, 거절, 단절, 일부 결과를 구분한다', () => {
  assert.equal(listStatus({state:'connected', items:[]}), null);
  assert.equal(listStatus({state:'connected', items:[], skipped:0}), null);
  assert.deepEqual(listStatus(undefined), {title:'조회 중', detail:'개발 목록 조회 중'});
  assert.equal(listStatus({state:'forbidden'}).title, '권한 없음');
  assert.equal(listStatus(null).title, '연결 끊김');
  assert.equal(listStatus({state:'connected'}).title, '연결 끊김');
  assert.deepEqual(listStatus({state:'connected', items:[], skipped:2}),
    {title:'일부만 조회됨', detail:'읽지 못한 개발 2'});
});

test('일반 글은 고른 서버와 개발에만 전송', () => {
  const item = {server_id:'one', agent_id:'two', state:'waiting'};
  assert.deepEqual(instruction(item,'허락','id'), {
    command:'hub_message', request_id:'id', server_id:'one', agent_id:'two', text:'허락',
  });
  assert.equal(instruction({...item, state:'disconnected'},'글','id'), null);
});

test('오류를 포함한 전체 편수와 표시 상태의 합이 같다', async () => {
  const { totals } = await import('../../dashboard/webapp/js/devhub.js');
  const items = ['waiting','running','running','finished','disconnected','error'].map(state => ({state}));
  assert.deepEqual(totals(items), {waiting:1,running:2,finished:1,disconnected:1,error:1});
});

test('같은 목록은 상세를 한 번만 읽고 바뀐 개발만 다시 읽는다', async () => {
  const { createHubDetails } = await import('../../dashboard/webapp/js/hubdetail.js');
  const calls = [];
  const details = createHubDetails({async devHub(body) {
    calls.push(body.agent_id);
    return {state:'connected', questions:[], timeline:[{text:'최근 답변'}]};
  }}, () => 'id', () => {});
  const items = Array.from({length:14}, (_,i) => ({server_id:'s', agent_id:String(i),state:'running',updated_at:'a'}));
  for (let i = 0; i < 2; i++) {
    details.retain(items);
    await Promise.all(items.slice(0,6).map(item => details.read(item)));
  }
  assert.equal(details.preview(items[0]),'최근 답변');
  items[2].updated_at = 'b';
  details.retain(items);
  await Promise.all(items.slice(0,6).map(item => details.read(item)));
  assert.deepEqual(calls,['0','1','2','3','4','5','2']);
  details.destroy();
});

test('이전 서버는 상세만 중단하고 일반 지시는 유지한다', async () => {
  const { createHubDetails } = await import('../../dashboard/webapp/js/hubdetail.js');
  let count = 0;
  const details = createHubDetails({async devHub() { count++; throw {status:422}; }}, () => 'id', () => {});
  const item = {server_id:'s',agent_id:'a',state:'waiting'};
  await details.read(item);
  await details.read({...item,agent_id:'b'});
  assert.equal(count,1);
  assert.equal(instruction(item,'계속','id').command,'hub_message');
  details.destroy();
});

test('끊긴 상세는 간격을 두고 같은 목록에서도 복구한다', async () => {
  const { createHubDetails } = await import('../../dashboard/webapp/js/hubdetail.js');
  let calls = 0, now = 0;
  const hub = createHubDetails({async devHub() {
    if (!calls++) return {state:'disconnected'};
    return {state:'connected',questions:[],timeline:[{text:'복구'}]};
  }}, () => 'id', () => {}, () => now);
  const item = {server_id:'s',agent_id:'a',state:'waiting'};
  await hub.read(item);
  await hub.read(item);
  assert.equal(calls,1);
  now += 8000;
  await hub.read(item);
  assert.equal(hub.preview(item),'복구');
  hub.destroy();
});

test('허락 미리보기는 도구 이름보다 실제 요청을 먼저 보인다', async () => {
  const { createHubDetails } = await import('../../dashboard/webapp/js/hubdetail.js');
  for (const [detail,expected] of [
    ['{"name":"Bash","input":{"command":"ls -l"}}','ls -l'],
    ['{"input":{"file_path":"src/app.js"}}','src/app.js'],
    ['{"detail":{"url":"https://example.com"}}','https://example.com'],
    ['첫 줄\n둘째\u202e줄','첫 줄\n둘째[U+202E]줄'],
  ]) {
    const hub = createHubDetails({async devHub() {
      return {state:'connected',questions:[{detail,title:'도구',questions:[]}]};
    }}, () => 'id', () => {});
    const item = {server_id:'s',agent_id:'a',state:'waiting'};
    await hub.read(item);
    assert.ok(hub.preview(item).startsWith(expected));
    hub.destroy();
  }
});
