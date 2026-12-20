import assert from 'node:assert/strict'
import test from 'node:test'
import { actionable, batchRequest, episodeName, targets } from '../src/subtitleCenter.ts'

const entry = { id: 'pick', writable: true, state: 'missing', season: 4, episode: 3,
  version: { file_key: 'file-key', file: 'not-sent.mkv', item_id: 'owner' },
  track: { external: false, language: 'eng' } }
const film = { type: 'TV', title: 'Test', item_id: 'shelf' }
test('center batches address the selected episode owner and never send server paths', () => {
  assert.equal(episodeName(entry), 'S04E03')
  assert.deepEqual(batchRequest({ film, entry }, 'fill', 'opensubtitles', false), {
    kind: 'TV', item: 'owner', mid: 'local', key: 'file-key', season: 4, episode: 3,
    selection: 'pick', task: 'fill', confirmed: true, source: 'opensubtitles', auto: false,
  })
  assert.equal(actionable(entry, 'fill', false), true)
  assert.equal(actionable({ ...entry, writable: false }, 'fill', true), false)
  assert.equal(actionable({ ...entry, state: 'unknown' }, 'fill', true), false)
  assert.equal(actionable(entry, 'duplicates', true), false)
})
test('only originals can sync or retry and duplicate checks run once per video', () => {
  const sub = { ...entry, state: 'failed', track: { external: true } }
  const picks = [{ film, entry: sub }, { film, entry: { ...sub, id: 'other', state: 'ready' } }]
  assert.equal(targets(picks, 'duplicates', false).length, 1)
  assert.equal(targets(picks, 'sync', true).length, 2)
  assert.equal(targets(picks, 'retry', true).length, 1)
  assert.equal(targets(picks, 'sync', false).length, 0)
  for (const state of ['saved', 'copy', 'queued', 'running', 'synced', 'aligned']) {
    assert.equal(actionable({ ...sub, state }, 'sync', true), false)
  }
})
