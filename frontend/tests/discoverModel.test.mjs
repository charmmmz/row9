import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  baseLayout,
  bookmarkKey,
  calendarEvent,
  festival,
  festivalDisplay,
  homeRows,
  lineupView,
  moved,
  personInitials,
  personLink,
  withEpisodes,
  withPending,
} from '../src/discoverModel.ts'

const film = (id) => ({ key: 'local:' + id, tmdbid: id, local: true, title: 'Film ' + id, genres: ['Drama'] })
const section = (id, items) => ({ id, title: id, subtitle: '', items })
const now = new Date(2026, 11, 15)
test('credit links use only TMDB person IDs and a missing portrait keeps the name', () => {
  assert.equal(personLink('488'), 'https://www.themoviedb.org/person/488')
  for (const value of ['0', '01', 'name:Ford', '3/4', '12345678901234', '1?x=y', '']) {
    assert.equal(personLink(value), undefined)
  }
  assert.equal(personInitials('  Steven Spielberg '), 'SS')
  assert.equal(personInitials('成龙'), '成')
})
test('the home lineup preserves recommendation order when selecting and paging', () => {
  const films = Array.from({ length: 10 }, (_, n) => film(n + 1))
  assert.equal(lineupView(films, undefined, false).current, films[0])
  const home = lineupView(films, films[3].key, false)
  assert.deepEqual(home.visible, films.slice(0, 5))
  assert.equal(home.current, films[3])
  assert.equal(home.next, films[8])
  const second = lineupView(films, home.next.key, false)
  assert.deepEqual(second.visible, films.slice(5))
  assert.equal(second.index, 3)
  assert.equal(second.previous, home.current)
  assert.equal(second.next, home.current)
  assert.equal(lineupView(films, films[9].key, false).current, films[9])
  const short = lineupView(films.slice(0, 7), films[4].key, false)
  assert.equal(short.next, films[6])
  assert.equal(lineupView(films.slice(0, 5), films[4].key, false).next, undefined)
  assert.equal(lineupView(films.slice(0, 6), films[9].key, false).current, films[0])
})
test('the mobile carousel moves one film at a time across groups and shares the desktop selection', () => {
  const films = Array.from({ length: 10 }, (_, n) => film(n + 1))
  const fifth = lineupView(films, films[4].key, false)
  assert.equal(fifth.carousel.next, films[5])
  const sixth = lineupView(films, fifth.carousel.next.key, false)
  assert.equal(sixth.carousel.previous, films[4])
  assert.equal(sixth.carousel.visible[sixth.carousel.index], sixth.current)
  assert.equal(sixth.index, 0)
  assert.equal(sixth.offset, 5)
  assert.equal(sixth.current, films[5])
  assert.equal(lineupView(films, undefined, false).carousel.previous, undefined)
  assert.equal(lineupView(films, films[9].key, false).carousel.next, undefined)
  assert.equal(lineupView([films[0]], films[5].key, false).carousel.next, undefined)
})
test('the full lineup stays unpaged and keeps the home selection', () => {
  const films = Array.from({ length: 10 }, (_, n) => film(n + 1))
  const home = lineupView(films, films[8].key, false)
  const full = lineupView(films, home.current.key, true)
  assert.deepEqual(full.visible, films)
  assert.equal(full.current, films[8])
  assert.equal(full.next, undefined)
  const shorter = lineupView(films.slice(1), films[9].key, true)
  assert.equal(shorter.current, films[9])
  assert.equal(shorter.index, 8)
  assert.equal(lineupView(films.slice(0, 4), films[9].key, true).current, films[0])
  assert.equal(lineupView([], undefined, true).current, undefined)
})
test('personal queue shows no artificial progress and gives real playback priority', () => {
  const queue = [
    { ...film(1), item_id: 'a' },
    { ...film(2), item_id: 'b' },
  ]
  const preferences = { queue, layout: baseLayout() }
  assert.deepEqual(homeRows([], preferences)[0].items, queue)
  const playing = { ...film(2), item_id: 'b', progress_percent: 12 }
  const rows = homeRows([section('continue', [playing])], preferences)
  assert.deepEqual(rows[0].items, [playing, queue[0]])
  assert.equal(queue[0].progress_percent, undefined)
})
test('resume keeps real plays first and interleaves distinct pending episodes once', () => {
  const show = { ...film(1), type: 'TV', item_id: 'series' }
  const playing = [{ ...show, key: 'local:ep1', episode: 'S02E01' }, film(2), film(3), film(4)]
  const episode = { ...show, key: 'local:ep2', episode: 'S02E02' }
  const version = { ...film(2), item_id: 'other', key: 'local:other' }
  const queue = [playing[0], episode, episode, version, film(6)]
  assert.deepEqual(withPending(playing, queue), [
    playing[0], episode, playing[1], playing[2], version, playing[3], queue[4],
  ])
  assert.deepEqual(withPending([], queue), [playing[0], episode, version, queue[4]])
})
test('episode removal is per episode while saving keeps the series identity', () => {
  const show = {
    key: 'local:ep',
    item_id: 'series',
    title: 'Series',
    type: 'TV',
    episode: 'S02E01',
    progress_percent: 57,
    last_played_date: '2026-12-15',
  }
  const rows = withEpisodes([section('continue', [{ ...film(1), last_played_date: '2026-12-14' }])], [show])
  assert.deepEqual(
    rows[0].items.map((i) => i.key),
    ['local:ep', 'local:1'],
  )
  assert.equal(bookmarkKey(show), 'local:series')
  assert.deepEqual(
    homeRows(rows, { layout: baseLayout(), removed: { 'local:ep': 57 } })[0].items.map((i) => i.key),
    ['local:1'],
  )
})
test('festival uses at least three distinct local films with a shared genre and respects active playback', () => {
  const unavailable = [
    { ...film(3), local: false },
    { ...film(4), type: 'TV' },
    { ...film(5), progress_percent: 7 },
    { ...film(6), genres: ['Adventure'] },
  ]
  const initial = [
    section('top_picks', [film(1), film(2), ...unavailable]),
    section('recent', [{ ...film(1), key: 'copy' }]),
  ]
  assert.equal(festival(initial, now), undefined)
  const all = [...initial, section('high_rated', [film(7)])]
  const special = festival(all, now)
  assert.deepEqual(special.items.map(bookmarkKey).sort(), ['MOV:1', 'MOV:2', 'MOV:7'])
  assert.deepEqual(festival(all, new Date(2026, 11, 19)), special)
  assert.notDeepEqual(festival(all, new Date(2026, 11, 21)), special)
})
test('the festival window shows three posters, dates and count from the entire program', () => {
  const items = [2015, '1959', 2022, 2025].map((year, n) => ({
    ...film(n + 1), year, image: n === 1 ? '' : 'art-' + n,
  }))
  const row = { ...section('festival', items), subtitle: 'Comedy' }
  assert.deepEqual(festivalDisplay(row), {
    label: '喜剧', caption: '1959 – 2025　·　4 部', posters: [items[0], items[2], items[3]],
  })
  assert.deepEqual(items.map(item => item.tmdbid), [1, 2, 3, 4])
  const noArt = [1, 2, 3].map(film)
  const fallback = festivalDisplay({ ...row, items: noArt, subtitle: '黑色电影' })
  assert.deepEqual(fallback, { label: '类型精选', caption: '3 部', posters: noArt })
  assert.equal(festivalDisplay({ ...row, items: items.map(f => ({ ...f, year: 2000 })) }).caption, '2000　·　4 部')
  assert.equal(festivalDisplay({ ...row, items: [...items, { ...film(5), year: '0' }] }).caption, '5 部')
})
test('the same six-film fixture as iOS rotates at local Monday midnight', () => {
  const items = [1, 2, 3, 4, 5, 6].map(i => ({ ...film(i), genres: [' Comedy ', 'Drama'] }))
  const rows = [section('recent', items)]
  const sunday = festival(rows, new Date(2026, 11, 20, 23, 59, 59))
  const monday = festival(rows, new Date(2026, 11, 21))
  assert.equal(sunday.subtitle, 'Comedy')
  assert.deepEqual(sunday.items.map(f => f.tmdbid), [3, 4, 5, 6, 1, 2])
  assert.equal(monday.subtitle, 'Drama')
  assert.deepEqual(monday.items.map(f => f.tmdbid), [4, 5, 6, 1, 2, 3])
})
test('layout changes are immutable and resume hides only the removed progress', () => {
  const original = baseLayout()
  const layout = moved(original, 2, -1)
  assert.equal(layout.order[1], 'recent')
  assert.equal(original.order[1], 'festival')
  assert.equal(moved(original, 0, -1), original)
  const sections = [
    section('continue', [{ ...film(1), progress_percent: 7.8 }]),
    section('recent', [film(2)]),
    section('trending', [film(9)]),
  ]
  const prefs = { layout: { ...layout, hidden: ['trending'] }, removed: { 'local:1': 7.8 }, saved: [film(8)] }
  assert.deepEqual(
    homeRows(sections, prefs).map((s) => s.id),
    ['recent', 'saved'],
  )
  assert.equal(homeRows(sections, { ...prefs, removed: { 'local:1': 6.2 } })[0].id, 'continue')
  assert.equal(sections[0].items.length, 1)
})
test('calendar exports escape provider text and contain a one-day alarm', () => {
  assert.equal(calendarEvent(film(1)), '')
  const ics = calendarEvent({
    ...film(2),
    title: 'A;B,C\r\nEND:VEVENT',
    event_id: 'film:2:theatrical',
    event_date: '2027-02-11',
  })
  assert.ok(ics.includes('DTSTART;VALUE=DATE:20270211\r\n'))
  assert.ok(ics.includes('TRIGGER:-P1D\r\n'))
  assert.ok(ics.includes('A\\;B\\,C\\nEND:VEVENT'))
  assert.equal(ics.split('\r\nEND:VEVENT').length, 2)
})
