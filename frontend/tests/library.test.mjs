import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { formatStyle, losslessAspect, trackStyle } from '../src/formatMetrics.ts'
import {
  badges, guideMarks, formats, formatGroups, groupAudio, audioMark, emptyFilters, pick, subset, order, seasonList,
  listFormats, searchFormats, activityFormats, editionFormats, editionIndex, editionSubtitles, releaseFormats, videoFields, audioFields,
  editionSummary, movieEdition, originalNameParts, upgradeIndex, upgradeLocation, withoutEdition,
} from '../src/library.ts'

test('movie summaries and highlighted release markers belong only to the selected version', () => {
  const movie = {
    resolution: '4K', source: '原盘封装', inferred: ['source'],
    cut: { label: '最终剪辑版', name: 'Final Cut', matched: 'Final.Cut' },
    original_file: 'The.Final.Cut.2004.Final.Cut.2160p.mkv',
  }
  assert.deepEqual(movieEdition(movie, 0, false), {
    title: '最终剪辑版', version: 'Final Cut', description: '原盘封装',
  })
  assert.equal(movieEdition(movie, 1, true).description, '4K · 原盘封装')
  assert.deepEqual(originalNameParts(movie), {
    before: 'The.Final.Cut.2004.', marker: 'Final.Cut', after: '.2160p.mkv',
  })
  assert.equal(movieEdition({}, 2, true).title, '版本 3')
  assert.equal(movieEdition({}, 0, false).title, '电影文件')
  assert.deepEqual(originalNameParts({ cut: movie.cut }), { before: '' })
  assert.deepEqual(originalNameParts({ original_file: 'Film.mkv', cut: movie.cut }), { before: 'Film.mkv' })
})

test('edition summaries show known sources and preserve provenance for comparisons', () => {
  const file = {
    source: 'WEB-DL', codec: 'HEVC', size: '23.5 GB', resolution: '4K',
    inferred: ['source', 'resolution'], inference_note: '分辨率、片源',
  }
  assert.equal(editionSummary(file), 'WEB-DL · HEVC · 23.5 GB')
  assert.equal(movieEdition(file, 0, true).description, '4K · WEB-DL')
  assert.equal(movieEdition({ source: '蓝光', inference_note: '片源' }, 0, false).description, '蓝光')
  assert.deepEqual(file.inferred, ['source', 'resolution'])
  assert.equal(file.inference_note, '分辨率、片源')
  for (const source of [undefined, null, '', '  ', '未知', '未标注', 'Unknown']) {
    assert.equal(editionSummary({ ...file, source }), 'HEVC · 23.5 GB')
    assert.equal(movieEdition({ ...file, source }, 0, false).description, '')
  }
  assert.equal(editionSummary({ size: '8 GB' }), '8 GB')
  assert.equal(editionSummary({}), '')
})

test('header playback and file inspection resolve the same edition after a refresh', () => {
  const versions = [{ file_key: 'a' }, { file_key: 'b' }]
  assert.equal(editionIndex(versions, { fileKey: 'b', index: 0 }), 1)
  assert.equal(editionIndex(versions, { fileKey: 'missing', index: 1 }), 0)
  assert.equal(editionIndex(versions, { index: 1 }), 1)
  assert.equal(editionIndex(versions, { index: 2 }), 0)
})

test('subtitle management follows the selected file owner across entry points and reordering', () => {
  const stock = { local: true, server: 'jellyfin' }
  const a = { item_id: 'movie-A', file_key: 'a'.repeat(64) }
  const b = { item_id: 'movie-B', file_key: 'b'.repeat(64) }
  for (const film of [{ tmdbid: 550 }, { type: 'MOV', tmdbid: '550', item_id: a.item_id }]) {
    const target = editionSubtitles(film, stock, b, 1, 42)
    assert.deepEqual(target.film, { type: 'MOV', tmdbid: '550', item_id: b.item_id })
    assert.equal(target.season, 0)
    assert.equal(target.episode, 0)
    assert.equal(target.version, b)
    const reordered = [b, a]
    const index = editionIndex(reordered, { fileKey: b.file_key, index: 1 })
    assert.equal(editionSubtitles(film, stock, reordered[index], 1, 0).key, target.key)
    assert.notEqual(editionSubtitles(film, stock, a, 1, 0).key, target.key)
  }
})

