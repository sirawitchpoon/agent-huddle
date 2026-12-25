#!/usr/bin/env node
// Adds or removes the Agent Huddle PermissionRequest hook in Claude Code's settings.json.
// Dry run unless --apply is given. See docs/DESIGN.md.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const MARKER = 'AgentHuddle/bin/huddle-hook'
const BINARY = 'Library/Application Support/AgentHuddle/bin/huddle-hook'

export const HOOK_ENTRY = {
  matcher: '*',
  hooks: [{
    type: 'command',
    timeout: 3600,
    command: `[ -x "$HOME/${BINARY}" ] && exec "$HOME/${BINARY}" --max-wait 3590 || exit 0`,
  }],
}

class Refusal extends Error {}

const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v)
const serialize = (v) => JSON.stringify(v, null, 2) + '\n'
const isOurs = (hook) => typeof hook?.command === 'string' && hook.command.includes(MARKER)
const hasOurs = (group) => Array.isArray(group?.hooks) && group.hooks.some(isOurs)

function parseArgs(argv) {
  const opts = {
    apply: false,
    uninstall: false,
    allowMissingBinary: false,
    settings: path.join(os.homedir(), '.claude', 'settings.json'),
  }
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]
    if (arg === '--apply') opts.apply = true
    else if (arg === '--uninstall') opts.uninstall = true
    else if (arg === '--allow-missing-binary') opts.allowMissingBinary = true
    else if (arg === '--settings') {
      const value = argv[++i]
      if (!value || value.startsWith('--')) throw new Refusal('--settings ต้องตามด้วย path ของไฟล์')
      opts.settings = path.resolve(value)
    } else throw new Refusal(`ไม่รู้จักตัวเลือก ${arg}`)
  }
  return opts
}

function load(settings) {
  let real, bytes, mode
  try {
    real = fs.realpathSync(settings)
    bytes = fs.readFileSync(real)
    mode = fs.statSync(real).mode & 0o7777
  } catch (error) {
    throw new Refusal(`อ่านไฟล์ไม่ได้: ${settings} (${error.code})`)
  }
  let data
  try {
    data = JSON.parse(bytes.toString('utf8'))
  } catch {
    throw new Refusal(`ไฟล์ไม่ใช่ JSON ที่ถูกต้อง: ${settings}`)
  }
  if (!Buffer.from(serialize(data)).equals(bytes)) {
    throw new Refusal('ถ้าเขียนกลับ รูปแบบเดิมของไฟล์จะเปลี่ยน (ต้องเป็น JSON ย่อหน้า 2 ช่องและจบด้วยขึ้นบรรทัดใหม่) จึงไม่แก้')
  }
  const hooks = isObject(data) ? data.hooks : null
  if (!isObject(data) ||
      (hooks !== undefined && !isObject(hooks)) ||
      (hooks?.PermissionRequest !== undefined && !Array.isArray(hooks.PermissionRequest))) {
    throw new Refusal('โครงสร้าง settings ไม่ตรงที่คาดไว้ จึงไม่แก้')
  }
  return { real, bytes, mode, data }
}

// Both edits change `data` in place and return a message when there is nothing to do.
function install(data) {
  const groups = data.hooks?.PermissionRequest ?? []
  if (groups.some(hasOurs)) return 'ติดตั้งอยู่แล้ว ไม่ได้แก้อะไร'
  if (groups.length > 0) {
    throw new Refusal('มี PermissionRequest hook ของอย่างอื่นอยู่แล้ว จึงไม่แก้')
  }
  data.hooks ??= {}
  data.hooks.PermissionRequest = [structuredClone(HOOK_ENTRY)]
}

function uninstall(data) {
  const groups = data.hooks?.PermissionRequest ?? []
  if (!groups.some(hasOurs)) return 'ไม่ได้ติดตั้งอยู่ ไม่ได้แก้อะไร'
  const kept = groups.flatMap((group) => {
    if (!hasOurs(group)) return [group]
    const others = group.hooks.filter((hook) => !isOurs(hook))
    return others.length > 0 ? [{ ...group, hooks: others }] : []
  })
  if (kept.length > 0) data.hooks.PermissionRequest = kept
  else delete data.hooks.PermissionRequest
  if (Object.keys(data.hooks).length === 0) delete data.hooks
}

