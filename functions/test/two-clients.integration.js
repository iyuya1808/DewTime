import test from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {initializeApp,deleteApp} from 'firebase/app';
import {getAuth,connectAuthEmulator,createUserWithEmailAndPassword,signInWithEmailAndPassword} from 'firebase/auth';
import {getFunctions,connectFunctionsEmulator,httpsCallable} from 'firebase/functions';
import {emptySnapshot} from '../src/snapshot.js';

test('two independent sign-ins cannot overwrite a concurrent edit',async t=>{
  const device=()=>{
    const app=initializeApp({projectId:'demo-dewtime',apiKey:'demo-only'},randomUUID());
    t.after(()=>deleteApp(app));
    const auth=getAuth(app);
    connectAuthEmulator(auth,'http://127.0.0.1:9099',{disableWarnings:true});
    const fn=getFunctions(app,'asia-northeast1');
    connectFunctionsEmulator(fn,'127.0.0.1',5001);
    return {auth,load:async()=> (await httpsCallable(fn,'loadCloudSnapshot')({})).data,
      save:async data=>(await httpsCallable(fn,'saveCloudSnapshot')(data)).data};
  };
  const a=device(), b=device(), email=randomUUID()+'@example.test', password=randomUUID();
  const {user}=await createUserWithEmailAndPassword(a.auth,email,password);
  assert.equal((await signInWithEmailAndPassword(b.auth,email,password)).user.uid,user.uid);
  const row={id:randomUUID(),user_id:user.uid,total_departures:0,bonus_feed_stock:0,created_at:1,updated_at:1};
  const edit=(expectedRevision,n)=>({expectedRevision,requestId:randomUUID(),
    snapshot:{...emptySnapshot(),aquariums:[{...row,total_departures:n}]}});
  const [x,y]=await Promise.all([a.load(),b.load()]);
  assert.equal(x.revision,0);
  assert.deepEqual(x,y);
  const changes=[edit(x.revision,1),edit(y.revision,2)];
  const results=await Promise.allSettled([a.save(changes[0]),b.save(changes[1])]);
  const winner=results.findIndex(r=>r.status==='fulfilled');
  assert.notEqual(winner,-1);
  assert.equal(results[1-winner].reason.code,'functions/aborted');
  assert.equal((await b.save(changes[winner])).revision,1);
  const latest=await a.load();
  assert.deepEqual(latest.snapshot,changes[winner].snapshot);
  await b.save(edit(latest.revision,3));
  assert.deepEqual(await a.load(),await b.load());
  assert.equal((await a.load()).revision,2);
});
