import {collections,emptySnapshot,digest,validateSnapshot} from './snapshot.js';
export class RevisionConflict extends Error {}
export async function readSnapshot(db, uid) {
  const user = db.doc(`users/${uid}`);
  const head = await user.get();
  const revision = head.get('revision') ?? 0;
  const generation = head.get('generation');
  if (!generation) return {revision,snapshot:emptySnapshot()};
  const rows = await user.collection('snapshots').doc(generation).collection('rows').get();
  const snapshot = emptySnapshot();
  for (const row of rows.docs) {
    const data = row.data();
    if (!collections.includes(data.collection)) throw new Error('Invalid stored collection');
    snapshot[data.collection].push(data.value);
  }
  return {revision,snapshot:validateSnapshot(snapshot, uid)};
}
export async function writeSnapshot(db, uid, snapshot, expectedRevision, requestId, source='firebase') {
  const user = db.doc(`users/${uid}`);
  const hash = digest(snapshot);
  const generationId = `${requestId}-${hash}`;
  const generation = user.collection('snapshots').doc(generationId);
  const receipt = user.collection('commits').doc(requestId);
  // Read the head first so a concurrent commit observed here is visible to the
  // retry checks below. The final transaction still decides who can publish.
  const currentRevision = (await user.get()).get('revision') ?? 0;
  const committed = await receipt.get();
  if (committed.exists) {
    if (committed.get('hash') !== hash) throw new Error('Request ID reused for different data');
    return {revision: committed.get('revision')};
  }
  const existing = await generation.get();
  if (existing.exists) {
    if (existing.get('hash') !== hash) throw new Error('Request ID reused for different data');
    if (existing.get('status') === 'committed') return {revision:existing.get('revision')};
  }
  if (currentRevision !== expectedRevision) throw new RevisionConflict('Cloud data changed on another device');
  if (!existing.exists) {
    try { await generation.create({hash,status:'staging',createdAt:new Date(),source}); }
    catch (error) { if (error.code !== 6) throw error; }
  }
  // Staged rows are invisible to readers until the head switches in a transaction.
  let batch = db.batch(), count = 0;
  for (const collection of collections) for (const value of snapshot[collection]) {
    batch.set(generation.collection('rows').doc(`${collection}_${value.id.toLowerCase()}`), {collection,value});
    if (++count === 400) { await batch.commit(); batch = db.batch(); count = 0; }
  }
  if (count) await batch.commit();
  return db.runTransaction(async tx => {
    const [head, staged, previous] = await Promise.all([tx.get(user),tx.get(generation),tx.get(receipt)]);
    if (previous.exists) {
      if (previous.get('hash') !== hash) throw new Error('Request ID reused for different data');
      return {revision: previous.get('revision')};
    }
    if (staged.get('hash') !== hash) throw new Error('Request ID reused');
    if (staged.get('status') === 'committed') return {revision:staged.get('revision')};
    if (staged.get('status') !== 'staging') throw new Error('Expired staging generation');
    const revision = head.get('revision') ?? 0;
    if (revision !== expectedRevision) throw new RevisionConflict('Cloud data changed on another device');
    tx.set(user,{revision:revision+1,generation:generationId,updatedAt:new Date(),source},{merge:true});
    tx.set(generation,{status:'committed',revision:revision+1},{merge:true});
    tx.create(receipt,{hash,revision:revision+1,createdAt:new Date()});
    return {revision:revision+1};
  });
}