function unifiedDiff(before, after, name, context = 3) {
  const a = before.replace(/\n$/, '').split('\n')
  const b = after.replace(/\n$/, '').split('\n')
  // Longest common subsequence; lengths[i][j] covers a[i..] and b[j..].
  const lengths = Array.from({ length: a.length + 1 }, () => new Uint32Array(b.length + 1))
  for (let i = a.length - 1; i >= 0; i--) {
    for (let j = b.length - 1; j >= 0; j--) {
      lengths[i][j] = a[i] === b[j] ? lengths[i + 1][j + 1] + 1 : Math.max(lengths[i + 1][j], lengths[i][j + 1])
    }
  }
  const ops = []
  for (let i = 0, j = 0; i < a.length || j < b.length;) {
    if (i < a.length && j < b.length && a[i] === b[j]) ops.push([' ', a[i], i++, j++])
    else if (i < a.length && (j === b.length || lengths[i + 1][j] >= lengths[i][j + 1])) ops.push(['-', a[i], i++, j])
    else ops.push(['+', b[j], i, j++])
  }
  const hunks = []
  ops.forEach(([tag], k) => {
    if (tag === ' ') return
    const start = Math.max(0, k - context)
    const end = Math.min(ops.length, k + context + 1)
    const last = hunks.at(-1)
    if (last && start <= last[1]) last[1] = end
    else hunks.push([start, end])
  })
  const out = [`--- ${name}`, `+++ ${name}`]
  for (const [start, end] of hunks) {
    const lines = ops.slice(start, end)
    const oldCount = lines.filter(([tag]) => tag !== '+').length
    const newCount = lines.filter(([tag]) => tag !== '-').length
    const [, , i, j] = lines[0]
    out.push(`@@ -${oldCount ? i + 1 : i},${oldCount} +${newCount ? j + 1 : j},${newCount} @@`)
    for (const [tag, text] of lines) out.push(tag + text)
  }
  return out.join('\n')
}

function createFile(file, bytes, mode) {
  fs.writeFileSync(file, bytes, { flag: 'wx', mode: 0o600 })
  fs.chmodSync(file, mode)
}

function write(settings, { real, bytes, mode }, next, beforeRename) {
  const stamp = new Date().toISOString().replaceAll(':', '-')
  const backup = `${settings}.bak-huddle-${stamp}`
  const temp = path.join(path.dirname(real), `.${path.basename(real)}.huddle-tmp-${process.pid}`)
  let renamed = false
  let backedUp = false
  try {
    createFile(backup, bytes, mode)
    backedUp = true
    createFile(temp, next, mode)
    beforeRename?.()
    if (fs.realpathSync(settings) !== real || !fs.readFileSync(real).equals(bytes)) {
      throw new Refusal('ไฟล์ถูกแก้ระหว่างที่กำลังทำงาน จึงไม่เขียนทับ ลองรันใหม่')
    }
    fs.renameSync(temp, real)
    renamed = true
  } finally {
    if (!renamed) {
      fs.rmSync(temp, { force: true })
      if (backedUp) fs.rmSync(backup, { force: true })
    }
  }
  return backup
}

function isExecutableFile(file) {
  try {
    fs.accessSync(file, fs.constants.X_OK)
    return fs.statSync(file).isFile()
  } catch {
    return false
  }
}

export function run(argv, { log = console.log, logError = console.error, beforeRename } = {}) {
  try {
    const opts = parseArgs(argv)
    const file = load(opts.settings)
    const nothingToDo = (opts.uninstall ? uninstall : install)(file.data)
    if (nothingToDo) {
      log(nothingToDo)
      return 0
    }
    const next = serialize(file.data)
    if (!opts.apply) {
      log(unifiedDiff(file.bytes.toString('utf8'), next, opts.settings))
      log('ยังไม่ได้แก้ไฟล์ ถ้าโอเคให้รันซ้ำด้วย --apply')
      return 0
    }
    const binary = path.join(os.homedir(), BINARY)
    if (!opts.uninstall && !opts.allowMissingBinary && !isExecutableFile(binary)) {
      throw new Refusal(`ไม่พบโปรแกรม hook ที่รันได้: ${binary} ติดตั้งแอปก่อน`)
    }
    log(unifiedDiff(file.bytes.toString('utf8'), next, opts.settings))
    const backup = write(opts.settings, file, next, beforeRename)
    log(opts.uninstall ? 'ถอน hook แล้ว' : 'ติดตั้ง hook แล้ว')
    log(`สำรองไฟล์เดิมไว้ที่ ${backup}`)
    return 0
  } catch (error) {
    logError(error instanceof Refusal ? error.message : `ผิดพลาด: ${error.message}`)
    return 1
  }
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = run(process.argv.slice(2))
}
