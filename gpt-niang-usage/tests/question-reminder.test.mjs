import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {QuestionRequestTracker,CompletionMonitor} from '../runtime/completion-monitor.mjs';
import {waitingForUserInput,DesktopWorkTracker} from '../runtime/desktop-work-state.mjs';
const record=payload=>({timestamp:new Date().toISOString(),type:'response_item',payload});
const ask=(id='call-a',async=true,count=1)=>record({type:'function_call',name:async?'request_user_input_async':'request_user_input',call_id:id,arguments:JSON.stringify({questions:Array.from({length:count},()=>({title:'private question',options:['one','two']}))})});
const answer=(id,index=0)=>record({type:'message',role:'user',content:[{type:'input_text',text:'<send_user_message_question_reply>'+JSON.stringify([{questionItemId:JSON.stringify(['request_user_input_async',id,index]),answer:'private answer'}])+'</send_user_message_question_reply>'}]});
test('async acceptance stays pending; actual answers clear only their own question items',()=>{
 const t=new QuestionRequestTracker({since:0});t.observe(ask('a',true,2),'one');t.observe(ask('b'),'two');
 t.observe(record({type:'function_call_output',call_id:'a',output:'{"accepted":true}'}),'one');assert.equal(t.snapshot().count,2);
 t.observe(answer('a',0),'one');assert.equal(t.snapshot().count,2);
 t.observe(answer('a',1),'two');assert.equal(t.snapshot().count,2);
 t.observe(answer('a',1),'one');assert.equal(t.snapshot().count,1);
 t.observe(answer('b'),'two');assert.equal(t.snapshot().count,0);
});
test('sync answers, cancellation, task end and a superseding turn clear requests',()=>{
 const t=new QuestionRequestTracker({since:0});
 t.observe(ask('a',false),'one');t.observe(record({type:'function_call_output',call_id:'a',output:'{}'}),'one');assert.equal(t.snapshot().count,0);
 t.observe(ask(),'one');t.observe(record({type:'function_call_output',call_id:'call-a',output:'{"accepted":false}'}),'one');assert.equal(t.snapshot().count,0);
 for(const type of ['task_complete','turn_aborted','task_started']){t.observe(ask(),'one');t.observe({type:'event_msg',payload:{type}},'one');assert.equal(t.snapshot().count,0);}
});
test('ordinary questions, approval tools, imported history and malformed replies are ignored',()=>{
 const t=new QuestionRequestTracker({since:Date.now()-1000});
 t.observe(record({type:'message',role:'assistant',content:[{text:'Should I continue?'}]}),'one');
 t.observe(record({type:'function_call',name:'exec_command',call_id:'approval',arguments:'{"sandbox_permissions":"require_escalated"}'}),'one');
 const old=ask();old.timestamp='2020-01-01';t.observe(old,'one');assert.equal(t.snapshot().count,0);
 t.observe(ask(),'one');const version=t.snapshot().version;t.observe(ask(),'one');assert.equal(t.snapshot().version,version);
 t.observe(record({type:'message',role:'user',content:[{text:'<send_user_message_question_reply>oops</send_user_message_question_reply>'}]}),'one');assert.equal(t.snapshot().count,1);
 assert.ok(!JSON.stringify(t.snapshot()).includes('private'));
});
test('native user-input flags are distinct from approval and generic attention',async()=>{
 assert.equal(waitingForUserInput({status:{type:'active',activeFlags:['waitingOnUserInput']}}),true);
 assert.equal(waitingForUserInput({status:{type:'active',activeFlags:['waitingOnApproval']}}),false);
 assert.equal(waitingForUserInput({status:'needs_attention'}),null);
 let waiting=true;const states=[];
 const tracker=new DesktopWorkTracker({client:{async list(){return {threads:[{id:'a',kind:'codex',status:'active'}]};},async read(){return {id:'a',status:{type:'active',activeFlags:waiting?['waitingOnUserInput']:[]}};}},onState:s=>states.push(s)});
 await tracker.poll();assert.equal(states.at(-1).waitingCount,1);
 waiting=false;await tracker.poll();assert.equal(states.at(-1).waitingCount,0);
});
test('real rollout tail publishes a deduplicated reminder and clears it on reply',()=>{
 const home=fs.mkdtempSync(path.join(os.tmpdir(),'gpt-question-test-'));
 try{
  fs.mkdirSync(path.join(home,'sessions'));const file=path.join(home,'sessions','a.jsonl');
  fs.writeFileSync(file,JSON.stringify({type:'session_meta',payload:{source:'cli'}})+'\n');
  const states=[],m=new CompletionMonitor({codexHome:home,onQuestionState:s=>states.push(s)});m.scan(true);
  const line=JSON.stringify(ask());fs.appendFileSync(file,line);m.scan();assert.equal(states.at(-1).pendingCount,0);
  fs.appendFileSync(file,'\n');m.scan();assert.equal(states.at(-1).pendingCount,1);
  const length=states.length;m.scan();assert.equal(states.length,length);
  fs.appendFileSync(file,JSON.stringify(answer('call-a'))+'\n');m.scan();assert.equal(states.at(-1).pendingCount,0);
  m.stop();
 }finally{fs.rmSync(home,{recursive:true,force:true});}
});
