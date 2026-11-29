import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {atomicJson} from './usage.mjs';
import {readCodexDashboard, addDashboardTokens} from './dashboard-codex.mjs';

const day = 86_400_000;
const beijing = 8 * 3_600_000;
const rangeDays = new Map([['today', 1], ['7d', 7], ['30d', 30]]);
const activeStatus = new Set(['running', 'waiting', 'unknown']);
const maximumStatusAge = 120_000;

function readJson(file) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '')); } catch { return null; }
}

export function rangeStart(now, range) {
  const days = rangeDays.get(range);
  if (!days) throw Error('Invalid dashboard range');
  return Math.floor((now + beijing) / day) * day - beijing - (days - 1) * day;
}

function projectResolver() {
  const normalizedPaths = new Map();
  const gitRoots = new Map();
  function normalize(value) {
    if (typeof value !== 'string' || !path.isAbsolute(value)) return null;
    if (normalizedPaths.has(value)) return normalizedPaths.get(value);
    let full = path.normalize(value);
    try { full = fs.realpathSync.native(full); } catch {}
    if (process.platform === 'win32') full = full.replace(/^\\\\\?\\UNC\\/i, '\\\\').replace(/^\\\\\?\\/, '');
    const result = {key: process.platform === 'win32' ? full.toLowerCase() : full, full};
    normalizedPaths.set(value, result);
    return result;
  }
  function root(value) {
    const origin = normalize(value);
    if (!origin) return null;
    if (gitRoots.has(origin.key)) return gitRoots.get(origin.key);
    let result = origin;
    for (let current = origin.full; current !== path.dirname(current); current = path.dirname(current)) {
      const git = path.join(current, '.git');
      try {
        const stat = fs.statSync(git);
        if (stat.isDirectory()) result = normalize(current);
        else {
          const pointer = /^gitdir:\s*(.+)$/im.exec(fs.readFileSync(git, 'utf8'))?.[1]?.trim();
          if (pointer) {
            const actualGit = path.resolve(current, pointer);
            let common = null;
            try { common = path.resolve(actualGit, fs.readFileSync(path.join(actualGit, 'commondir'), 'utf8').trim()); } catch {}
            result = normalize(common && path.basename(common) === '.git' ? path.dirname(common) : current);
          }
        }
        break;
      } catch {}
    }
    gitRoots.set(origin.key, result);
    return result;
  }
  return {normalize, root};
}

function scopeAgyChildren(tasks) {
  const byId = new Map(tasks.map(task => [task.id, task]));
  for (const child of tasks) {
    if (!byId.has(child.parentId)) continue;
    const visited = new Set([child.id]);
    let root = byId.get(child.parentId);
    while (root && byId.has(root.parentId) && !visited.has(root.id)) {
      visited.add(root.id);
      root = byId.get(root.parentId);
    }
    if (!root || visited.has(root.id)) continue;
    child.child = true;
    root.tokens = addDashboardTokens(root.tokens, child.tokens);
    root.incomplete ||= child.incomplete;
  }
  return tasks.filter(task => !task.child);
}

