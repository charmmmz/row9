import assert from 'node:assert/strict'
import test from 'node:test'
import { adjustmentText, candidateSources, canSync, syncing, syncLabel, shiftText, language, trackNote, filterTracks, groupCaptions, matchLabel, matched, providerName } from '../src/subtitles.ts'
import { filterCandidates, languageMatches } from '../src/subtitleChoices.ts'

test('provider filter intersects script and format without changing server order or tickets', () => {
  const rows = [
    { source: 'opensubtitles', language: '简体中文', format: 'SRT', candidate: 'first' },
    { source: 'assrt', language: '繁体中文', format: 'SRT', candidate: 'second' },
    { language: '简英双语', format: 'ASS', candidate: 'legacy' },
  ]
  assert.deepEqual(candidateSources(['assrt'], rows), ['assrt', 'opensubtitles'])
  assert.deepEqual(candidateSources(['assrt', 'opensubtitles'], []), ['assrt', 'opensubtitles'])
  assert.deepEqual(filterCandidates(rows, 'assrt', 'zh-CN', 'ASS'), [rows[2]])
  assert.deepEqual(filterCandidates(rows, 'opensubtitles', 'zh-TW', ''), [])
  assert.deepEqual(filterCandidates(rows, '', 'exact:繁体中文', 'SRT'), [rows[1]])
  assert.deepEqual(filterCandidates(rows, '', 'all', ''), rows)
  assert.equal(matchLabel({ filename_match: true }), '文件名匹配')
  assert.equal(matchLabel({ filename_match: true, hash_match: true }), '文件哈希匹配')
  assert.equal(matched({ filename_match: true, rate_mismatch: true }), false)
})

test('subtitle results distinguish releases, hash matches, script and frame rate', () => {
  assert.equal(providerName(), 'Assrt')
  assert.equal(providerName('opensubtitles'), 'OpenSubtitles')
  assert.equal(matchLabel({ match: true }), '片源规格相符')
  assert.equal(matchLabel({ hash_match: true }), '文件哈希匹配')
  assert.equal(matched({ hash_match: true }), true)
  const drift = { match: true, rate_mismatch: true }
  assert.equal(matched(drift), false)
  assert.equal(matchLabel(drift), '帧率不同')
  assert.equal(languageMatches('英 简 繁 双语', 'zh-CN'), true)
  assert.equal(languageMatches('中文', 'zh-CN'), false)
  assert.equal(languageMatches('中文', 'all'), true)
})

const base = { file: '', language: 'eng', label: 'English', format: 'PGS', external: false }
const cn = {
  ...base,
  file: 'Demo.zh-CN.assrt.srt',
  language: 'zh-CN',
  label: 'Chinese (Simplified)',
  format: 'SRT',
  external: true,
  source: 'assrt',
}
const tc = { ...base, language: 'zho', label: 'Chinese (Traditional)' }
const en = { ...base, default: true, sdh: true }
const all = [cn, tc, en]

test('only verified external originals can request timing, active jobs cannot be submitted again', () => {
  const source = { ...cn, sync_ticket: 'signed' }
  assert.equal(canSync(source), true)
  assert.equal(canSync(cn), false)
  assert.equal(canSync({ ...source, external: false }), false)
  assert.equal(canSync({ ...source, synced_copy: true }), false)
  for (const state of ['queued', 'running']) {
    const row = { ...source, sync: { state } }
    assert.equal(syncing(row), true)
    assert.equal(canSync(row), false)
  }
  assert.equal(syncing({ ...source, sync: { state: 'review' } }), false)
})

