// End-to-end checks: the real `claude`, the real hook program and the headless broker, against a fake API.
//
//   node Tests/E2E/run.mjs [part of a case name]      "long wait" is skipped unless named
//
// Everything runs in a temporary folder with its own CLAUDE_CONFIG_DIR. No real session is touched.
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { startHost } from './host.mjs';

const repo = path.resolve(import.meta.dirname, '../..');
const temp = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'ahe2e-'));
const work = path.join(temp, 'work');
const config = path.join(temp, 'claude');
const desktop = path.join(temp, 'desktop');
const hookLog = path.join(temp, 'hooks');
const socket = path.join(temp, 's');
const shim = path.join(repo, '.build/debug/huddle-hook');
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const median = (list) => [...list].sort((a, b) => a - b)[Math.floor(list.length / 2)];

let env; // the whole environment of every `claude` and of the broker
let broker;

// MARK: set-up

function check(condition, message) {
  if (!condition) throw new Error(message);
}

function writeSettings({ withHook }) {
  // The wrapper keeps a copy of what the hook printed and how it exited, then passes the output on.
  const wrapper = path.join(temp, 'hook.sh');
  fs.writeFileSync(wrapper, `#!/bin/sh
log="${hookLog}/$$"
[ -x "${shim}" ] && HUDDLE_SOCKET="${socket}" "${shim}" --max-wait 3590 >"$log.out" 2>"$log.err"
echo $? >"$log.code"
cat "$log.out"
`, { mode: 0o755 });
  const logger = { type: 'command', command: `cat >> "${temp}/pretooluse.log"`, timeout: 10 };
  fs.writeFileSync(path.join(config, 'settings.json'), JSON.stringify({
    permissions: { defaultMode: 'default' },
    env: { ANTHROPIC_BASE_URL: env.ANTHROPIC_BASE_URL, ANTHROPIC_API_KEY: env.ANTHROPIC_API_KEY },
    hooks: {
      PreToolUse: [{ matcher: '*', hooks: [logger] }],
      ...(withHook && { PermissionRequest: [{ matcher: '*', hooks: [{ type: 'command', timeout: 3600, command: `exec "${wrapper}"` }] }] }),
    },
  }));
}

function setUp(port) {
  for (const folder of [work, config, desktop, path.join(desktop, 'account/org'), hookLog]) fs.mkdirSync(folder, { recursive: true });
  env = {
    HOME: process.env.HOME, USER: process.env.USER, TERM: 'xterm-256color', TMPDIR: process.env.TMPDIR ?? '/tmp',
    PATH: `/opt/homebrew/bin:${process.env.HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin`,
    CLAUDE_CONFIG_DIR: config, CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
    ANTHROPIC_BASE_URL: `http://127.0.0.1:${port}`, ANTHROPIC_API_KEY: 'fake-key-local-test',
    HUDDLE_HOME: path.join(temp, 'huddle'), HUDDLE_SOCKET: socket, HUDDLE_DESKTOP_SESSIONS: desktop,
  };
  fs.writeFileSync(path.join(config, '.claude.json'), JSON.stringify({
    hasCompletedOnboarding: true, customApiKeyResponses: { approved: ['fake-key-local-test'], rejected: [] },
    projects: { [work]: { hasTrustDialogAccepted: true, allowedTools: [] } },
  }));
  writeSettings({ withHook: true });
}

