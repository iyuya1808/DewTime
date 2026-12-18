// Server-only access to the legacy Supabase project, used solely to erase accounts that asked for deletion.
const base='https://iysdxlrogxpeveqlpzus.supabase.co';
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
// Only migrated accounts keep their Supabase UUID; accounts created on Firebase have no legacy data.
export const isLegacyId=uid=>uuid.test(uid);

export function legacyAdmin(key,fetcher=fetch){
  if(typeof key!=='string'||!key.length)throw new Error('Legacy admin key is missing');
  // New-style secret keys are not JWTs and go only in the apikey header.
  const headers=key.startsWith('sb_secret_')?{apikey:key}:{apikey:key,Authorization:`Bearer ${key}`};
  const call=(path,init={})=>fetcher(base+path,{...init,headers:{...headers,...init.headers},signal:AbortSignal.timeout(15000)});
  // supabase/migrations/202612180001_erase_legacy_user.sql: deletes and returns what is left (idempotent).
  const erase=async uid=>{
    if(!uuid.test(uid))throw new Error('Invalid legacy user id');
    const response=await call('/rest/v1/rpc/erase_legacy_user',{method:'POST',
      headers:{'Content-Type':'application/json'},body:JSON.stringify({target:uid})});
    if(!response.ok)throw new Error(`Legacy erase failed (${response.status})`);
    return response.json();
  };
  return {
    async eraseUser(uid){
      if(!isLegacyId(uid))return;
      // The auth admin API also ends sessions; the SQL function then removes anything left.
      const removed=await call(`/auth/v1/admin/users/${uid}`,{method:'DELETE'});
      if(!removed.ok&&removed.status!==404)throw new Error(`Legacy auth deletion failed (${removed.status})`);
      await erase(uid);
    },
    async verifyErased(uid){
      if(!isLegacyId(uid))return;
      const left=await erase(uid);
      const remaining=Object.entries(left??{}).filter(([,count])=>count!==0).map(([table])=>table);
      if(!left||!('auth_users' in left)||remaining.length)throw new Error(`Legacy data remains: ${remaining.join(',')||'unknown'}`);
    }
  };
}
