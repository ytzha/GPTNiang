import fs from 'node:fs';
import path from 'node:path';
import { processAlive, readJson } from './worker-state.mjs';

const tokenFields = {
  input: 'input_tokens',
  cacheRead: 'cache_read_tokens',
  output: 'output_tokens',
  reasoning: 'reasoning_tokens',
};
const idPattern = /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/;
const modelPattern = /^[a-zA-Z0-9][a-zA-Z0-9_. ()-]{0,127}$/;
const terminalStatuses = new Set(['completed', 'interrupted']);
const activeStatuses = new Set(['running', 'waiting']);
const maxHeartbeatAgeMs = 15_000;
const maxTranscriptBytes = 32 * 1024 * 1024;
const maxChildrenPerLaunch = 128;
const provider = 'agy';

function identifier(value) {
  return typeof value === 'string' && idPattern.test(value) ? value : null;
}

function modelName(value) {
  return typeof value === 'string' && modelPattern.test(value) ? value : null;
}

function absolutePath(value) {
  return typeof value === 'string' && path.isAbsolute(value) && !value.includes('\0')
    ? path.normalize(value) : null;
}

function displayTitle(value, fallback) {
  return typeof value === 'string'
    ? Array.from(value.replace(/[\u0000-\u001f\u007f-\u009f]/g, ' ').trim()).slice(0, 120).join('') || fallback
    : fallback;
}

function timestamp(value) {
  let time = value;
  if (typeof value === 'string' && /^\d{4}-\d{2}-\d{2}[T ].+(?:Z|[+-]\d{2}:\d{2})$/i.test(value)) {
    time = Date.parse(value.replace(' ', 'T'));
  }
  return Number.isSafeInteger(time) && time > 0 && time <= 8_640_000_000_000_000 ? time : null;
}

function nanoseconds(value) {
  return typeof value === 'number' && Number.isFinite(value)
    ? timestamp(Math.floor(value / 1_000_000)) : null;
}

function ledgerLaunch(file, filename, now) {
  const record = readJson(file);
  if (record?.schemaVersion !== 1 || !identifier(record.id) || filename !== record.id + '.json') return null;
  const startedAt = timestamp(record.startedAt);
  const observedAt = timestamp(record.observedAt);
  const endedAt = timestamp(record.endedAt);
  if (!startedAt || !observedAt || observedAt < startedAt
      || (endedAt !== null && (endedAt < startedAt || endedAt > observedAt))) return null;

  const live = activeStatuses.has(record.status) && !endedAt && now >= observedAt
    && now - observedAt <= maxHeartbeatAgeMs && processAlive(record.pid);
  const stopped = terminalStatuses.has(record.status) && endedAt !== null;
  return {
    id: record.id, conversationId: identifier(record.conversationId),
    projectRoot: absolutePath(record.projectRoot), cwd: absolutePath(record.cwd),
    title: displayTitle(record.title, '反重力协作'), model: modelName(record.model),
    status: live || stopped ? record.status : 'unknown', startedAt, endedAt, observedAt,
    parentId: identifier(record.parentId),
  };
}

function legacyLaunch(entry) {
  const receiptPath = absolutePath(entry?.path);
  if (!receiptPath) return null;
  const record = readJson(receiptPath);
  const stop = record?.agy_stop ?? record;
  if (stop?.schema_version !== 1 || !identifier(stop.conversation_id)) return null;
  const endedAt = timestamp(stop.observed_at_ms) ?? timestamp(stop.received_at) ?? nanoseconds(stop.received_unix_ns);
  const startedAt = timestamp(record.started_at) ?? nanoseconds(record.started_unix_ns);
  if (!endedAt || (startedAt !== null && startedAt > endedAt)) return null;

  const status = stop.success === true && (stop.status === 'completed'
    || ['model_stop', 'NO_TOOL_CALL'].includes(stop.termination_reason)) ? 'completed'
    : stop.success === false ? 'interrupted' : 'unknown';
  return {
    id: 'legacy-' + stop.conversation_id + '-' + endedAt, conversationId: stop.conversation_id,
    projectRoot: absolutePath(entry.projectRoot), cwd: absolutePath(entry.cwd) ?? absolutePath(entry.projectRoot),
    title: displayTitle(entry.title, '反重力协作'), model: modelName(stop.model), status,
    startedAt, endedAt, observedAt: endedAt, parentId: null,
  };
}

