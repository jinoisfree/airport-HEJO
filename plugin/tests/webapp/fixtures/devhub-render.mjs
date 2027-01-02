import assert from 'node:assert/strict';
import { mountDevHub } from '../../../dashboard/webapp/js/devhub.js';

// 실제 개발실과 상세 렌더러에 DOM·그림판·서버만 대역으로 붙인다.
class TextNode {
  constructor(text) { this.textContent = text; }
  remove() { this.parentNode?.detach(this); }
  before(node) { this.parentNode.insertBefore(node, this); }
}
class Element extends TextNode {
  constructor(tag) {
    super('');
    Object.assign(this, { tag, childNodes:[], dataset:{}, attributes:{}, className:'',
      disabled:false, hidden:false, value:'', listeners:new Map() });
    const names = () => this.className.split(' ').filter(Boolean);
    this.classList = {
      contains: (name) => names().includes(name),
      toggle: (name,on) => { this.className = [...names().filter(x => x !== name), ...(on ? [name] : [])].join(' '); },
      add: (name) => this.classList.toggle(name,true),
      remove: (...names) => names.forEach(name => this.classList.toggle(name,false)),
    };
  }
  get ownerDocument() { return document; }
  get parentElement() { return this.parentNode; }
  get isConnected() { return this === document.body || !!this.parentNode?.isConnected; }
  contains(node) {
    for (let child = node; child; child = child.parentNode) if (child === this) return true;
    return false;
  }
  get children() { return this.childNodes.filter(node => node instanceof Element); }
  get lastChild() { return this.childNodes.at(-1); }
  get textContent() { return this.childNodes?.map(node => node.textContent).join('') || ''; }
  set textContent(text) { if (this.childNodes) this.replaceChildren(...(text ? [text] : [])); }
  detach(node) { this.childNodes.splice(this.childNodes.indexOf(node),1); node.parentNode = null; }
  insertBefore(node, next) {
    if (!(node instanceof TextNode)) node = new TextNode(String(node));
    node.remove();
    this.childNodes.splice(next == null ? this.childNodes.length : this.childNodes.indexOf(next),0,node);
    node.parentNode = this;
  }
  append(...nodes) { nodes.forEach(node => this.insertBefore(node,null)); }
  replaceChildren(...nodes) { for (const child of [...this.childNodes]) child.remove(); this.append(...nodes); }
  matches(selector) {
    if (selector.startsWith('.')) return this.classList.contains(selector.slice(1));
    if (selector.startsWith('#')) return this.attributes.id === selector.slice(1);
    return this.tag === selector;
  }
  querySelectorAll(selector) {
    return this.children.flatMap(node => [...(node.matches(selector) ? [node] : []), ...node.querySelectorAll(selector)]);
  }
  querySelector(selector) { return this.querySelectorAll(selector)[0] ?? null; }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  addEventListener(name, fn) { this.listeners.set(name,fn); }
  removeEventListener(name) { this.listeners.delete(name); }
  click() { if (!this.disabled) return this.listeners.get('click')?.({target:this}); }
  getClientRects() { return this.isConnected ? [{}] : []; }
  getContext() { return {}; }
}
export const settle = () => new Promise(resolve => setImmediate(resolve));
export const connected = (items, extra) => ({state:'connected',items,...extra});
export const items = Array.from({length:5}, (_,i) => ({
  server_id:'demo',agent_id:String(i),name:'예전 개발 ' + i,
  state:i === 0 ? 'waiting' : 'running',permissions:i === 0 ? 1 : 0,questions:0,updated_at:'2027-01-02T01:00:00Z',
}));
export function setup(t, initial) {
  let response = initial, detailResponse, topic, sync;
  const deliveries = [];
  const calls = [];
  const document = new Element('document');
  document.body = new Element('body');
  document.createElement = tag => new Element(tag);
  document.createTextNode = text => new TextNode(text);
  document.getElementById = () => ({content:{querySelector:() => ({})}});
  document.importNode = () => new Element('svg');
  const room = new Element('div'), card = new Element('div'), header = new Element('div');
  card.setAttribute('id','card');
  header.setAttribute('id','header');
  room.append(card,header);
  document.body.append(room);
  const observers = class { observe() {} unobserve() {} disconnect() {} };
  Object.assign(globalThis,{document,Node:TextNode,ResizeObserver:observers,IntersectionObserver:observers,
    requestAnimationFrame:() => 1,cancelAnimationFrame() {},
    matchMedia:() => ({matches:true,addEventListener() {},removeEventListener() {}})});
  t.mock.method(globalThis,'fetch',async () => ({ok:false,status:404}));
  const state = {phase:'ready',head:{state:'ready',projectId:'head'},projectId:'head',topicId:'topic',stream:'live',
    projects:[{id:'head',members:[{profile:'lead',display_name:'팀장 이름'}]}],
    pending:[],chat:{items:[]},secure:{items:[]},drafts:{},epoch:1};
  const api = {async devHub(body) {
    calls.push(body);
    if (body.command === 'hub_list') {
      if (typeof response === 'number') throw {status:response};
      return response;
    }
    if (body.command === 'hub_message') return new Promise((resolve,reject) => { deliveries.push({resolve,reject}); });
    assert.equal(body.command,'hub_detail');
    if (typeof detailResponse === 'function') return detailResponse(body);
    if (detailResponse) return detailResponse;
    return {state:'connected',timeline:[{kind:'assistant_message',text:'예전 상세 본문'}],questions:[
      {id:'one',fingerprint:'q',kind:'tool',title:'예전 승인 카드',detail:'읽기',questions:[],actions:[{id:'allow',label:'허용',behavior:'allow'}]},
    ]};
  }};
  let id = 0;
  const mounted = mountDevHub(room,{
    store:{get:() => state,subscribe(fn) { sync = fn; return () => {}; }},
    api, newId:() => ['one','two'][id++] || String(id),
    session:{topicOf:() => topic},
  });
  t.after(mounted.destroy);
  mounted.open();
  return {room,calls,open:mounted.open,
    async list(next) { response = next; await document.listeners.get('visibilitychange')(); await settle(); },
    resolveMessage: (receipt, index = 0) => deliveries.splice(index,1)[0].resolve(receipt),
    rejectMessage: (status) => deliveries.shift().reject({status}),
    selectTopic(next, stream = 'live') { topic = next; state.topicId = next.id; state.stream = stream; sync(); },
    setExpired(expired) { state.expired = expired; sync(); },
    detail: (value) => { detailResponse = value; },
    rows: () => room.querySelector('.hub-wall').children, log: () => room.querySelector('.hub-log'),
    summary: () => room.querySelector('.hub-summary').textContent,
  };
}
