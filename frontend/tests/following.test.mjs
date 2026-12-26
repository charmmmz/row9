import assert from 'node:assert/strict'
import test from 'node:test'
import {
  calendarRefreshMessage, digitalReleaseHint, hasReleaseDates, releaseDetailStatus, releasePhase, releaseStatus,
  calendarFeature, releaseLabel, releaseTimeline, calendarDays, calendarEvents, dayName, episodes, key, matchesPart, moveDay, pickEpisode, ruleLabel, selection,
} from '../src/following.ts'

test('movie overview advances through theatrical, digital and physical release days using the server date', () => {
  const dates = { GLOBAL: { 影院上映: '2026-12-26', 数字发行: '2026-12-28', 实体发行: '2027-01-02' } }
  const phase = day => releasePhase(dates, 'GLOBAL', day)
  assert.deepEqual(phase('2026-12-25'), { name: '影院上映', day: '2026-12-26', countdown: '明天' })
  assert.equal(phase('2026-12-26').countdown, '今天')
  assert.equal(phase('2026-12-27').name, '数字发行')
  assert.equal(phase('2026-12-28').countdown, '今天')
  assert.deepEqual(phase('2026-12-29'), { name: '实体发行', day: '2027-01-02', countdown: '4 天后' })
  assert.equal(phase('2027-01-02').countdown, '今天')
  assert.equal(phase('2027-01-03'), undefined)
  assert.equal(hasReleaseDates(dates), true)
  assert.equal(releaseTimeline(dates, 'GLOBAL', '2027-01-03').points[2].day, '2027-01-02')
})

test('only digital can be pending after cinema, and missing or finished schedules do not add a row', () => {
  const phase = GLOBAL => releasePhase({ GLOBAL }, 'GLOBAL', '2026-12-26')
  assert.deepEqual(phase({ 影院上映: '2026-12-25' }), { name: '数字发行', day: undefined, countdown: '' })
  assert.equal(phase({ 数字发行: '2026-12-25' }), undefined)
  assert.equal(phase({ 影院上映: '2026-12-01', 实体发行: '2026-12-25' }), undefined)
  assert.equal(phase({ 影院上映: '2026-12-26', 数字发行: '2026-12-26' }).name, '数字发行')
  assert.equal(phase({ 首映: '2027-02-01', 电视播出: '2027-05-01' }), undefined)
  assert.equal(hasReleaseDates({ GLOBAL: { 限定上映: '2027-02-01' } }), false)
  assert.equal(hasReleaseDates({}), false)
})

test('refresh feedback distinguishes partial results from an unchanged calendar', () => {
  const fresh = { updated: '2026-12-26T02:41:43+08:00', partial: false }
  assert.equal(calendarRefreshMessage(fresh), '日历已刷新')
  assert.equal(calendarRefreshMessage({ ...fresh, partial: true }), '日历已刷新，部分排期未能更新')
  assert.equal(calendarRefreshMessage({ ...fresh, partial: true }, fresh.updated), '日历未更新，请稍后重试')
  assert.equal(calendarRefreshMessage({ partial: true }), '日历未更新，请稍后重试')
})

test('resource selection is independent of resolution and freezes the chosen score weight', () => {
  const options = { order: 'seeder', weight: 5 }
  const rules = { quality: '4k', source: [] }
  assert.equal(ruleLabel(rules), '4K')
  const saved = selection('score', options)
  options.weight = 20
  assert.deepEqual(saved, { mode: 'score', weight: 5 })
  assert.equal(ruleLabel({ ...rules, selection: saved }), '4K · 评分优先')
  for (const mode of ['site', 'seeder']) {
    assert.deepEqual(selection(mode, options), { mode })
  }
})

const show = { type: 'TV', tmdbid: '11', season: 2, total: 7 }
const dates = ['2026-01-01', '2026-01-02', '2026-01-03', '2026-01-04', '2026-01-05', '2026-01-06', ''].map(
  (date, i) => ({ n: i + 1, date, name: '' }),
)
const today = '2026-01-05'
const library = { episodes: { 1: [{ file: 'local' }] }, local: true, complete: true }
const downloading = { film_key: 'TV:11', season: 2, target: 'E02–03', state: 'Stoped' }
const statuses = (s = show, l = library, t = [downloading], checking = []) =>
  episodes(s, dates, l, t, today, checking).map((e) => e.state)

