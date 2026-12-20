import assert from 'node:assert/strict'
import test from 'node:test'
import { reviewEpisode, reviewFilename } from '../src/reviewSelection.ts'

test('long titles keep their single episode code visible without hiding the original filename', () => {
  const name = 'Series (2005) - S07E23 - Part One.mkv'
  assert.deepEqual(reviewFilename('video/' + name), { name, title: 'Series (2005)', detail: 'S07E23 - Part One.mkv' })
  assert.equal(reviewFilename('Series.s02e01.2024.mkv').detail, 's02e01.2024.mkv')
  assert.equal(reviewFilename('S08E11/film.mkv').title, 'film.mkv')
  assert.equal(reviewFilename('series.S01E01-E02.mkv').detail, '')
})

test('file review only suggests numbers from one explicit episode in the filename', () => {
  assert.deepEqual(reviewEpisode(["Season 7/Series - S07E23 - Part One.mkv"]), { season: 7, episode: 23 })
  assert.deepEqual(reviewEpisode(['Series.s02e01.2024.mkv']), { season: 2, episode: 1 })
  assert.deepEqual(reviewEpisode(['Special.S00E09.mkv']), { season: 0, episode: 9 })
  for (const names of [[], ['S01E01/film.mkv'], ['S01E11.mkv', 'S01E12.mkv'], ['S01E01E02.mkv'],
    ['S01E01-S01E02.mkv'], ['S01E01-02.mkv'], ['S01E00.mkv'], ['S01E22x.mkv']])
    assert.equal(reviewEpisode(names), undefined)
})
