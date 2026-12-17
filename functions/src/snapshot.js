import {createHash} from 'node:crypto';
export const collections = ['activeFishes','collectedFishes','careRecords','aquariums','profiles'];
export const emptySnapshot = () => Object.fromEntries(collections.map(k => [k, []]));
const fields = {
  activeFishes: {species_id:'string',name:'string',started_at:'number',last_watered_at:'optional',departures:'integer',is_completed:'boolean'},
  collectedFishes: {name:'string',species_id:'string',recorded_at:'number',succeeded:'boolean',water_ratio:'number'},
  careRecords: {species_id:'string',recorded_at:'number',departures_after:'integer',earned_drop:'boolean',growth_stage_raw_value:'string',completed_growth:'boolean'},
  aquariums: {total_departures:'integer',bonus_feed_stock:'integer'},
  profiles: {nickname:'string',avatar_emoji:'string',claimed_achievement_reward_ids:'strings'}
};
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function validateRow(row, uid, extra) {
  const schema = {id:'uuid',user_id:'owner',created_at:'number',updated_at:'number',...extra};
  if (!row || typeof row !== 'object' || Array.isArray(row)) throw new Error('Invalid row');
  for (const key of Object.keys(row)) if (!(key in schema)) throw new Error('Unexpected field');
  for (const [key, type] of Object.entries(schema)) {
    const value = row[key];
    const valid = type === 'optional' ? value == null || typeof value === 'number' && Number.isFinite(value)
      : type === 'uuid' ? typeof value === 'string' && uuid.test(value)
      : type === 'owner' ? value === uid
      : type === 'integer' ? Number.isSafeInteger(value) && value >= 0
      : type === 'number' ? typeof value === 'number' && Number.isFinite(value)
      : type === 'strings' ? Array.isArray(value) && value.length <= 500 && value.every(v => typeof v === 'string' && v.length <= 256)
      : typeof value === type && (type !== 'string' || value.length <= 1024);
    if (!valid) throw new Error(`Invalid ${key}`);
  }
  return JSON.parse(JSON.stringify(row));
}
export function validateSnapshot(input, uid) {
  if (!input || Object.keys(input).length !== collections.length) throw new Error('Invalid snapshot');
  let total = 0;
  const result = {};
  for (const key of collections) {
    if (!Array.isArray(input[key])) throw new Error('Missing collection');
    const ids = new Set();
    result[key] = input[key].map(row => {
      const value = validateRow(row, uid, fields[key]);
      const id = value.id.toLowerCase();
      if (ids.has(id)) throw new Error('Duplicate ID');
      ids.add(id); return value;
    });
    total += result[key].length;
  }
  if (total > 20000 || Buffer.byteLength(JSON.stringify(result)) > 8_000_000) throw new Error('Snapshot too large');
  return result;
}
export function validatePurchase(row, uid) {
  const result = validateRow({...row, updated_at:row.created_at}, uid, {product_id:'string',original_transaction_id:'string',purchased_at:'number'});
  if (!['com.technophere.DewTime.tip.snack','com.technophere.DewTime.tip.coffee','com.technophere.DewTime.tip.pizza'].includes(result.product_id)) {
    // Actual product identifiers are checked by the client StoreKit transaction; no paid capability is granted by this record.
    if (!result.product_id.startsWith('com.technophere.')) throw new Error('Invalid product');
  }
  delete result.updated_at; return result;
}
const canonical = value => Array.isArray(value) ? value.map(canonical) : value && typeof value === 'object' ? Object.fromEntries(Object.keys(value).sort().map(key => [key, canonical(value[key])])) : value;
export const digest = value => createHash('sha256').update(JSON.stringify(canonical(value))).digest('hex');
export function legacySnapshot(backup, uid) {
  const map = {activeFishes:'active_fishes',collectedFishes:'collected_fishes',careRecords:'fish_care_records',aquariums:'aquariums',profiles:'user_profiles'};
  const result = emptySnapshot();
  for (const [key,table] of Object.entries(map)) {
    result[key] = (backup[table] ?? []).filter(r => r.user_id === uid).map(r => {
      const value = {...r};
      for (const field of ['created_at','updated_at','started_at','last_watered_at','recorded_at']) {
        if (typeof value[field] === 'string') value[field] = Date.parse(value[field]) / 1000;
      }
      if (key === 'profiles') value.claimed_achievement_reward_ids ??= [];
      return value;
    });
  }
  return validateSnapshot(result, uid);
}
