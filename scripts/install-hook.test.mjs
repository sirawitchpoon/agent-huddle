import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { HOOK_ENTRY, run } from './install-hook.mjs'

const SCRIPT = fileURLToPath(new URL('./install-hook.mjs', import.meta.url))
const DRY_LINE = 'ยังไม่ได้แก้ไฟล์ ถ้าโอเคให้รันซ้ำด้วย --apply'

const command = (cmd) => [{ type: 'command', command: cmd }]
const withHooks = () => ({
  model: 'opus',
  env: { EXAMPLE: 'ค่าทดสอบ' },
  hooks: {
    PreToolUse: [{ matcher: 'Bash', hooks: command('node gate.mjs') }],
    Stop: [{ hooks: command('node stop.mjs') }],
    Notification: [{ hooks: command('say done') }],
  },
  theme: 'dark',
})
const withoutHooks = () => ({ model: 'opus', permissions: { allow: [] } })
const text = (data) => JSON.stringify(data, null, 2) + '\n'

// Every test gets its own directory, which also serves as HOME so no real file is reachable.
function sandbox(t, content = text(withHooks())) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'huddle-hook-test-'))
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }))
  const file = path.join(dir, 'settings.json')
  fs.writeFileSync(file, content)
  const cli = (...args) =>
    spawnSync(process.execPath, [SCRIPT, '--settings', file, ...args], {
      env: { ...process.env, HOME: dir },
      encoding: 'utf8',
    })
  const install = () => cli('--apply', '--allow-missing-binary')
  const read = () => fs.readFileSync(file)
  const backups = () => fs.readdirSync(dir).filter((n) => n.startsWith('settings.json.bak-huddle-'))
  return { dir, file, cli, install, read, backups }
}

function ok(result) {
  assert.equal(result.status, 0, result.stderr)
  return result.stdout
}