function readLaunches(dataDir, legacyReceipts, now, addCoverage) {
  const launches = [];
  if (dataDir) {
    const directory = path.join(dataDir, 'dashboard-agy');
    try {
      for (const file of fs.readdirSync(directory, { withFileTypes: true })) {
        if (!file.isFile() || !file.name.endsWith('.json')) continue;
        const launch = ledgerLaunch(path.join(directory, file.name), file.name, now);
        if (launch) launches.push(launch);
        else addCoverage('部分反重力派发记录无法识别。');
      }
    } catch (error) {
      if (error.code !== 'ENOENT') addCoverage('反重力派发记录暂时无法读取。');
    }
  }

  const legacy = new Map();
  for (const entry of Array.isArray(legacyReceipts) ? legacyReceipts : []) {
    const launch = legacyLaunch(entry);
    if (!launch) {
      addCoverage('部分指定的反重力历史回执无法读取或缺少会话关联。');
      continue;
    }
    if (launches.some(current => current.conversationId === launch.conversationId && current.endedAt
        && Math.abs(current.endedAt - launch.endedAt) <= 1)) continue;
    const previous = legacy.get(launch.id);
    if (!previous || (previous.startedAt === null && launch.startedAt !== null)) legacy.set(launch.id, launch);
  }

  return launches.concat([...legacy.values()]);
}

function nativeRoot(directory) {
  if (!absolutePath(directory)) return null;
  try {
    return fs.realpathSync(directory);
  } catch {
    return null;
  }
}

function isNativeFile(file) {
  return path.relative(file, fs.realpathSync(file)) === '' && fs.statSync(file).isFile();
}

function readTranscript(agyHome, conversationId) {
  const missing = { steps: new Map(), firstAt: null, partial: true };
  if (!agyHome || !conversationId) return missing;
  let empty = missing;
  const directory = path.join(agyHome, 'brain', conversationId, '.system_generated', 'logs');
  for (const name of ['transcript.jsonl', 'transcript_full.jsonl']) {
    const file = path.join(directory, name);
    try {
      if (!isNativeFile(file) || fs.statSync(file).size > maxTranscriptBytes) continue;
      const body = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
      const steps = new Map();
      let partial = false;
      let firstAt = null;
      for (const line of body.split(/\r?\n/)) {
        if (!line.trim()) continue;
        let row;
        try {
          row = JSON.parse(line);
        } catch {
          partial = true;
          continue;
        }
        const at = timestamp(row?.created_at);
        if (at !== null && (firstAt === null || at < firstAt)) firstAt = at;
        if (row?.type !== 'PLANNER_RESPONSE') continue;
        if (!Number.isSafeInteger(row.step_index) || row.step_index < 0) {
          partial = true;
          continue;
        }
        const previous = steps.get(row.step_index);
        const tokens = {};
        for (const [bucket, field] of Object.entries(tokenFields)) {
          const count = row[field];
          tokens[bucket] = Number.isSafeInteger(count) && count >= 0 ? count : previous?.tokens[bucket] ?? null;
        }
        steps.set(row.step_index, { at: at ?? previous?.at ?? null, model: modelName(row.model) ?? previous?.model ?? null, tokens });
      }
      if (steps.size) return { steps, firstAt, partial };
      if (empty === missing) empty = { steps, firstAt, partial };
    } catch {
      // App releases may publish either file. The two copies must never be added together.
    }
  }
  return empty;
}

