import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {initializeTestEnvironment,assertFails,assertSucceeds} from '@firebase/rules-unit-testing';
import {doc,getDoc,setDoc} from 'firebase/firestore';
test('only the owner reads; clients cannot publish or edit migration markers',async()=>{
 const env=await initializeTestEnvironment({projectId:'demo-dewtime',firestore:{rules:readFileSync('../firestore.rules','utf8')}});
 try {
  await env.withSecurityRulesDisabled(async ctx=>setDoc(doc(ctx.firestore(),'users/alice/snapshots/v1'),{hash:'test'}));
  await assertSucceeds(getDoc(doc(env.authenticatedContext('alice').firestore(),'users/alice/snapshots/v1')));
  await assertFails(getDoc(doc(env.authenticatedContext('bob').firestore(),'users/alice/snapshots/v1')));
  await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(),'users/alice/snapshots/v1')));
  await assertFails(setDoc(doc(env.authenticatedContext('alice').firestore(),'users/alice/snapshots/v1'),{hash:'tamper'}));
  await assertFails(setDoc(doc(env.authenticatedContext('alice').firestore(),'migrationUsers/alice'),{verified:true}));
 } finally {await env.cleanup();}
});
