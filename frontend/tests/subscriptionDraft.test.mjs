import assert from 'node:assert/strict'
import test from 'node:test'
import { selectMissing, subscriptionDraft, subscriptionPayload, upgrading } from '../src/subscriptionDraft.ts'

const options = { selection: { order: 'site', weight: 5 } }
const empty = { options, entries: [], movieOwned: null, future: '', seasons: [] }
const series = {
  ...empty, seasons: [
    { number: 1, total: 4, owned: [1, 3, 4] },
    { number: 2, total: 2, owned: [] },
    { number: 3, total: 2, owned: [1, 2] },
    { number: 4, total: 0, owned: [] },
    { number: 5, total: 3, owned: null },
  ],
}
const rules = { quality: '4k', audio: ['Atmos'], source: ['WEB'], search: ['A'], rss: [], team: 'Group', word: 'Film' }
const entry = { id: 11, revision: 'R', number: 2, start: 2, limit: 2, rules, upgrade: true, busy: false }

test('movie defaults to scoring, saves the advanced conditions and only defaults to upgrading owned copies', () => {
  const draft = subscriptionDraft(empty, 0)
  Object.assign(draft.rules, rules, { team: '  Group ', word: 'Film ' })
  assert.deepEqual(subscriptionPayload(draft), {
    operation: 'add', items: [{ number: 0, start: 1, upgrade: false }],
    rules: { ...rules, selection: { mode: 'score', weight: 5 } },
  })
  assert.equal(subscriptionDraft({ ...empty, movieOwned: true }, 0).movieUpgrade, true)
  draft.rules.word = 'x'.repeat(41)
  assert.equal(subscriptionPayload(draft), undefined)
})

test('only missing, start episode and upgrade follow the visible inventory in each selected season', () => {
  const draft = subscriptionDraft(series, 3)
  assert.equal(subscriptionPayload(draft).items[0].upgrade, true)
  selectMissing(draft.rows)
  assert.deepEqual(draft.rows.map(r => r.selected), [true, true, false, false, false])
  draft.rows[0].start = 3
  draft.future = true
  const saved = subscriptionPayload(draft)
  assert.deepEqual(saved.items, [
    { number: 1, start: 3, upgrade: true },
    { number: 2, start: 1, upgrade: false },
  ])
  assert.deepEqual(saved.future, { enabled: true, revision: '' })
  draft.rows[0].manualUpgrade = false
  assert.equal(upgrading(draft.rows[0]), false)
  draft.rows[0].start = 5
  assert.equal(subscriptionPayload(draft), undefined)
})

test('edits and cancellation use the original revision, preserve hidden upgrades and never mutate shared rules', () => {
  const settings = { ...series, entries: [entry], future: 'plan' }
  const draft = subscriptionDraft(settings, 2)
  draft.rules.audio.push('DTS')
  assert.deepEqual(entry.rules.audio, ['Atmos'])
  const saved = subscriptionPayload(draft)
  assert.equal(saved.operation, 'edit')
  assert.deepEqual(saved.items, [{ id: 11, revision: 'R', number: 2, start: 2, upgrade: true }])
  assert.equal(saved.rules.selection, undefined)
  assert.equal(saved.future, undefined)
  assert.deepEqual(subscriptionPayload(draft, true), {
    operation: 'cancel', items: [{ id: 11, revision: 'R', number: 2 }],
  })
  const others = subscriptionDraft(settings, 2, true)
  assert.equal(subscriptionPayload(others), undefined)
  others.future = false
  assert.deepEqual(subscriptionPayload(others).future, { enabled: false, revision: 'plan' })
  selectMissing(others.rows)
  assert.deepEqual(subscriptionPayload(others).items.map(r => r.number), [1])
})

test('a busy subscription cannot change and a custom rule can only be cancelled', () => {
  for (const busy of [true, false]) {
    const draft = subscriptionDraft({ ...series, entries: [{ ...entry, rules: null, busy }] }, 2)
    assert.equal(subscriptionPayload(draft), undefined)
    assert.equal(!!subscriptionPayload(draft, true), !busy)
  }
})

test('4K preference seeds new drafts without adding a hard team filter', () => {
  const data = { ...empty, options: { ...options, fourKAtmos: true, quality: ['4k', '1080p'] } }
  const draft = subscriptionDraft(data, 0)
  assert.equal(draft.rules.quality, '4k')
  assert.equal(draft.rules.team, '')
  assert.equal(subscriptionDraft(empty, 0).rules.quality, '')
})