export function groupDashboard({codex, agy, range, now}) {
  const {normalize, root} = projectResolver();
  const projects = new Map(), aliases = new Map();
  const since = rangeStart(now, range);
  const all = [...codex.tasks, ...scopeAgyChildren(agy.tasks.map(task => ({
    ...task, tokens: task.tokens ? {...task.tokens} : null,
  })))];
  for (const project of codex.projects) {
    const directory = root(project.path);
    if (directory && project.project_id && !aliases.has(directory.key)) aliases.set(directory.key, {id: project.project_id, name: project.name});
  }
  for (const task of codex.tasks) {
    const directory = root(task.projectRoot ?? task.cwd);
    if (directory && task.projectId && !aliases.has(directory.key)) aliases.set(directory.key, {id: task.projectId, name: task.projectName});
  }
  const live = [];
  const threadTitles = new Map(codex.tasks.map(task => [task.threadId, task.title]));
  for (const task of all) {
    const canonical = root(task.projectRoot ?? task.cwd);
    const alias = canonical ? aliases.get(canonical.key) : null;
    const id = task.projectId ?? alias?.id ?? canonical?.key ?? null;
    const group = id ? 'project:' + id : 'unknown';
    const name = task.projectName || alias?.name || (canonical ? path.basename(canonical.full) || canonical.full : '项目未知');
    const row = {...task, project: name, cwd: normalize(task.cwd)?.full ?? task.cwd ?? null,
      parentTitle: task.parentId ? threadTitles.get(task.parentId) ?? null : null};
    if (!task.endedAt && !task.superseded && activeStatus.has(task.status) && now - (task.observedAt ?? task.startedAt ?? 0) <= maximumStatusAge) live.push(row);
    const date = task.startedAt ?? task.endedAt;
    if (!date || date < since || date > now) continue;
    if (!projects.has(group)) projects.set(group, {id: group, name, providers: {}, tasks: []});
    const project = projects.get(group);
    project.tasks.push(row);
    const total = project.providers[task.provider] ??= {taskCount: 0, durationMs: null, tokens: {}, incomplete: false};
    total.taskCount += 1;
    if (Number.isFinite(task.elapsedMs)) total.durationMs = (total.durationMs ?? 0) + task.elapsedMs;
    total.tokens = addDashboardTokens(total.tokens, task.tokens);
    if (task.incomplete || !Number.isFinite(task.elapsedMs) || !id) total.incomplete = true;
  }
  live.sort((a, b) => (b.startedAt ?? 0) - (a.startedAt ?? 0));
  const rows = [...projects.values()];
  for (const project of rows) project.tasks.sort((a, b) => (b.startedAt ?? b.endedAt ?? 0) - (a.startedAt ?? a.endedAt ?? 0));
  rows.sort((a, b) => {
    const count = row => Object.values(row.providers).reduce((sum, part) => sum + part.taskCount, 0);
    return count(b) - count(a) || a.name.localeCompare(b.name, 'zh-CN');
  });
  return {generatedAt: now, coverage: [...codex.coverage, ...agy.coverage], tasks: live, projects: rows};
}

export async function collectDashboard({dataDir, codexHome, agyHome, range, agyEnabled, now = Date.now()}) {
  const since = rangeStart(now, '30d');
  const cacheFile = path.join(dataDir, 'dashboard-codex-cache.json');
  const saved = readJson(cacheFile);
  const codex = await readCodexDashboard({dataDir, codexHome, since, now,
    cache: saved?.schemaVersion === 2 && saved.codexHome === codexHome ? saved.entries : {}});
  try {
    if (Object.keys(codex.cache).length > 0 && JSON.stringify(saved?.entries) !== JSON.stringify(codex.cache))
      atomicJson(cacheFile, {schemaVersion: 2, codexHome, entries: codex.cache});
  } catch {}
  let agy = {tasks: [], coverage: []};
  if (agyEnabled) {
    try {
      const {readAgyDashboard} = await import('./dashboard-agy.mjs');
      const legacyReceipts = readJson(path.join(dataDir, 'dashboard-agy-legacy.json'));
      agy = await readAgyDashboard({dataDir, agyHome, since, now, legacyReceipts: Array.isArray(legacyReceipts) ? legacyReceipts : []});
    } catch {
      agy.coverage.push({provider: 'agy', message: '反重力任务记录暂时无法读取。'});
    }
  }
  return groupDashboard({codex, agy, range, now});
}

async function main() {
  const {values} = parseArgs({options: {
    'data-dir': {type: 'string'}, 'codex-home': {type: 'string'}, 'agy-home': {type: 'string'},
    'range': {type: 'string', default: 'today'}, 'agy-enabled': {type: 'string', default: 'false'},
  }});
  if (!values['data-dir'] || !['true', 'false'].includes(values['agy-enabled'])) throw Error('Invalid dashboard arguments');
  const result = await collectDashboard({
    dataDir: path.resolve(values['data-dir']),
    codexHome: path.resolve(values['codex-home'] || process.env.CODEX_HOME || path.join(os.homedir(), '.codex')),
    agyHome: path.resolve(values['agy-home'] || path.join(process.env.GEMINI_CLI_HOME || os.homedir(), '.gemini', 'antigravity-cli')),
    range: values.range, agyEnabled: values['agy-enabled'] === 'true',
  });
  process.stdout.write(JSON.stringify(result));
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch(() => {
    process.stderr.write('Dashboard data could not be read.\n');
    process.exitCode = 1;
  });
}

