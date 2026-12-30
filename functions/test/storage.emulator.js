import {test} from 'node:test';
import assert from 'node:assert/strict';
import {initializeApp} from 'firebase-admin/app';
import {getFirestore} from 'firebase-admin/firestore';
import {writeSnapshot,readSnapshot,RevisionConflict} from '../src/storage.js';
import {emptySnapshot,digest} from '../src/snapshot.js';
initializeApp({projectId:'demo-dewtime'});
const db=getFirestore();
const uid='storage-test';
function snapshot(n){const s=emptySnapshot();s.aquariums=[{id:'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',user_id:uid,total_departures:n,bonus_feed_stock:0,created_at:1,updated_at:1}];return s;}
test('complete generations, idempotency, conflicts and failed staging preserve published data',async()=>{
 assert.equal((await writeSnapshot(db,uid,snapshot(1),0,'first')).revision,1);
 assert.equal((await writeSnapshot(db,uid,snapshot(1),0,'first')).revision,1);
 assert.equal((await readSnapshot(db,uid)).snapshot.aquariums[0].total_departures,1);
 const broken={doc:db.doc.bind(db),batch:()=>({set(){},async commit(){throw new Error('network failure');}})};
 await assert.rejects(writeSnapshot(broken,uid,snapshot(2),1,'failed'));
 assert.equal((await readSnapshot(db,uid)).revision,1);
 await writeSnapshot(db,uid,snapshot(3),1,'next');
 assert.equal((await writeSnapshot(db,uid,snapshot(1),0,'first')).revision,1);
 await assert.rejects(writeSnapshot(db,uid,snapshot(9),1,'stale'),RevisionConflict);
 const stale=db.doc(`users/${uid}/snapshots/stale-${digest(snapshot(9))}`);
 assert.equal((await stale.get()).exists,false);
 assert.equal((await stale.collection('rows').get()).empty,true);
 // A failed staging attempt must not resume writing rows after the head advances.
 await assert.rejects(writeSnapshot(db,uid,snapshot(2),1,'failed'),RevisionConflict);
 assert.equal((await db.collection(`users/${uid}/snapshots/failed-${digest(snapshot(2))}/rows`).get()).empty,true);
 assert.equal((await readSnapshot(db,uid)).snapshot.aquariums[0].total_departures,3);
 await assert.rejects(writeSnapshot(db,uid,snapshot(7),2,'first'));
 assert.equal((await readSnapshot(db,uid)).snapshot.aquariums[0].total_departures,3);
});
test('simultaneous writers publish one complete winner',async()=>{
 const results=await Promise.allSettled([writeSnapshot(db,uid,snapshot(10),2,'race-a'),writeSnapshot(db,uid,snapshot(20),2,'race-b')]);
 assert.equal(results.filter(r=>r.status==='fulfilled').length,1);
 assert.equal(results.filter(r=>r.status==='rejected'&&r.reason instanceof RevisionConflict).length,1);
 assert.equal((await readSnapshot(db,uid)).revision,3);
});
test('digest ignores map key order',()=>assert.equal(digest({a:1,b:2}),digest({b:2,a:1})));
