import assert from 'node:assert/strict'
import test from 'node:test'
import { evaluate, weights, bytes, librarySpecs, sortCandidates, unknown } from '../src/resourceScore.ts'

function score(changes = {}, weight = 15, profile = null) {
  return evaluate(
    {
      id: 1,
      kind: 'MOV',
      tmdbid: '123',
      media: '',
      episode: '',
      site: 'One',
      size: '67.8G',
      seeders: 42,
      releasegroup: 'Orbit',
      respix: '',
      restype: '',
      video_encode: '',
      reseffect: '',
      torrent_name: 'Example.2160p.UHD.REMUX.DV.HDR10.HEVC.TrueHD.7.1.Atmos-Orbit',
      audio_tags: ['TrueHD Atmos'],
      specs: { res: '2160p', hdr: 'DV / HDR10', source: 'UHD Remux', codec: 'HEVC', basis: 'release' },
      ...changes,
    },
    { weight, profile },
  )
}
const luma = {
  id: 2,
  releasegroup: 'Luma',
  seeders: 75,
  specs: { res: '2160p', hdr: 'DV / HDR10', source: 'UHD Blu-ray', codec: 'HEVC', basis: 'release' },
  audio_tags: ['DTS:X'],
  torrent_name: 'Example.2160p.UHD.BluRay.DV.HDR10.x265.DTS-X.7.1-Luma',
}

test('weights always total 100 and can reverse two otherwise similar editions', () => {
  for (const w of weights) {
    const { limits } = score({}, w)
    assert.deepEqual(limits, { audio: 35, res: 25, hdr: 15, source: 25 - w, seeds: w })
    assert.equal(score({ seeders: 50 }, w).total, 100)
  }
  assert.deepEqual(score().points, { audio: 35, res: 25, hdr: 15, source: 10, seeds: 12 })
  assert.deepEqual(
    sortCandidates([score(), score(luma)], 'rank').map((c) => c.total),
    [98, 97],
  )
  assert.deepEqual(
    sortCandidates([score(luma, 5), score({}, 5)], 'rank').map((c) => c.total),
    [99, 96],
  )
  assert.equal(score(luma, 5).id, 2)
})
test('seeding thresholds, ties and unknown values', () => {
  for (const [n, points] of [
    [null, null],
    [-1, null],
    [0, 0],
    [1, 3],
    [4, 3],
    [5, 6],
    [19, 6],
    [20, 12],
    [49, 12],
    [50, 15],
    [1234, 15],
  ]) {
    assert.equal(score({ seeders: n }).points.seeds, points)
  }
  assert.equal(sortCandidates([score({ seeders: 50 }), score({ seeders: 60 })], 'rank')[0].seeds, 60)
  assert.equal(score({ seeders: null }).grade, '85+')
})
test('audio tags never stack and capability hints never change score', () => {
  const profile = { device: 'Apple TV', player: 'Native Player', truehd: false, dv: false, dtsx: true }
  const c = score({ audio_tags: ['TrueHD Atmos', 'DTS:X', 'AAC'] }, 15, profile)
  assert.equal(c.total, 97)
  assert.deepEqual(c.issues, ['4K 杜比视界', 'Dolby TrueHD'])
  assert.equal(score({ audio_tags: ['TrueHD'] }).points.audio, 32)
  assert.equal(score({ audio_tags: ['DD+ Atmos'] }).points.audio, 26)
  assert.equal(score({ audio_tags: ['Atmos（编码未标注）'] }).points.audio, null)
})
test('unmarked HDR and subtitles stay unknown, CHS and size do not change totals', () => {
  const weak = {
    torrent_name: 'Example.1080p.WEB-DL.DDP5.1.Mandarin',
    audio_tags: ['DD+'],
    specs: { res: '1080p', source: 'WEB-DL', audio: 'DD+ 5.1' },
  }
  const c = score(weak)
  assert.equal(c.specs.audio, 'DD+ 5.1')
  assert.equal(c.specs.subs, unknown)
  assert.equal(c.specs.hdr, unknown)
  assert.deepEqual(c.points, { audio: 20, res: 15, hdr: null, source: 6, seeds: 12 })
  const tagged = score({ ...weak, specs: { ...weak.specs, subs: '标注简中' }, size: '800M' })
  assert.equal(tagged.grade, c.grade)
  assert.equal(tagged.specs.subs, '标注简中')
  assert.equal(score({ specs: {}, torrent_name: 'Example.DVDRip', audio_tags: ['未标注'], seeders: null }).grade, '—')
})
test('structured metadata and file units are respected', () => {
  const c = score({
    torrent_name: 'Example',
    specs: { res: '2160p', hdr: 'DV', source: 'UHD Blu-ray', codec: 'HEVC' },
    respix: '4K',
    reseffect: 'Dolby Vision',
    restype: 'BluRay',
    video_encode: 'x265',
  })
  assert.equal(c.specs.codec, 'HEVC')
  assert.equal(c.specs.source, 'UHD Blu-ray')
  assert.equal(c.specs.hdr, 'DV')
  assert.equal(bytes('512 MiB'), bytes('0.5G'))
  for (const [sort, order] of [
    ['small', [2, 1, 3]],
    ['large', [1, 2, 3]],
    ['original', [1, 3, 2]],
  ]) {
    assert.deepEqual(
      sortCandidates([score(), score({ id: 3, size: null }), score({ id: 2, size: '980M' })], sort).map(
        (c) => c.id,
      ),
      order,
    )
  }
})
test('identity requires the correct work, type, season and exact episode', () => {
  const tv = { kind: 'TV', episode: 'S01 E03' }
  assert.equal(score(tv).valid, true)
  assert.equal(score(tv).target, score({ kind: 'ANI', episode: 'S1E3' }).target)
  for (const other of [
    {},
    { ...tv, tmdbid: '92' },
    { ...tv, episode: 'S01 E04' },
    { ...tv, episode: 'S02 E03' },
  ]) {
    assert.notEqual(score(tv).target, score(other).target)
  }
  for (const other of [
    { kind: 'TV' },
    { tmdbid: 'DB:1' },
    { tmdbid: '' },
    { ...tv, episode: 'S01' },
    { ...tv, episode: 'S01 E02-E05' },
  ]) {
    assert.equal(score(other).valid, false)
  }
})
test('library stream metadata wins over filenames and unavailable tracks are not empty tracks', () => {
  const file = {
    file: 'Example.1080p.BluRay.SDR.mkv',
    specs: { res: '2160p', hdr: 'DV / HDR10', codec: 'HEVC' },
    range: 'DOVIWithHDR10',
    resolution: '4K',
    codec: 'HEVC',
    audio: [],
    subtitles: null,
  }
  const c = librarySpecs(file, 'Jellyfin')
  assert.equal(c.res, '2160p')
  assert.equal(c.hdr, 'DV / HDR10')
  assert.equal(c.subs, unknown)
  assert.equal(librarySpecs({ ...file, subtitles: [] }, 'Emby').subs, '无字幕')
  assert.equal(
    librarySpecs({ ...file, subtitles: [{ label: '简中', external: true }] }, 'Emby').subs,
    '简中 · 外挂',
  )
})

