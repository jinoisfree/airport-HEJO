import { instruction, listStatus, monitors } from '../../../dashboard/webapp/js/devhub.js';
import { refused } from '../../../dashboard/webapp/js/hubdetail.js';

const key = item => item.server_id + '/' + item.agent_id;
const results = {
  accepted:'접수됨', rejected:'거절됨', disconnected:'끊김 · 보내지 않음',
  unknown:'접수 불명 · 다시 보내면 중복될 수 있어요',
};

// Offline design model. Only a committed list response can change the rows and summary.
export function createOwnershipModel(deliver) {
  let latestPoll = 0, appliedPoll = 0, accessEpoch = 0, requestNumber = 0;
  let page, rows = [], selected;
  const drafts = new Map(), history = new Map(), pending = new Set(), blocked = new Set();
  const current = () => rows.find(item => key(item) === selected);
  const draft = () => current() ? drafts.get(selected) || '' : '';
  const canSend = () => !!instruction(current(), draft(), 'check') &&
    !pending.has(selected) && !blocked.has(selected);

  return {
    beginList() { return ++latestPoll; },
    applyList(generation, nextPage) {
      if (generation !== latestPoll || generation === appliedPoll) return;
      page = nextPage;
      appliedPoll = generation;
      rows = monitors(page, rows);
      blocked.clear();
      if (!current()) selected = undefined;
      if (page?.state === 'unauthorized' || page?.state === 'forbidden') {
        accessEpoch++;
        history.clear();
      }
    },
    select(id) { if (rows.some(item => key(item) === id)) selected = id; },
    edit(text) { if (current() && !pending.has(selected)) drafts.set(selected, text); },
    async send() {
      if (!canSend()) return;
      const target = selected, epoch = accessEpoch, generation = appliedPoll;
      const body = instruction(current(), draft(), String(++requestNumber));
      pending.add(target);
      let receipt;
      try {
        receipt = await deliver(body);
      } catch (error) {
        if (refused(error)) receipt = {state:'rejected'};
      } finally {
        pending.delete(target);
      }
      // Access changes invalidate receipt and draft effects. A refresh only invalidates the send lock.
      if (epoch !== accessEpoch) return;
      if (receipt?.state === 'accepted' && drafts.get(target) === body.text) drafts.delete(target);
      if (receipt?.state === 'disconnected' && generation === appliedPoll) blocked.add(target);
      const result = results[receipt?.state] || results.unknown;
      const prior = receipt?.prior_unknown ? ' · 앞서 보낸 같은 글도 전달됐을 수 있어요' : '';
      history.set(target, [...(history.get(target) || []), body.text + '\n' + result + prior].slice(-30));
    },
    view() {
      return {
        summary:listStatus(page)?.title || '개발 ' + rows.length + '편',
        rows:rows.map(item => ({ id:key(item), state:item.state })),
        selected:current() ? selected : undefined,
        draft:draft(),
        canSend:canSend(),
        log:current() ? (history.get(selected) || []).join('\n') : '',
      };
    },
  };
}
