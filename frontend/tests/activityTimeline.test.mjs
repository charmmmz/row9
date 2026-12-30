import assert from 'node:assert/strict'
import test from 'node:test'
import { activityLabel, filmRecords, tabs, timelineSteps } from '../src/activity.ts'

const at = new Date(2020, 11, 15, 12, 4, 11).getTime() / 1000
const event = (kind, time = at) => ({ kind, time, detail: kind === 'manual' ? '' : 'Qbittorrent' })
const job = { id: '1', name: 'Movie', state: 'Downloading', progress: 1 }

test('watching a film is independent of completing a download', () => {
  assert.equal(tabs.watched, '已看完')
  assert.equal(activityLabel({ state: 'watched' }), '已看完')
  assert.equal(timelineSteps([event('watched', at)])[0].title, '已看完')
})

test('film history keeps ready tasks, reads shared milestones once and supports older servers', () => {
  const ready = { id: 3, state: 'ready', revision: 12 }
  const history = [event('indexed'), event('sorted', at - 100), event('submitted', at - 86400)]
  const records = filmRecords([
    { items: [ready], history },
    { items: [{ ...ready, revision: 9 }, { id: 1, state: 'ready' }] },
  ])
  assert.deepEqual(records.tasks, [ready, { id: 1, state: 'ready' }])
  assert.deepEqual(timelineSteps(records.history).map(s => s.title), ['已入库', '整理完成', '已提交下载'])
  assert.deepEqual(filmRecords([{ items: [ready] }]), { tasks: [ready], history: [] })
  assert.deepEqual(filmRecords([{ items: [], history }]), { tasks: [], history })
})

test('watchability is separate from import and save-only completion', () => {
  assert.equal(tabs.watchable, '可观看')
  assert.equal(activityLabel({ state: 'ready', watchable: true }), '可以观看')
  assert.equal(activityLabel({ state: 'ready' }), '已入库')
  assert.equal(activityLabel({ state: 'complete', delivery: 'save' }), '下载完成')
  assert.equal(activityLabel({ state: 'complete', delivery: 'link' }), '正在入库')
  assert.equal(activityLabel({ state: 'sorted' }), '正在入库')
  const steps = timelineSteps([
    { ...event('ready', at + 40), watchable: true }, event('complete', at + 30),
    event('indexed', at + 20), event('sorted', at + 10), event('running'),
  ])
  assert.deepEqual(steps.map((s) => s.title), ['可以观看', '下载完成', '已入库', '整理完成', '开始下载'])
})

test('keeps server order and submission when events share a timestamp', () => {
  const steps = timelineSteps(
    [event('running', at + 220), event('queued', at + 4), event('submitted'), event('manual')],
    job,
  )
  assert.deepEqual(
    steps.map((s) => s.title),
    ['下载中', '排队中', '已提交下载', '手动添加'],
  )
  assert.deepEqual(
    steps.map((s) => s.time),
    ['12:07:51', '12:04:15', '12:04:11', '12:04:11'],
  )
  assert.equal(steps[0].detail, 'qBittorrent')
  assert.equal(steps[0].running.progress, 1)
  assert.equal(steps[3].detail, '')
})

test('groups dates and preserves historical starts and pauses after a resume', () => {
  const steps = timelineSteps([event('running'), event('paused'), event('running', at - 86400)], job)
  assert.deepEqual(
    steps.map((s) => Boolean(s.dateLabel)),
    [true, false, true],
  )
  assert.deepEqual(
    steps.map((s) => s.title),
    ['下载中', '已暂停', '开始下载'],
  )
  assert.deepEqual(
    steps.map((s) => Boolean(s.running)),
    [true, false, false],
  )
})

test('only shows measured progress when both the event and the downloader are running', () => {
  for (const live of [
    undefined,
    { ...job, progress: undefined },
    { ...job, noprogress: true },
    { ...job, state: 'Stoped' },
  ]) {
    assert.equal(timelineSteps([event('running')], live)[0].running, undefined)
  }
  for (const kind of ['queued', 'awaiting', 'paused', 'download_error', 'ready']) {
    assert.equal(timelineSteps([event(kind)], job)[0].running, undefined)
  }
  assert.equal(timelineSteps([event('running')], { ...job, progress: 0 })[0].running.progress, 0)
  assert.deepEqual(timelineSteps([]), [])
})
