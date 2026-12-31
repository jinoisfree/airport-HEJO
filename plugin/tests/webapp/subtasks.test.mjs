import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { initialState } from '../../dashboard/webapp/js/contract.js';
import { applyEvent } from '../../dashboard/webapp/js/store.js';

test('0.8.20 웹은 하위 작업 유무와 관계없이 주제 갱신을 처리한다', () => {
  const file = new URL('../../../docs/api-examples/plugin/event-topic-updated-dev.json', import.meta.url);
  const { event: type, data, owner_topic_fields: fields } = JSON.parse(readFileSync(file, 'utf8'));
  const old = data.topic;
  assert.ok(fields.subtasks.items[0].instructed_at);
  let state = { ...initialState(), projectId: old.project_id };
  for (const topic of [old, { ...old, ...fields }, old]) {
    state = applyEvent(state, { type, data: { ...data, topic } });
    assert.deepEqual(state.topics.items.map((row) => row.id), [old.id]);
    assert.equal(state.topics.items[0].status, old.status);
  }
});