test('timing detail separates the verified adjustment from confidence and suggested offsets', () => {
  const adjustment = { total: 1691, changed: 1691, resized: 0, min_ms: 9573, max_ms: 10183,
    segments: [9573, 9802, 10021, 10183].map(offset_ms => ({ offset_ms })) }
  const sync = { state: 'synced', confidence: 0.755239, adjustment }
  assert.equal(adjustmentText(sync), '分 4 段延后 9.573–10.183 秒 · 1,691 条')
  assert.equal(adjustmentText({ ...sync, adjustment: { ...adjustment, min_ms: -3000, max_ms: -10 } }),
    '分 4 段提前 0.010–3.000 秒 · 1,691 条')
  assert.equal(adjustmentText({ ...sync, adjustment: { ...adjustment, min_ms: -348, max_ms: 120, resized: 1 } }),
    '起止时间提前 0.348 秒至延后 0.120 秒 · 1,691 条')
  assert.equal(adjustmentText({ ...sync, adjustment: { ...adjustment, changed: 0 } }), '时间码未变化')
  assert.equal(adjustmentText({ state: 'synced' }), '无法核对调整量')
  assert.equal(adjustmentText({ state: 'synced', offset_ms: -500 }), '整体提前 0.500 秒')
  assert.equal(syncLabel({ sync: { state: 'synced', offset_ms: 500 } }, true), '已生成校时版')
  assert.equal(adjustmentText({ state: 'aligned', offset_ms: 40 }), '未调整时间轴')
  assert.equal(adjustmentText({ state: 'review', offset_ms: 2000 }), '未调整时间轴')
  assert.equal(adjustmentText({ state: 'running' }), '')
  assert.equal(shiftText(0), '未调整')
})

test('timing labels distinguish directions, confidence failures, originals and output copies', () => {
  const status = (state, offset_ms) => syncLabel({ ...cn, sync: { state, offset_ms } })
  assert.equal(status('synced', 23946), '已生成校时版 · 延后 23.946 秒')
  assert.equal(status('synced', -500), '已生成校时版 · 提前 0.500 秒')
  assert.equal(status('aligned', 0), '时间轴已匹配')
  assert.match(status('review'), /核对片源/)
  assert.match(status('failed'), /原字幕已保留/)
  assert.equal(syncLabel(cn), '')
  const copy = { ...cn, synced_copy: true }
  assert.deepEqual(filterTracks([cn, copy], 0, '校时版'), [copy])
})

test('language summaries ignore storage, merge formats and preserve accessibility and commentary', () => {
  const tracks = [
    base,
    en,
    tc,
    cn,
    { ...cn, external: false },
    { ...cn, format: 'ASS' },
    { ...base, forced: true },
    { ...base, language: 'fra', label: 'French' },
    { ...base, label: 'English Commentary 1', commentary: true },
  ]
  const result = groupCaptions(tracks)
  assert.equal(result.summary, '简中 · 繁中 · 英语')
  assert.deepEqual(result.main[0].details, ['SRT / ASS'])
  assert.deepEqual(result.main[0].tracks.map(track => track.external), [true, false, true])
  assert.equal(result.comments[0].tracks.length, 1)
  assert.deepEqual(result.main[2].details, ['PGS', '听障 · PGS', '强制 · PGS'])
  assert.equal(result.other[0].name, '法语')
  assert.deepEqual(result.comments[0].details, ['PGS · 评论 1'])
})
test('unprobed, absent and script-unspecified captions stay distinct', () => {
  assert.equal(groupCaptions(null).summary, '暂无信息')
  assert.equal(groupCaptions([]).summary, '未发现字幕')
  assert.equal(groupCaptions([{ ...tc, label: 'Chinese' }]).summary, '中文')
  assert.equal(groupCaptions([{ ...tc, label: 'Chinese (Cantonese)' }]).summary, '粤语')
  assert.equal(groupCaptions([{ ...cn, language: 'chi', label: 'Chinese' }]).summary, '简中')
  assert.equal(groupCaptions([{ label: 'English SRT', external: false }]).summary, '英语')
})

test('filter subtitles by origin and all search terms', () => {
  assert.deepEqual(filterTracks(all, 0, '中文'), [cn, tc])
  assert.deepEqual(filterTracks(all, 0, '简中 sRt'), [cn])
  assert.deepEqual(filterTracks(all, 2, '中文'), [tc])
  assert.deepEqual(filterTracks(all, 1, 'assrt'), [cn])
  assert.deepEqual(filterTracks(all, 2, 'assrt'), [])
  assert.deepEqual(filterTracks(all, 2, '英语 听障辅助'), [en])
  assert.deepEqual(filterTracks(all, 1, 'demo.zh-cn.'), [cn])
})
test('track names distinguish script, bilingual and missing metadata', () => {
  assert.equal(language(cn), '简体中文')
  assert.equal(language(tc), '繁体中文')
  assert.equal(language({ ...cn, label: '简英' }), '简英双语')
  assert.equal(language({ ...cn, language: '', label: 'Demo.srt', file: 'Demo.srt' }), '语言未知')
  assert.equal(trackNote(en), '默认 · 听障辅助')
})
