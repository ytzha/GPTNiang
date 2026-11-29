import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { normalizeAgyQuota, queryAgyQuota, refreshAgyQuotaSnapshot, resolveAgyExecutable } from '../runtime/agy-quota.mjs';

const payload = (fiveHour, weekly) => ({ quota: { 'gemini-5h': fiveHour, 'gemini-weekly': weekly } });
const window = (minutes, remaining, resetsAt = null, group = 'gemini') =>
  ({ kind: 'timed', group, minutes, used: 100 - remaining, remaining, resetsAt });

test('reads Gemini’s two timed periods, including a genuine zero and full quota', () => {
  const reset = '2026-12-04T09:33:44.970Z';
  assert.deepEqual(normalizeAgyQuota(payload(
    { remaining_fraction: 0, reset_time: '1970-01-01T00:00:00.000Z' },
    { remaining_fraction: 1, reset_time: reset }
  )), [window(300, 0), window(10080, 100, Math.floor(Date.parse(reset) / 1000))]);
});

test('reads Claude and GPT as a separate shared group and clears placeholder reset times', () => {
  const reset = '2026-12-04T09:33:44.970Z';
  assert.deepEqual(normalizeAgyQuota({ quota: {
    'gemini-5h': { remaining_fraction: 0.5 },
    'gemini-weekly': { remaining_fraction: 0.25 },
    '3p-5h': { remaining_fraction: 1, reset_time: '1970-01-01T00:00:00Z' },
    '3p-weekly': { remaining_fraction: 0, reset_time: reset }
  } }), [
    window(300, 50),
    window(10080, 25),
    window(300, 100, null, 'thirdParty'),
    window(10080, 0, Math.floor(Date.parse(reset) / 1000), 'thirdParty')
  ]);
});

test('ignores absent, disabled, out-of-bounds and nonnumeric buckets', () => {
  for (const invalid of [null, {}, { remaining_fraction: null }, { remaining_fraction: -0.5 },
      { remaining_fraction: 1.0001 }, { remaining_fraction: Infinity },
      { remaining_fraction: '0.97' }, { remaining_fraction: 0, disabled: true }]) {
    assert.deepEqual(normalizeAgyQuota(payload(invalid, invalid)), []);
  }
  const result = normalizeAgyQuota({ quota: {
    '3p-weekly': { remaining_fraction: 1, disabled: true },
    'unknown-5h': { remaining_fraction: 1 },
    'gemini-5h': { remaining_fraction: 0.4375, reset_time: 'tomorrow' }
  } });
  assert.deepEqual(result, [window(300, 43.75)]);
});