test('upgrade pins the exact copy and removal preserves other owners and episodes', () => {
  const a = { item_id: 'A', file_key: 'a'.repeat(64), url: 'a' }
  const b = { item_id: 'B', file_key: 'b'.repeat(64), url: 'b' }
  const stock = { server: 'emby', local: true, versions: [a, b], episodes: { 1: [a, b], 2: [b] } }
  const target = editionSubtitles({ tmdbid: 12 }, stock, b, 1, 0)
  assert.deepEqual(upgradeLocation('TV:12', 2, 3, b), {
    path: '/upgrade', query: { key: 'TV:12', season: 2, episode: 3, item: 'B', file: b.file_key },
  })
  assert.equal(upgradeIndex(stock.versions, b.item_id, b.file_key), 1)
  assert.equal(upgradeIndex([b, a], b.item_id, b.file_key), 0)
  assert.equal(upgradeIndex([a], b.item_id, b.file_key), -1)
  assert.equal(upgradeIndex([b], a.item_id, b.file_key), -1)
  assert.equal(upgradeIndex([b], b.item_id, undefined), -1)
  const remaining = withoutEdition(stock, target)
  assert.deepEqual(remaining.versions, [a])
  assert.equal(remaining.url, 'a')
  assert.equal(remaining.local, true)
  assert.equal(withoutEdition({ ...stock, versions: [b] }, target).local, false)
  const episode = editionSubtitles({ type: 'TV', tmdbid: 23 }, stock, b, 2, 2)
  assert.deepEqual(withoutEdition(stock, episode).episodes, { 1: [a, b] })
  assert.deepEqual(stock.versions, [a, b])
})

test('local episodes and revisions have independent subtitle sessions', () => {
  const film = { type: 'TV' }
  const stock = { local: true, media_server: 'emby' }
  const file = { item_id: 'series-1', file_key: '1'.repeat(64) }
  const target = editionSubtitles(film, stock, file, 2, 4)
  assert.deepEqual(target.film, { type: 'TV', tmdbid: 'local', item_id: 'series-1' })
  assert.deepEqual([target.season, target.episode], [2, 4])
  assert.notEqual(editionSubtitles(film, stock, file, 2, 5).key, target.key)
  assert.notEqual(editionSubtitles(film, stock, file, 3, 4).key, target.key)
  assert.notEqual(editionSubtitles(film, stock, { ...file, file_key: '2'.repeat(64) }, 2, 4).key, target.key)
  for (const [s, e] of [[0, 4], [2, 0], [1000, 1], [2, 10000], [2, 1.5]]) {
    assert.equal(editionSubtitles(film, stock, file, s, e), undefined)
  }
})

test('unverified files and unsupported servers keep stream inspection read-only', () => {
  const film = { type: 'MOV', tmdbid: '550', item_id: 'seed' }
  const stock = { local: true, server: 'jellyfin' }
  const file = { item_id: 'owner', file_key: '1'.repeat(64) }
  for (const invalid of [undefined, { ...stock, local: false }, { ...stock, server: 'plex' }]) {
    assert.equal(editionSubtitles(film, invalid, file, 0, 0), undefined)
  }
  for (const invalid of [undefined, {}, { file_key: file.file_key }, { ...file, file_key: 'unknown' },
    { ...file, item_id: '../other' }]) {
    assert.equal(editionSubtitles(film, stock, invalid, 0, 0), undefined)
  }
})

