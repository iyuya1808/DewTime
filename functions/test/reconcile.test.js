import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,writeFileSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';

test('report additions and removals without replacing backup or previous evidence', t=>{
 const dir=mkdtempSync(join(tmpdir(),'dew-check-'));
 t.after(()=>rmSync(dir,{recursive:true,force:true}));
 const paths=['old.json','new.json'].map(name=>join(dir,name));
 const backup=id=>JSON.stringify({rows:[{backup:{auth_users:[{id}]}}]});
 writeFileSync(paths[0],backup('old'));
 writeFileSync(paths[1],backup('new'));
 const run=()=>spawnSync(process.execPath,[fileURLToPath(new URL('../../scripts/reconcile-legacy.mjs',import.meta.url)),...paths]);
 assert.equal(run().status,0);
 const report=JSON.parse(readFileSync(join(dir,'new.reconciliation.json')));
 assert.deepEqual(report.removedAccounts,['old']);
 assert.deepEqual(report.newAccounts,['new']);
 assert.notEqual(run().status,0);
 assert.equal(readFileSync(paths[1],'utf8'),backup('new'));
});
