/** Read-only report. Never overwrite Firebase edits made after migration. */
import {readFileSync,writeFileSync} from 'node:fs';
import {legacySnapshot,digest} from '../functions/src/snapshot.js';
const paths=process.argv.slice(2);
if(paths.length!==2 || !paths[1].endsWith('.json'))throw new Error('Pass verified baseline and latest restricted backups');
const [before,after]=paths.map(path=>JSON.parse(readFileSync(path,'utf8')).rows[0].backup);
const oldIds=new Set(before.auth_users.map(u=>u.id));
const newIds=new Set(after.auth_users.map(u=>u.id));
const removed=[...oldIds].filter(id=>!newIds.has(id));
const changed=[],added=[];
const fingerprint=(backup,id)=>{
 const snapshot=legacySnapshot(backup,id);
 for(const rows of Object.values(snapshot))rows.sort((a,b)=>a.id.localeCompare(b.id));
 return digest(snapshot);
};
for(const user of after.auth_users){
 if(!oldIds.has(user.id))added.push(user.id);
 else if(fingerprint(before,user.id)!==fingerprint(after,user.id))changed.push(user.id);
}
const report={capturedAt:after.captured_at,removedAccounts:removed,newAccounts:added,changedAccounts:changed,action:'Review affected accounts. Do not automatically overwrite Firebase data.'};
// Restrict identifiers to the local private backup directory.
const output=paths[1].replace(/\.json$/,'.reconciliation.json');
writeFileSync(output,JSON.stringify(report,null,2)+'\n',{mode:0o600,flag:"wx"});
console.log({removedAccounts:removed.length,newAccounts:added.length,changedAccounts:changed.length,reportSaved:true});
