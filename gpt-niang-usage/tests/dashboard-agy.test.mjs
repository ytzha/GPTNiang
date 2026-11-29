import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { readAgyDashboard } from '../runtime/dashboard-agy.mjs';

const clock = Date.parse('2026-11-29T00:00:00Z');
const start = clock - 10_000;
const end = clock - 2_000;
const sqlite = await import('node:sqlite').catch(() => null);

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'agy-dashboard-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const dataDir = path.join(root, 'state');
  const agyHome = path.join(root, 'agy');
  fs.mkdirSync(path.join(dataDir, 'dashboard-agy'), { recursive: true });
  fs.mkdirSync(agyHome);
  return { root, dataDir, agyHome, now: clock };
}

function json(file, body) {
  fs.writeFileSync(file, JSON.stringify(body), 'utf8');
}

function receipt(f, id, extra = {}) {
  json(path.join(f.dataDir, 'dashboard-agy', id + '.json'), {
    schemaVersion: 1, id, conversationId: id, projectRoot: f.root, cwd: f.root,
    title: '任务一', parentId: 'codex-parent', model: 'gemini-medium', status: 'completed',
    startedAt: start, endedAt: end, observedAt: end, pid: process.pid, ...extra,
  });
}

function step(index, at, fields = {}) {
  return {
    type: 'PLANNER_RESPONSE', step_index: index, created_at: new Date(at).toISOString(),
    input_tokens: 6, cache_read_tokens: 11, output_tokens: 3, model: 'gemini-medium',
    ...fields,
  };
}

function transcript(f, id, lines, name = 'transcript.jsonl') {
  const dir = path.join(f.agyHome, 'brain', id, '.system_generated', 'logs');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, name), lines.map(row => typeof row === 'string' ? row : JSON.stringify(row)).join('\n'));
}

function summaryDb(f, rows = []) {
  const db = new sqlite.DatabaseSync(path.join(f.agyHome, 'conversation_summaries.db'));
  db.exec('CREATE TABLE conversation_summaries (conversation_id TEXT, parent_conversation_id TEXT, agent_name TEXT, status TEXT, killed INTEGER)');
  const insert = db.prepare('INSERT INTO conversation_summaries VALUES (?, ?, ?, ?, ?)');
  for (const row of rows) insert.run(...row);
  db.close();
}

test('reads only linked planner steps, prefers one transcript, and keeps the latest counters for each step', async t => {
  const f = fixture(t);
  receipt(f, 'mine');
  transcript(f, 'mine', [
    { type: 'USER_INPUT', content: 'private input text' },
    step(1, start + 1000, { input_tokens: 80, content: 'private reply text' }),
    step(1, start + 1000, { input_tokens: 9 }),
    step(2, start + 2000, { reasoning_tokens: 2 }),
    step(3, end + 1, { input_tokens: 1000 }),
  ]);
  transcript(f, 'mine', [step(1, start + 1000, { input_tokens: 500 })], 'transcript_full.jsonl');
  transcript(f, 'someone-else', [step(1, start + 1000, { input_tokens: 1000 })]);
  if (sqlite) summaryDb(f);
  const { tasks, coverage } = await readAgyDashboard(f);
  assert.equal(tasks.length, 1);
  assert.deepEqual(tasks[0], {
    provider: 'agy', id: 'mine', projectRoot: f.root, cwd: f.root, title: '任务一',
    model: 'gemini-medium', status: 'completed', startedAt: start, endedAt: end,
    observedAt: end, elapsedMs: end - start, parentId: 'codex-parent',
    tokens: { input: 15, cacheRead: 22, output: 6, reasoning: 2 }, incomplete: !sqlite,
  });
  assert.match(coverage.map(x => x.message).join(' '), /独立推理/);
  assert.doesNotMatch(JSON.stringify(tasks), /private|someone-else/);
});

