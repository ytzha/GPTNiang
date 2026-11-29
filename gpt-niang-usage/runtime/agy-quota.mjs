import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { atomicJson } from './usage.mjs';

const bucketWindows = [
  ['gemini-5h', 'gemini', 300],
  ['gemini-weekly', 'gemini', 10080],
  ['3p-5h', 'thirdParty', 300],
  ['3p-weekly', 'thirdParty', 10080]
];
const maxResetSeconds = 253402271999;
const partialQuotaWaitMs = 750;
const unavailable = '未读取到反重力额度，请检查 CLI 登录';
const timedOut = '反重力额度查询超时';
const readFailed = '反重力额度查询失败';

const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
const validPercent = value => typeof value === 'number' && Number.isFinite(value) && value >= 0 && value <= 100;

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
  } catch {
    return null;
  }
}

function resetSeconds(timestamp) {
  if (typeof timestamp !== 'string' || !/^\d{4}-\d{2}-\d{2}T.+(?:Z|[+-]\d{2}:\d{2})$/i.test(timestamp)) return null;
  const seconds = Math.floor(Date.parse(timestamp) / 1000);
  return seconds > 0 && seconds <= maxResetSeconds ? seconds : null;
}

export function normalizeAgyQuota(payload) {
  const windows = [];
  for (const [key, group, minutes] of bucketWindows) {
    const bucket = payload?.quota?.[key];
    const fraction = bucket?.remaining_fraction;
    if (bucket?.disabled === true || typeof fraction !== 'number' || !Number.isFinite(fraction)
        || fraction < 0 || fraction > 1) continue;
    const remaining = fraction * 100;
    windows.push({ kind: 'timed', group, minutes, used: 100 - remaining, remaining, resetsAt: resetSeconds(bucket.reset_time) });
  }
  return windows;
}

export function resolveAgyExecutable(env = process.env, widgetDataDir) {
  const isFile = file => {
    try { return fs.statSync(file).isFile(); } catch { return false; }
  };
  const appData = env.LOCALAPPDATA ?? env.LocalAppData;
  // The installer stores the physical state path. A CLI installed from a
  // packaged shell can share its LocalCache\Local folder with that state.
  const cacheState = typeof widgetDataDir === 'string'
    && path.isAbsolute(widgetDataDir)
    && /[\\/]LocalCache[\\/]Local[\\/]GPTNiangUsage[\\/]state[\\/]?$/i.test(widgetDataDir);
  const cacheAppData = cacheState ? path.resolve(widgetDataDir, '..', '..') : null;
  for (const directory of new Set([appData, cacheAppData])) {
    if (!directory) continue;
    const installed = path.join(directory, 'agy', 'bin', 'agy.exe');
    if (isFile(installed)) return installed;
  }
  for (const part of (env.PATH ?? env.Path ?? '').split(';')) {
    const directory = part.trim().replace(/^"(.*)"$/, '$1');
    if (!directory) continue;
    const executable = path.join(directory, 'agy.exe');
    if (isFile(executable)) return executable;
  }
  return null;
}

function statusLineEnvironment(env) {
  const systemRoot = env.SystemRoot ?? env.WINDIR;
  if (!systemRoot) return env;

  // Scheduled launches may not have the Windows PowerShell folder on PATH.
  const childEnv = { ...env };
  const pathKey = Object.keys(childEnv).find(key => key.toLowerCase() === 'path') ?? 'Path';
  const shellDirectory = path.win32.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0');
  childEnv[pathKey] = [shellDirectory, childEnv[pathKey]].filter(Boolean).join(';');
  return childEnv;
}

function statusLineCommand(output) {
  const destination = "'" + output.replaceAll("'", "''") + "'";
  const bucketKeys = bucketWindows.map(([key]) => "'" + key + "'").join(', ');
  const code = [
    "$ErrorActionPreference = 'Stop'",
    '$state = [Console]::In.ReadToEnd() | ConvertFrom-Json',
    '$quota = @{}',
    'foreach ($key in @(' + bucketKeys + ')) {',
    '  $bucket = $state.quota.$key',
    '  if ($null -ne $bucket.remaining_fraction -and $bucket.disabled -ne $true) {',
    '    $quota[$key] = @{remaining_fraction=$bucket.remaining_fraction; reset_time=$bucket.reset_time}',
    '  }',
    '}',
    'if ($quota.Count) {',
    '  $json = @{quota=$quota} | ConvertTo-Json -Depth 4 -Compress',
    '  [IO.File]::WriteAllText(' + destination + ', $json, [Text.UTF8Encoding]::new($false))',
    '}',
    "[Console]::WriteLine('quota')"
  ].join('\r\n');
  return 'powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand ' + Buffer.from(code, 'utf16le').toString('base64');
}

