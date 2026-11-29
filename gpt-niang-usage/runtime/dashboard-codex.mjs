import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import {allowedRollout} from './thread-speed.mjs';

const counterKeys = {
  input: 'input_tokens',
  cacheRead: 'cached_input_tokens',
  output: 'output_tokens',
  reasoning: 'reasoning_output_tokens',
};
const finalEvents = new Set(['task_complete', 'turn_complete', 'turn_completed', 'turn_aborted', 'task_aborted', 'task_failed']);
const desktopOrigin = /^codex(?: desktop|_work_desktop)$/i;
const metadataLine = /^\s*\{(?:\s*"timestamp"\s*:\s*"[^"]+"\s*,)?(?:\s*"ordinal"\s*:\s*\d+\s*,)?\s*"type"\s*:\s*"(session_meta|turn_context|event_msg)"/;
const tokenKeys = Object.keys(counterKeys);
const liveCutoff = 120_000;

function timeMs(value) {
  if (typeof value === 'string') return Date.parse(value) || null;
  if (!Number.isFinite(value) || value <= 0) return null;
  return value < 1e11 ? value * 1000 : value;
}

function readCounters(raw) {
  return Object.fromEntries(Object.entries(counterKeys).map(([key, source]) => {
    const value = raw?.[source];
    return [key, Number.isSafeInteger(value) && value >= 0 ? value : null];
  }));
}

export function addDashboardTokens(previous, next) {
  return Object.fromEntries(tokenKeys.map(key => [
    key,
    previous?.[key] == null && next?.[key] == null ? null : (previous?.[key] ?? 0) + (next?.[key] ?? 0),
  ]));
}

async function scanRollout(file) {
  const turns = new Map(), contexts = new Map();
  let meta = {}, current = null, previous = null, partial = false;
  const input = fs.createReadStream(file, {encoding: 'utf8'});
  const lines = readline.createInterface({input, crlfDelay: Infinity});
  for await (const raw of lines) {
    const line = raw.replace(/^\uFEFF/, '');
    const type = metadataLine.exec(line)?.[1];
    if (!type) continue;
    if (type === 'event_msg' && !/"type"\s*:\s*"(?:token_count|task_started|task_complete|turn_complete|turn_completed|turn_aborted|task_aborted|task_failed)"/.test(line)) continue;
    let event;
    try { event = JSON.parse(line); } catch { partial = true; continue; }
    const value = event.payload;
    if (!value || typeof value !== 'object') continue;
    if (type === 'session_meta') {
      if (!meta.id) meta = {
        id: value.id ?? value.session_id, cwd: value.cwd, originator: value.originator,
        parentId: value.parent_thread_id ?? null, rootTurnId: null,
        child: !!value.parent_thread_id || typeof value.source === 'object' && !!value.source?.subagent,
      };
      continue;
    }
    if (type === 'turn_context') {
      if (value.turn_id) contexts.set(value.turn_id, {cwd: value.cwd, model: value.model});
      continue;
    }
    const at = timeMs(event.timestamp);
    if (value.type === 'task_started' && value.turn_id) {
      current = turns.get(value.turn_id) ?? {id: value.turn_id, tokens: readCounters()};
      current.startedAt = timeMs(value.started_at) ?? at;
      current.rootTurnId = value.root_turn_id ?? null;
      turns.set(value.turn_id, current);
    } else if (value.type === 'token_count' && value.info?.total_token_usage) {
      const next = readCounters(value.info.total_token_usage);
      const last = readCounters(value.info.last_token_usage);
      const delta = Object.fromEntries(tokenKeys.map(key => {
        if (next[key] == null) return [key, null];
        if (previous == null) return [key, last[key] ?? next[key]];
        if (previous[key] == null) return [key, last[key]];
        if (next[key] >= previous[key]) return [key, next[key] - previous[key]];
        return [key, last[key]];
      }));
      if (current) {
        current.tokens = addDashboardTokens(current.tokens, delta);
        current.observedAt = at;
        if (delta.input == null || delta.output == null) current.incomplete = true;
      }
      previous = next;
    } else if (finalEvents.has(value.type)) {
      const turn = turns.get(value.turn_id);
      if (!turn) continue;
      turn.endedAt = timeMs(value.completed_at) ?? at;
      turn.status = ['task_complete', 'turn_complete', 'turn_completed'].includes(value.type) &&
        !value.error && !['failed', 'interrupted', 'cancelled', 'canceled'].includes(value.status) ? 'completed' : 'interrupted';
      if (current === turn) current = null;
    }
  }
  return {
    meta, partial,
    turns: [...turns.values()].map(turn => ({...turn, ...contexts.get(turn.id)})),
  };
}

async function readCodexCatalog(codexHome) {
  let db;
  try {
    const {DatabaseSync} = await import('node:sqlite');
    const databases = fs.readdirSync(codexHome).filter(name => /^state_\d+\.sqlite$/.test(name))
      .sort((a, b) => Number(b.match(/\d+/)[0]) - Number(a.match(/\d+/)[0]));
    if (!databases.length) throw Error('Local Codex database missing');
    db = new DatabaseSync(path.join(codexHome, databases[0]), {readOnly: true});
    const columns = new Set(db.prepare('PRAGMA table_info(threads)').all().map(row => row.name));
    const pick = key => columns.has(key) ? key : 'NULL AS ' + key;
    const threads = db.prepare([
      'SELECT id, rollout_path, cwd, title, model,',
      ['project_id', 'originator', 'name', 'thread_source', 'attached_thread_parent_id'].map(pick).join(', '),
      'FROM threads',
    ].join(' ')).all();
    const projects = new Map();
    const parents = new Map();
    const roots = [];
    try { for (const row of db.prepare('SELECT id, name FROM projects').all()) projects.set(row.id, row.name); } catch {}
    try { roots.push(...db.prepare('SELECT project_id, path FROM project_roots').all()); } catch {}
    try {
      for (const row of db.prepare('SELECT parent_thread_id, child_thread_id FROM thread_spawn_edges').all()) {
        if (!parents.has(row.child_thread_id)) parents.set(row.child_thread_id, row.parent_thread_id);
      }
    } catch {}
    return {threads, projects, parents, roots, available: true};
  } catch {
    return {threads: [], projects: new Map(), parents: new Map(), roots: [], available: false};
  } finally { db?.close(); }
}

function listRollouts(root, minDay = null, prefix = '', depth = 0) {
  let entries;
  try { entries = fs.readdirSync(root, {withFileTypes: true}); } catch { return []; }
  const result = [];
  for (const entry of entries) {
    const file = path.join(root, entry.name);
    if (entry.isDirectory() && depth < 3 && /^\d{2,4}$/.test(entry.name)) {
      const child = prefix + entry.name;
      if (!minDay || child >= minDay.slice(0, child.length)) result.push(...listRollouts(file, minDay, child, depth + 1));
    } else if (entry.isFile() && /^rollout-.*\.jsonl$/.test(entry.name)) result.push(file);
  }
  return result;
}

function loadObject(file) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '')); } catch { return null; }
}