test('dry run prints a diff and writes nothing', (t) => {
  const s = sandbox(t)
  const before = s.read()
  const out = ok(s.cli())
  assert.match(out, /^--- .*settings\.json\n\+\+\+ .*settings\.json\n@@ /)
  assert.match(out, /^\+ +"PermissionRequest": \[$/m)
  assert.ok(out.includes(DRY_LINE))
  assert.deepEqual(s.read(), before)
  assert.deepEqual(fs.readdirSync(s.dir), ['settings.json'])
})

for (const [name, data] of [['with hooks', withHooks()], ['without hooks', withoutHooks()]]) {
  test(`apply then uninstall is byte-identical, ${name}`, (t) => {
    const s = sandbox(t, text(data))
    const before = s.read()
    ok(s.install())
    const installed = JSON.parse(s.read())
    assert.deepEqual(installed.hooks.PermissionRequest, [HOOK_ENTRY])
    ok(s.cli('--uninstall', '--apply'))
    assert.deepEqual(s.read(), before)
  })
}

test('the installed entry is exactly the agreed one', () => {
  const bin = '$HOME/Library/Application Support/AgentHuddle/bin/huddle-hook'
  assert.deepEqual(HOOK_ENTRY, {
    matcher: '*',
    hooks: [{ type: 'command', timeout: 3600, command: `[ -x "${bin}" ] && exec "${bin}" --max-wait 3590 || exit 0` }],
  })
})

test('the installed command exits 0 silently when the binary is missing', (t) => {
  const s = sandbox(t)
  const result = spawnSync('/bin/sh', ['-c', HOOK_ENTRY.hooks[0].command], { env: { HOME: s.dir }, encoding: 'utf8' })
  assert.equal(result.status, 0)
  assert.equal(result.stdout + result.stderr, '')
})

test('every other setting and hook entry stays the same', (t) => {
  const s = sandbox(t)
  ok(s.install())
  const installed = JSON.parse(s.read())
  delete installed.hooks.PermissionRequest
  assert.deepEqual(installed, withHooks())
})

test('second apply is a no-op', (t) => {
  const s = sandbox(t)
  ok(s.install())
  const once = s.read()
  assert.match(ok(s.install()), /ติดตั้งอยู่แล้ว/)
  assert.deepEqual(s.read(), once)
  assert.equal(s.backups().length, 1)
})

test('uninstall is a dry run unless --apply is given', (t) => {
  const s = sandbox(t)
  ok(s.install())
  const installed = s.read()
  const out = ok(s.cli('--uninstall'))
  assert.match(out, /^- +"PermissionRequest": \[$/m)
  assert.ok(out.includes(DRY_LINE))
  assert.deepEqual(s.read(), installed)
})

test('uninstall without an install changes nothing', (t) => {
  const s = sandbox(t)
  const before = s.read()
  assert.match(ok(s.cli('--uninstall', '--apply')), /ไม่ได้ติดตั้งอยู่/)
  assert.deepEqual(s.read(), before)
  assert.equal(s.backups().length, 0)
})

test('uninstall removes only our hook, even inside a shared group', (t) => {
  const other = { matcher: 'Edit', hooks: command('other.sh') }
  const shared = { matcher: '*', hooks: [...HOOK_ENTRY.hooks, ...command('mine.sh')] }
  const data = withHooks()
  data.hooks.PermissionRequest = [other, shared, HOOK_ENTRY]
  const s = sandbox(t, text(data))
  ok(s.cli('--uninstall', '--apply'))
  data.hooks.PermissionRequest = [other, { matcher: '*', hooks: command('mine.sh') }]
  assert.deepEqual(JSON.parse(s.read()), data)
})

test('backup equals the original and keeps the mode', (t) => {
  const s = sandbox(t)
  fs.chmodSync(s.file, 0o640)
  const before = s.read()
  ok(s.install())
  const [backup] = s.backups()
  assert.match(backup, /^settings\.json\.bak-huddle-\d{4}-\d\d-\d\dT\d\d-\d\d-\d\d\.\d{3}Z$/)
  assert.deepEqual(fs.readFileSync(path.join(s.dir, backup)), before)
  assert.equal(fs.statSync(path.join(s.dir, backup)).mode & 0o7777, 0o640)
  assert.equal(fs.statSync(s.file).mode & 0o7777, 0o640)
  assert.deepEqual(fs.readdirSync(s.dir).sort(), ['settings.json', backup])
})

test('a symlinked settings file stays a symlink and the real file is written', (t) => {
  const s = sandbox(t)
  const dotfiles = path.join(s.dir, 'dotfiles')
  fs.mkdirSync(dotfiles)
  const target = path.join(dotfiles, 'claude-settings.json')
  fs.renameSync(s.file, target)
  fs.symlinkSync(target, s.file)
  const before = fs.readFileSync(target)

  ok(s.install())
  assert.ok(fs.lstatSync(s.file).isSymbolicLink())
  assert.deepEqual(JSON.parse(fs.readFileSync(target)).hooks.PermissionRequest, [HOOK_ENTRY])
  ok(s.cli('--uninstall', '--apply'))
  assert.ok(fs.lstatSync(s.file).isSymbolicLink())
  assert.deepEqual(fs.readFileSync(target), before)
  assert.deepEqual(fs.readdirSync(dotfiles), ['claude-settings.json'])
})

const foreign = withHooks()
foreign.hooks.PermissionRequest = [{ matcher: '*', hooks: command('other-approver') }]

for (const [name, content, message] of [
  ['invalid JSON', '{ "model": ', /ไม่ใช่ JSON/],
  ['4-space indent', JSON.stringify(withHooks(), null, 4) + '\n', /รูปแบบเดิม/],
  ['no trailing newline', JSON.stringify(withHooks(), null, 2), /รูปแบบเดิม/],
  ['CRLF line endings', text(withHooks()).replaceAll('\n', '\r\n'), /รูปแบบเดิม/],
  ['a foreign PermissionRequest hook', text(foreign), /ของอย่างอื่น/],
  ['hooks of the wrong type', text({ hooks: [] }), /โครงสร้าง/],
]) {
  test(`refuses ${name} and leaves the bytes unchanged`, (t) => {
    const s = sandbox(t, content)
    const before = s.read()
    for (const result of [s.cli(), s.install()]) {
      assert.equal(result.status, 1)
      assert.match(result.stderr, message)
    }
    assert.deepEqual(s.read(), before)
    assert.deepEqual(fs.readdirSync(s.dir), ['settings.json'])
  })
}

test('refuses --apply while the binary is missing, then accepts it once present', (t) => {
  const s = sandbox(t)
  const before = s.read()
  const refused = s.cli('--apply')
  assert.equal(refused.status, 1)
  assert.match(refused.stderr, /ไม่พบโปรแกรม hook/)
  assert.deepEqual(s.read(), before)
  assert.deepEqual(fs.readdirSync(s.dir), ['settings.json'])

  const bin = path.join(s.dir, 'Library/Application Support/AgentHuddle/bin')
  fs.mkdirSync(bin, { recursive: true })
  fs.writeFileSync(path.join(bin, 'huddle-hook'), '#!/bin/sh\n', { mode: 0o755 })
  ok(s.cli('--apply'))
  assert.deepEqual(JSON.parse(s.read()).hooks.PermissionRequest, [HOOK_ENTRY])
})

test('refuses when the file changes between read and rename', (t) => {
  const s = sandbox(t)
  const edited = text({ ...withHooks(), theme: 'light' })
  const errors = []
  const status = run(['--settings', s.file, '--apply', '--allow-missing-binary'], {
    log: () => {},
    logError: (line) => errors.push(line),
    beforeRename: () => fs.writeFileSync(s.file, edited),
  })
  assert.equal(status, 1)
  assert.match(errors.join(), /ถูกแก้ระหว่าง/)
  assert.equal(s.read().toString(), edited)
  assert.deepEqual(fs.readdirSync(s.dir), ['settings.json'])
})

test('an unknown option is refused', (t) => {
  const s = sandbox(t)
  const before = s.read()
  const result = s.cli('--aply')
  assert.equal(result.status, 1)
  assert.deepEqual(s.read(), before)
})
