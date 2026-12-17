import test from 'node:test';
import assert from 'node:assert/strict';
import {verifyDeletionIdentity} from '../src/deletion.js';
const check=(provider,age,linked=[],overrides={})=>verifyDeletionIdentity(
  {uid:'a',token:{auth_time:1000-age,firebase:{sign_in_provider:provider}}},
  {uid:'a',providerData:linked.map(providerId=>({providerId})),...overrides},1000);
test('only active unlinked guests skip reauthentication',()=>{
  for(const provider of ['custom','anonymous']){
    assert.equal(check(provider,900),'guest');
    assert.throws(()=>check(provider,1,['apple.com']));
    assert.throws(()=>check(provider,1,[],{email:'a@example.test'}));
    assert.throws(()=>check(provider,1,[],{uid:'b'}));
    assert.throws(()=>check(provider,1,[],{disabled:true}));
    assert.throws(()=>check(provider,50,[],{tokensValidAfterTime:new Date(970000).toUTCString()}));
  }
});
test('recent authentication must match a linked provider',()=>{
  for(const provider of ['apple.com','password']){
    assert.equal(check(provider,300,[provider]),provider);
    assert.throws(()=>check(provider,301,[provider]));
    assert.throws(()=>check(provider,1,['other']));
  }
});
