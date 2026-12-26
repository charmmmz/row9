import assert from 'node:assert/strict'
import test from 'node:test'
import { createCalendarPreferences } from '../src/calendarPreferences.ts'
import { calendarEvents } from '../src/following.ts'

function fixture() {
  const saved = new Map()
  const storage = { getItem: key => saved.get(key), setItem: (key, value) => saved.set(key, value) }
  return (scope = 'viewer', canFilter = true) => createCalendarPreferences(scope, canFilter, storage)
}

test('calendar restores digital releases and independent subscription and range choices on re-entry', () => {
  const open = fixture()
  const first = open()
  first.format.value = '数字发行'
  first.only.value = true
  first.list.value = true
  first.days.value = 14
  first.subKind.value = 'TV'
  const next = open()
  next.openView(undefined, undefined)
  assert.equal(next.kind.value, 'MOV')
  assert.equal(next.format.value, '数字发行')
  assert.equal(next.only.value, true)
  assert.equal(next.subKind.value, 'TV')
  assert.equal(next.list.value, true)
  assert.equal(next.days.value, 14)
  const film = { type: 'MOV', tmdbid: '1', season: 0, n: 0, region: 'US', date: '2026-12-26' }
  const feed = { events: ['影院上映', '数字发行', '实体发行'].map(name => ({ ...film, name })), searches: [], history: [] }
  const events = calendarEvents(feed, [], [film], next.kind.value, next.only.value, 'US', next.format.value)
  assert.deepEqual(events.map(event => event.ep.name), ['数字发行'])
  assert.equal(open('other').kind.value, 'all')
  assert.equal(open('viewer', false).only.value, false)
  assert.equal(open().only.value, true)
  next.reset()
  const reset = open()
  assert.equal(reset.kind.value, 'all')
  assert.equal(reset.format.value, '')
  assert.equal(reset.only.value, false)
  assert.equal(reset.subKind.value, 'TV')
  assert.equal(reset.days.value, 14)
})

test('temporary upcoming links leave normal calendar choices unchanged', () => {
  const open = fixture()
  const filters = open()
  filters.days.value = 60
  filters.list.value = false
  filters.setKind('TV')
  filters.openView('upcoming', '7')
  assert.equal(filters.kind.value, 'MOV')
  assert.equal(filters.list.value, true)
  assert.equal(filters.days.value, 7)
  filters.only.value = true
  filters.openView(undefined, undefined)
  assert.equal(filters.kind.value, 'TV')
  assert.equal(filters.days.value, 60)
  assert.equal(open().list.value, false)
  assert.equal(open().only.value, true)
  filters.format.value = '数字发行'
  filters.setKind('TV')
  assert.equal(open().format.value, '')
})

test('bad or unavailable storage keeps the calendar usable and ignores incompatible filters', () => {
  for (const raw of ['{', 'null', '{"kind":"all","format":"数字发行","only":"true","days":900,"list":"true"}']) {
    const filters = createCalendarPreferences('a', true, { getItem: () => raw, setItem() {} })
    assert.equal(filters.kind.value, 'all')
    assert.equal(filters.format.value, '')
    assert.equal(filters.only.value, false)
    assert.equal(filters.days.value, 45)
    assert.equal(filters.list.value, false)
  }
  const denied = () => { throw new Error('storage blocked') }
  const filters = createCalendarPreferences('a', true, { getItem: denied, setItem: denied })
  filters.format.value = '数字发行'
  filters.openView(undefined, undefined)
  assert.equal(filters.format.value, '数字发行')
  assert.equal(filters.kind.value, 'MOV')
})