test('calendar has whole Monday weeks and clamps month movement in leap years', () => {
  assert.equal(moveDay('2024-01-31', 1, true), '2024-02-29')
  assert.equal(moveDay('2026-12-31', 1), '2027-01-01')
  assert.deepEqual(calendarDays('2026-12-31', false), [
    '2026-12-28',
    '2026-12-29',
    '2026-12-30',
    '2026-12-31',
    '2027-01-01',
    '2027-01-02',
    '2027-01-03',
  ])
  const month = calendarDays('2026-08-14', true)
  assert.equal(month.length, 42)
  assert.equal(dayName(month[0]), '一')
  assert.equal(dayName(month.at(-1)), '日')
})
test('dates, verified episodes and paused range tasks win over stored lack counts', () => {
  assert.deepEqual(statuses({ ...show, lack: 7 }), ['have', 'job', 'job', 'miss', 'miss', 'later', 'unknown'])
  assert.equal(pickEpisode(episodes(show, dates, library, [downloading], today), today).n, 5)
  assert.equal(statuses({ ...show, start: 5 })[3], 'unknown')
  assert.equal(statuses(show, library, [], [downloading])[1], 'unknown')
  assert.equal(statuses(show, library, [], [downloading])[3], 'miss')
})
test('uncertain library, task feed and ambiguous pack never manufacture gaps', () => {
  assert.ok(!statuses(show, { ...library, complete: false }).includes('miss'))
  assert.ok(!episodes(show, dates, library, undefined, today).some((e) => e.state === 'miss'))
  assert.ok(!statuses(show, library, [{ ...downloading, target: '4K' }]).includes('miss'))
  assert.ok(!statuses(show, library, [{ ...downloading, season: undefined }]).includes('miss'))
  assert.equal(statuses(show, library, [{ ...downloading, season: 3 }])[1], 'miss')
  assert.equal(statuses(show, library, [{ ...downloading, film_key: 'MOV:11' }])[1], 'miss')
})
test('scope requires the exact film, season and single episode or full-season range', () => {
  const matches = (episode, n = 0, extra = {}) =>
    matchesPart({ kind: 'TV', tmdbid: '11', episode, ...extra }, show, n, 7)
  assert.ok(matches('S02'))
  assert.ok(matches('S02 E01-E07'))
  assert.ok(matches('S02E04', 4, { kind: 'ANI' }))
  for (const part of ['S02E01-E06', 'S01', 'S01-S02', 'E01', 'S02E05', '']) assert.ok(!matches(part))
  assert.ok(!matches('S02 E01-E07', 1))
  assert.ok(!matches('S02E04', 4, { tmdbid: '12' }))
  assert.ok(!matches('S02E04', 4, { kind: 'MOV' }))
  assert.notEqual(key(show), key({ ...show, season: 1 }))
})
test('film is a single dated row even without a schedule or library match', () => {
  const film = { ...show, type: 'MOV', season: 0 }
  assert.equal(episodes(film, [], undefined, [], today)[0].state, 'unknown')
  assert.equal(episodes(film, [{ n: 0, date: today, name: '数字发行' }], library, [], today)[0].state, 'have')
})

test('calendar combines digital releases and individual episodes and applies corrected dates and filters', () => {
  const film = { type: 'MOV', tmdbid: '11', season: 0, title: 'Film' }
  const sub = { ...show, start: 3 }
  const catalog = {
    events: [
      { ...film, date: today, n: 0, backdrop: 'art' },
      { ...show, date: today, n: 2 },
      { ...show, date: '2026-01-01', n: 3 },
      { ...show, date: today, n: 4 },
      { ...show, date: today, season: 3, n: 1 },
    ],
    searches: [{ date: today, tmdbid: '11', status: 'unmatched' }],
  }
  const scheduled = [
    { work: sub, ep: { date: today, n: 3, state: 'have' } },
    { work: film, ep: { date: today, n: 0, state: 'unknown' } },
  ]
  const rows = calendarEvents(catalog, scheduled, [film, sub], 'all', false)
  assert.equal(rows.length, 4)
  assert.ok(rows.every(r => r.ep.date === today))
  assert.equal(rows.find(r => r.work.type === 'MOV').work.backdrop, 'art')
  assert.equal(rows.find(r => r.work.type === 'MOV').status, 'unmatched')
  assert.equal(rows.find(r => r.ep.n === 3).state, 'have')
  const filtered = calendarEvents(catalog, scheduled, [sub], 'TV', true)
  assert.deepEqual(filtered.map(r => r.ep.n), [3, 4])
  assert.ok(filtered.every(r => !r.status))
  assert.equal(calendarEvents(catalog, [], [], 'MOV', false).length, 1)
  assert.equal(calendarEvents(catalog, [], [], 'MOV', true).length, 0)
})

test('regional releases retain distinct formats but only the first global digital day has a search status', () => {
  const film = { type: 'MOV', tmdbid: '11', season: 0, n: 0, title: 'Film', region: 'US',
    date: '2026-01-30', digital_date: '2026-01-28', name: '数字发行' }
  const catalog = {
    events: [film, { ...film, name: '实体发行' }, { ...film, region: 'JP', date: film.digital_date }],
    searches: [film.date, film.digital_date].map(date => ({ date, tmdbid: '11', status: 'matched' })),
  }
  const rows = calendarEvents(catalog, [], [film], 'MOV', true, 'US')
  assert.equal(new Set(rows.map(row => row.id)).size, 2)
  assert.ok(rows.every(row => !row.status))
  assert.equal(calendarEvents(catalog, [], [], 'MOV', false, 'JP')[0].status, 'matched')
  assert.equal(calendarEvents(catalog, [], [], 'MOV', false, 'US', '实体发行').length, 1)
  assert.equal(calendarEvents(catalog, [], [], 'MOV', false, 'JP', '实体发行').length, 0)
})

