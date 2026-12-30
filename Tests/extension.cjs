const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const path = require('node:path');
const source = path.resolve(__dirname, '../ChromeWindows');
const files = name => fs.readFileSync(path.join(source,name),'utf8');
const manifest = JSON.parse(files('manifest.json'));
const extID = crypto.createHash('sha256').update(Buffer.from(manifest.key,'base64')).digest('hex').slice(0,32)
  .replace(/[a-f0-9]/g,h=>'abcdefghijklmnop'[parseInt(h,16)]);
assert.equal(extID,'cbobljieaieffnaooaklddklppaaaemd');
assert.equal(manifest.incognito,'not_allowed');
assert.deepEqual(manifest.permissions,['nativeMessaging','scripting']);
assert.deepEqual(manifest.host_permissions,['http://*/*','https://*/*']);
const evt=()=>{
  const handlers=new Set();
  return {addListener: cb=>handlers.add(cb),emit:(...args)=>{for(const h of [...handlers]) h(...args)}};
};
const on = names => Object.fromEntries(names.split(' ').map(name=>[name,evt()]));
function pair() {
  const a=on('onMessage onDisconnect'),b=on('onMessage onDisconnect');
  let alive=true;
  a.postMessage = v=>{assert(alive); b.onMessage.emit(v)};
  b.postMessage = v=>{assert(alive); a.onMessage.emit(v)};
  a.disconnect = b.disconnect = ()=>{if(alive){alive=false;a.onDisconnect.emit();b.onDisconnect.emit()}};
  return [a,b];
}
let list=[
  {type:'normal',id:10,tabs:[{id:37,title:'secret',url:'https://invalid.example',audible:true}, {id:38}]},
  {type:'normal',id:4,tabs:[{id:26,mutedInfo:{muted:true},audible:true}]},
  {type:'normal',id:12, incognito:true,tabs:[{id:80,audible:true}]},
  {type:'popup',id:1,tabs:[{id:80,audible:true}]}
];
let native;
const reports=[], injections=[];
const chrome = {
  runtime: {
    id:extID,
    ...on('onConnect onStartup onInstalled'),
    connectNative(name){
      assert.equal(name,'local.shengbu.mixer');
      const [worker,host]=pair();native=host;
      native.onMessage.addListener(r=>reports.push(JSON.parse(JSON.stringify(r))));
      return worker;
    }
  },
  scripting:{executeScript:async cmd=>injections.push(cmd.target.tabId)},
  windows:{...on('onFocusChanged onCreated onRemoved'),getAll:async()=>list,getLastFocused:async()=>({id:10})},
  tabs:on('onCreated onRemoved onAttached onDetached onReplaced onUpdated')
};
let serial=0;
const timers = new Map();
const register=(fn,delay,persistent)=>{const id=++serial;timers.set(id,{fn,delay,persistent});return id};
const clock = {
  setTimeout:(f,ms)=>register(f,ms,false),setInterval:(f,ms)=>register(f,ms,true),
  clearInterval:id=>timers.delete(id),clearTimeout:id=>timers.delete(id)
};
const flush=async delay=>{
  for (const [id,t] of [...timers]) if (t.delay===delay) {
    if (!t.persistent) timers.delete(id);
    t.fn();
  }
  await new Promise(resolve=>setImmediate(resolve));
};
vm.runInNewContext(files('worker.js'),{chrome,...clock});
class Media {
  nodeType=1; isConnected=true; muted=false;
  constructor(volume){this.volume=volume}
  querySelectorAll(){return []}
}
function makeFrame(tabId,frameId,initial,protocol='https:') {
  const docs=initial.map(level=>new Media(level));
  const events={}, nav={};
  let observed;
  const runtime={id:extID,connect({name}){
    const [a,b]=pair();
    a.name=name;
    a.sender={id:extID,tab:{id:tabId},frameId};
    // Worker receives Chrome ports asynchronously.
    queueMicrotask(()=>chrome.runtime.onConnect.emit(a));
    return b;
  }};
  const context=vm.createContext({
    ...clock,chrome:{runtime},location:{protocol},performance,
    HTMLMediaElement:Media,
    MutationObserver:class {
      constructor(callback){this.callback=callback}
      observe(){observed=this.callback}
      disconnect(){observed=undefined}
    },
    document:{
      querySelectorAll:()=>docs,
      addEventListener:(k,fn)=>events[k]=fn,removeEventListener:k=>delete events[k]
    },
    window:{addEventListener:(k,fn)=>nav[k]=fn}
  });
  vm.runInContext(files('media.js'),context);
  vm.runInContext(files('media.js'),context);
  return {docs,runtime,events,nav,
    add(value){let el=new Media(value);docs.push(el);observed?.([{removedNodes:[],addedNodes:[el]}]);return el},
    remove(el){el.isConnected=false;docs.splice(docs.indexOf(el),1);observed?.([{removedNodes:[el],addedNodes:[]}])}
  };
}
(async()=>{
  const main=makeFrame(37,0,[0.8,1]),child=makeFrame(37,2,[0.5]),other=makeFrame(26,0,[1]);
  const file=makeFrame(37,3,[0.6],'file:');
  await flush(0);
  assert.deepEqual(reports[0],{windows:[
    {id:4,playing:false,active:false,tabs:1},
    {id:10,playing:true,active:true,tabs:2}
  ]});
  native.postMessage({volumes:{10:50}});
  assert.deepEqual(injections,[38]);
  const [first,second]=main.docs;
  assert.equal(first.volume,.4);assert.equal(second.volume,.5);
  assert.equal(child.docs[0].volume,.25);
  assert.equal(other.docs[0].volume,1);
  assert.equal(file.docs[0].volume,.6);
  first.muted=true;
  main.events.volumechange({target:first});
  assert.equal(first.volume,.4);
  first.volume=.6;main.events.volumechange({target:first});
  assert.equal(first.volume,.3);
  const newVideo=main.add(.9);assert.equal(newVideo.volume,.45);
  main.remove(newVideo);assert.equal(newVideo.volume,.9);
  native.postMessage({volumes:{10:0,4:20}});
  assert.equal(first.volume,0);assert.equal(first.muted,true);assert.equal(other.docs[0].volume,.2);
  native.postMessage({volumes:{10:100,4:25}});
  assert.equal(first.volume,.6);assert.equal(second.volume,1);assert.equal(other.docs[0].volume,.25);
  native.postMessage({volumes:{10:50,4:25}});
  chrome.windows.onFocusChanged.emit(-1);
  await flush(40);assert.equal(reports.at(-1).windows[1].active,true);
  chrome.windows.onFocusChanged.emit(4);
  await flush(40);assert.equal(reports.at(-1).windows[0].active,true);
  list[1].tabs.push(list[0].tabs.shift());
  chrome.tabs.onAttached.emit(37,{newWindowId:4});
  await flush(40);
  assert.equal(first.volume,.15);assert.equal(child.docs[0].volume,.125);
  assert.equal(reports.at(-1).windows[0].tabs,2);
  assert.equal(reports.at(-1).windows[0].playing,true);
  const lateFrame=makeFrame(37,5,[1]);await flush(0);assert.equal(lateFrame.docs[0].volume,.25);
  main.nav.pagehide();
  assert.equal(first.volume,.6);
  main.nav.pageshow();await flush(0);assert.equal(first.volume,.15);
  const prev=reports.length;
  await flush(3000);assert.equal(reports.length,prev+1);
  native.disconnect();
  assert.equal(first.volume,.6);assert.equal(second.volume,1);assert.equal(other.docs[0].volume,1);
  for(const delay of [1000,2000,4000,8000,16000,20000,20000]){
    const old=native;
    await flush(delay);
    assert.notEqual(old,native);
    if(delay!==20000 || reports.length<prev+8)native.disconnect();
  }
  native.postMessage({volumes:{4:65}});
  assert.equal(first.volume,.6*.65);
  main.runtime.id=undefined;
  await flush(2000);
  assert.equal(first.volume,.6);
  native.postMessage({volumes:{}});
  assert.equal(other.docs[0].volume,1);
  console.log('PASS',extID,'mock native messaging, privacy filtering, ordering, focus retention, moving tabs, new frames, scaling and restoration, heartbeat, backoff');
})().catch(err=>{console.error(err);process.exitCode=1});