async function openSummaries(agyHome, addCoverage) {
  if (!agyHome) return null;
  let db;
  try {
    const file = path.join(agyHome, 'conversation_summaries.db');
    if (!isNativeFile(file)) throw new Error('Unexpected conversation index path');
    const { DatabaseSync } = await import('node:sqlite');
    db = new DatabaseSync(file, { readOnly: true });
    const children = db.prepare(`
      SELECT conversation_id AS id, agent_name AS name, status, killed
      FROM conversation_summaries WHERE parent_conversation_id = ? LIMIT ${maxChildrenPerLaunch + 1}
    `);
    return { db, children };
  } catch {
    db?.close();
    addCoverage('反重力会话索引不可用，子任务未计入。');
    return null;
  }
}

function ownsStep(launch, at) {
  if (at === null) return false;
  // Native transcript times can be rounded down to the whole second.
  return (!launch.startedAt || at >= Math.floor(launch.startedAt / 1000) * 1000)
    && (!launch.endedAt || at <= launch.endedAt);
}

function tokenSummary(steps) {
  const tokens = { input: null, cacheRead: null, output: null, reasoning: null };
  let partial = steps.length === 0;
  let reasoningUnavailable = false;
  let model = null;
  let observedAt = null;
  for (const step of steps) {
    if (step.at !== null && (observedAt === null || step.at > observedAt)) {
      observedAt = step.at;
      model = step.model ?? model;
    }
    model ??= step.model;
    for (const key of Object.keys(tokens)) {
      const count = step.tokens[key];
      if (count === null) {
        if (key === 'reasoning') reasoningUnavailable = true;
        else partial = true;
        continue;
      }
      const sum = (tokens[key] ?? 0) + count;
      if (Number.isSafeInteger(sum)) tokens[key] = sum;
      else partial = true;
    }
  }
  return { tokens, partial, reasoningUnavailable, model, observedAt };
}

function taskFrom(launch, summary, incomplete, now) {
  const { id, projectRoot, cwd, title, status, startedAt, endedAt, parentId } = launch;
  const observedAt = launch.observedAt ?? summary.observedAt;
  const endpoint = endedAt ?? (activeStatuses.has(status) ? now : null);
  return {
    id, provider, projectRoot, cwd, title, model: launch.model ?? summary.model,
    status, startedAt, endedAt, observedAt,
    elapsedMs: startedAt !== null && endpoint !== null ? Math.max(0, endpoint - startedAt) : null,
    parentId, tokens: summary.tokens, incomplete,
  };
}

function childStatus(parentStatus, row) {
  if (row.killed === 1) return 'interrupted';
  if (!activeStatuses.has(parentStatus)) return 'unknown';
  if (row.status === 'CASCADE_RUN_STATUS_WAITING_FOR_USER') return 'waiting';
  if (row.status === 'CASCADE_RUN_STATUS_RUNNING') return 'running';
  return 'unknown';
}

