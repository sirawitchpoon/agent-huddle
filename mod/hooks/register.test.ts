import { expect, test } from 'claude-code/testing'
import { merge } from './register'

const FILE = '/home/me/Library/Application Support/AgentHuddle/usage.json'
const NOW = Date.parse('2026-01-05T12:00:00.000Z')
const minutesAgo = (minutes: number) => new Date(NOW - minutes * 60_000).toISOString()
const THIS_WEEK = '2026-01-08T00:00:00.000Z'
const week = (percentUsed: number, resetsAt: string | undefined = THIS_WEEK) => ({ kind: 'seven_day', percentUsed, resetsAt })
const hours = (percentUsed: number, resetsAt: string) => ({ kind: 'five_hour', percentUsed, resetsAt })

test('of two close readings the higher counts', () => {
  expect(merge([{ ...week(41), at: minutesAgo(3) }], [week(30)], NOW)).toEqual([{ ...week(41), at: minutesAgo(3) }])
  expect(merge([{ ...week(41), at: minutesAgo(3) }], [week(42)], NOW)).toEqual([{ ...week(42), at: minutesAgo(0) }])
})

test('a lower reading counts after a while, as when the plan has grown', () => {
  expect(merge([{ ...week(90), at: minutesAgo(11) }], [week(18)], NOW)[0].percentUsed).toBe(18)
})

test('a new week starts over', () => {
  expect(merge([{ ...week(90), at: minutesAgo(1) }], [week(2, '2026-01-15T00:00:00.000Z')], NOW)[0].percentUsed).toBe(2)
})

test('a limit without a reset time takes every reading', () => {
  const spend = (percentUsed: number) => ({ kind: 'spend_limit', percentUsed })
  expect(merge([{ ...spend(130), at: minutesAgo(1) }], [spend(5)], NOW)[0].percentUsed).toBe(5)
})

test('a window that is not named stays until it resets', () => {
  const open = { ...hours(95, '2026-01-05T14:00:00.000Z'), at: minutesAgo(20) }
  const over = { ...hours(95, '2026-01-05T11:00:00.000Z'), at: minutesAgo(200) }
  expect(merge([open], [week(51)], NOW)).toEqual([{ ...week(51), at: minutesAgo(0) }, open])
  expect(merge([over], [week(51)], NOW).length).toBe(1)
})

test('a window that is over does not replace the current one', () => {
  const open = { ...hours(50, '2026-01-05T16:00:00.000Z'), at: minutesAgo(20) }
  expect(merge([open], [hours(95, '2026-01-05T11:00:00.000Z')], NOW)).toEqual([open])
})

const measured = { context: { windowTokens: 1 }, rateLimits: [week(40)], changed: ['rateLimits'] } as never

for (const [name, stored, hasApp, writes] of [
  ['the first reading is written', undefined, true, 1],
  ['a broken file is replaced', '{', true, 1],
  ['without the app nothing is written', undefined, false, 0],
] as const) {
  test(name, async ($, on) => {
    const written: string[] = []
    on('env.get', () => ({ value: '/home/me' }))
    on('clock.now', () => ({ value: NOW }))
    on('fs.exists', (_, e) => ({ value: hasApp && (e.path !== FILE || stored !== undefined) }))
    on('fs.read', () => ({ value: stored ?? '' }))
    on('fs.write', (_, e) => {
      written.push(e.text)
      return { value: undefined }
    })
    on('session.measure', (_, e) => ({ changed: e.changed }))
    await $.session.measure(measured)
    expect(written.length).toBe(writes)
    if (writes) expect(JSON.parse(written[0]).limits).toEqual([{ ...week(40), at: minutesAgo(0) }])
  })
}