const movie = {
  type: 'MOV',
  title: '星际穿越',
  original_title: 'Interstellar',
  year: 2014,
  choices: [
    { count: 2, resolution: '4K', effect: 'vision', chinese: null, sound: 'atmos', carrier: 'thd' },
    { count: 2, resolution: '1080p', effect: 'sdr', chinese: true, sound: 'ma' },
  ],
}
const tv = {
  type: 'TV',
  title: 'The Expanse',
  year: '2015',
  seasons: { 2: 2, 1: 1 },
  choices: [
    { season: 1, episode: 1, count: 1, resolution: '4K', effect: 'plus', chinese: false, sound: 'dtsx' },
    { season: 2, episode: 2, count: 1, resolution: '1080p', effect: 'hdr', chinese: true, sound: 'ddp' },
  ],
}
const all = [movie, tv]
test('stream grids preserve old server measurements and keep tracks separate after reordering', () => {
  const v = { video_detail: '3840 × 1600 · 10 bit · 23.976 fps · 22.42 Mbps', effect: 'vision', range: 'DV / HDR10',
    audio_tracks: [
      { id: 0, title: 'Restored Mono Mix', codec: 'FLAC', language: 'eng', bitrate: 480000, is_default: true },
      { id: 1, codec: 'TrueHD', spatial: 'Dolby Atmos', language: 'eng', is_best: true, bitrate: 5600000 },
    ] }
  assert.deepEqual(videoFields(v).map(f => f.value), ['3840 × 1600', '10', '23.976', '22.42', 'HDR10'])
  assert.deepEqual(videoFields(v, [{label: '色深', value: '10'}]).map(f => f.label), ['色深', '兼容格式'])
  const rows = groupAudio(v).sections[0].rows
  const data = { 1: [{label: '动态对象', value: '13', unit: '个'}] }
  assert.deepEqual(rows.map(row => audioFields(row, data[row.id])[0].value), ['13', '480'])
  assert.equal(rows[1].original, 'Restored Mono Mix')
  assert.deepEqual(audioFields(rows[0]), [{label: '码率', value: '5.60', unit: 'Mbps'}])
  assert.deepEqual(videoFields({file: 'Test.4K.DV.mkv'}), [])
})
const filters = emptyFilters()
test('poster puts resolution beside one effect and keeps audio on its own row', () => {
  const poster = spec => listFormats(spec, 'poster')
  assert.deepEqual(poster({ ...movie.choices[0], enhanced: true }), {
    picture: [{ mark: 'uhd' }, { mark: 'vision' }],
    audio: 'thdatmos',
    label: '4K UHD · Dolby Vision · Dolby TrueHD + Atmos',
  })
  assert.equal(poster(pick(tv, { ...filters, resolution: '1080p' })).label, 'FHD · HDR10 · Dolby Digital Plus')
  assert.equal(poster({ resolution: '2160p', effect: 'plus', sound: 'atmos', carrier: 'ddp' }).label,
    '4K UHD · HDR10+ · Dolby Digital Plus + Atmos')
  assert.equal(poster({ resolution: '720p', effect: 'sdr', enhanced: true }).label, 'HD · IMAX Enhanced')
  assert.equal(poster({ resolution: '480p', effect: 'sdr' }).label, 'SD')
  assert.equal(poster({ resolution: '4K' }).label, '4K UHD')
  assert.equal(poster({ resolution: '1440p' }).label, '1440p')
  assert.deepEqual(poster({ sound: 'dtsx' }).picture, [])
  assert.equal(poster({ effect: 'sdr' }), undefined)
  assert.equal(poster(undefined), undefined)
})