test('propagates unknown counts and requires fresh run evidence for current state', async t => {
  const f = fixture(t);
  if (sqlite) summaryDb(f);
  receipt(f, 'waiting', { status: 'waiting', startedAt: clock - 5000, endedAt: null, observedAt: clock - 1000 });
  receipt(f, 'stale', { status: 'running', startedAt: clock - 80_000, endedAt: null, observedAt: clock - 60_000 });
  receipt(f, 'without-pid', { status: 'running', endedAt: null, pid: null });
  receipt(f, 'no-link', { conversationId: null, projectRoot: null, endedAt: null, status: 'unknown' });
  receipt(f, 'invalid', { conversationId: '../other', endedAt: null, status: 'unknown' });
  transcript(f, 'waiting', [step(1, clock - 2000, { cache_read_tokens: null }), '{"type":'], 'transcript_full.jsonl');

  const { tasks, coverage } = await readAgyDashboard(f);
  const byId = Object.fromEntries(tasks.map(task => [task.id, task]));
  assert.equal(byId.waiting.status, 'waiting');
  assert.equal(byId.waiting.elapsedMs, 5000);
  assert.deepEqual(byId.waiting.tokens, { input: 6, cacheRead: null, output: 3, reasoning: null });
  assert.equal(byId.waiting.incomplete, true);
  assert.equal(byId.stale.status, 'unknown');
  assert.equal(byId.stale.endedAt, null);
  assert.equal(byId['without-pid'].status, 'unknown');
  assert.equal(byId['no-link'].projectRoot, null);
  assert.equal(byId['invalid'].tokens.input, null);
  assert.ok(coverage.every(note => note.provider === 'agy'));
  assert.match(coverage.map(x => x.message).join(' '), /不可用或不完整/);
});

test('only attaches children proven by conversation metadata and counts each child separately', { skip: !sqlite }, async t => {
  const f = fixture(t);
  receipt(f, 'swarm', { status: 'running', endedAt: null, observedAt: clock - 1000 });
  summaryDb(f, [
    ['leaf', 'swarm', '验收', 'CASCADE_RUN_STATUS_WAITING_FOR_USER', 0],
    ['grandchild', 'leaf', null, 'CASCADE_RUN_STATUS_RUNNING', 0],
    ['missing', 'swarm', null, 'CASCADE_RUN_STATUS_IDLE', 0],
    ['unrelated', 'different', '别的会话', 'CASCADE_RUN_STATUS_RUNNING', 0],
    ['swarm', 'leaf', null, 'CASCADE_RUN_STATUS_RUNNING', 0],
  ]);
  transcript(f, 'swarm', [step(1, start + 1000)]);
  transcript(f, 'leaf', [step(1, start + 2000, { input_tokens: 3 })]);
  transcript(f, 'grandchild', [step(1, start + 3000, { input_tokens: 2 })]);
  transcript(f, 'unrelated', [step(1, start + 2000, { input_tokens: 500 })]);

  const { tasks, coverage } = await readAgyDashboard(f);
  const byId = Object.fromEntries(tasks.map(task => [task.id, task]));
  assert.equal(tasks.length, 4);
  assert.equal(byId.swarm.incomplete, true);
  assert.equal(byId['child-leaf'].parentId, 'swarm');
  assert.equal(byId['child-leaf'].status, 'waiting');
  assert.equal(byId['child-leaf'].title, '验收');
  assert.equal(byId['child-grandchild'].parentId, 'child-leaf');
  assert.equal(byId['child-grandchild'].status, 'running');
  assert.equal(byId['child-missing'].tokens.input, null);
  assert.equal(tasks.reduce((sum, task) => sum + (task.tokens.input ?? 0), 0), 11);
  assert.match(coverage.map(x => x.message).join(' '), /子任务的本机会话/);
});

