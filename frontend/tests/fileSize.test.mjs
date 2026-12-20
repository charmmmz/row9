import assert from 'node:assert/strict'
import test from 'node:test'
import { formatBytes } from '../src/fileSize.ts'

const gb = 1024 ** 3
const tb = 1024 * gb

test('queue sizes use automatic units and keep zero distinct from missing', () => {
  for (const n of [undefined, NaN, -1, Infinity]) assert.equal(formatBytes(n), '—')
  assert.equal(formatBytes(0), '0 B')
  assert.equal(formatBytes(1536), '1.5 KB')
  assert.equal(formatBytes(gb), '1 GB')
  assert.equal(formatBytes(tb), '1 TB')
})

test('disk estimates round small shortages up and show absolute differences', () => {
  assert.equal(formatBytes(-1, 'space'), '1 MB')
  assert.equal(formatBytes(-gb, 'space'), '1.0 GB')
  assert.equal(formatBytes(tb, 'space'), '1.00 TB')
  assert.equal(formatBytes(-1, 'difference'), '不到 0.1 GB')
  assert.equal(formatBytes(-gb / 2, 'difference'), '0.5 GB')
})

test('activity and release labels keep their original precision', () => {
  assert.equal(formatBytes(1536, 'activity'), '2 KB')
  assert.equal(formatBytes(gb / 2, 'activity'), '512.0 MB')
  assert.equal(formatBytes(gb / 2, 'release'), '0.5 GB')
})
