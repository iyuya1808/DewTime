import test from 'node:test';
import assert from 'node:assert/strict';
import {legacyAdmin} from '../src/legacy-admin.js';
const uid='11111111-2222-4333-8444-555555555555';
const zeros={auth_users:0,active_fishes:0,legacy_write_events:0};
function fake(respond){
  const calls=[];
  const fetcher=async(url,init)=>{calls.push({url,method:init.method??'GET',headers:init.headers,body:init.body});
    const r=respond(url,init.method??'GET');return {ok:r.status<300,status:r.status,json:async()=>r.body};};
  return {calls,fetcher};
}
test('erases through the auth admin API then the SQL function, tolerating a missing user',async()=>{
  const {calls,fetcher}=fake(url=>url.includes('/auth/')?{status:404}:{status:200,body:zeros});
  await legacyAdmin('sb_secret_x',fetcher).eraseUser(uid);
  assert.deepEqual(calls.map(c=>c.method),['DELETE','POST']);
  assert.match(calls[1].url,/rpc\/erase_legacy_user$/);
  assert.deepEqual(JSON.parse(calls[1].body),{target:uid});
  assert.equal(calls[0].headers.Authorization,undefined);
});
test('uses a bearer token for JWT keys and rejects bad ids and failures',async()=>{
  const {calls,fetcher}=fake(()=>({status:500}));
  const admin=legacyAdmin('eyJ.jwt.key',fetcher);
  await admin.eraseUser('FirebaseNativeUid0123456789ab');
  await admin.verifyErased('FirebaseNativeUid0123456789ab');
  assert.equal(calls.length,0,'accounts created on Firebase never touch Supabase');
  await assert.rejects(admin.eraseUser(uid),/500/);
  assert.equal(calls[0].headers.Authorization,'Bearer eyJ.jwt.key');
  assert.throws(()=>legacyAdmin(''),/missing/);
});
test('verification fails unless every count is zero',async()=>{
  await assert.rejects(legacyAdmin('k',fake(()=>({status:200,body:{...zeros,aquariums:1}})).fetcher).verifyErased(uid),/aquariums/);
  await assert.rejects(legacyAdmin('k',fake(()=>({status:200,body:{}})).fetcher).verifyErased(uid),/remains/);
  await assert.rejects(legacyAdmin('k',fake(()=>({status:403})).fetcher).verifyErased(uid),/403/);
  await legacyAdmin('k',fake(()=>({status:200,body:zeros})).fetcher).verifyErased(uid);
});
