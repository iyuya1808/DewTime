import {test} from 'node:test';
import assert from 'node:assert/strict';
import {verifyLegacySession} from '../src/legacy-session.js';
const uid='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const response=(body,ok=true)=>({ok,json:async()=>body});
const imported=async()=>({verified:true,legacyWatermark:4});
test('expired or fabricated tokens do not authorize migration',async()=>{
 let lookupCalled=false;
 await assert.rejects(verifyLegacySession('forged',async()=>{lookupCalled=true;},async()=>response({},false)),e=>e.code==='unauthenticated');
 assert.equal(lookupCalled,false);
});
test('UID comes only from verified legacy Auth response',async()=>{
 const seen=[];
 const user=await verifyLegacySession('valid-token',async id=>{assert.equal(id,uid);return imported();},async(url,options)=>{
  seen.push(url);assert.equal(options.headers.Authorization,'Bearer valid-token');
  return response(url.includes('/auth/')?{id:uid}:[{id:4}]);
 });
 assert.equal(user.id,uid);assert.ok(seen[1].includes(`user_id=eq.${uid}`));
});
test('unverified imports are rejected',async()=>{
 await assert.rejects(verifyLegacySession('valid',async()=>null,async()=>response({id:uid})),e=>e.code==='failed-precondition');
});
test('old client writes after import require reconciliation',async()=>{
 await assert.rejects(verifyLegacySession('valid',imported,async url=>response(url.includes('/auth/')?{id:uid}:[{id:5}])),e=>e.code==='failed-precondition');
});
