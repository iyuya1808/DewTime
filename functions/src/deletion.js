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

const notFound=error=>{if(error?.code!=='auth/user-not-found')throw error;};
// Requests wait this long so the app can revoke Sign in with Apple while the Firebase user still exists.
export const deletionGraceMs=60*60*1000;
// Longer than any callable timeout, so writes admitted before 'processing' have finished.
export const inFlightDrainMs=130*1000;

/** Marks due requests as processing. Returns the UIDs that this run owns. */
export async function claimDueDeletions(db,now=Date.now()){
  const claimed=[];
  // Read both lists before claiming, so a request claimed here is not seen again as 'processing'.
  const lists=await Promise.all(['pending','processing'].map(status=>
    db.collection('accountDeletionRequests').where('status','==',status).limit(50).get()));
  for(const [index,due] of lists.entries()){
    const status=index===0?'pending':'processing';
    for(const job of due.docs){
      if(claimed.includes(job.id))continue;
      const requestedAt=job.get('requestedAt')?.toMillis?.()??0;
      if(status==='pending'&&now-requestedAt<deletionGraceMs)continue;
      const owned=await db.runTransaction(async tx=>{
        const current=await tx.get(job.ref);
        if(!current.exists||!['pending','processing'].includes(current.get('status')))return false;
        tx.update(job.ref,{status:'processing',attempts:FieldValue.increment(1),processingAt:FieldValue.serverTimestamp()});
        return true;
      });
      if(owned)claimed.push(job.id);
    }
  }
  return claimed;
}

/** Erases one account on both services. Only marks completed after verifying nothing remains. */
export async function eraseAccount(db,auth,legacy,uid){
  await auth.revokeRefreshTokens(uid).catch(notFound);
  const user=db.doc(`users/${uid}`);
  await db.recursiveDelete(user);
  await db.doc(`migrationUsers/${uid}`).delete();
  await legacy.eraseUser(uid);
  await auth.deleteUser(uid).catch(notFound);
  await db.recursiveDelete(user);
  if((await user.get()).exists||(await user.listCollections()).length)throw new Error('Firestore data remains');
  await auth.getUser(uid).then(()=>{throw new Error('Firebase user remains');},notFound);
  await legacy.verifyErased(uid);
  // Keep only the receipt and status so the app can confirm completion and re-imports stay excluded.
  await db.doc(`accountDeletionRequests/${uid}`).update({status:'completed',completedAt:FieldValue.serverTimestamp(),
    provider:FieldValue.delete(),processingAt:FieldValue.delete()});
}

export async function processDueDeletions(db,auth,legacy,log,wait=ms=>new Promise(r=>setTimeout(r,ms))){
  const uids=await claimDueDeletions(db);
  if(!uids.length)return {processed:0,failed:0};
  await wait(inFlightDrainMs);
  let failed=0;
  for(const uid of uids){
    try{await eraseAccount(db,auth,legacy,uid);}
    catch(error){failed++;log.error('Account deletion failed; it will be retried on the next run',{reason:error.message});}
  }
  log.info('Account deletion run finished',{processed:uids.length-failed,failed});
  return {processed:uids.length-failed,failed};
}
