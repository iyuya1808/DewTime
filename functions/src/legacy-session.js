const base='https://iysdxlrogxpeveqlpzus.supabase.co';
const key='sb_publishable_gHfKrvMEOpDnUcpm0BxZyQ_Agafitor';
export class LegacySessionError extends Error {
 constructor(code,message){super(message);this.code=code;}
}
export async function verifyLegacySession(accessToken,lookupImport,fetcher=fetch){
 if(typeof accessToken!=='string'||!accessToken.length||accessToken.length>8192)throw new LegacySessionError('unauthenticated','Invalid session');
 const headers={apikey:key,Authorization:`Bearer ${accessToken}`};
 const response=await fetcher(base+'/auth/v1/user',{headers,signal:AbortSignal.timeout(10000)});
 if(!response.ok)throw new LegacySessionError('unauthenticated','Legacy session could not be verified');
 const legacy=await response.json();
 if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(legacy.id??''))throw new LegacySessionError('unauthenticated','Invalid identity');
 const imported=await lookupImport(legacy.id);
 if(!imported?.verified)throw new LegacySessionError('failed-precondition','Account import is not verified yet');
 const changes=await fetcher(`${base}/rest/v1/legacy_write_events?user_id=eq.${legacy.id}&select=id&order=id.desc&limit=1`,{headers,signal:AbortSignal.timeout(10000)});
 if(!changes.ok)throw new LegacySessionError('unavailable','Legacy updates could not be checked');
 const events=await changes.json();
 if(Number(events[0]?.id??0)>(imported.legacyWatermark??0))throw new LegacySessionError('failed-precondition','Legacy data changed since the verified import. Reconciliation is required.');
 return legacy;
}