test('list badges preserve video order and keep precise values available for filters', () => {
  for (const [resolution, mark] of [['1080p','fhd'], ['1080P','fhd'], ['720p','hd'], ['480p','sd'],
    ['576p','sd'], ['FHD','fhd'], ['HD','hd'], ['SD','sd']]) {
    assert.deepEqual(listFormats({ resolution, effect: 'sdr' }).picture, [{ mark }, { text: 'SDR' }])
    assert.deepEqual(listFormats({ resolution, effect: 'vision' }, 'poster').picture, [{ mark }, { mark: 'vision' }])
    assert.deepEqual(guideMarks({ resolution }), new Set([mark]))
  }
  for (const resolution of ['1080i', '1440p']) {
    assert.deepEqual(listFormats({ resolution }).picture, [{ text: resolution }])
  }
  const choice = pick(movie, { ...filters, resolution: '1080p' })
  assert.equal(listFormats(choice).label, 'FHD · SDR · DTS-HD MA')
  assert.equal(choice.resolution, '1080p')
  assert.deepEqual(listFormats({resolution:'4K', effect:'SDR'}).picture, [{mark:'uhd'}, {text:'SDR'}])
  assert.deepEqual(listFormats({resolution:'720p'}).picture, [{mark:'hd'}])
})
test('search and shelf use one confirmed file, even if a preview reports another resolution', () => {
  const version = { resolution: '1080p', effect: 'DV', sound: 'atmos', carrier: 'ddp', local: true }
  assert.equal(searchFormats(version, '4K').label, 'FHD · Dolby Vision · Dolby Digital Plus + Atmos')
  assert.deepEqual(searchFormats(version), listFormats({...version, effect:'vision'}))
  assert.equal(searchFormats({ ...version, local: false }), undefined)
  assert.equal(searchFormats({ ...version, type: 'TV' }), undefined)
  assert.equal(searchFormats({ ...version, type: 'TV', spec_episode: 2 }).audio, 'ddpatmos')
  assert.equal(searchFormats({local:true}, '720p').label, 'HD')
  assert.equal(listFormats({sound:'dtsx', inferred:['audio']}), undefined)
  assert.equal(listFormats({effect:'HDR10+', sound:'dd'}).label, 'HDR10+ · Dolby Digital')
  assert.equal(listFormats({sound:'dtsx',carrier:'ma'}).label, 'DTS:X')
  assert.equal(listFormats({}), undefined)
})
test('query and sort work across all records without mutating the last-added order', () => {
  assert.deepEqual(subset(all, '  INTERSTELLAR ', filters), [movie])
  assert.deepEqual(subset(all, '2015', filters), [tv])
  assert.deepEqual(order(all, 'all', 1), [tv, movie])
  assert.equal(all[0], movie)
  assert.deepEqual(order(all, 'TV', 0), [tv])
  assert.deepEqual(subset([{ ...movie, choices: [] }], '', filters).length, 1)
})
test('combined filters must match a single file and episode, never count episodes as copies', () => {
  assert.equal(pick(movie, { ...filters, effect: 'vision', subtitles: 'yes' }), undefined)
  assert.equal(pick(movie, { ...filters, effect: 'vision', subtitles: 'no' }), undefined)
  assert.deepEqual(subset(all, '', { ...filters, copies: true }), [movie])
  assert.deepEqual(subset(all, '', { ...filters, resolution: '4K', subtitles: 'no' }), [tv])
  assert.equal(pick(tv, { ...filters, resolution: '4K', effect: 'hdr' }), undefined)
  assert.deepEqual(seasonList(tv), [1, 2])
  assert.equal(pick(tv, { ...filters, effect: 'hdr' }).season, 2)
})
test('shelf and detail show one Atmos badge with the selected carrier when known', () => {
  assert.deepEqual(badges(movie.choices[0]), ['vision', 'thdatmos'])
  assert.deepEqual(badges(movie.choices[0], true), ['uhd', 'vision', 'thdatmos'])
  assert.deepEqual(guideMarks(movie.choices[0]), new Set(['uhd', 'vision', 'atmos', 'thd', 'thdatmos']))
  assert.deepEqual(badges({ sound: 'atmos', carrier: 'ddp' }), ['ddpatmos'])
  assert.deepEqual(badges({ sound: 'atmos' }), ['atmos'])
  assert.deepEqual(badges({ sound: 'thd', carrier: 'thd' }), ['thd'])
  assert.deepEqual(badges({ sound: 'dtsx', carrier: 'ma' }), ['dtsx'])
  assert.deepEqual(badges(movie.choices[1], true), ['ma'])
  assert.deepEqual(badges(tv.choices[0], true), ['uhd', 'plus', 'dtsx'])
  assert.deepEqual(badges(tv.choices[1]), ['hdr', 'ddp'])
  assert.deepEqual(badges(undefined), [])
})