const claude = (...args) => {
  check(env.CLAUDE_CONFIG_DIR.startsWith(temp), 'refusing to run claude outside the temporary folder');
  return execFileSync('claude', args, { cwd: work, env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
};

async function startBroker() {
  const child = spawn(path.join(repo, '.build/debug/huddlectl'), ['serve'], { env, stdio: ['pipe', 'pipe', 'inherit'] });
  const b = { child, snapshot: { sessions: [], requests: [] }, everShown: new Set(), waiters: new Set(), answers: [] };
  readline.createInterface({ input: child.stdout }).on('line', (line) => {
    const message = JSON.parse(line);
    if (message.type === 'snapshot') {
      b.snapshot = message;
      for (const request of message.requests) b.everShown.add(request.session);
    }
    if (message.type === 'answer') b.answers.shift()?.(message.result);
    if (message.type === 'ready') b.ready = true;
    for (const waiter of b.waiters) waiter();
  });
  b.until = (what, find, limit = 20000) => new Promise((resolve, reject) => {
    const timer = setTimeout(() => { b.waiters.delete(look); reject(new Error(`timed out: ${what}`)); }, limit);
    const look = () => {
      const found = find();
      if (!found) return;
      clearTimeout(timer);
      b.waiters.delete(look);
      resolve(found);
    };
    b.waiters.add(look);
    look();
  });
  b.request = (session) => b.snapshot.requests.find((r) => r.session === session);
  b.open = (session) => b.until(`open request of ${session}`, () => {
    const request = b.request(session);
    return request?.phase === 'open' && request;
  });
  b.phase = (session, start, limit) => b.until(`phase ${start}`, () => b.request(session)?.phase.startsWith(start) && b.request(session), limit);
  // Answers after the arming delay, as a person would.
  b.answer = async (verb, request, rest = '') => {
    await sleep(600);
    return new Promise((resolve) => {
      b.answers.push(resolve);
      child.stdin.write(`${verb} ${request.id} ${request.digest} ${rest}\n`);
    });
  };
  b.stop = (signal) => new Promise((resolve) => {
    if (child.exitCode !== null || child.signalCode !== null) return resolve();
    child.on('exit', resolve);
    if (signal) child.kill(signal); else child.stdin.write('quit\n');
  });
  await b.until('broker ready', () => b.ready);
  return b;
}

// MARK: running sessions

let counter = 0;
const newFile = () => path.join(work, `file-${++counter}.txt`);

/** A session Claude Desktop would know, unless `desktopFile` is false. */
function host(prompt, options = {}) {
  const sessionId = crypto.randomUUID();
  if (options.desktopFile !== false) {
    const local = 'local_' + crypto.randomUUID();
    fs.writeFileSync(path.join(desktop, 'account/org', local + '.json'),
      JSON.stringify({ sessionId: local, cliSessionId: sessionId, title: `Desktop ${counter}`, originCwd: work }));
  }
  return { sessionId, run: startHost({ prompt, cwd: work, env, sessionId, ...options }) };
}

async function background(prompt) {
  const name = `bg-${++counter}`;
  claude('--bg', '--name', name, '--permission-mode', 'default', prompt);
  for (let i = 0; i < 40; i++) {
    const found = JSON.parse(claude('agents', '--json', '--all')).find((s) => s.name === name);
    if (found?.sessionId) return { sessionId: found.sessionId };
    await sleep(250);
  }
  throw new Error('the background session did not start');
}

/** The first tool_result in the session's transcript, as text. */
async function toolResult(sessionId) {
  for (let i = 0; i < 80; i++) {
    for (const file of fs.globSync(path.join(config, 'projects/*', sessionId + '.jsonl'))) {
      for (const line of fs.readFileSync(file, 'utf8').split('\n').filter(Boolean)) {
        let row;
        try { row = JSON.parse(line); } catch { continue; }
        const result = row.type === 'user' && Array.isArray(row.message?.content) && row.message.content.find((c) => c.type === 'tool_result');
        if (result) return JSON.stringify(result.content);
      }
    }
    await sleep(100);
  }
  throw new Error('no tool_result in the transcript');
}

/** What the hook program printed for each call since the last look. */
function hookOutputs() {
  const files = fs.readdirSync(hookLog).filter((f) => f.endsWith('.code'));
  const outputs = files.map((file) => {
    const base = path.join(hookLog, file.slice(0, -5));
    const read = (kind) => fs.readFileSync(`${base}.${kind}`, 'utf8');
    return { code: read('code').trim(), out: read('out'), err: read('err') };
  });
  for (const file of fs.readdirSync(hookLog)) fs.rmSync(path.join(hookLog, file));
  return outputs;
}
const silent = (o) => o.code === '0' && o.out === '' && o.err === '';

async function finish(run) {
  await run.result;
  run.end();
  const code = await run.exit;
  check(code === 0, `claude exited with ${code}: ${run.stderr}`);
  check(run.stderr === '', `stderr: ${run.stderr}`);
}

// MARK: cases

const cases = [];
const test = (name, body) => cases.push({ name, body });

for (const [kind, start] of [['host', host], ['--bg', background]]) {
  test(`${kind}: allow`, async () => {
    const file = newFile();
    const session = await start(`SCRIPT:write ${file}`);
    const request = await broker.open(session.sessionId);
    const row = broker.snapshot.sessions.find((s) => s.id === session.sessionId);
    check(row?.state === 'needsAnswer(1)', `row state is ${row?.state}`);
    check(kind === 'host' ? row.open.startsWith('claude://claude.ai/epitaxy/local_') : row.open.startsWith('claude attach '), `open is ${row.open}`);
    check(await broker.answer('allow', request) === 'sent', 'the answer was not sent');
    check((await toolResult(session.sessionId)).includes('File created'), 'the tool did not run');
    check(fs.existsSync(file), 'the file is missing');
    if (session.run) await finish(session.run);
    return row.open.replace(/[0-9a-f-]{8,}/, '…');
  });

  test(`${kind}: deny`, async () => {
    const file = newFile();
    const session = await start(`SCRIPT:write ${file}`);
    const request = await broker.open(session.sessionId);
    check(await broker.answer('deny', request, 'Not this file') === 'sent', 'the answer was not sent');
    const result = await toolResult(session.sessionId);
    check(result.includes('Not this file'), `the message is missing from: ${result}`);
    check(!fs.existsSync(file), 'the file exists');
    if (session.run) await finish(session.run);
    return result;
  });

  test(`${kind}: question`, async () => {
    const session = await start('SCRIPT:ask');
    const request = await broker.open(session.sessionId);
    const chosen = { 'Which color?': ['Blue'], 'Which sizes?': ['Small', 'Large'] };
    check(await broker.answer('answer', request, JSON.stringify(chosen)) === 'sent', 'the answer was not sent');
    const result = await toolResult(session.sessionId);
    check(result.includes('Which color?\\"=\\"Blue'), result);
    check(result.includes('Small, Large'), result);
    if (session.run) await finish(session.run);
    return result.slice(0, 130);
  });
}

test('terminal-like host without a Desktop file is still answerable', async () => {
  const file = newFile();
  const { sessionId, run } = host(`SCRIPT:write ${file}`, { desktopFile: false });
  const request = await broker.open(sessionId);
  check(await broker.answer('allow', request) === 'sent', 'the answer was not sent');
  await finish(run);
  check(fs.existsSync(file), 'the file is missing');
});

test('card answered first: closes within 2 s, a late answer writes nothing', async () => {
  hookOutputs();
  const file = newFile();
  const { sessionId, run } = host(`SCRIPT:write ${file}`, { card: 'allow', cardDelay: 1500 });
  const request = await broker.open(sessionId);
  const closed = await broker.phase(sessionId, 'resolvedElsewhere');
  const took = Date.now() - run.cardAnsweredAt;
  check(closed.phase.includes('true'), closed.phase);
  check(took <= 2000, `took ${took} ms`);
  const late = await broker.answer('deny', request);
  check(late.startsWith('alreadyClosed'), late);
  await finish(run);
  check(fs.existsSync(file), 'the late deny undid the card');
  const outputs = hookOutputs();
  check(outputs.length === 1 && silent(outputs[0]), JSON.stringify(outputs));
  return `closed after ${took} ms, late answer: ${late}, hook printed 0 bytes`;
});

test('card denied first', async () => {
  const file = newFile();
  const { sessionId, run } = host(`SCRIPT:write ${file}`, { card: 'deny', cardDelay: 1200 });
  const request = await broker.open(sessionId);
  await broker.phase(sessionId, 'resolvedElsewhere');
  const late = await broker.answer('allow', request);
  check(late.startsWith('alreadyClosed'), late);
  await finish(run);
  check(!fs.existsSync(file), 'the late allow undid the card');
  return late;
});

test('card allows a long command: closes when it starts, not when it ends', async () => {
  const { sessionId, run } = host(`SCRIPT:bash touch ${newFile()}; sleep 6`, { card: 'allow', cardDelay: 1000 });
  await broker.open(sessionId);
  await broker.phase(sessionId, 'resolvedElsewhere');
  const took = Date.now() - run.cardAnsweredAt;
  check(took <= 2000, `took ${took} ms`);
  await finish(run);
  return `closed after ${took} ms of a 6 s command`;
});

test('two sessions: allowing A leaves B untouched', async () => {
  const [fileA, fileB] = [newFile(), newFile()];
  const a = host(`SCRIPT:write ${fileA}`);
  const b = host(`SCRIPT:write ${fileB}`);
  const [requestA, requestB] = [await broker.open(a.sessionId), await broker.open(b.sessionId)];
  check(await broker.answer('allow', requestA) === 'sent', 'the answer was not sent');
  await finish(a.run);
  await sleep(1500);
  check(fs.existsSync(fileA) && !fs.existsSync(fileB), 'wrong files');
  check(broker.request(b.sessionId).phase === 'open', `B is ${broker.request(b.sessionId).phase}`);
  check(await broker.answer('deny', requestB) === 'sent', 'the answer was not sent');
  await finish(b.run);
  check(!fs.existsSync(fileB), 'B ran');
});

test('two requests of one session are told apart', async () => {
  const [fileA, fileB] = [newFile(), newFile()];
  const { sessionId, run } = host(`SCRIPT:write2 ${fileA} ${fileB}`);
  const answered = new Set();
  for (const verb of ['allow', 'deny']) {
    const target = verb === 'allow' ? fileA : fileB;
    const request = await broker.until(`request for ${path.basename(target)}`, () =>
      broker.snapshot.requests.find((r) => r.session === sessionId && r.phase === 'open' && r.fullText.includes(target)));
    check(!answered.has(request.id), 'same request twice');
    answered.add(request.id);
    check(await broker.answer(verb, request) === 'sent', 'the answer was not sent');
  }
  await finish(run);
  check(fs.existsSync(fileA) && !fs.existsSync(fileB), 'wrong files');
});

test('subagent request: shown on the parent, allow runs it', async () => {
  const file = newFile();
  const { sessionId, run } = host(`SCRIPT:agent ${file}`);
  const request = await broker.open(sessionId);
  check(request.agentType === 'general-purpose', `agent type is ${request.agentType}`);
  check(await broker.answer('allow', request) === 'sent', 'the answer was not sent');
  await finish(run);
  check(fs.existsSync(file), 'the file is missing');
});

test('subagent request answered on the card closes within 2 s', async () => {
  const { sessionId, run } = host(`SCRIPT:agent ${newFile()}`, { card: 'allow', cardDelay: 1200 });
  await broker.open(sessionId);
  await broker.phase(sessionId, 'resolvedElsewhere');
  const took = Date.now() - run.cardAnsweredAt;
  check(took <= 2000, `took ${took} ms`);
  await finish(run);
  return `closed after ${took} ms`;
});

test('unattended claude -p is released quickly and never shown', async () => {
  hookOutputs();
  const file = newFile();
  const { sessionId, run } = host(`SCRIPT:write ${file}`, { attended: false, desktopFile: false });
  await finish(run);
  check(!fs.existsSync(file), 'the file exists');
  check(!broker.everShown.has(sessionId), 'it was shown');
  check(run.resultAfter < 5000, `took ${run.resultAfter} ms`);
  const outputs = hookOutputs();
  check(outputs.length === 1 && silent(outputs[0]), JSON.stringify(outputs));
  return `whole run ${run.resultAfter} ms`;
});

test('the other hooks still fire', async () => {
  const log = fs.readFileSync(path.join(temp, 'pretooluse.log'), 'utf8');
  check(log.includes('"PreToolUse"') && log.includes('"AskUserQuestion"'), 'the logging PreToolUse hook did not run');
});

test('broker killed mid-request: the card still answers', async () => {
  hookOutputs();
  const file = newFile();
  const { sessionId, run } = host(`SCRIPT:write ${file}`, { card: 'allow', cardDelay: 2500 });
  await broker.open(sessionId);
  const killedAt = Date.now();
  await broker.stop('SIGKILL');
  let outputs = [];
  while (outputs.length === 0 && Date.now() - killedAt < 2000) { await sleep(10); outputs = hookOutputs(); }
  const left = Date.now() - killedAt;
  check(outputs.length === 1 && silent(outputs[0]), JSON.stringify(outputs));
  await finish(run);
  check(fs.existsSync(file), 'the file is missing');
  broker = await startBroker(); // also proves that the stale socket file is replaced
  return `hook left silently ${left} ms after the kill`;
});

test('quitting the broker lets go of open requests', async () => {
  hookOutputs();
  const { sessionId, run } = host(`SCRIPT:write ${newFile()}`, { card: 'allow', cardDelay: 2500 });
  await broker.open(sessionId);
  await broker.stop();
  check(!fs.existsSync(socket), 'the socket file is still there');
  await finish(run);
  const outputs = hookOutputs();
  check(outputs.length === 1 && silent(outputs[0]), JSON.stringify(outputs));
});

test('the app: SIGTERM lets go of open requests and quits', async () => {
  hookOutputs();
  await broker.stop();
  const app = spawn(path.join(repo, '.build/debug/AgentHuddleApp'), ['-mode', 'hidden'], { env, stdio: 'ignore' });
  const gone = new Promise((resolve) => app.on('exit', () => resolve(true)));
  try {
    for (let i = 0; i < 100 && !fs.existsSync(socket); i++) await sleep(50);
    const file = newFile();
    const { run } = host(`SCRIPT:write ${file}`, { card: 'allow', cardDelay: 6000 });
    await sleep(3500);
    const running = fs.readdirSync(hookLog).map((f) => path.extname(f));
    check(running.includes('.out') && !running.includes('.code'), `the hook is not waiting for the app: ${running}`);
    const asked = Date.now();
    app.kill('SIGTERM');
    check(await Promise.race([gone, sleep(4000)]), 'the app is still running 4 s after SIGTERM');
    const took = Date.now() - asked;
    let outputs = [];
    while (outputs.length === 0 && Date.now() - asked < 5000) { await sleep(10); outputs = hookOutputs(); }
    check(outputs.length === 1 && silent(outputs[0]), JSON.stringify(outputs));
    await finish(run);
    check(fs.existsSync(file), 'the card did not work after the app had gone');
    return `gone after ${took} ms`;
  } finally {
    app.kill('SIGKILL');
  }
});

test('broker down: the card answers with no notice and no delay', async () => {
  await broker.stop();
  hookOutputs();
  const times = { with: [], without: [] };
  for (let i = 0; i < 9; i++) {
    for (const kind of ['with', 'without']) {
      writeSettings({ withHook: kind === 'with' });
      const file = newFile();
      const { run } = host(`SCRIPT:write ${file}`, { card: 'allow' });
      await finish(run);
      check(fs.existsSync(file), 'the file is missing');
      check(!JSON.stringify(run.events).toLowerCase().includes('hook error'), 'a hook notice was shown');
      if (i > 0) times[kind].push(run.resultAfter); // the first pair warms the caches
    }
  }
  writeSettings({ withHook: true });
  const outputs = hookOutputs();
  check(outputs.length === 9 && outputs.every(silent), JSON.stringify(outputs));
  const [withHook, without] = [median(times.with), median(times.without)];
  check(withHook - without <= 100, `with hook ${withHook} ms, without ${without} ms`);
  return `median run ${withHook} ms with the hook, ${without} ms without, n=8 each`;
});

test('broker down: the hook program alone leaves in under 50 ms', async () => {
  await broker.stop();
  const input = JSON.stringify({ hook_event_name: 'PermissionRequest', session_id: 'x', tool_name: 'Bash', tool_input: {} });
  const times = [];
  for (let i = 0; i < 41; i++) {
    const start = performance.now();
    const result = spawnSync(shim, ['--max-wait', '3590'], { input, env: { HUDDLE_SOCKET: socket } });
    if (i > 0) times.push(performance.now() - start);
    check(result.status === 0 && result.stdout.length === 0 && result.stderr.length === 0, 'it was not silent');
  }
  const [mid, max] = [median(times), Math.max(...times)];
  check(max < 50, `slowest ${max.toFixed(1)} ms`);
  return `median ${mid.toFixed(1)} ms, slowest ${max.toFixed(1)} ms, n=40`;
});

// Longer than the 600 s that Claude gives a hook by default. Runs only when asked for by name.
test('long wait: a request is still answered after 11 minutes', async () => {
  const file = newFile();
  const { sessionId, run } = host(`SCRIPT:write ${file}`);
  const request = await broker.open(sessionId);
  await sleep(11 * 60 * 1000);
  check(await broker.answer('allow', request) === 'sent', 'the answer was not sent');
  await finish(run);
  check(fs.existsSync(file), 'the file is missing');
});

// MARK: main

console.log('swift build');
execFileSync('swift', ['build'], { cwd: repo, stdio: ['ignore', 'ignore', 'inherit'] });
const api = spawn(process.execPath, [path.join(import.meta.dirname, 'fake-api.mjs')], { stdio: ['ignore', 'pipe', 'inherit'] });
const [port] = await new Promise((resolve) => api.stdout.once('data', (d) => resolve(String(d).match(/\d+/))));
setUp(port);
let failed = 0;
try {
  broker = await startBroker();
  const wanted = process.argv[2];
  for (const { name, body } of cases.filter((c) => (wanted ? c.name.includes(wanted) : !c.name.startsWith('long wait')))) {
    const started = Date.now();
    try {
      const note = await body();
      console.log(`ok    ${name} (${((Date.now() - started) / 1000).toFixed(1)} s)${note ? `\n        ${note}` : ''}`);
    } catch (error) {
      failed++;
      console.log(`FAIL  ${name}\n        ${error.message}`);
    }
  }
} finally {
  await broker?.stop();
  try { claude('daemon', 'stop', '--any'); } catch {}
  api.kill();
  if (process.env.KEEP) console.log('kept', temp); else fs.rmSync(temp, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
console.log(failed ? `${failed} failed` : 'all passed');
process.exit(failed ? 1 : 0);
