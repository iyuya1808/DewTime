import test from 'node:test';
import assert from 'node:assert/strict';
import {initializeApp} from 'firebase-admin/app';
import {getAuth} from 'firebase-admin/auth';
import {getFirestore,Timestamp} from 'firebase-admin/firestore';
import {processDueDeletions,requireActiveAccount} from '../src/deletion.js';

test('due requests are erased on both services; recent ones wait; failures stay retryable',async t=>{
  assert.ok(process.env.FIRESTORE_EMULATOR_HOST&&process.env.FIREBASE_AUTH_EMULATOR_HOST);
  const app=initializeApp({projectId:'demo-dewtime'},'auto-deletion');
  const db=getFirestore(app),auth=getAuth(app);
  t.after(()=>db.terminate());
  const old=Timestamp.fromMillis(Date.now()-2*60*60*1000);
  const ids={due:'aaaaaaaa-0000-4000-8000-000000000001',recent:'aaaaaaaa-0000-4000-8000-000000000002',
    failing:'aaaaaaaa-0000-4000-8000-000000000003',other:'aaaaaaaa-0000-4000-8000-000000000004'};
  for(const uid of Object.values(ids)){
    await auth.createUser({uid});
    await db.doc(`users/${uid}`).set({revision:1,generation:'g'});
    await db.doc(`users/${uid}/snapshots/g/rows/r`).set({collection:'aquariums',value:{id:'x'}});
    await db.doc(`users/${uid}/purchases/p`).set({value:{}});
    await db.doc(`migrationUsers/${uid}`).set({verified:true});
  }
  const request=(uid,requestedAt)=>db.doc(`accountDeletionRequests/${uid}`).set({status:'pending',requestId:'r-'+uid,provider:'guest',requestedAt});
  await request(ids.due,old);
  await request(ids.recent,Timestamp.now());
  await request(ids.failing,old);
  const erased=[];
  const legacy={eraseUser:async uid=>{if(uid===ids.failing)throw new Error('legacy down');erased.push(uid);},verifyErased:async()=>{}};
  const errors=[];
  const log={error:(m)=>errors.push(m),info:()=>{}};
  const result=await processDueDeletions(db,auth,legacy,log,async()=>{});
  assert.deepEqual(result,{processed:1,failed:1});
  assert.deepEqual(erased,[ids.due]);
  assert.equal(errors.length,1);
  // Erased account: nothing left but the receipt.
  assert.equal((await db.doc(`users/${ids.due}`).get()).exists,false);
  assert.equal((await db.doc(`users/${ids.due}`).listCollections()).length,0);
  assert.equal((await db.doc(`migrationUsers/${ids.due}`).get()).exists,false);
  await assert.rejects(auth.getUser(ids.due),{code:'auth/user-not-found'});
  const receipt=(await db.doc(`accountDeletionRequests/${ids.due}`).get()).data();
  assert.equal(receipt.status,'completed');
  assert.equal(receipt.requestId,'r-'+ids.due);
  assert.equal(receipt.provider,undefined);
  await assert.rejects(requireActiveAccount(db,ids.due),{code:'permission-denied'});
  // Recent request untouched; account still usable.
  assert.equal((await db.doc(`accountDeletionRequests/${ids.recent}`).get()).get('status'),'pending');
  assert.ok((await db.doc(`users/${ids.recent}`).get()).exists);
  // Failed request stays processing (writes blocked), never completed, and is retried next run.
  assert.equal((await db.doc(`accountDeletionRequests/${ids.failing}`).get()).get('status'),'processing');
  await assert.rejects(requireActiveAccount(db,ids.failing),{code:'permission-denied'});
  legacy.eraseUser=async uid=>{erased.push(uid);};
  assert.deepEqual(await processDueDeletions(db,auth,legacy,log,async()=>{}),{processed:1,failed:0});
  assert.equal((await db.doc(`accountDeletionRequests/${ids.failing}`).get()).get('status'),'completed');
  assert.equal((await db.doc(`accountDeletionRequests/${ids.failing}`).get()).get('attempts'),2);
  // Unrelated account is never touched.
  assert.ok((await db.doc(`users/${ids.other}`).get()).exists);
  await auth.getUser(ids.other);
  // An account created on Firebase (non-UUID id) is erased with the real legacy client making no calls.
  const {legacyAdmin}=await import('../src/legacy-admin.js');
  const native=(await auth.createUser({})).uid;
  await db.doc(`users/${native}`).set({revision:1});
  await request(native,old);
  const noNetwork=legacyAdmin('sb_secret_test',async()=>{throw new Error('network used');});
  assert.deepEqual(await processDueDeletions(db,auth,noNetwork,log,async()=>{}),{processed:1,failed:0});
  assert.equal((await db.doc(`accountDeletionRequests/${native}`).get()).get('status'),'completed');
  // Nothing due: no wait, no work.
  assert.deepEqual(await processDueDeletions(db,auth,legacy,log,async()=>{throw new Error('should not wait');}),{processed:0,failed:0});
});