test('server projection wins over stale file and candidate names, including explicit unknowns', () => {
  const specs = { res: '1080p', hdr: 'SDR', codec: 'H.264', audio: '默认 · AAC\n最佳 · TrueHD' }
  const file = { file: 'Wrong.4K.DV.HEVC.mkv', audio: [], subtitles: null, specs }
  for (const s of [librarySpecs(file, 'Jellyfin'), score({ specs }).specs]) {
    assert.equal(s.res, '1080p')
    assert.equal(s.hdr, 'SDR')
    assert.equal(s.codec, 'H.264')
    assert.equal(s.audio, specs.audio)
  }
  assert.equal(librarySpecs({ ...file, specs: undefined }, 'Jellyfin').res, unknown)
  assert.equal(score({ specs: undefined, torrent_name: 'Wrong.4K.DV.mkv' }).specs.hdr, unknown)
})

test('4K Atmos precedes the DD+ 5.1 fallback and preferred groups only break recommendation ties', () => {
  const choice = (id, tier, group, seeders) => score({
    id, preference: { tier, group }, seeders, audio_tags: ['DD+'], respix: '2160p', restype: 'WEB-DL',
  })
  const fallback = choice(1, 1, 0, 800)
  const preferred = choice(2, 1, 1, 50)
  const atmos = choice(3, 2, 0, 5)
  const unrelated = choice(4, 0, 1, 1200)
  const weaker = choice(5, 1, 2, 20)
  const rows = [unrelated, fallback, preferred, atmos, weaker]
  assert.equal(fallback.total, preferred.total)
  assert.deepEqual(sortCandidates([...rows], 'rank').map(r => r.id), [3, 2, 1, 5, 4])
  assert.deepEqual(sortCandidates([...rows], 'seeds').map(r => r.id), [4, 1, 2, 5, 3])
  assert.deepEqual(sortCandidates(rows, 'original').map(r => r.id), [4, 1, 2, 3, 5])
})