test('format groups cover all available badges and use self-contained SVGs', () => {
  assert.equal(Object.keys(formats).length, 16)
  assert.deepEqual(Object.values(formatGroups).flat().sort(), Object.keys(formats).sort())
  for (const id of Object.keys(formats)) {
    const svg = readFileSync(new URL('../src/assets/formats/' + id + '.svg', import.meta.url), 'utf8')
    assert.match(svg, /<svg[\s>]/)
    assert.doesNotMatch(svg, /<(image|script|foreignObject|animate)\b|\bon(load|error)\s*=|\bhref=["'](?!#)/i)
  }
})

test('resolution wordmarks share the HDR canvas and use their own aspect ratios', () => {
  for (const id of ['fhd', 'hd', 'sd']) {
    const svg = readFileSync(new URL('../src/assets/formats/' + id + '.svg', import.meta.url), 'utf8')
    assert.doesNotMatch(svg, /<text\b/)
    const [, width] = svg.match(/viewBox="0 0 ([\d.]+) 15\.66"/)
    for (const compact of [true, false]) {
      const size = parseFloat(formatStyle(id, compact)['--format-width'])
      assert.ok(Math.abs(size - Number(width) / 15.66) < 0.001)
    }
  }
})

test('detail and list logos use distinct frames from the shared measurements', () => {
  for (const mark of Object.keys(formats)) {
    const detail = formatStyle(mark, false)
    const list = formatStyle(mark, true)
    assert.ok(parseFloat(detail['--format-width']) > 0)
    assert.equal(list['--format-translate'], 'none')
    assert.equal(list['--format-height'], '0.768em')
  }
  const dts = formatStyle('dtsx', false)
  assert.equal(dts['--format-zoom'], '119%')
  assert.equal(dts['--format-translate'], 'translateY(-0.14em)')
  assert.equal(formatStyle('dtsx', true)['--format-top'], '-1.31em')
  assert.equal(formatStyle('ma', false)['--format-translate'], 'translateY(0.05em)')
  assert.equal(formatStyle('imax', false)['--format-translate'], 'translateY(0.08em)')
  for (const codec of ['aac', 'flac', 'pcm', 'opus', 'mp3']) {
    assert.match(trackStyle(codec).transform, /^translateY\(-/)
  }
  assert.equal(trackStyle('alac'), undefined)
})

test('the best main track leads without changing the default or borrowing its properties', () => {
  const base = { codec: 'TrueHD', language: 'eng', channels: 8, channel_label: '7.1' }
  const audio_tracks = [
    { ...base, id: 0, spatial: 'Dolby Atmos', is_best: true },
    { ...base, id: 1, is_default: true, language: 'jpn' },
  ]
  const result = groupAudio({ audio: ['Original', 'Dub'], audio_tracks })
  assert.equal(result.primary.name, '英语')
  assert.equal(result.primary.mark, 'thdatmos')
  assert.equal(result.primary.channels, '7.1')
  assert.deepEqual(result.sections[0].rows.map(t => t.mark), ['thdatmos', 'thd'])
  assert.equal(result.sections[0].rows[1].preferred, true)
  assert.equal(audioMark({ sound: 'atmos', carrier: 'ddp' }), 'ddpatmos')
  assert.equal(audioMark({ sound: 'atmos' }), 'atmos')
  assert.equal(audioMark({ sound: 'dtsx', carrier: 'ma' }), 'dtsx')
  assert.equal(groupAudio({ audio: [] }).primary, undefined)
})

test('single tracks never move ahead of higher priority language groups', () => {
  const audio_tracks = [
    { id: 0, language: 'fra' },
    { id: 1, language: 'eng' },
    { id: 2, language: 'eng', is_default: true },
    { id: 3, language: 'jpn', is_best: true },
    { id: 4, language: 'kor' },
  ]
  const order = () => groupAudio({ audio_tracks }).sections.map(s => s.rows.map(t => t.id))
  assert.deepEqual(order(), [[3], [2, 1], [0, 4]])
  audio_tracks[3].is_best = false
  assert.deepEqual(order(), [[2, 1], [0, 3, 4]])
  assert.deepEqual(audio_tracks.map(t => t.id), [0, 1, 2, 3, 4])
})

test('single language rows keep their names and commentary stays separate', () => {
  const base = { codec: 'Dolby Digital', channels: 2, channel_label: '2.0', language: 'eng' }
  const audio_tracks = [
    { ...base, id: 0, title: 'Original' },
    { ...base, id: 1, title: 'Doublage', language: 'fra' },
    { ...base, id: 2, title: '导演', commentary: true },
    { ...base, id: 3, title: 'Remix', is_best: true, codec: 'DTS-HD MA', channel_label: '5.1' },
  ]
  const { primary, sections } = groupAudio({ audio: [], audio_tracks })
  assert.equal(primary.mark, 'ma')
  assert.ok(!primary.preferred)
  assert.deepEqual(sections.map(s => s.title), ['英语', '', '评论音轨'])
  assert.deepEqual(sections.map(s => s.rows.map(t => t.id)), [[3, 0], [1], [2]])
  assert.equal(sections[1].rows[0].title, 'Doublage')
  assert.equal(groupAudio({ audio: ['Legacy track'] }).total, 1)
})

test('codec assets stay independent of the library format guide', () => {
  for (const codec of ['FLAC', 'AAC', 'PCM', 'Opus', 'MP3']) {
    const { primary } = groupAudio({ audio: [], audio_tracks: [{ id: 0, codec, is_default: true }] })
    assert.equal(primary.mark, undefined)
    assert.equal(primary.codec, codec)
    assert.ok(!Object.values(formats).some(([name]) => name === codec))
    const svg = readFileSync(new URL('../src/assets/formats/tracks/' + codec.toLowerCase() + '.svg', import.meta.url), 'utf8')
    assert.match(svg, /<svg[^>]*viewBox=/)
    assert.doesNotMatch(svg, /<(image|script|foreignObject|animate)\b|\bon(load|error)\s*=|\bhref=["'](?!#)/i)
  }
})

test('the lossless indicator is separate from codec logos and fits its column', () => {
  const root = new URL('../src/assets/formats/', import.meta.url)
  const svg = readFileSync(new URL('indicators/lossless.svg', root), 'utf8')
  const [, width, height] = svg.match(/viewBox="0 0 ([\d.]+) ([\d.]+)"/)
  assert.ok(Math.abs(Number(width) / Number(height) - losslessAspect) < 0.05)
  assert.equal(trackStyle('lossless'), undefined)
})

test('lossless labels stay with the confirmed tracks, even when the spatial logo and channels match', () => {
  const base = { codec: 'DTS-HD MA', spatial: 'DTS:X', channels: 8, lossless: true }
  const { sections } = groupAudio({
    audio: [],
    audio_tracks: [
      { ...base, id: 0, language: 'eng' },
      { ...base, id: 1, language: 'fra', codec: 'DTS', lossless: null },
      { ...base, id: 2, language: 'jpn' },
      { ...base, id: 3, language: 'deu', lossless: false },
      { id: 4, codec: 'TrueHD', spatial: 'Dolby Atmos', lossless: true, channels: 8 },
      { id: 5, codec: 'DD+', spatial: 'Dolby Atmos', lossless: false, channels: 8 },
      { id: 6, codec: 'FLAC', channels: 2, lossless: true, commentary: true },
    ],
  })
  assert.deepEqual(sections.map(s => s.rows.map(t => t.id)), [[0, 1, 2, 3, 4, 5], [6]])
  assert.deepEqual(sections[0].rows.map(t => [t.mark, t.lossless]), [
    ['dtsx', true], ['dtsx', false], ['dtsx', true], ['dtsx', false], ['thdatmos', true], ['ddpatmos', false],
  ])
  assert.equal(sections[1].rows[0].lossless, true)
  assert.equal(groupAudio({ audio: ['TrueHD Atmos 7.1'], lossless_surround: true }).primary, undefined)
})

test('best Atmos leads the edition while both FLAC mixes, unknowns and score keep their own rows', () => {
  const mono = { codec: 'FLAC', lossless: true, channels: 1, language: 'eng', bitrate: 480000 }
  const version = {
    resolution: '4K', effect: 'hdr', sound: 'atmos', carrier: 'thd',
    audio_tracks: [
      { ...mono, id: 0, title: 'Unrestored Mono Mix', is_default: true },
      { ...mono, id: 1, title: 'Restored Mono Mix' },
      { id: 2, language: 'eng', codec: 'TrueHD', spatial: 'Dolby Atmos', channels: 8, is_best: true, lossless: true },
      { id: 3, codec: 'Dolby Digital', channels: 6, language: 'zxx', title: 'Isolated Score' },
      { id: 4, codec: 'Dolby Digital', channels: 6, language: 'zxx' },
    ],
  }
  const { sections, summary } = groupAudio(version)
  assert.equal(summary, '5 条')
  assert.deepEqual(sections.map(s => s.title), ['英语', '', '独立配乐'])
  assert.deepEqual(sections.map(s => s.rows.map(t => t.id)), [[2, 0, 1], [4], [3]])
  const mixes = sections[0].rows.slice(1)
  assert.deepEqual(mixes.map(t => t.title), ['Unrestored Mono Mix', 'Restored Mono Mix'])
  assert.deepEqual(mixes.map(t => t.mix), ['原始混音', '修复混音'])
  assert.equal(mixes[0].preferred, true)
  assert.equal(sections[1].rows[0].name, '音轨 5')
  assert.equal(editionFormats(version).label, '4K UHD · HDR10 · Dolby TrueHD + Atmos · 7.1')
  assert.deepEqual(version.audio_tracks.map(t => t.id), [0, 1, 2, 3, 4])
  version.audio_tracks[2].is_best = false
  assert.equal(editionFormats(version).label, '4K UHD · HDR10 · FLAC · 1.0')
  assert.equal(editionFormats({ ...version, inferred: ['audio'] }).audio, undefined)
  assert.equal(editionFormats({ audio_tracks: [{ id: 0, codec: 'FLAC', commentary: true }] }), undefined)
})

test('extras never become a main track, even with a server best or default flag', () => {
  const file = { audio_tracks: [
    { id: 0, label: 'Isolated Music', codec: 'TrueHD', is_best: true },
    { id: 1, label: 'Commentary', codec: 'DD+', commentary: true, is_default: true },
  ] }
  const { primary, sections } = groupAudio(file)
  assert.equal(primary, undefined)
  assert.equal(editionFormats(file), undefined)
  assert.equal(sections[0].title, '配乐与评论')
  assert.equal(sections[0].rows[0].best, false)
  assert.equal(sections[0].rows[1].preferred, true)
})

test('a multilingual file has one row per track and only repeated languages have headings', () => {
  const languages = ['eng', 'eng', 'eng', 'eng', 'cmn', 'cmn', 'yue', 'jpn', 'kor', 'fra', 'deu',
    'spa', 'ita', 'por', 'rus', 'pol', 'tha', 'hin', 'zxx', 'eng']
  const audio_tracks = languages.map((language, id) => ({
    id, language, codec: 'Dolby Digital', channels: 6, is_default: id === 2, is_best: id === 2,
    title: id === 18 ? 'Isolated Score' : '', commentary: id === 19,
  }))
  const { summary, sections, primary } = groupAudio({ audio_tracks })
  assert.equal(summary, '14 种语言 · 20 条')
  assert.deepEqual(sections.map(s => [s.title, s.rows.length]), [['英语', 4], ['普通话', 2], ['', 12], ['配乐与评论', 2]])
  assert.equal(new Set(sections.flatMap(s => s.rows.map(t => t.id))).size, 20)
  assert.equal(primary.id, 2)
  assert.ok(primary.best && primary.preferred)
})

test('published claims keep unknowns, compound ranges and independent soundtracks distinct', () => {
  const marks = releaseFormats({ res: '1080p', hdr: 'DV / HDR10', audio: 'DD+ Atmos 5.1' })
  assert.deepEqual(marks.picture.map(b => b.mark), ['fhd', 'vision', 'hdr'])
  assert.equal(marks.audio, 'ddpatmos')
  assert.equal(marks.channels, '5.1')
  assert.equal(releaseFormats({ hdr: 'HDR' }).picture[0].text, 'HDR')
  assert.equal(releaseFormats({ audio: 'TrueHD / Dolby Atmos' }).audio, undefined)
  assert.equal(releaseFormats({ hdr: '未知', audio: '未标注' }), undefined)
})

test('lossless surround and 4K must be present on one version', () => {
  const film = { ...movie, choices: [
    { resolution: '4K', lossless_surround: false },
    { resolution: '1080p', lossless_surround: true },
  ] }
  assert.equal(pick(film, { ...filters, lossless: true }).resolution, '1080p')
  assert.equal(pick(film, { ...filters, lossless: true, resolution: '4K' }), undefined)
})

test('activity uses advertised video until confirmed, never combines versions or guesses audio', () => {
  const formats = { resolution: '4K', effect: 'vision', sound: 'dtsx', carrier: 'ma' }
  for (const state of ['running', 'paused', 'copying', 'sorted']) {
    assert.equal(activityFormats({ state, formats }).label, '4K UHD · Dolby Vision')
  }
  assert.equal(activityFormats({ state: 'ready', formats }).label, '4K UHD · Dolby Vision · DTS:X')
  assert.equal(activityFormats({ state: 'ready', resolution: '4K' }), undefined)
  assert.equal(activityFormats({ state: 'ready', formats: {}, effect: 'DV' }), undefined)
  assert.equal(activityFormats({ state: 'running', resolution: '1080p', effect: 'SDR' }).label, 'FHD · SDR')
  assert.equal(activityFormats({ state: 'running', formats: {} }), undefined)
})
