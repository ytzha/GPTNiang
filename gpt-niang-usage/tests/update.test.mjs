import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {createHash,randomUUID} from 'node:crypto';
import {deflateRawSync} from 'node:zlib';
import {spawn,spawnSync} from 'node:child_process';
import {compareVersions,versionParts,verifyHash,inspectZip,validatePackage,extractPackage,validateExtractedPackage,safeZipName,runUpdate,acquireUpdateLock,installIdle} from '../runtime/update.mjs';
import {requestRefresh} from '../runtime/refresh-client.mjs';

const required=JSON.parse(fs.readFileSync(new URL('../runtime/install-files.json',import.meta.url),'utf8'));
function crc(bytes){let value=0xffffffff;for(const byte of bytes){value^=byte;for(let bit=0;bit<8;bit++)value=(value>>>1)^((value&1)?0xedb88320:0);}return (value^0xffffffff)>>>0;}
export function zipFixture(files,{mode=0x8000,compressed=false,expandedOverride}={}) {
  let offset=0;const local=[],central=[];
  for(const [name,value] of Object.entries(files)) {
    const raw=Buffer.from(name),data=Buffer.from(value),packed=compressed?deflateRawSync(data):data;
    const head=Buffer.alloc(30);head.writeUInt32LE(0x04034b50);head.writeUInt16LE(20,4);head.writeUInt16LE(0x800,6);head.writeUInt16LE(compressed?8:0,8);
    head.writeUInt32LE(crc(data),14);head.writeUInt32LE(packed.length,18);head.writeUInt32LE(expandedOverride??data.length,22);head.writeUInt16LE(raw.length,26);
    const entry=Buffer.alloc(46);entry.writeUInt32LE(0x02014b50);entry.writeUInt16LE(0x314,4);entry.writeUInt16LE(20,6);entry.writeUInt16LE(0x800,8);entry.writeUInt16LE(compressed?8:0,10);
    entry.writeUInt32LE(crc(data),16);entry.writeUInt32LE(packed.length,20);entry.writeUInt32LE(expandedOverride??data.length,24);entry.writeUInt16LE(raw.length,28);entry.writeUInt32LE((mode<<16)>>>0,38);entry.writeUInt32LE(offset,42);
    local.push(head,raw,packed);central.push(entry,raw);offset+=30+raw.length+packed.length;
  }
  const directory=Buffer.concat(central),end=Buffer.alloc(22);end.writeUInt32LE(0x06054b50);end.writeUInt16LE(Object.keys(files).length,8);end.writeUInt16LE(Object.keys(files).length,10);end.writeUInt32LE(directory.length,12);end.writeUInt32LE(offset,16);
  return Buffer.concat([...local,directory,end]);
}
function packageFiles(version='1.3.3') {
  const files=Object.fromEntries(required.map(name=>['GPT娘额度挂件/gpt-niang-usage/'+name,'fixture']));
  for(const name of ['package.json','.codex-plugin/plugin.json'])files['GPT娘额度挂件/gpt-niang-usage/'+name]=JSON.stringify({version});
  files['GPT娘额度挂件/gpt-niang-usage/runtime/install-files.json']=JSON.stringify(required);
  files['GPT娘额度挂件/.agents/plugins/marketplace.json']='{}';return files;
}
function temporary(t) {
  // macOS exposes its temporary directory through /var -> /private/var.
  // Give the Windows updater fixture a canonical path without weakening link checks.
  const dir=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'gpt-niang-update-')));
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));return dir;
}
function setup(t,bytes=zipFixture(packageFiles())) {
  const dir=temporary(t),config={appDir:path.join(dir,'app','gpt-niang-usage'),dataDir:path.join(dir,'data'),version:'1.3.2'};
  fs.mkdirSync(config.appDir,{recursive:true});fs.mkdirSync(config.dataDir);
  const name='dragon-niang-v1.3.3-windows.zip',packagePath=path.join(dir,name),checksumPath=path.join(dir,'SHA256SUMS.txt');
  const sums=createHash('sha256').update(bytes).digest('hex')+'  '+name+'\n';
  fs.writeFileSync(packagePath,bytes);
  fs.writeFileSync(checksumPath,sums);
  const options={packagePath,agentDir:path.join(dir,'agent'),waitIdle:async()=>true,launch:async()=>{options.installs++;},installs:0};
  return {dir,config,options,checksumPath};
}
test('stable versions compare numerically and exclude prereleases',()=>{
  assert.equal(compareVersions('v1.10.0','1.9.99'),1);assert.equal(compareVersions('2.0.0','10.0.0'),-1);
  assert.equal(compareVersions('999999999999999999.0.0','999999999999999998.9.9'),1);
  for(const version of ['1.3.3-rc.1','01.3.3','1.3','1.3.3+repack'])assert.equal(versionParts(version),null);
});
test('SHA256SUMS requires a unique matching ZIP filename and digest',()=>{
  const bytes=Buffer.from('payload'),name='dragon-niang-v1.3.3-windows.zip',hash=createHash('sha256').update(bytes).digest('hex');
  const sums=Buffer.from(hash.toUpperCase()+'  '+name+'\n');
  assert.equal(verifyHash(bytes,sums,name),hash);
  assert.equal(verifyHash(bytes,Buffer.from('\uFEFF'+hash+' *'+name+'\r\n'),name),hash);
  assert.throws(()=>verifyHash(Buffer.from('wrong'),sums,name));
  assert.throws(()=>verifyHash(bytes,sums,'other.zip'));
  assert.throws(()=>verifyHash(bytes,Buffer.concat([sums,sums]),name));
});
test('ZIP validation rejects traversal, Windows invalid names, links, executables and duplicates',()=>{
  for(const name of ['../bad','root/../bad','/bad','root\\bad','root/a:stream','root/CON.txt','root/a.','root/b ','root/a.exe','root/b.DLL','root/.git/config'])assert.throws(()=>safeZipName(name));
  assert.throws(()=>inspectZip(zipFixture({'root/link':'x'},{mode:0xa000})));
  assert.throws(()=>inspectZip(zipFixture({'root/A.txt':'a','root/a.txt':'b'})));
  assert.throws(()=>inspectZip(zipFixture({'root/file':'a','root/file/child':'b'})));
  assert.throws(()=>inspectZip(zipFixture({'one/a':'a','two/b':'b'})));
});
test('ZIP entry limits, decompression limits, CRC and local path checks precede extraction',()=>{
  assert.throws(()=>inspectZip(zipFixture(Object.fromEntries(Array.from({length:1001},(_,i)=>['root/'+i,''])))));
  assert.throws(()=>inspectZip(zipFixture({'root/bomb':'x'},{compressed:true,expandedOverride:101*1024*1024})));
  const bytes=zipFixture({'root/a':'abc'});bytes[30+6]^=1;assert.throws(()=>inspectZip(bytes));
  const wrong=zipFixture({'root/a':'abc'});wrong[30]^=1;assert.throws(()=>inspectZip(wrong));
  assert.throws(()=>inspectZip(Buffer.alloc(50*1024*1024+1)));
  const normal=inspectZip(zipFixture(packageFiles(),{compressed:true}));validatePackage(normal,'1.3.3');
});
test('version and required-file validation rejects incomplete packages',()=>{
  assert.throws(()=>validatePackage(inspectZip(zipFixture(packageFiles('9.0.0'))),'1.3.3'));
  const files=packageFiles();delete files['GPT娘额度挂件/gpt-niang-usage/runtime/watch.mjs'];assert.throws(()=>validatePackage(inspectZip(zipFixture(files)),'1.3.3'));
});
test('candidate files are compared to the validated archive again before replacement',t=>{
  const dir=temporary(t),bytes=zipFixture(packageFiles()),archive=path.join(dir,'release.zip');fs.writeFileSync(archive,bytes);
  const hash=createHash('sha256').update(bytes).digest('hex'),candidate=extractPackage(inspectZip(bytes),path.join(dir,'extracted'));
  validateExtractedPackage(archive,candidate,'1.3.3',hash);
  fs.writeFileSync(path.join(candidate,'gpt-niang-usage','Install.ps1'),'changed');
  assert.throws(()=>validateExtractedPackage(archive,candidate,'1.3.3',hash));
});
test('local update ignores stale online deadlines and repeated requests reuse one transaction',async t=>{
  const {config,options}=setup(t);
  fs.writeFileSync(path.join(config.dataDir,'update-status.json'),JSON.stringify({nextCheckAt:Date.now()+86400000,retryAfterAt:Date.now()+86400000}));
  options.launch=async(journal)=>{
    assert.equal(journal.mode,'manual');
    assert.equal(journal.version,'1.3.3');
    validateExtractedPackage(journal.archive,journal.candidate,journal.version,journal.hash);
    options.installs++;
  };
  const first=runUpdate(config,options),second=runUpdate(config,options);assert.equal(first,second);await first;
  assert.equal(options.installs,1);
});
test('old update modes and preferences only report the local update instructions',async t=>{
  const {config,options}=setup(t),stateFile=path.join(config.dataDir,'update-status.json');
  fs.writeFileSync(path.join(config.dataDir,'update-preferences.json'),'{"automatic":true}');
  for(const mode of ['automatic','automatic-enabled','manual']){
    await runUpdate(config,{...options,mode,packagePath:mode==='manual'?undefined:options.packagePath});
    assert.equal(JSON.parse(fs.readFileSync(stateFile)).phase,'local');
  }
  assert.equal(options.installs,0);
  assert.equal(fs.existsSync(options.agentDir),false);
  assert.equal(fs.existsSync(path.join(config.dataDir,'updates')),false);
});
test('local update protects a source checkout',async t=>{
  const {config,options}=setup(t);
  fs.mkdirSync(path.join(path.dirname(config.appDir),'.git'));
  await runUpdate(config,options);
  assert.equal(options.installs,0);
  assert.equal(JSON.parse(fs.readFileSync(path.join(config.dataDir,'update-status.json'))).phase,'source');
});
test('cancelled idle wait removes the staged package without touching user preferences',async t=>{
  const {config,options}=setup(t);options.waitIdle=async()=>false;
  const preferences=path.join(config.dataDir,'settings.json');fs.writeFileSync(preferences,'{"scale":1.4}');
  await runUpdate(config,options);
  assert.equal(JSON.parse(fs.readFileSync(path.join(config.dataDir,'update-status.json'))).cleanupError,undefined);
  assert.equal(options.installs,0);assert.deepEqual(fs.readdirSync(path.join(config.dataDir,'updates')),[]);
  assert.equal(fs.readFileSync(preferences,'utf8'),'{"scale":1.4}');
});
test('lock creation failure reports the error without starting installation',async t=>{
  const {config,options}=setup(t);
  const invalidAgent=path.join(config.dataDir,'not-a-directory');
  fs.writeFileSync(invalidAgent,'occupied');
  await runUpdate(config,{...options,agentDir:invalidAgent});
  const status=JSON.parse(fs.readFileSync(path.join(config.dataDir,'update-status.json')));
  assert.equal(status.phase,'failed');
  assert.match(status.message,/not-a-directory/);
  assert.equal(options.installs,0);
});
test('pending cleanup failure blocks a new local update and preserves its transaction',async t=>{
  const {config,options}=setup(t);fs.mkdirSync(options.agentDir,{recursive:true});
  const journal=path.join(options.agentDir,'update-transaction.json'),record=JSON.stringify({phase:'committed',cleanupPending:true,token:'old'});
  fs.writeFileSync(journal,record);let attempts=0;
  options.cleanup=async()=>{attempts++;throw new Error('Backup is occupied');};
  await runUpdate(config,options);
  assert.equal(attempts,1);assert.equal(options.installs,0);assert.equal(fs.readFileSync(journal,'utf8'),record);
  assert.equal(JSON.parse(fs.readFileSync(path.join(config.dataDir,'update-status.json'))).phase,'failed');
});
test('real cleanup helper reclaims an interrupted cache and releases its claim before installation',{skip:process.platform!=='win32'},async t=>{
  const {config,options}=setup(t),token=randomUUID(),job=path.join(config.dataDir,'updates',token);
  fs.mkdirSync(job,{recursive:true});fs.mkdirSync(options.agentDir,{recursive:true});
  fs.writeFileSync(path.join(job,'update-job.json'),JSON.stringify({schema:1,token,appDir:config.appDir,dataDir:config.dataDir}));
  fs.writeFileSync(path.join(job,'release.zip'),'interrupted');
  for(const name of ['update-helper.ps1','update-common.ps1','supervisor-task.ps1','install-preflight.ps1']){
    fs.copyFileSync(new URL('../runtime/'+name,import.meta.url),path.join(options.agentDir,name));
  }
  const executable=path.join(process.env.WINDIR,'System32','WindowsPowerShell','v1.0','powershell.exe');
  const identity=spawnSync(executable,['-NoProfile','-Command','[Security.Principal.WindowsIdentity]::GetCurrent().User.Value'],{windowsHide:true,encoding:'utf8',timeout:15000});
  assert.equal(identity.status,0,identity.stderr);
  fs.writeFileSync(path.join(options.agentDir,'binding.json'),JSON.stringify({sid:identity.stdout.trim(),appDir:config.appDir,dataDir:config.dataDir}));
  options.launch=async()=>{
    assert.equal(fs.existsSync(job),false);
    assert.equal(JSON.parse(fs.readFileSync(path.join(options.agentDir,'update.lock','owner.json'))).helperPid,undefined);
    options.installs++;
  };
  await runUpdate(config,options);assert.equal(options.installs,1);
});
test('idle installation rejects drag, menus, editors, busy workers and expired signals',t=>{
  const {config}=setup(t),now=Date.now(),file=path.join(config.dataDir,'update-idle.json');
  for(const value of [{drag:true},{menu:true},{editor:true},{at:now-5001}]){fs.writeFileSync(file,JSON.stringify({at:now,pid:process.pid,...value}));assert.equal(installIdle(config,now),false);}
  fs.writeFileSync(file,JSON.stringify({at:now,pid:process.pid}));assert.equal(installIdle(config,now),true);
  fs.writeFileSync(path.join(config.dataDir,'worker-status.json'),'{"busy":true}');assert.equal(installIdle(config,now),false);
});
test('invalid packages, missing checksums, and same or older versions never launch installation',async t=>{
  for(const kind of ['hash','zip','version','missing','no-checksum','missing-zip','upstream-name','same-version','downgrade']) {
    const files=packageFiles(kind==='version'?'9.0.0':'1.3.3');if(kind==='missing')delete files['GPT娘额度挂件/gpt-niang-usage/widget.xaml'];
    const bytes=zipFixture(kind==='zip'?{'root/../evil':'evil'}:files),{config,options,checksumPath,dir}=setup(t,bytes);
    if(kind==='hash')fs.appendFileSync(options.packagePath,'changed');
    if(kind==='no-checksum')fs.unlinkSync(checksumPath);
    if(kind==='missing-zip')fs.unlinkSync(options.packagePath);
    if(kind==='upstream-name'){
      const upstreamPath=path.join(dir,'gpt-niang-usage-widget-v1.3.3-windows.zip');
      fs.renameSync(options.packagePath,upstreamPath);
      fs.writeFileSync(checksumPath,createHash('sha256').update(bytes).digest('hex')+'  '+path.basename(upstreamPath)+'\n');
      options.packagePath=upstreamPath;
    }
    if(kind==='same-version')config.version='1.3.3';
    if(kind==='downgrade')config.version='1.3.4';
    await runUpdate(config,options);assert.equal(options.installs,0,kind);
    const state=JSON.parse(fs.readFileSync(path.join(config.dataDir,'update-status.json')));assert.equal(state.phase,'failed',kind);
  }
});
test('cross-process lock is exclusive and a foreign token cannot release it',t=>{
  const dir=temporary(t),lock=acquireUpdateLock(dir);assert.equal(acquireUpdateLock(dir),null);
  const ownerFile=path.join(dir,'update.lock','owner.json');fs.writeFileSync(ownerFile,JSON.stringify({pid:process.pid,token:'foreign'}));lock.release();assert.ok(fs.existsSync(ownerFile));
});
test('a damaged transaction is retained and cannot be replaced by another update',async t=>{
  const {config,options}=setup(t);fs.mkdirSync(options.agentDir,{recursive:true});
  const file=path.join(options.agentDir,'update-transaction.json');fs.writeFileSync(file,'{broken');
  await runUpdate(config,options);assert.equal(fs.readFileSync(file,'utf8'),'{broken');assert.equal(options.installs,0);
});
test('concurrent stale Windows lock recovery grants ownership to one live process',{skip:process.platform!=='win32'},async t=>{
  const dir=temporary(t),lockDir=path.join(dir,'update.lock');fs.mkdirSync(lockDir);fs.writeFileSync(path.join(lockDir,'owner.json'),'{"pid":0,"token":"stale"}');
  const module=new URL('../runtime/update.mjs',import.meta.url).href;
  const code=`import {acquireUpdateLock} from ${JSON.stringify(module)};const lock=acquireUpdateLock(process.argv[1]);console.log(JSON.stringify({token:lock?.owner.token??null}));process.stdin.resume();process.stdin.once('data',()=>{lock?.release();process.exit(0);});`;
  const children=Array.from({length:2},()=>spawn(process.execPath,['--input-type=module','-e',code,dir],{windowsHide:true,stdio:['pipe','pipe','pipe']}));
  t.after(()=>{for(const child of children)if(child.exitCode===null)child.kill();});
  const owners=await Promise.all(children.map(child=>new Promise((resolve,reject)=>{
    const timeout=setTimeout(()=>reject(new Error('Lock bridge timed out')),20000);let out='',err='';
    child.stdout.on('data',chunk=>{out+=chunk;if(out.includes('\n')){clearTimeout(timeout);resolve(JSON.parse(out.split('\n')[0]));}});
    child.stderr.on('data',chunk=>{err+=chunk;});child.on('error',reject);
    child.on('exit',code=>{clearTimeout(timeout);if(code!==0)reject(new Error('Lock bridge failed: '+err));});
  })));
  assert.equal(owners.filter(owner=>owner.token).length,1);
  await Promise.all(children.map(child=>new Promise(resolve=>{child.once('exit',resolve);child.stdin.end('release\n');})));
});
test('quota requests return retryable UPDATING without starting a worker',async t=>{
  const {config}=setup(t);fs.writeFileSync(path.join(config.dataDir,'update-installing.json'),JSON.stringify({pid:process.pid}));
  const snapshot=await requestRefresh(config,'unused',{startWorker:()=>assert.fail('Worker must not start')});assert.equal(snapshot.retryable,true);assert.equal(snapshot.errorCode,'UPDATING');
});
