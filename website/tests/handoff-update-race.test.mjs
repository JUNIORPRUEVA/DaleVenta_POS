import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { test } from 'node:test';
import assert from 'node:assert/strict';

function startup({ waiting = true, timestamps = new Map() } = {}) {
  const html = readFileSync(new URL('../../apps/fulltech_app/web/index.html', import.meta.url), 'utf8').replace(/\r\n/g,'\n');
  const start = html.indexOf('    (function () {\n      var storageKeyPrefix');
  const end = html.indexOf('    })();', start) + '    })();'.length;
  assert.ok(start >= 0 && end > start);
  const events = new Map(), workerEvents = new Map(), serviceWorkerEvents = new Map(), timers = [];
  let activations = 0, cacheClears = 0, reloads = 0;
  const worker = { state: 'installing', addEventListener: (n, cb) => workerEvents.set(n, cb),
    postMessage: () => { activations++; } };
  const registration = { waiting: waiting ? worker : null, installing: waiting ? null : worker,
    addEventListener() {} };
  const element = () => ({classList: {add(){},remove(){}},addEventListener(){},style:{},setAttribute(){}});
  const sandbox = {
    document: {getElementById: () => element(),addEventListener(){}},
    window: {
      location:{pathname:'/home',hash:'',search:'?handoff=single-use-fixture',reload(){reloads++;}},
      localStorage:{getItem:key=>timestamps.get(key) ?? null,
        setItem:(key,value)=>timestamps.set(key,value),removeItem:key=>timestamps.delete(key)},
      caches:{keys:async()=>{cacheClears++;return[];}},
      matchMedia:()=>({matches:false,addEventListener(){}}),
      navigator:{userAgent:'test',serviceWorker:{controller:{},ready:Promise.resolve(registration),
        addEventListener:(name,callback)=>serviceWorkerEvents.set(name,callback)}},
      addEventListener:(n,cb)=>events.set(n,cb),setTimeout:cb=>{timers.push(cb);},
    },
  };
  vm.runInNewContext(html.slice(start,end),sandbox);
  return {events,workerEvents,serviceWorkerEvents,worker,registration,timers,
    counts:()=>({activations,cacheClears,reloads})};
}

test('controller activation and fallback reload only once without clearing caches', async () => {
  const app = startup();
  await new Promise(resolve=>setImmediate(resolve));
  app.events.get('flutter-first-frame')();
  await new Promise(resolve=>setImmediate(resolve));
  app.serviceWorkerEvents.get('controllerchange')();
  for (const timer of app.timers) timer();
  assert.deepEqual(app.counts(),{activations:1,cacheClears:0,reloads:1});
});

test('a still-waiting worker after reload does not cause another automatic reload', async () => {
  const timestamps = new Map();
  const first = startup({timestamps});
  await new Promise(resolve=>setImmediate(resolve));
  first.events.get('flutter-first-frame')();
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(first.counts().activations,1);
  const second = startup({timestamps});
  await new Promise(resolve=>setImmediate(resolve));
  second.events.get('flutter-first-frame')();
  await new Promise(resolve=>setImmediate(resolve));
  assert.deepEqual(second.counts(),{activations:0,cacheClears:0,reloads:0});
});

for (const waiting of [true,false]) {
  test(`an ${waiting?'already waiting':'installing'} update cannot interrupt the single-use handoff`, async () => {
    const app = startup({waiting});
    await new Promise(resolve=>setImmediate(resolve));
    if (!waiting) {
      app.worker.state='installed';app.registration.waiting=app.worker;
      app.workerEvents.get('statechange')();
    }
    await new Promise(resolve=>setImmediate(resolve));
    assert.deepEqual(app.counts(),{activations:0,cacheClears:0,reloads:0});
    app.events.get('flutter-first-frame')();
    await new Promise(resolve=>setImmediate(resolve));
    assert.equal(app.counts().activations,1);
    app.events.get('flutter-first-frame')();
    assert.equal(app.counts().activations,1);
  });
}