export async function readAgyDashboard({ dataDir, agyHome, legacyReceipts, now = Date.now(), since = 0 }) {
  const messages = new Set();
  const addCoverage = message => messages.add(message);
  const launches = readLaunches(dataDir, legacyReceipts, now, addCoverage);
  const visible = launches.filter(launch => launch.observedAt >= since || activeStatuses.has(launch.status));
  const tasks = [];
  const knownConversations = new Map();
  for (const launch of launches) {
    if (!launch.conversationId) continue;
    if (!knownConversations.has(launch.conversationId)) knownConversations.set(launch.conversationId, []);
    knownConversations.get(launch.conversationId).push(launch);
  }
  for (const records of knownConversations.values()) {
    records.sort((a, b) => (b.startedAt ?? 0) - (a.startedAt ?? 0) || a.observedAt - b.observedAt);
  }

  const sourceRoot = nativeRoot(agyHome);
  const transcripts = new Map();
  const transcriptOf = id => {
    if (!transcripts.has(id)) transcripts.set(id, readTranscript(sourceRoot, id));
    return transcripts.get(id);
  };
  const catalog = visible.some(launch => launch.conversationId) ? await openSummaries(sourceRoot, addCoverage) : null;
  const childOwners = new Set(knownConversations.keys());
  // See newest routed run first when a conversation was resumed.
  visible.sort((a, b) => (b.startedAt ?? b.observedAt) - (a.startedAt ?? a.observedAt));
  try {
    for (const launch of visible) {
      const transcript = transcriptOf(launch.conversationId);
      const records = knownConversations.get(launch.conversationId) ?? [];
      const allSteps = [...transcript.steps.values()];
      const steps = allSteps.filter(step => step.at === null
        ? records.length === 1 : records.find(record => ownsStep(record, step.at)) === launch);
      const summary = tokenSummary(steps);
      const unknownAssignment = records.length > 1 && allSteps.some(step => step.at === null);
      const task = taskFrom(launch, summary, summary.partial || transcript.partial || unknownAssignment || !catalog, now);
      if (summary.reasoningUnavailable) addCoverage('部分反重力日志未提供独立推理 Token。');
      if (summary.partial || transcript.partial || unknownAssignment) addCoverage('部分反重力任务的本机会话用量不可用或不完整。');
      tasks.push(task);

      if (!catalog || !launch.conversationId) continue;
      const queue = [{ conversationId: launch.conversationId, parentId: task.id }];
      let descendants = 0;
      for (let index = 0; index < queue.length; index++) {
        const parent = queue[index];
        let children;
        try {
          children = catalog.children.all(parent.conversationId);
        } catch {
          task.incomplete = true;
          addCoverage('反重力子任务索引暂时无法读取。');
          break;
        }
        for (const child of children) {
          const conversationId = identifier(child.id);
          if (!conversationId || childOwners.has(conversationId)) continue;
          if (++descendants > maxChildrenPerLaunch) {
            task.incomplete = true;
            addCoverage('反重力子任务数量超出单次读取范围。');
            break;
          }
          const childTranscript = transcriptOf(conversationId);
          const childSteps = [...childTranscript.steps.values()].filter(step => step.at === null && records.length === 1
            || ownsStep(launch, step.at));
          // A resumed conversation's old descendants remain attached to their original launch.
          if (childTranscript.firstAt !== null && !ownsStep(launch, childTranscript.firstAt) && !childSteps.length) continue;
          if (childTranscript.firstAt === null && records.length > 1 && !childSteps.length) {
            task.incomplete = true;
            addCoverage('部分反重力子任务无法关联到一次具体启动。');
            continue;
          }
          childOwners.add(conversationId);
          const childSummary = tokenSummary(childSteps);
          const status = childStatus(launch.status, child);
          const childLaunch = {
            id: 'child-' + conversationId, projectRoot: launch.projectRoot, cwd: launch.cwd,
            title: displayTitle(child.name, '反重力子任务'), model: null, status,
            startedAt: childTranscript.firstAt, endedAt: null, observedAt: null, parentId: parent.parentId,
          };
          const childIncomplete = childSummary.partial || childTranscript.partial;
          if (childIncomplete) {
            task.incomplete = true;
            addCoverage('部分反重力子任务的本机会话用量不可用或不完整。');
          }
          if (childSummary.reasoningUnavailable) addCoverage('部分反重力日志未提供独立推理 Token。');
          tasks.push(taskFrom(childLaunch, childSummary, childIncomplete, now));
          queue.push({ conversationId, parentId: childLaunch.id });
        }
        if (descendants > maxChildrenPerLaunch) break;
      }
    }
  } finally {
    catalog?.db.close();
  }
  return { tasks, coverage: [...messages].map(message => ({ provider, message })) };
}