export async function queryAgyQuota({
  platform = process.platform,
  env = process.env,
  widgetDataDir = readJson(new URL('../installation.json', import.meta.url))?.dataDir,
  resolveExecutable = resolveAgyExecutable,
  spawnCli = spawn,
  timeoutMs = 15000,
  pollMs = 150
} = {}) {
  if (platform !== 'win32') return { windows: [], error: '当前系统不支持反重力额度查询' };
  const executable = resolveExecutable(env, widgetDataDir);
  if (!executable) return { windows: [], error: '未找到 Antigravity CLI' };

  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'gpt-niang-agy-quota-'));
  const output = path.join(directory, 'quota.json');
  let child;
  let childFinished;
  let exited = false;
  let launchFailed = false;
  try {
    const settings = {
      altScreenMode: 'never',
      statusLine: { type: 'command', enabled: true, command: statusLineCommand(output) }
    };
    // /usage is a native local command. Keeping the stdin pipe open lets the
    // status-line callback finish while the terminal is hidden.
    child = spawnCli(executable, ['--settings', JSON.stringify(settings), '--prompt-interactive', '/usage'], {
      cwd: directory, env: statusLineEnvironment(env), windowsHide: true, stdio: ['pipe', 'ignore', 'ignore']
    });
    childFinished = new Promise(resolve => {
      child.once('exit', () => { exited = true; resolve(); });
      child.once('error', () => { exited = true; launchFailed = true; resolve(); });
    });
    child.stdin?.on('error', () => {});

    let deadline = performance.now() + timeoutMs;
    let windows = [];
    while (true) {
      const observed = normalizeAgyQuota(readJson(output));
      // Some accounts lack a quota group. Allow a brief wait for the full payload.
      if (observed.length && !windows.length) deadline = Math.min(deadline, performance.now() + partialQuotaWaitMs);
      if (observed.length >= windows.length) windows = observed;
      const remaining = deadline - performance.now();
      if (windows.length && (windows.length === bucketWindows.length || exited || remaining <= 0)) return { windows };
      if (exited) return { windows: [], error: launchFailed ? readFailed : unavailable };
      if (remaining <= 0) return { windows: [], error: timedOut };
      await pause(Math.min(pollMs, remaining));
    }
  } catch {
    return { windows: [], error: readFailed };
  } finally {
    if (child) {
      child.stdin?.destroy();
      if (!exited) {
        try { child.kill(); } catch {}
        let grace;
        await Promise.race([childFinished, new Promise(resolve => { grace = setTimeout(resolve, 300); })]);
        clearTimeout(grace);
        if (!exited) child.unref?.();
      }
    }
    // Wait briefly for the Windows process to release its current directory.
    // Only the probe's own output and empty directory are removed.
    for (let attempt = 0; attempt < 3; attempt++) {
      try { fs.unlinkSync(output); } catch {}
      try { fs.rmdirSync(directory); break; } catch {
        if (attempt < 2) await pause(50);
      }
    }
  }
}

function cachedSnapshot(snapshot) {
  if (snapshot?.ok !== true || !Number.isFinite(snapshot.observedAt) || !Array.isArray(snapshot.windows)) return null;
  const windows = snapshot.windows.filter(window =>
    window?.kind === 'timed' && bucketWindows.some(([, group, minutes]) =>
      (window.group === undefined ? 'gemini' : window.group) === group && window.minutes === minutes)
      && validPercent(window.used) && validPercent(window.remaining)
  ).map(({ kind, group = 'gemini', minutes, used, remaining, resetsAt }) => ({
    kind, group, minutes, used, remaining,
    resetsAt: Number.isSafeInteger(resetsAt) && resetsAt > 0 && resetsAt <= maxResetSeconds ? resetsAt : null
  }));
  return windows.length ? { observedAt: snapshot.observedAt, windows } : null;
}

export async function refreshAgyQuotaSnapshot(file, { query = queryAgyQuota, now = Date.now } = {}) {
  let result;
  try { result = await query(); } catch { result = { windows: [], error: readFailed }; }
  const checkedAt = now();
  const fresh = result.windows.length > 0;
  const observed = fresh ? { observedAt: checkedAt, windows: result.windows } : cachedSnapshot(readJson(file));
  const next = {
    ok: observed !== null,
    queryOk: fresh,
    observedAt: observed?.observedAt ?? null,
    checkedAt,
    windows: observed?.windows ?? [],
    ...(!fresh && { error: result.error ?? unavailable })
  };
  atomicJson(file, next);
  return next;
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  if (process.argv.length !== 3) {
    console.error('用法：node runtime/agy-quota.mjs <额度快照路径>');
    process.exitCode = 2;
  } else {
    try {
      const result = await refreshAgyQuotaSnapshot(path.resolve(process.argv[2]));
      if (!result.queryOk) process.exitCode = 1;
    } catch {
      console.error('无法保存反重力额度快照');
      process.exitCode = 1;
    }
  }
}
