import {verifyDeletionIdentity,queueDeletion,requireActiveAccount,processDueDeletions} from './deletion.js';
import {legacyAdmin} from './legacy-admin.js';
import {defineSecret} from 'firebase-functions/params';
import * as logger from 'firebase-functions/logger';
import {initializeApp} from 'firebase-admin/app';
import {getAuth} from 'firebase-admin/auth';
import {getFirestore} from 'firebase-admin/firestore';
import {onCall,HttpsError} from 'firebase-functions/v2/https';
import {onSchedule} from 'firebase-functions/v2/scheduler';
import {validateSnapshot,validatePurchase,digest} from './snapshot.js';
import {readSnapshot,writeSnapshot,RevisionConflict} from './storage.js';
import {verifyLegacySession,LegacySessionError} from './legacy-session.js';
initializeApp();
const db = getFirestore();
const options = {region:'asia-northeast1',maxInstances:1,minInstances:0,memory:'256MiB',timeoutSeconds:120,
  serviceAccount:'dewtime-runtime@dewtime-technophere.iam.gserviceaccount.com'};
function uidOf(request) {
  if (!request.auth?.uid) throw new HttpsError('unauthenticated','Sign in first');
  return requireActiveAccount(db,request.auth.uid);
}
function validation(action) {
  try { return action(); } catch { throw new HttpsError('invalid-argument','Invalid data'); }
}
export const requestAccountDeletion = onCall(options,async request=>{
  const uid=await uidOf(request);
  if(request.data!=null && (typeof request.data!=='object' || Array.isArray(request.data) || Object.keys(request.data).length)){
    throw new HttpsError('invalid-argument','No parameters allowed');
  }
  const user=await getAuth().getUser(uid);
  const provider=verifyDeletionIdentity(request.auth,user);
  return queueDeletion(db,uid,provider);
});
const legacyAdminKey=defineSecret('LEGACY_SUPABASE_ADMIN_KEY');
// Daily: erase accounts whose deletion was requested at least an hour ago. Failures are logged as errors and retried.
export const processAccountDeletions = onSchedule({...options,schedule:'every day 04:00',timeZone:'Asia/Tokyo',
  timeoutSeconds:540,secrets:[legacyAdminKey],retryCount:0},async()=>{
  await processDueDeletions(db,getAuth(),legacyAdmin(legacyAdminKey.value()),logger);
});
// A high-entropy receipt remains usable after Firebase Authentication has been erased.
export const getAccountDeletionStatus = onCall(options,async request=>{
  const id=request.data?.requestId;
  if(typeof id!=='string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(id)){
    throw new HttpsError('invalid-argument','Invalid receipt');
  }
  const jobs=await db.collection('accountDeletionRequests').where('requestId','==',id).limit(1).get();
  if(jobs.empty)throw new HttpsError('not-found','Receipt not found');
  return {status:jobs.docs[0].get('status')==='completed'?'completed':'pending'};
});
export const loadCloudSnapshot = onCall(options, async request => readSnapshot(db,await uidOf(request)));
export const saveCloudSnapshot = onCall(options, async request => {
  const uid = await uidOf(request);
  const {expectedRevision,requestId} = request.data ?? {};
  if (!Number.isSafeInteger(expectedRevision) || expectedRevision < 0 || typeof requestId !== 'string' || !/^[a-zA-Z0-9-]{1,128}$/.test(requestId ?? '')) {
    throw new HttpsError('invalid-argument','Invalid commit');
  }
  const snapshot = validation(() => validateSnapshot(request.data.snapshot,uid));
  try { return await writeSnapshot(db,uid,snapshot,expectedRevision,requestId); }
  catch(error) {
    if (error instanceof RevisionConflict) throw new HttpsError('aborted','Data changed on another device. Local changes are preserved.');
    throw new HttpsError('internal','Commit failed. Retry safely.');
  }
});
export const loadCloudPurchases = onCall(options, async request => {
  const rows = await db.collection(`users/${await uidOf(request)}/purchases`).get();
  return {purchases:rows.docs.map(doc => doc.data().value)};
});
export const saveCloudPurchase = onCall(options, async request => {
  const uid = await uidOf(request);
  const purchase = validation(() => validatePurchase(request.data?.purchase,uid));
  // StoreKit completes tips locally. Acknowledge retries of existing records only.
  // Never turn unsigned client data into a purchase, even with App Check.
  const ref = db.doc(`users/${uid}/purchases/${digest(purchase.original_transaction_id)}`);
  const existing = (await ref.get()).get('value');
  if (existing?.user_id !== uid || existing.original_transaction_id !== purchase.original_transaction_id ||
      existing.product_id !== purchase.product_id) {
    throw new HttpsError('failed-precondition','No matching purchase on file');
  }
  return {saved:true};
});
export const exchangeLegacySession = onCall(options, async request => {
  let legacy;
  try {
    legacy = await verifyLegacySession(request.data?.accessToken,async uid => {
      const record = await db.doc(`migrationUsers/${uid}`).get();
      return record.exists ? record.data() : null;
    });
  } catch (error) {
    if (error instanceof LegacySessionError) throw new HttpsError(error.code,error.message);
    throw new HttpsError('unavailable','Legacy verification is unavailable');
  }
  const uid = legacy.id;
  // A missing imported identity may already have been erased. Never recreate it from legacy data.
  await requireActiveAccount(db,uid);
  const user=await getAuth().getUser(uid).catch(error=>{
    if(error.code==='auth/user-not-found')throw new HttpsError('failed-precondition','Import required');
    throw error;
  });
  if(user.disabled)throw new HttpsError('permission-denied','Account unavailable');
  return {uid,token:await getAuth().createCustomToken(uid)};
});

// Preserve the verified import and the current generation; expire obsolete Firebase stages after seven days.
export const pruneObsoleteSnapshots = onSchedule({...options,schedule:'every 24 hours',timeZone:'Asia/Tokyo'},async()=>{
  const cutoff = new Date(Date.now() - 7 * 24 * 60 * 60 * 1000);
  const candidates = await db.collectionGroup('snapshots').where('source','==','firebase').where('createdAt','<',cutoff).limit(100).get();
  for (const generation of candidates.docs) {
    const user = generation.ref.parent.parent;
    const expired = await db.runTransaction(async tx => {
      const [head, staged] = await Promise.all([tx.get(user), tx.get(generation.ref)]);
      if (!staged.exists || head.get('generation') === generation.id) return false;
      tx.update(generation.ref,{status:'expired'});
      return true;
    });
    if (expired) await db.recursiveDelete(generation.ref);
  }
});