test('partitions resumed conversations and preserves the history cutoff', { skip: !sqlite }, async t => {
  const f = fixture(t);
  summaryDb(f, [
    ['first-child', 'continued', null, 'CASCADE_RUN_STATUS_IDLE', 0],
    ['last-child', 'continued', null, 'CASCADE_RUN_STATUS_IDLE', 0],
  ]);
  receipt(f, 'first-run', { conversationId: 'continued', endedAt: start + 2000, observedAt: start + 2000 });
  receipt(f, 'last-run', { conversationId: 'continued', startedAt: start + 4000 });
  transcript(f, 'continued', [
    step(1, start + 1000, { input_tokens: 2 }),
    step(2, start + 5000, { input_tokens: 3 }),
    step(3, start + 6000, { created_at: null, input_tokens: 500 }),
  ]);
  transcript(f, 'first-child', [step(1, start + 1000, { input_tokens: 5 })]);
  transcript(f, 'last-child', [step(1, start + 5000, { input_tokens: 7 })]);

  const all = await readAgyDashboard(f);
  assert.equal(all.tasks.find(task => task.id === 'first-run').tokens.input, 2);
  assert.equal(all.tasks.find(task => task.id === 'last-run').tokens.input, 3);
  assert.equal(all.tasks.find(task => task.id === 'child-first-child').parentId, 'first-run');
  assert.equal(all.tasks.find(task => task.id === 'child-last-child').parentId, 'last-run');
  assert.equal(all.tasks.find(task => task.id === 'last-run').incomplete, true);

  const recent = await readAgyDashboard({ ...f, since: start + 3000 });
  assert.deepEqual(recent.tasks.map(task => task.id), ['last-run', 'child-last-child']);
});

test('imports bounded legacy Stop and benchmark wrappers without doubling or overstating completion', async t => {
  const f = fixture(t);
  if (sqlite) summaryDb(f);
  const completionPath = path.join(f.root, 'completion.json');
  const stopPath = path.join(f.root, 'stop.json');
  const finishPath = path.join(f.root, 'finish.json');
  const unlistedPath = path.join(f.root, 'unlisted.json');
  const stop = { schema_version: 1, received_at: new Date(end).toISOString(), conversation_id: 'single',
    termination_reason: 'NO_TOOL_CALL', model: 'gemini-medium', success: false };
  json(stopPath, stop);
  json(finishPath, { started_at: new Date(start).toISOString(), success: true, agy_stop: stop });
  json(completionPath, { schema_version: 1, observed_at_ms: end, conversation_id: 'review',
    status: 'completed', success: true });
  json(unlistedPath, { ...stop, conversation_id: 'unlisted' });
  transcript(f, 'single', [step(1, start + 1000)]);
  transcript(f, 'review', [step(1, start + 1000)]);

  const legacyReceipts = [stopPath, completionPath, finishPath].map((location, i) => ({
    path: location, projectRoot: f.root, cwd: path.join(f.root, 'work'), title: '任务 ' + i,
  }));
  const { tasks } = await readAgyDashboard({ ...f, legacyReceipts });
  assert.equal(tasks.length, 2);
  const single = tasks.find(row => row.id.startsWith('legacy-single-'));
  assert.equal(single.status, 'interrupted');
  assert.equal(single.elapsedMs, end - start);
  assert.equal(single.cwd, path.join(f.root, 'work'));
  const review = tasks.find(row => row.id.startsWith('legacy-review-'));
  assert.equal(review.status, 'completed');
  assert.equal(review.startedAt, null);
  assert.equal(review.elapsedMs, null);
});

test('rejects a matched directory alias that redirects to an unrelated conversation', async t => {
  const f = fixture(t);
  if (sqlite) summaryDb(f);
  receipt(f, 'alias');
  transcript(f, 'other', [step(1, start + 1000, { input_tokens: 5000 })]);
  const brain = path.join(f.agyHome, 'brain');
  fs.symlinkSync(path.join(brain, 'other'), path.join(brain, 'alias'), process.platform === 'win32' ? 'junction' : 'dir');
  const { tasks } = await readAgyDashboard(f);
  assert.equal(tasks.length, 1);
  assert.equal(tasks[0].tokens.input, null);
  assert.equal(tasks[0].incomplete, true);
});
