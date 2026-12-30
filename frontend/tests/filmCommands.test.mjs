import test from 'node:test'
import assert from 'node:assert/strict'
import { activityFilm, filmTarget } from '../src/filmCommands.ts'
import { reviewSelection, reviewQuery } from '../src/reviewSelection.ts'

test('a finished movie opens the local overview without a download task', () => {
  const seen = { id: 202, state: 'watched', type: 'MOV', title: 'Film', item_id: 'movie-3', media_server: 'jellyfin' }
  const film = activityFilm(seen)
  assert.equal(film.local, true)
  assert.equal(film.item_id, 'movie-3')
  assert.equal(film.initialTab, '概览')
  assert.equal(film.originTaskId, undefined)
  assert.equal(filmTarget(film), undefined)
  assert.equal(filmTarget(activityFilm({ ...seen, tmdbid: '13' })).id, '13')
})

test('a task cover opens the identified film, keeping artwork and the return path', () => {
  const item = { id: 8, type: 'MOV', title: 'Example', year: '2024', tmdbid: 42,
    backdrop: '/tmdb/image?url=art', episode: 'S02E01', files: ['private.mkv'] }
  const film = activityFilm(item)
  assert.equal(film.originTaskId, 8)
  assert.equal(film.backdrop, item.backdrop)
  assert.equal(film.year, '2024')
  assert.equal(film.episode, undefined)
  assert.equal('files' in film, false)
  assert.equal(filmTarget(film).id, '42')
  const series = activityFilm({ ...item, type: 'TV', episode: 'S03E01-E03' })
  assert.equal(filmTarget(series).season, 3)
  assert.equal(filmTarget(series).episode, undefined)
})

test('queue details link to the personal task, never use a torrent hash as its ID', () => {
  const job = { id: 'digest', activity: 35, type: 'TV', episode: 'S02E04', title: 'Example', tmdbid: '42' }
  const film = activityFilm(job)
  assert.equal(film.originTaskId, 35)
  assert.equal(filmTarget(film).episode, 4)
  assert.equal(activityFilm({ ...job, activity: undefined }).originTaskId, undefined)
})

test('unidentified task covers do not offer film details', () => {
  const item = { id: 8, type: 'MOV', title: 'Example', tmdbid: '42' }
  for (const tmdbid of [undefined, '', 0, '-1', '42/1', [42]]) {
    assert.equal(activityFilm({ ...item, tmdbid }), undefined)
  }
  assert.equal(activityFilm({ ...item, type: 'unknown' }), undefined)
  assert.equal(activityFilm({ ...item, title: ' ' }), undefined)
})

test('commands retain the provider and selected season, never targeting a stale episode', () => {
  const film = { title: 'Example', type: 'TV', tmdbid: 'DB:42', episode: 'S03 E05' }
  assert.deepEqual(filmTarget(film), { type: 'TV', title: 'Example', id: 'DB:42', season: 3, episode: 5 })
  assert.equal(filmTarget({ ...film, season: 2 }).episode, undefined)
  assert.equal(filmTarget({ ...film, episode: 'S03 E01-E04', season: 3 }).episode, undefined)
  assert.equal(filmTarget({ ...film, tmdbid: '' }), undefined)
  assert.equal(filmTarget({ ...film, season: 1234 }), undefined)
  assert.equal(filmTarget({ ...film, type: 'MOV' }).season, undefined)
})
test('pending context carries only valid task revisions and caps selection at 80', () => {
  assert.deepEqual(reviewQuery({ focus: '12', filter: ' Name ', checked: '1.3,1.3,no,2.4' }), {
    focus: '12',
    filter: 'Name',
    checked: '1.3,2.4',
  })
  assert.equal(
    reviewSelection(Array.from({ length: 100 }, (_, i) => String(i + 1) + '.1').join(',')).length,
    80,
  )
})
