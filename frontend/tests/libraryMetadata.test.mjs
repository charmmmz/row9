import assert from 'node:assert/strict'
import test from 'node:test'
import { filmPresentation, libraryCatalog } from '../src/libraryMetadata.ts'
import { imageUrl } from '../src/artwork.ts'
import { detailScores } from '../src/providerMarks.ts'

test('Douban search preserves signed thumbnails, detail identity and provider-specific scores', () => {
  const image = 'https://qnmob3-sign.doubanio.com/view/photo/large/public/blue.jpg?sa_ct=1&sa_cv=a+b%2Fz'
  const seed = { key: 'MOV:DB:26184352', tmdbid: 'DB:26184352', title: '生为蓝调', image, overview: '加拿大 / 音乐' }
  const detail = { title: 'Born to Be Blue', image: 'full', overview: '剧情简介', backdrop: 'wide' }
  const film = filmPresentation(seed, detail)
  assert.equal(new URL(imageUrl(image), 'https://row9.example').searchParams.get('url'), image)
  assert.equal(film.image, 'full')
  assert.equal(film.overview, '剧情简介')
  assert.equal(film.title, seed.title)
  assert.equal(film.key, seed.key)
  assert.equal(filmPresentation(seed, detail, { image: 'local' }).image, 'local')
  assert.equal(filmPresentation(seed, undefined).image, image)
  const tmdb = { source: 'tmdb', label: 'TMDB', display: '6.5', url: 'https://www.themoviedb.org/movie/327528' }
  const scores = detailScores({ id: film.tmdbid, tv: false, vote: 7.6, extra: [tmdb] })
  assert.deepEqual(scores.primary.map(r => r.href), ['https://movie.douban.com/subject/26184352/', tmdb.url])
})

const online = {
  title: 'Online', genres: ['Drama'], runtime_minutes: 105, overview: 'External', year: '2001',
  directors: ['Jane'], cast: ['Jackie Chan', 'Guest'], related: [{ title: 'Another' }],
  people: [
    { role: 'creator', id: '2', name: 'Jane' },
    { role: 'actor', id: '3', name: 'Jackie Chan', character: 'Character', image: 'portrait' },
    { role: 'actor', id: '4', name: 'Guest', image: 'guest' },
  ],
}
const local = {
  etag: 'j1', title: '自定片名', overview: '馆藏简介', year: '2002', cast: ['成龙', 'Guest', '新演员'],
  people: [
    { role: 'actor', id: '3', name: '成龙', character: '自定角色' },
    { role: 'actor', id: 'name:Guest', name: 'Guest' },
    { role: 'actor', id: 'name:新演员', name: '新演员' },
  ],
}

test('discovery, library and activity present the same copy and fill gaps without changing the source card', () => {
  for (const key of ['discover:1', 'library:2', 'activity:3']) {
    const seed = { key, title: 'List', display_title: 'List display', overview: 'Old', runtime_minutes: 99 }
    const film = filmPresentation(seed, online, local)
    assert.equal(film.display_title, '自定片名')
    assert.equal(film.title, '自定片名')
    assert.equal(film.year, '2002')
    assert.equal(film.overview, '馆藏简介')
    assert.equal(film.runtime_minutes, 105)
    assert.equal(filmPresentation(seed, undefined, local).overview, '馆藏简介')
    assert.equal(filmPresentation(seed, online).display_title, 'List display')
    assert.equal(filmPresentation(seed, online).overview, 'Old')
    assert.equal(seed.title, 'List')
  }
})

test('opening library files before online details arrive does not treat shelf counts as a season list', () => {
  const seed = { type: 'TV', seasons: { 2: 4 } }
  assert.equal(libraryCatalog(seed, undefined, local).seasons, undefined)
  assert.equal(libraryCatalog({ type: 'MOV', seasons: {} }, online, local).seasons, undefined)
  const seasons = [{ number: 2, total: 6 }]
  assert.deepEqual(libraryCatalog(seed, { ...online, seasons }, local).seasons, seasons)
  assert.deepEqual(seed.seasons, { 2: 4 })
})

test('local cast preserves order, names and roles without losing confirmed TMDB links or related films', () => {
  const result = libraryCatalog({}, online, local)
  assert.deepEqual(result.directors, ['Jane'])
  assert.deepEqual(result.people.map(p => p.name), ['Jane', '成龙', 'Guest', '新演员'])
  assert.deepEqual(result.people.map(p => p.id), ['2', '3', '4', 'name:新演员'])
  assert.equal(result.people[1].image, 'portrait')
  assert.equal(result.people[1].character, '自定角色')
  assert.equal(result.related, online.related)
  assert.deepEqual(result.genres, ['Drama'])
  const duplicate = { ...online, people: [...online.people, { role: 'actor', name: 'Guest', id: '5' }] }
  assert.equal(libraryCatalog({}, duplicate, local).people[2].id, 'name:Guest')
  assert.equal(libraryCatalog({}, online), online)
  assert.equal(libraryCatalog({}, undefined, local).people.length, 3)
})
