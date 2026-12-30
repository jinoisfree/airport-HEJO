import assert from 'node:assert/strict';
import { test } from 'node:test';
import { monitors, instruction } from '../../dashboard/webapp/js/devhub.js';

test('답 대기 우선, 연결 실패 때 이전 목록을 끊김으로 표시', () => {
  const items = [{state:'running'}, {state:'waiting'}];
  const sorted = monitors({state:'connected', items}, []);
  assert.equal(sorted[0].state, 'waiting');
  assert.deepEqual(monitors(null, sorted).map(x => x.state), ['disconnected','disconnected']);
  assert.equal(items[0].state, 'running');
});

test('일반 글은 고른 서버와 개발에만 전송', () => {
  const item = {server_id:'one', agent_id:'two', state:'waiting'};
  assert.deepEqual(instruction(item,'허락','id'), {
    command:'hub_message', request_id:'id', server_id:'one', agent_id:'two', text:'허락',
  });
  assert.equal(instruction({...item, state:'disconnected'},'글','id'), null);
});
