// Runs install-app.sh on small stand-in bundles in temporary folders. No build, and nothing outside those folders.
import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, test } from 'node:test';

const script = path.join(import.meta.dirname, 'install-app.sh');
let temp, apps, home, trash;

beforeEach(() => {
  temp = fs.mkdtempSync(path.join(os.tmpdir(), 'ahi-'));
  [apps, home, trash] = ['Applications', 'home', 'trash'].map((name) => {
    fs.mkdirSync(path.join(temp, name));
    return path.join(temp, name);
  });
});
afterEach(() => fs.rmSync(temp, { recursive: true, force: true }));

function bundle(folder, id) {
  fs.mkdirSync(path.join(folder, 'Contents/MacOS'), { recursive: true });
  // A real program, so that codesign accepts the bundle and a test can run it. `sleep` plays the app.
  fs.copyFileSync('/bin/sleep', path.join(folder, 'Contents/MacOS/AgentHuddle'));
  fs.writeFileSync(path.join(folder, 'Contents/Info.plist'), `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>${id}</string>
<key>CFBundleExecutable</key><string>AgentHuddle</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>`);
}

const setName = (appName) => fs.writeFileSync(path.join(home, 'config.json'), JSON.stringify({ byFolder: {}, appName }));

function install() {
  const built = path.join(temp, 'built.app');
  fs.rmSync(built, { recursive: true, force: true });
  bundle(built, 'com.poonlabs.agent-huddle');
  // No LANG, as in a launch from another program.
  const { LANG, LC_ALL, LC_CTYPE, ...env } = process.env;
  const run = spawnSync(script, [], {
    encoding: 'utf8',
    env: { ...env, HUDDLE_BUILT: built, HUDDLE_APPLICATIONS: apps, HUDDLE_HOME: home, HUDDLE_TRASH: trash, HUDDLE_NO_OPEN: '1' },
  });
  return { code: run.status, text: run.stdout + run.stderr };
}
const installed = () => fs.readdirSync(apps).map((name) => name.normalize('NFC')).sort();

test('without a name it is Agent Huddle, and a second run replaces it', () => {
  assert.equal(install().code, 0);
  assert.equal(install().code, 0);
  assert.deepEqual(installed(), ['Agent Huddle.app']);
  assert.equal(fs.readdirSync(trash).length, 1);
});

for (const [name, file] of [
  ['ห้องพักนกฮูก', 'ห้องพักนกฮูก.app'], ['a/b:c', 'a-b-c.app'], ['..ซ่อน', 'ซ่อน.app'], ['...', 'Agent Huddle.app'],
  ['ทีม 👩‍💻 (1)+*[x]', 'ทีม 👩‍💻 (1)+*[x].app'], ['"$HOME" `id`', '"$HOME" `id`.app'],
]) {
  test(`the name ${name} works twice and keeps its spelling inside`, () => {
    setName(name);
    for (let i = 0; i < 2; i++) assert.equal(install().code, 0);
    assert.deepEqual(installed(), [file]);
    const plist = path.join(apps, file, 'Contents/Info.plist');
    assert.equal(execFileSync('plutil', ['-extract', 'CFBundleDisplayName', 'raw', plist], { encoding: 'utf8' }).trimEnd(), name);
    execFileSync('codesign', ['--verify', '--strict', path.join(apps, file)]);
  });
}

test('a long Thai name is cut between letters', () => {
  setName('ก่ำ'.repeat(40));
  assert.equal(install().code, 0);
  assert.match(installed()[0], /^(ก่ำ)+(ก่?)?\.app$/);
});

test('a change of upper and lower case is a rename, not a clash', () => {
  setName('Owl');
  install();
  setName('owl');
  assert.equal(install().code, 0);
  assert.deepEqual(installed(), ['owl.app']);
});

test('another app with that name is left alone', () => {
  bundle(path.join(apps, 'Notes.app'), 'com.example.notes');
  setName('Notes');
  const { code, text } = install();
  assert.equal(code, 1);
  assert.match(text, /มีแอปอื่นชื่อ Notes/);
  assert.deepEqual([installed(), fs.readdirSync(trash)], [['Notes.app'], []]);
});

test('a name the disk refuses leaves the old app in place', () => {
  setName('Good');
  install();
  setName('ก' + '\u0E48'.repeat(300));
  assert.notEqual(install().code, 0);
  assert.deepEqual([installed(), fs.readdirSync(trash)], [['Good.app'], []]);
});

test('a broken config counts as no name', () => {
  fs.writeFileSync(path.join(home, 'config.json'), 'not json');
  assert.equal(install().code, 0);
  assert.deepEqual(installed(), ['Agent Huddle.app']);
});

test('the running app is ended first, also after someone renamed it in the Finder', async () => {
  setName('café');
  install();
  const lock = path.join(home, 'broker.sock.lock');
  const program = path.join(apps, installed()[0], 'Contents/MacOS/AgentHuddle');
  const held = fs.openSync(lock, 'w');
  const app = spawn(program, ['60'], { stdio: ['ignore', 'ignore', 'ignore', held] });
  fs.closeSync(held);
  const gone = new Promise((resolve) => app.on('exit', () => resolve('gone')));
  fs.renameSync(path.join(apps, fs.readdirSync(apps)[0]), path.join(apps, 'Moved.app'));
  assert.equal(install().code, 0);
  assert.equal(await Promise.race([gone, new Promise((r) => setTimeout(r, 10000, 'running'))]), 'gone');
  assert.deepEqual(installed(), ['café.app']);
});

test('another program that has the lock file open is not touched', () => {
  const lock = fs.openSync(path.join(home, 'broker.sock.lock'), 'w');
  const other = spawn('/bin/sleep', ['60'], { stdio: ['ignore', 'ignore', 'ignore', lock] });
  fs.closeSync(lock);
  assert.equal(install().code, 0);
  assert.equal(other.exitCode, null);
  process.kill(other.pid, 0);
  other.kill();
});
