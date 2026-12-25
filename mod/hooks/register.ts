import type { Register } from 'claude-code'

type Reading = { kind: string; percentUsed: number; resetsAt?: string }
type Limit = Reading & { at: string }

/** How long a higher figure from another session may stand against a lower one. */
const SETTLING = 10 * 60_000

/**
 * Every session reports what its own last response said, and only the windows that response named. So of two close
 * readings of one window the higher is the newer, and a window that is missing now is kept until it resets. A session
 * that has been idle may still report a window that is over.
 */
export function merge(before: Limit[], reported: Reading[], time: number): Limit[] {
  const at = new Date(time).toISOString()
  const now = reported.filter(limit => limit.resetsAt === undefined || Date.parse(limit.resetsAt) > time)
  const fresh = now.map(limit => {
    const old = before.find(other => other.kind === limit.kind && other.resetsAt === limit.resetsAt)
    const stands = old?.resetsAt !== undefined && old.percentUsed > limit.percentUsed && time - Date.parse(old.at) < SETTLING
    return stands ? old : { ...limit, at }
  })
  const missing = before.filter(
    old => !now.some(limit => limit.kind === old.kind) && old.resetsAt !== undefined && Date.parse(old.resetsAt) > time,
  )
  return [...fresh, ...missing]
}

export function parse(text: string): Limit[] {
  try {
    const { limits } = JSON.parse(text)
    return Array.isArray(limits) ? limits : []
  } catch {
    return []
  }
}

export const register: Register = on => {
  on('session.measure', async ($, e, next) => {
    const result = await next(e)
    if (e.rateLimits.length === 0) return result
    const home = await $.env.get('HOME')
    const folder = `${home}/Library/Application Support/AgentHuddle`
    // The app makes this folder. Without the app there is nobody to tell.
    if (!home || !(await $.fs.exists(folder))) return result
    const file = `${folder}/usage.json`
    const before = (await $.fs.exists(file)) ? parse(await $.fs.read(file)) : []
    const time = await $.clock.now()
    const limits = merge(before, e.rateLimits, time)
    await $.fs.write(file, JSON.stringify({ at: new Date(time).toISOString(), limits }))
    return result
  })
}
