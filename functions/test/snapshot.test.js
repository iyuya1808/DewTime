import {test} from 'node:test';
import assert from 'node:assert/strict';
import {emptySnapshot,validateSnapshot,legacySnapshot,validatePurchase} from '../src/snapshot.js';
const uid='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const row={id:'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',user_id:uid,created_at:1,updated_at:1,total_departures:3,bonus_feed_stock:1};
test('snapshot preserves IDs and rewards',()=>{
 const s=emptySnapshot();s.aquariums=[row];assert.deepEqual(validateSnapshot(s,uid).aquariums,[row]);
});
test('rejects cross-account data',()=>{
 const s=emptySnapshot();s.aquariums=[row];assert.throws(()=>validateSnapshot(s,'different-owner'));
});
test('rejects missing collections, duplicate IDs and non-finite numbers',()=>{
 assert.throws(()=>validateSnapshot({},uid));const s=emptySnapshot();s.aquariums=[row,row];assert.throws(()=>validateSnapshot(s,uid));
 s.aquariums=[{...row,total_departures:-1}];assert.throws(()=>validateSnapshot(s,uid));
});
test('legacy import scopes rows and converts dates',()=>{
 const b={aquariums:[{...row,created_at:'2026-01-01T00:00:00Z',updated_at:'2026-01-01T00:00:00Z'}]};
 assert.equal(legacySnapshot(b,uid).aquariums[0].created_at,1767225600);assert.equal(legacySnapshot(b,'other').aquariums.length,0);
});
