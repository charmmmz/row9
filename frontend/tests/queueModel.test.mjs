import test from 'node:test'
import assert from 'node:assert/strict'
import { diskUsage, extraQueueIssues, matchesQueueJob, selectedRow, revealRow, ratePaths, queueProgress, sortJobs, scheduleActions } from '../src/queueModel.ts'

test('disk usage follows the selected volume, excluding reserved space and the upcoming download', () => {
  const tb = 1024 ** 4
  const first = { total: 10 * tb, used: 6 * tb, free: 3 * tb }
  assert.deepEqual(diskUsage(first), { total: 10 * tb, used: 6 * tb, percent: 60 })
  assert.equal(diskUsage({ ...first, free: 2 * tb }).percent, 60)
  assert.equal(diskUsage({ total: 8 * tb, used: 7 * tb, free: tb }).percent, 87.5)
  assert.equal(diskUsage({ total: tb, used: 0, free: tb }).percent, 0)
  assert.equal(diskUsage({ total: tb, used: tb, free: 0 }).percent, 100)
})

test('unknown or invalid disk metrics never produce a misleading usage bar', () => {
  for (const d of [undefined, { free: 123 }, { total: null, used: 1 }, { total: 10, used: null },
    { total: 0, used: 0 }, { total: 1, used: 2 }, { total: 10, used: -1 }, { total: NaN, used: 0 }])
    assert.equal(diskUsage(d), undefined)
})

test('pending downloads match the mobile transfer list and exclude issues already in the inbox', () => {
  const error = { id: 'a', identity: 'first', state: 'Error', complete: false }
  const other = { id: 'b', state: 'Error', activity: 11, issue: false }
  assert.deepEqual(extraQueueIssues([
    error, { ...error }, other, { ...other },
    { ...error, identity: 'second', issue: true, activity: 12 },
    { ...error, identity: 'seeding', complete: true },
    { ...error, identity: 'paused', state: 'Stoped' },
  ]), [error, other])
})

test('scheduling requires a live, manageable task and explicit support from the downloader', () => {
  const job = { identity: 'one', state: 'Queued', controls: ['start-now', 'priority-up', 'remove'] }
  assert.deepEqual(scheduleActions(job), ['start-now', 'priority-up'])
  assert.deepEqual(scheduleActions({ ...job, controls: ['cancel-force'] }), ['cancel-force'])
  for (const change of [{ nomenu: true }, { identity: '' }, { complete: true }, { controls: undefined },
    { state: 'Error' }, { state: 'Checking' }]) {
    assert.deepEqual(scheduleActions({ ...job, ...change }), [])
  }
})

test('queue sorting puts tasks without positions last in both directions', () => {
  const rows = [2, null, 1, 0].map(queuePosition => ({ queuePosition }))
  for (const ascending of [true, false]) {
    const sorted = sortJobs(rows, { key: 'queuePosition', ascending })
    assert.deepEqual(sorted.map(t => t.queuePosition), ascending ? [1, 2, null, 0] : [2, 1, null, 0])
  }
})

test('alias matches require the same media type and ID, literal release and site search still work', () => {
  const film = { type: 'MOV', tmdbid: '671', name: 'Harry.Potter.2001.REMUX', site: 'Example' }
  const keys = new Set(['MOV:671'])
  assert.equal(matchesQueueJob(film, 'Harry Potter', '魔法石', keys), true)
  assert.equal(matchesQueueJob({ ...film, type: 'TV' }, 'Series', '魔法石', keys), false)
  assert.equal(matchesQueueJob({ ...film, tmdbid: undefined }, 'Series', '魔法石', keys), false)
  assert.equal(matchesQueueJob(film, 'Harry Potter', '魔法石', new Set()), false)
  for (const word of ['remux', 'example', 'harry potter', '2001', ''])
    assert.equal(matchesQueueJob(film, 'Harry Potter', word, new Set()), true)
})

test('the ring uses all measurable unfinished bytes even when the fastest task changes', () => {
  const rows = [
    { size: 30, progress: 10, down: 800 },
    { size: 10, progress: 90, down: 12 },
    { size: 20, progress: 40, down: 80 },
    { size: 40, progress: 0, down: 0 },
    { size: 900, progress: 99, noprogress: true },
    { size: 0, progress: 88 },
    { size: 15 },
    { size: NaN, progress: 90 },
  ]
  assert.equal(queueProgress(rows), 20)
  rows[1].down = 1000
  assert.equal(queueProgress(sortJobs(rows, { key: 'down', ascending: false })), 20)
  assert.equal(queueProgress(rows.slice(0, 3)), 33.3)
  assert.equal(queueProgress(rows.slice(4)), undefined)
  assert.equal(queueProgress([]), undefined)
  assert.equal(queueProgress([{ size: 10, progress: 0 }]), 0)
})

test('queue order applies before pagination, keeps ties stable and unknown progress last', () => {
  const rows = Array.from({ length: 32 }, (_, n) => ({ id: String(n), progress: n, size: 32 - n }))
  rows[1].noprogress = true
  rows[4].progress = 3
  const sorted = (key, ascending = false) => sortJobs(rows, { key, ascending })
  const byProgress = sorted('progress')
  assert.equal(byProgress[0].id, '31')
  assert.equal(byProgress.at(-1).id, '1')
  const ascending = sorted('progress', true)
  assert.deepEqual(ascending.slice(0, 4).map((t) => t.id), ['0', '2', '3', '4'])
  assert.equal(ascending.at(-1).id, '1')
  assert.equal(sorted('size', true)[0].id, '31')
  assert.equal(selectedRow(byProgress, '9'), rows[9])
  assert.equal(sorted('')[0].id, '0')
  assert.equal(rows[0].id, '0')
})

test('an explicit target never falls through to an unrelated job', () => {
  const rows = Array.from({ length: 90 }, (_, n) => ({ id: String(n), added: 100 + n }))
  assert.equal(selectedRow(rows, ''), rows[0])
  assert.equal(selectedRow(rows, 'missing'), undefined)
  assert.equal(selectedRow(rows, '42', '141'), undefined)
  assert.equal(selectedRow(rows, '42', '142'), rows[42])
  assert.equal(selectedRow(rows.slice(0, 20), '42'), undefined)
  assert.equal(revealRow(29, 30), 30)
  assert.equal(revealRow(30, 30), 60)
  assert.equal(revealRow(82, 30), 90)
  assert.equal(revealRow(0, 90), 90)
})
test('last minute uses real timestamps and comparable rates with gaps for missed samples', () => {
  const sample = (at, breakBefore = false) => ({ at, down: 10, up: 5, breakBefore })
  const paths = ratePaths(
    [sample(9999), sample(10000), sample(13000), sample(16000, true), sample(70000)],
    70000,
  )
  assert.equal(paths.down, 'M0.0 5.0 L18.0 5.0 M36.0 5.0 M360.0 5.0')
  assert.equal(paths.up, 'M0.0 30.0 L18.0 30.0 M36.0 30.0 M360.0 30.0')
})