test('resolves a packaged CLI from the installed physical state root outside the packaged shell', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gpt-niang-agy-path-'));
  const local = path.join(dir, 'AppData', 'Local');
  const cachedLocal = path.join(local, 'Packages', 'Codex_Test', 'LocalCache', 'Local');
  const widgetDataDir = path.join(cachedLocal, 'GPTNiangUsage', 'state');
  const cacheAgy = path.join(cachedLocal, 'agy', 'bin', 'agy.exe');
  const normalAgy = path.join(local, 'agy', 'bin', 'agy.exe');
  const env = { LOCALAPPDATA: local, PATH: '' };
  try {
    fs.mkdirSync(path.dirname(cacheAgy), { recursive: true });
    fs.writeFileSync(cacheAgy, '');
    assert.equal(resolveAgyExecutable(env), null);
    assert.equal(resolveAgyExecutable(env, widgetDataDir), cacheAgy);
    assert.equal(resolveAgyExecutable(env, path.join(cachedLocal, 'OtherApp', 'state')), null);
    fs.mkdirSync(path.dirname(normalAgy), { recursive: true });
    fs.writeFileSync(normalAgy, '');
    assert.equal(resolveAgyExecutable(env, widgetDataDir), normalAgy);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

function fakeChild() {
  const child = new EventEmitter();
  child.stdin = new EventEmitter();
  child.stdin.destroy = () => { child.stdinClosed = true; };
  child.killedTimes = 0;
  child.kill = () => { child.killedTimes++; child.emit('exit', null); };
  return child;
}

test('uses a hidden native /usage session and terminates only its own process', async () => {
  const child = fakeChild();
  const env = { SystemRoot: 'X:\\Windows System', PATH: 'X:\\Windows System\\System32' };
  const result = await queryAgyQuota({
    platform: 'win32', env, resolveExecutable: () => 'mock-agy.exe', timeoutMs: 500, pollMs: 5,
    spawnCli(executable, args, options) {
      assert.equal(executable, 'mock-agy.exe');
      assert.deepEqual(args.slice(2), ['--prompt-interactive', '/usage']);
      assert.equal(args[0], '--settings');
      assert.deepEqual(options.stdio, ['pipe', 'ignore', 'ignore']);
      assert.equal(options.windowsHide, true);
      assert.equal(options.env.PATH, 'X:\\Windows System\\System32\\WindowsPowerShell\\v1.0;' + env.PATH);
      assert.equal(env.PATH, 'X:\\Windows System\\System32');
      const statusLine = JSON.parse(args[1]).statusLine;
      assert.equal(statusLine.enabled, true);
      assert.match(statusLine.command, /^powershell\.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand /);
      const callback = Buffer.from(statusLine.command.split(' ').at(-1), 'base64').toString('utf16le');
      assert.match(callback, /@\('gemini-5h', 'gemini-weekly', '3p-5h', '3p-weekly'\)/);
      const file = path.join(options.cwd, 'quota.json');
      fs.writeFileSync(file, '{"quota":');
      setTimeout(() => fs.writeFileSync(file, JSON.stringify(payload({ remaining_fraction: 0.95 }))), 15);
      setTimeout(() => fs.writeFileSync(file, JSON.stringify({ quota: {
        'gemini-5h': { remaining_fraction: 0.95 },
        'gemini-weekly': { remaining_fraction: 0.8 },
        '3p-5h': { remaining_fraction: 0.6 },
        '3p-weekly': { remaining_fraction: 0.75 }
      } })), 30);
      return child;
    }
  });
  assert.deepEqual(result.windows, [
    window(300, 95), window(10080, 80),
    window(300, 60, null, 'thirdParty'), window(10080, 75, null, 'thirdParty')
  ]);
  assert.equal(child.killedTimes, 1);
  assert.equal(child.stdinClosed, true);
});

test('times out and stops the child when no quota appears', async () => {
  const child = fakeChild();
  const result = await queryAgyQuota({
    platform: 'win32', resolveExecutable: () => 'mock-agy.exe',
    spawnCli: () => child, timeoutMs: 25, pollMs: 5
  });
  assert.deepEqual(result, { windows: [], error: '反重力额度查询超时' });
  assert.equal(child.killedTimes, 1);
  assert.equal(child.stdinClosed, true);
});

test('a failed refresh preserves the previous valid observation and exposes a safe status', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gpt-niang-agy-test-'));
  const file = path.join(dir, 'quota.json');
  try {
    const windows = [window(10080, 0), window(300, 90, null, 'thirdParty')];
    const fresh = await refreshAgyQuotaSnapshot(file, { query: async () => ({ windows }), now: () => 100 });
    assert.deepEqual(fresh, { ok: true, queryOk: true, observedAt: 100, checkedAt: 100, windows });
    const failed = await refreshAgyQuotaSnapshot(file, {
      query: async () => { throw new Error('do-not-publish-process-output'); }, now: () => 200
    });
    assert.deepEqual(failed, {
      ok: true, queryOk: false, observedAt: 100, checkedAt: 200, error: '反重力额度查询失败', windows
    });
    assert.deepEqual(JSON.parse(fs.readFileSync(file, 'utf8')), failed);
    const newWindows = [window(300, 36)];
    const refreshed = await refreshAgyQuotaSnapshot(file, { query: async () => ({ windows: newWindows }), now: () => 300 });
    assert.deepEqual(refreshed, { ok: true, queryOk: true, observedAt: 300, checkedAt: 300, windows: newWindows });
  } finally {
    try { fs.unlinkSync(file); } catch {}
    fs.rmdirSync(dir);
  }
});

test('maps an ungrouped cached snapshot to Gemini if its first upgraded refresh fails', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gpt-niang-agy-test-'));
  const file = path.join(dir, 'quota.json');
  const oldWindow = { kind: 'timed', minutes: 300, used: 16, remaining: 84, resetsAt: 0 };
  try {
    fs.writeFileSync(file, JSON.stringify({
      ok: true, observedAt: 100, windows: [oldWindow, { ...oldWindow, group: 'unknown' }]
    }));
    const result = await refreshAgyQuotaSnapshot(file, {
      query: async () => ({ windows: [], error: '反重力额度查询超时' }), now: () => 200
    });
    assert.deepEqual(result, {
      ok: true, queryOk: false, observedAt: 100, checkedAt: 200, error: '反重力额度查询超时',
      windows: [window(300, 84)]
    });
  } finally {
    try { fs.unlinkSync(file); } catch {}
    fs.rmdirSync(dir);
  }
});

test('a failed first refresh shows no fabricated quota or observation time', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gpt-niang-agy-test-'));
  const file = path.join(dir, 'quota.json');
  try {
    const result = await refreshAgyQuotaSnapshot(file, {
      query: async () => ({ windows: [], error: '未找到 Antigravity CLI' }), now: () => 400
    });
    assert.deepEqual(result, {
      ok: false, queryOk: false, observedAt: null, checkedAt: 400, windows: [], error: '未找到 Antigravity CLI'
    });
  } finally {
    try { fs.unlinkSync(file); } catch {}
    fs.rmdirSync(dir);
  }
});
