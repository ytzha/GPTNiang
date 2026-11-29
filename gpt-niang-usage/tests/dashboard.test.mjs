import {after, test} from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {collectDashboard, groupDashboard, rangeStart} from '../runtime/dashboard.mjs';

const now = Date.parse('2026-11-29T04:00:00Z');
const fixture = fs.mkdtempSync(path.join(os.tmpdir(), 'gpt-niang-dashboard-'));
after(() => fs.rmSync(fixture, {recursive:true, force:true}));

function tokens(input, cacheRead, output, reasoning = null) {
  return {input, cacheRead, output, reasoning};
}
function task(values = {}) {
  return {id:'codex-1', provider:'codex', projectRoot:fixture, cwd:fixture, title:'Check','status':'completed',
    startedAt:now-900, endedAt:now-200, observedAt:now-200, elapsedMs:700, tokens:tokens(20,4,7,1), ...values};
}

test('filters today at Beijing midnight and supports the two rolling calendar ranges', () => {
  assert.equal(rangeStart(now,'today'),Date.parse('2026-11-28T16:00:00Z'));
  assert.equal(rangeStart(now,'7d'),Date.parse('2026-11-22T16:00:00Z'));
  assert.equal(rangeStart(now,'30d'),Date.parse('2026-10-30T16:00:00Z'));
});

test('merges worktrees and routed sessions, counts each child once and keeps unknown usage distinct', () => {
  const projectRoot = path.join(fixture,'main');
  const worktree = path.join(fixture,'isolated');
  fs.mkdirSync(path.join(projectRoot,'.git','worktrees','isolated'), {recursive:true});
  fs.mkdirSync(worktree);
  fs.writeFileSync(path.join(worktree,'.git'), 'gitdir: ' + path.join(projectRoot,'.git','worktrees','isolated') + '\n');
  fs.writeFileSync(path.join(projectRoot,'.git','worktrees','isolated','commondir'),'../..\n');
  const codex = {tasks:[task({projectRoot:worktree, cwd:worktree, projectId:'project-1', projectName:'Demo'})], projects:[], coverage:[]};
  const agy = {tasks:[
    task({id:'agy-1',provider:'agy',projectRoot,tokens:tokens(30,11,5),startedAt:null,elapsedMs:null}),
    task({id:'agy-child',parentId:'agy-1',provider:'agy',projectRoot,tokens:tokens(15,2,2)}),
    task({id:'agy-grandchild',parentId:'agy-child',provider:'agy',projectRoot,tokens:tokens(3,1,4)}),
  ], coverage:[]};
  const result = groupDashboard({codex,agy,range:'today',now});
  assert.equal(result.projects.length,1);
  assert.equal(result.projects[0].tasks.length,2);
  assert.equal(result.projects[0].name,'Demo');
  assert.deepEqual(result.projects[0].providers.agy, {taskCount:1, durationMs:null,tokens:tokens(48,14,11),incomplete:true});
  assert.equal(agy.tasks[0].tokens.input,30);
});

test('reads desktop tokens once across repeated cumulative events, and skips disabled Antigravity', async () => {
  const codexHome = path.join(fixture,'codex');
  const dataDir = path.join(fixture,'data');
  const sessions = path.join(codexHome,'sessions');
  fs.mkdirSync(sessions,{recursive:true});
  fs.mkdirSync(dataDir);
  const rec = (type, payload, offset, ordinal) => ({timestamp:new Date(now+offset).toISOString(),ordinal,type,payload});
  const token = (input, cache, output) => ({input_tokens:input,cached_input_tokens:cache,output_tokens:output});
  const count = (total,last) => ({type:'token_count',info:{total_token_usage:total,last_token_usage:last}});
  fs.writeFileSync(path.join(sessions,'rollout-test.jsonl'),[
    rec('session_meta',{id:'thread-1',originator:'codex_work_desktop',cwd:fixture},-9500,0),
    rec('event_msg',{type:'task_started',turn_id:'turn-A'},-9000,1),
    rec('turn_context',{turn_id:'turn-A',model:'test-model'},-8500,2),
    rec('event_msg',count(token(12,2,4),token(12,2,4)),-8000,3),
    rec('event_msg',count(token(12,2,4),token(12,2,4)),-7000,4),
    rec('event_msg',{type:'task_complete',turn_id:'turn-A'},-6000,5),
    rec('event_msg',{type:'task_started',turn_id:'turn-B'},-5000,6),
    rec('event_msg',count(token(21,3,8),token(9,1,4)),-2000,7),
  ].map(x=>JSON.stringify(x)).join('\n')+'\n');
  fs.writeFileSync(path.join(dataDir,'dashboard-codex-live.json'), JSON.stringify({observedAt:now,threads:[{id:'thread-1',status:'waiting'}]}));
  fs.writeFileSync(path.join(dataDir,'dashboard-agy-legacy.json'),'{invalid sentinel');
  const query = {dataDir,codexHome,agyHome:path.join(fixture,'agy'),range:'30d',agyEnabled:false,now};
  const a = await collectDashboard(query);
  const b = await collectDashboard(query);
  assert.deepEqual(a,b);
  assert.equal(a.tasks.length,1);
  assert.equal(a.tasks[0].status,'waiting');
  assert.equal(a.projects[0].providers.codex.taskCount,2);
  assert.deepEqual(a.projects[0].providers.codex.tokens,tokens(21,3,8));
  assert.equal(a.projects[0].providers.agy,undefined);
  assert.equal(a.coverage.some(row=>row.provider==='agy'),false);
});

