import assert from 'node:assert/strict'
import test from 'node:test'
import { filmPresentation, libraryCatalog } from '../src/libraryMetadata.ts'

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
