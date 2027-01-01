import assert from 'node:assert/strict'
import test from 'node:test'
import { calendarAddress, reminderID } from '../src/calendarReminders.ts'

test('reminder IDs survive changed dates without combining releases or episodes', () => {
  const film = { work: { type: 'MOV', tmdbid: '19' }, ep: { region: 'US', name: '数字发行', date: '2027-01-02' } }
  assert.equal(reminderID(film), 'MOV:19:US:数字发行')
  assert.equal(reminderID({ ...film, ep: { ...film.ep, date: '2027-04-23' } }), reminderID(film))
  assert.notEqual(reminderID({ ...film, ep: { ...film.ep, region: 'GB' } }), reminderID(film))
  assert.notEqual(reminderID({ ...film, ep: { ...film.ep, name: '影院上映' } }), reminderID(film))
  const episode = { work: { type: 'TV', tmdbid: '19', season: 2 }, ep: { n: 3 } }
  assert.equal(reminderID(episode), 'TV:19:2:3')
  assert.equal(reminderID(episode, true), 'TV:19:2:0')
})

test('use the configured HTTPS address on LAN and preserve nonstandard TLS ports', () => {
  const origin = 'https://local.example'
  const domain = 'https://server.example:8443/path/'
  const path = '/calendar/' + 'a'.repeat(32) + '.' + 'b'.repeat(64) + '.ics'
  assert.deepEqual(calendarAddress(domain, origin, path), {
    https: 'https://server.example:8443/path' + path,
    webcal: 'webcal://server.example:8443/path' + path,
  })
  assert.equal(calendarAddress('', origin, path).https, origin + path)
  for (const value of ['http://server.example', 'https://user:secret@example.com', 'https://test.example/?x=y']) {
    assert.equal(calendarAddress('', value, path), undefined)
  }
  assert.equal(calendarAddress('', origin, '//other.example/unknown'), undefined)
})
