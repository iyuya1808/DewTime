import {randomUUID} from 'node:crypto';
import {FieldValue} from 'firebase-admin/firestore';
import {HttpsError} from 'firebase-functions/v2/https';

export function verifyDeletionIdentity(auth,user,now=Math.floor(Date.now()/1000)) {
  const token=auth?.token;
  if(!auth?.uid || auth.uid!==user?.uid || user.disabled || !Number.isSafeInteger(token?.auth_time) ||
     token.auth_time>now+30 || token.auth_time<Date.parse(user.tokensValidAfterTime)/1000) {
    throw new HttpsError('unauthenticated','Sign in again');
  }
  const provider=token.firebase?.sign_in_provider;
  const linked=user.providerData.map(p=>p.providerId);
  if(!linked.length && !user.email && !user.phoneNumber && ['anonymous','custom'].includes(provider))return 'guest';
  if(now-token.auth_time>300 || !['apple.com','password'].includes(provider) || !linked.includes(provider)){
    throw new HttpsError('failed-precondition','Reauthenticate with a linked provider');
  }
  return provider;
}

export async function queueDeletion(db,uid,provider) {
  const ref=db.collection('accountDeletionRequests').doc(uid);
  return db.runTransaction(async tx=>{
    const previous=await tx.get(ref);
    if(previous.exists){
      if(previous.get('status')!=='pending')throw new HttpsError('failed-precondition','Deletion in progress');
      return {status:'pending',requestId:previous.get('requestId')};
    }
    const receipt={status:'pending',requestId:randomUUID()};
    tx.create(ref,{...receipt,provider,requestedAt:FieldValue.serverTimestamp()});
    return receipt;
  });
}

export async function requireActiveAccount(db,uid) {
  const job=await db.collection('accountDeletionRequests').doc(uid).get();
  if(job.exists && job.get('status')!=='pending')throw new HttpsError('permission-denied','Account unavailable');
  return uid;
}