test('calendar hero follows the filtered server ranking without reordering rows or losing rank zero', () => {
  const date = '2026-12-29'
  const row = { type: 'MOV', season: 0, n: 0, region: 'US', name: '数字发行', date }
  const catalog = {
    searches: [], events: [
      { ...row, tmdbid: '11' },
      { ...row, tmdbid: '12', backdrop: '/b', feature_rank: 3 },
      { ...row, tmdbid: '13', backdrop: '/a', feature_rank: 0, name: '实体发行' },
      { ...row, tmdbid: '14', backdrop: '/c', region: 'GB', feature_rank: 1 },
    ],
  }
  const visible = format => calendarEvents(catalog, [], [], 'all', false, 'US', format)
  const rows = visible('')
  assert.equal(calendarFeature(rows).work.tmdbid, '13')
  assert.deepEqual(rows.map(r => r.work.tmdbid), ['11', '12', '13'])
  assert.equal(calendarFeature(visible('数字发行')).work.tmdbid, '12')
  assert.equal(calendarFeature(rows.slice(0, 1)), undefined)
  assert.equal(calendarFeature([{ work: { backdrop: '/old' } }]).work.backdrop, '/old')
})

test('release details omit ordinary subscriptions but keep pauses and search outcomes', () => {
  assert.equal(releaseDetailStatus('已订阅'), '')
  assert.equal(releaseDetailStatus('已订阅', true), '订阅已暂停')
  assert.equal(releaseDetailStatus('订阅已暂停'), '订阅已暂停')
  assert.equal(releaseDetailStatus('订阅已暂停', false), '')
  assert.equal(releaseDetailStatus(releaseStatus.unmatched), '暂无匹配资源')
  assert.equal(releaseDetailStatus(releaseStatus.failed), '自动搜索失败')
})

test('release timeline keeps global search independent and counts down only to local digital release', () => {
  const today = '2026-12-26'
  const dates = {
    GLOBAL: { 数字发行: '2026-12-29' },
    US: { 影院上映: '2026-12-27', 数字发行: '2026-12-29', 实体发行: '2026-12-29' },
    GB: { 数字发行: '2027-01-01' },
  }
  const us = releaseTimeline(dates, 'US', today)
  assert.equal(us.global, undefined)
  assert.deepEqual(us.points.map(p => p.countdown), ['', '3 天后', ''])
  assert.deepEqual(us.points.map(p => p.year), ['', '', ''])
  assert.equal(releaseTimeline(dates, 'US', '2026-12-29').points[1].countdown, '今天')
  assert.equal(releaseTimeline(dates, 'US', '2026-12-30').points[1].countdown, '')
  const gb = releaseTimeline(dates, 'GB', today)
  assert.equal(gb.global, '2026-12-29')
  assert.equal(gb.digital, us.digital)
  assert.equal(gb.points[1].year, '2027')
  assert.equal(gb.points[1].countdown, '6 天后')
  const missing = releaseTimeline(dates, 'HK', today)
  assert.ok(missing.points.every(p => !p.day && !p.countdown && !p.year))
  assert.equal(missing.global, '2026-12-29')
  assert.equal(releaseLabel('2026-12-27', today, '实体发行'), '明天')
  assert.equal(releaseLabel(today, today, '数字发行'), '今天')
})

test('release lookup keeps digital dates separate from other releases and uses the earliest worldwide date', () => {
  const today = '2026-12-26'
  const dates = { GLOBAL: { 首映: '2026-10-10', 限定上映: '2026-12-01', 影院上映: today, 电视播出: '2027-03-15' } }
  assert.equal(digitalReleaseHint(dates, today), '数字发行日期待定')
  dates.GLOBAL.数字发行 = '2026-12-30'
  dates.FR = { 数字发行: '2027-02-23' }
  assert.equal(digitalReleaseHint(dates, today), '全球最早数字发行 12月30日 · 4 天后')
  assert.equal(digitalReleaseHint({ GLOBAL: { 数字发行: '2027-01-01' } }, today), '全球最早数字发行 2027-01-01 · 6 天后')
  assert.equal(releaseTimeline(dates, 'FR', today).global, '2026-12-30')
  const global = releaseTimeline(dates, 'GLOBAL', today)
  assert.deepEqual(global.points.map(p => p.name), ['影院上映', '数字发行', '实体发行'])
  assert.equal(global.points[2].day, undefined)
})
