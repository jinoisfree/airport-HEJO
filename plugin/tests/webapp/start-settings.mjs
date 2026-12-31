// Python 시험이 이 요청을 그대로 격리한 플러그인에 전달한다.
import { createApi } from '../../dashboard/webapp/js/api.js';
import { createSettings } from '../../dashboard/webapp/js/settings.js';
import { createStarts } from '../../dashboard/webapp/js/newtopic.js';
import { createStore } from '../../dashboard/webapp/js/store.js';

const id = process.argv[2];
const project = { id, lead_profile: 'mira', members: [{ profile: 'mira' }, { profile: 'atlas' }] };
const store = createStore();
store.update(s => ({ ...s, phase: 'ready', projects: [project] }));
const session = {
  onForget() {},
  onEvent() {},
  setDraft(key, draft) {
    store.update(s => ({ ...s, drafts: { ...s.drafts, [key]: draft } }));
  },
  async request(call) { await call(); return { stale: true }; },
};
const api = createApi({ base: '', async fetch(path, { method, body }) {
  process.stdout.write(JSON.stringify({ path, method, body: JSON.parse(body) }));
  return Response.json({}, { status: 201 });
} });
session.setDraft('new:' + id, { text: '첫 글', to: [] });
const settings = createSettings({ store, session, api, ui: { confirm: async () => true } });
await settings.saveStart(id, 'atlas', { permission: 'Plan' });
await settings.saveStart(id, 'mira', { model: { provider: 'example-provider', id: 'model-example-2' } });
await settings.saveStart(id, 'mira', { reasoning: 'High' });
await settings.saveStart(id, 'mira', { permission: 'Bypass' });
await createStarts({ store, session, api, attach: { inline: async () => [] },
  newId: () => 'first', now: Date.now }).start(id);