function safeLabel(value) {
  return typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f]/g, ' ').trim().slice(0, 180) : '';
}

export async function readCodexDashboard({codexHome, dataDir, now, since, cache = {}}) {
  const catalog = await readCodexCatalog(codexHome);
  const indexed = new Map(catalog.threads.map(row => [row.id, row]));
  const files = new Set();
  const allowedRoots = ['sessions', 'archived_sessions'].map(folder => path.resolve(codexHome, folder));
  const allowed = file => allowedRoots.some(root => {
    const relative = path.relative(root, file);
    return relative !== '' && !relative.startsWith('..' + path.sep) && !path.isAbsolute(relative) && relative !== '..';
  });
  const minDay = new Date(since - 86_400_000).toISOString().slice(0, 10).replace(/-/g, '');
  for (const file of listRollouts(allowedRoots[0], minDay)) files.add(path.resolve(file));
  for (const file of listRollouts(allowedRoots[1])) files.add(path.resolve(file));
  for (const row of catalog.threads) if (typeof row.rollout_path === 'string' && path.isAbsolute(row.rollout_path) && allowed(row.rollout_path)) files.add(path.resolve(row.rollout_path));
  const nextCache = {};
  const records = new Map();
  let failed = 0;
  const visitedFiles = new Set();
  for (const candidate of files) {
    try {
      const file = allowedRollout(candidate, codexHome);
      if (!file) { failed += 1; continue; }
      if (visitedFiles.has(file)) continue;
      visitedFiles.add(file);
      const stat = fs.statSync(file);
      if (!stat.isFile() || stat.mtimeMs < since - 86_400_000) continue;
      const stamp = stat.size + ':' + stat.mtimeMs;
      const result = cache?.[file]?.stamp === stamp ? cache[file].result : await scanRollout(file);
      nextCache[file] = {stamp, result};
      if (!result.meta.id) { failed += 1; continue; }
      const previous = records.get(result.meta.id);
      if (!previous || previous.mtime < stat.mtimeMs) records.set(result.meta.id, {...result, mtime: stat.mtimeMs});
    } catch { failed += 1; }
  }
  const liveData = loadObject(path.join(dataDir, 'dashboard-codex-live.json'));
  const live = new Map((Array.isArray(liveData?.threads) && now - liveData.observedAt <= 60_000 ? liveData.threads : []).map(row => [row.id,row.status]));
  const rowsByThread = new Map(), children = [];
  for (const {meta, turns, partial, mtime} of records.values()) {
    const info = indexed.get(meta.id);
    if (!desktopOrigin.test(info?.originator ?? meta.originator ?? '')) continue;
    if (info?.thread_source === 'guardian_review') continue;
    const title = safeLabel(info?.name) || safeLabel(info?.title) || 'Codex 任务';
    const projectId = info?.project_id ?? null;
    const projectName = safeLabel(catalog.projects.get(projectId));
    const parentId = meta.parentId ?? catalog.parents.get(meta.id) ?? info?.attached_thread_parent_id ?? null;
    const projectRoot = info?.cwd || meta.cwd || null;
    const isChild = meta.child || info?.thread_source === 'subagent';
    const latest = turns.at(-1);
    const tasks = turns.filter(turn => turn.startedAt && turn.startedAt <= now).map(turn => {
      const confirmed = turn === latest ? live.get(meta.id) : 'idle';
      const status = turn.status ?? (confirmed === 'waiting' || confirmed === 'running' ? confirmed :
        confirmed == null && now - (turn.observedAt ?? mtime) <= liveCutoff ? 'running' : 'unknown');
      const liveObservation = !turn.endedAt && (confirmed === 'waiting' || confirmed === 'running') ? liveData.observedAt : null;
      return {
        id: meta.id + ':' + turn.id, threadId: meta.id, turnId: turn.id, provider: 'codex',
        projectId, projectName, projectRoot, cwd: turn.cwd || projectRoot, title,
        model: safeLabel(turn.model ?? info?.model) || null, status, rootTurnId: turn.rootTurnId,
        startedAt: turn.startedAt, endedAt: turn.endedAt ?? null, observedAt: liveObservation ?? turn.observedAt ?? mtime,
        superseded: turn !== latest && !turn.endedAt,
        elapsedMs: turn.endedAt ? Math.max(0, turn.endedAt - turn.startedAt) :
          (status === 'running' || status === 'waiting' ? Math.max(0, now - turn.startedAt) : null),
        parentId, tokens: turn.tokens, incomplete: partial || !!turn.incomplete || turn.tokens.input == null || turn.tokens.output == null,
      };
    });
    if (isChild) children.push(...tasks);
    else if (!isChild) rowsByThread.set(meta.id, tasks);
  }
  let unmatched = 0;
  function findRootThread(id) {
    const visited = new Set();
    for (let current = id; current && !visited.has(current);) {
      visited.add(current);
      if (rowsByThread.has(current)) return current;
      current = records.get(current)?.meta.parentId ?? catalog.parents.get(current);
    }
    return null;
  }
  for (const child of children) {
    const sessions = rowsByThread.get(findRootThread(child.parentId)) ?? [];
    const root = sessions.find(turn => turn.turnId === child.rootTurnId) ?? sessions.find(turn => turn.startedAt <= child.startedAt && turn.endedAt && child.startedAt <= turn.endedAt);
    if (!root) { if (child.startedAt >= since) unmatched += 1; continue; }
    root.tokens = addDashboardTokens(root.tokens, child.tokens);
    root.incomplete ||= child.incomplete;
  }
  const coverage = [];
  if (!catalog.available) coverage.push({provider: 'codex', message: 'Codex 项目目录不可用，当前按本机工作目录归类。'});
  if (failed) coverage.push({provider: 'codex', message: '部分 Codex 日志缺失或暂时无法读取。'});
  if (unmatched) coverage.push({provider: 'codex', message: '部分子代理用量缺少可确认的主任务归属。'});
  return {tasks: [...rowsByThread.values()].flat(), projects: catalog.roots.map(row => ({...row, name: catalog.projects.get(row.project_id)})), coverage, cache: nextCache};
}

