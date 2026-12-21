<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, reactive, ref, watch } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { ArrowLeft, CaptionsOff, CheckCircle2, ChevronDown, ChevronLeft, ChevronRight, CircleX, Clock3,
  ListChecks, ListFilter, RefreshCw, Search, X } from '@lucide/vue'
import { allowed, request, session } from './api'
import { listFormats } from './library'
import { language, providerName } from './subtitles'
import { actionable, batchRequest, episodeName, filters, inventoryInterval, inventoryLabel, operations, sections, states, targets,
  type CenterPage, type CenterRow, type CenterTab, type FileEntry, type Operation, type Selected } from './subtitleCenter'
import LibrarySubtitles from './LibrarySubtitles.vue'
import FilmListFormats from './FilmListFormats.vue'
import Poster from './Poster.vue'
import Art from './Art.vue'
import InlineReveal from './InlineReveal.vue'
import Notice from './Notice.vue'
import LoadingStatus from './LoadingStatus.vue'
import './library.css'
import './subtitles.css'
import './subtitleCenter.css'

const canWrite = allowed('下载管理')
const tab = ref<CenterTab>('issues')
const filter = ref('')
const defaults = { type: '', source: '', language: '', format: '' }
const options = reactive({ ...defaults })
const optionCount = computed(() => Object.values(options).filter(Boolean).length)
const showFilters = ref(false)
const term = ref('')
const q = ref('')
watch(term, (value, _, clear) => {
  const timer = window.setTimeout(() => q.value = value.trim(), 260)
  clear(() => clearTimeout(timer))
})
const page = ref(1)
const query = computed(() => new URLSearchParams({ ...options, tab: tab.value, filter: filter.value,
  q: q.value, page: String(page.value) }).toString())
const cache = useQueryClient()
const key = ['subtitle-center', session.scope]
const { data, error, isPending, refetch } = useQuery({
  queryKey: [...key, query] as const,
  queryFn: ({ signal, queryKey }) => request<CenterPage>('library/subtitle-center?' + queryKey.at(-1), signal),
  retry: false,
  staleTime: 0,
  refetchInterval: ({ state }) => state.error ? false : inventoryInterval(state.data, tab.value === 'tasks'),
})
const refreshing = ref(false)
const problem = ref('')
async function refresh() {
  if (refreshing.value) return
  problem.value = ''
  refreshing.value = true
  try {
    const entry = query.value
    const value = await request<CenterPage>('library/subtitle-center?' + entry + '&refresh=1')
    cache.setQueryData([...key, entry], value)
  } catch (e) { problem.value = (e as Error).message }
  finally { refreshing.value = false }
}
function changed() {
  cache.invalidateQueries({ queryKey: key })
}
const busyScan = computed(() => !!data.value?.scanning)
const scanLabel = computed(() => inventoryLabel(data.value))
const rows = computed(() => data.value?.items ?? [])
const opened = reactive(new Set<string>())
const selected = ref<Selected>()
const writing = ref(false)
const pane = ref<HTMLElement>()
let anchor: HTMLElement | null = null
let position = 0
function show(group: CenterRow, entry: FileEntry, event: Event) {
  if (writing.value || running.value) return
  if (!selected.value) position = window.scrollY
  anchor = event.currentTarget as HTMLElement
  selected.value = { film: group.film, entry }
  nextTick(() => {
    pane.value?.focus({ preventScroll: true })
    if (pane.value && getComputedStyle(pane.value).position !== 'sticky') window.scrollTo(0, 0)
  })
}
function close() {
  if (writing.value || !selected.value) return
  const narrow = pane.value && getComputedStyle(pane.value).position !== 'sticky'
  selected.value = undefined
  nextTick(() => {
    if (narrow) window.scrollTo(0, position)
    anchor?.focus({ preventScroll: true })
  })
}
const bulk = ref(false)
const picks = reactive(new Map<string, Selected>())
const source = ref('')
const auto = ref(true)
const running = ref('')
const report = ref<string[]>([])
const summary = ref('')
const confirmation = ref<Operation>()
let stopping = false
onBeforeUnmount(() => { stopping = true })
const engine = computed(() => !!data.value?.engine)
const jobs = computed<Operation[]>(() => tab.value === 'tasks' ? ['retry'] : tab.value === 'all' ? ['fill', 'sync', 'duplicates'] : ['fill', 'sync'])
function eligible(e: FileEntry) { return jobs.value.some(op => actionable(e, op, engine.value)) }
const visible = computed(() => rows.value.flatMap(g => g.entries.filter(eligible).map(entry => ({ entry, film: g.film }))))
const all = computed(() => !!visible.value.length && visible.value.every(x => picks.has(x.entry.id)))
function pick(items: Selected[]) {
  if (running.value) return
  confirmation.value = undefined
  const remove = items.every(x => picks.has(x.entry.id))
  for (const x of items) {
    if (remove) picks.delete(x.entry.id)
    else picks.set(x.entry.id, x)
  }
}
function chosen(op: Operation) { return targets([...picks.values()], op, engine.value) }
function reset() {
  page.value = 1
  opened.clear()
  picks.clear()
  confirmation.value = undefined
  close()
}
watch([q, filter, options], reset, { flush: 'sync' })
function switchTab(value: CenterTab) {
  tab.value = value
  bulk.value = false
  filter.value = ''
  Object.assign(options, defaults)
  reset()
}
function toggleBatch() {
  bulk.value = !bulk.value
  picks.clear()
  confirmation.value = undefined
  close()
}
type BatchResult = { duplicates?: string[][]; skipped?: string; sync?: { state: string } }
async function run(op: Operation, items: Selected[]) {
  if (!items.length || running.value) return
  stopping = false
  summary.value = problem.value = ''
  report.value = []
  confirmation.value = undefined
  let done = 0
  let processed = 0
  for (const item of items) {
    if (stopping) break
    const name = [item.film.title, episodeName(item.entry), item.entry.version.file].filter(Boolean).join(' · ')
    running.value = operations[op] + ' ' + (processed + 1) + ' / ' + items.length
    try {
      const result = await request<BatchResult>('library/subtitles/batch', undefined,
        batchRequest(item, op, source.value, engine.value && auto.value))
      if (result.skipped) report.value.push(name + ' · ' + result.skipped)
      else {
        done++
        if (result.sync?.state === 'failed') report.value.push(name + ' · 已保存，未能启动校准')
        for (const copies of result.duplicates ?? []) report.value.push(name + ' · 内容相同 ' + copies.join('、'))
      }
    } catch (e) { report.value.push(name + ' · ' + (e as Error).message) }
    processed++
  }
  running.value = ''
  const verb = op === 'duplicates' ? '已检查' : op === 'fill' ? '已补全' : op === 'stop' ? '已请求停止' : '已提交校准'
  summary.value = verb + ' ' + done + ' 项' + (stopping ? '，已停止后续处理' : op === 'duplicates' && !report.value.length ? '，未发现重复' : '')
  bulk.value = false
  picks.clear()
  changed()
}
function action(e: FileEntry) {
  if (actionable(e, 'stop', engine.value)) return '停止'
  if (canWrite && e.writable && e.state === 'missing') return '搜索字幕'
  if (actionable(e, 'retry', engine.value)) return '重试'
  if (e.state === 'review') return '核对时间'
  if (e.state === 'ready' && engine.value && e.writable) return '校准'
  return '查看'
}
function perform(g: CenterRow, e: FileEntry, event: Event) {
  if (actionable(e, 'stop', engine.value)) return run('stop', [{ film: g.film, entry: e }])
  if (actionable(e, 'retry', engine.value)) return run('retry', [{ film: g.film, entry: e }])
  show(g, e, event)
}
function toggle(id: string) {
  if (opened.has(id)) opened.delete(id)
  else opened.add(id)
}
function sourceLabel(value: string) {
  return value === 'internal' ? '内嵌' : value === 'local' ? '本地' : providerName(value)
}
function trackLabel(e: FileEntry) {
  if (!e.track) return e.state === 'missing' ? '无字幕' : '暂无信息'
  return [language(e.track), e.track.format].filter(Boolean).join(' · ')
}
function subline(g: CenterRow) {
  const e = g.entries[0]
  if (tab.value === 'tasks') return [episodeName(e), e.state === 'saved' ? '下载字幕' : '时间轴校准',
    e.time ? new Date(e.time * 1000).toLocaleString('zh-CN', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' }) : ''].filter(Boolean).join(' · ')
  if (e.season) return g.entries.length > 1 ? '第 ' + e.season + ' 季 · ' + g.entries.length + ' 项' : episodeName(e)
  return g.entries.length > 1 ? g.entries.length + ' 个版本' : g.film.original_title !== g.film.title ? g.film.original_title : ''
}
function offset(e: FileEntry) {
  const ms = e.track?.sync?.offset_ms
  return ms && e.state === 'synced' ? (ms > 0 ? '延后 ' : '提前 ') + Math.abs(ms) / 1000 + ' 秒' : ''
}
const panelKey = computed(() => selected.value?.entry.id)
</script>

<template>
  <section class="lib sub-center" :class="{ 'sc-selected': selected }" @keydown.esc="close">
    <div class="sc-master">
      <div class="sc-title lib-flex">
        <RouterLink to="/library" aria-label="返回片库" class="lib-icon"><ArrowLeft /></RouterLink>
        <h1>字幕管理</h1>
        <button class="lib-icon" aria-label="重新扫描字幕" title="重新扫描全部字幕"
          :disabled="busyScan || data?.updating || refreshing || !!running" @click="refresh">
          <RefreshCw :class="{ 'lib-spinning': refreshing || busyScan || data?.updating }" />
        </button>
        <button v-if="canWrite" class="lib-primary lib-flex" :disabled="!!running || writing" @click="toggleBatch">
          <ListChecks />{{ bulk ? '完成' : tab === 'tasks' ? '批量重试' : '批量处理' }}
        </button>
      </div>
      <div class="r9-section-tabs sc-tabs" role="group" aria-label="字幕管理">
        <button v-for="(label, k) in sections" :key="k" :aria-pressed="tab === k" :disabled="!!running || writing" @click="switchTab(k)">
          {{ label }}<small v-if="k === 'issues' && data && data.indexed !== false">{{ data.issues }}</small><i v-if="k === 'tasks' && data?.active" aria-label="任务进行中" />
        </button>
      </div>
      <div class="sc-toolbar lib-flex">
        <div class="sc-options lib-flex">
          <button :aria-pressed="!filter" :disabled="!!running || writing" @click="filter = ''">全部</button>
          <button v-for="(label, k) in filters[tab]" :key="k" :aria-pressed="filter === k" :disabled="!!running || writing" @click="filter = String(k)">
            {{ label }} <span v-if="data && data.indexed !== false && tab === 'issues'">{{ data.counts[k] }}</span>
          </button>
        </div>
        <div class="sc-find lib-flex">
          <label class="lib-input r9-search"><Search /><input v-model="term" :disabled="!!running || writing" aria-label="搜索影片或剧集" placeholder="搜索影片或剧集" maxlength="120" type="search" /></label>
          <button class="lib-filter" :aria-expanded="showFilters" @click="showFilters = !showFilters"><ListFilter />筛选{{ optionCount || '' }}</button>
        </div>
      </div>
      <InlineReveal :open="showFilters">
        <div class="sc-filters lib-flex">
          <select v-model="options.type" :disabled="!!running || writing" aria-label="媒体类型"><option value="">全部类型</option><option value="MOV">电影</option><option value="TV">剧集</option></select>
          <select v-model="options.source" :disabled="!!running || writing" aria-label="字幕来源"><option value="">全部来源</option><option v-for="k in data?.sources" :key="k" :value="k">{{ sourceLabel(k) }}</option></select>
          <select v-model="options.language" :disabled="!!running || writing" aria-label="字幕语言"><option value="">全部语言</option><option v-for="k in data?.languages" :key="k" :value="k">{{ language({ language: k, label: k, external: true }) }}</option></select>
          <select v-model="options.format" :disabled="!!running || writing" aria-label="字幕格式"><option value="">全部格式</option><option v-for="k in data?.formats" :key="k">{{ k }}</option></select>
          <button class="link" :disabled="!!running || writing" @click="Object.assign(options, defaults)">清空筛选</button>
        </div>
      </InlineReveal>
      <div v-if="running" class="sc-batch lib-flex">
        <LoadingStatus :label="running" /><button class="link" @click="stopping = true">停止后续处理</button>
      </div>
      <div v-else-if="bulk" class="sc-batch lib-flex">
        <label><input type="checkbox" :checked="all" :disabled="!visible.length" @change="pick(visible)" />本页全选</label>
        <small>已选 {{ picks.size }} 项</small>
        <template v-if="chosen('fill').length">
          <select v-model="source" aria-label="批量搜索来源"><option value="">全部来源</option><option value="assrt">Assrt</option><option value="opensubtitles">OpenSubtitles</option></select>
          <label v-if="engine"><input v-model="auto" type="checkbox" />下载后自动校准</label>
        </template>
        <button v-for="op in jobs" :key="op" class="sc-action" :disabled="!chosen(op).length" @click="confirmation = op">
          {{ operations[op] }} {{ chosen(op).length || '' }}
        </button>
        <div v-if="confirmation" class="sc-confirm lib-flex">
          <span>{{ confirmation === 'fill' ? '仅另存唯一匹配的中文字幕，可能消耗字幕源额度。' : confirmation === 'duplicates' ? '按文件内容核对，不删除字幕。' : '校准后另存，保留原字幕。' }}</span>
          <button class="lib-primary" @click="run(confirmation, chosen(confirmation))">确认{{ operations[confirmation] }} {{ chosen(confirmation).length }} 项</button>
          <button class="link" @click="confirmation = undefined">取消</button>
        </div>
      </div>
      <div v-if="summary" class="sc-report" role="status">
        <div class="lib-flex">{{ summary }}<button v-if="tab !== 'tasks'" class="link" @click="switchTab('tasks')">查看任务</button>
          <button class="lib-icon" aria-label="关闭提示" @click="summary = ''"><X /></button></div>
        <p v-for="(line, n) in report" :key="n">{{ line }}</p>
      </div>
      <p v-if="problem || data?.warning" role="alert" class="lib-hint cc-warn">{{ problem || data?.warning }}</p>
      <p v-else-if="data?.skipped" class="lib-hint">有 {{ data.skipped }} 个条目未能核对。</p>
      <LoadingStatus v-if="busyScan && rows.length" :label="scanLabel" />
      <Notice v-if="!rows.length && !data?.warning" :busy="isPending || busyScan" :loading-label="scanLabel" :error="error"
        :empty="tab === 'issues' && !data?.issues ? '暂时没有待处理的字幕' : '没有符合条件的记录'" @retry="refetch()" />
      <template v-if="rows.length">
        <p v-if="error" role="alert" class="lib-hint">{{ error.message }} <button @click="refetch()">重试</button></p>
        <div class="sc-grid sc-labels"><span>影片 / 剧集</span><span>文件版本</span><span>字幕</span><span>状态</span><span>操作</span></div>
        <article v-for="group in rows" :key="group.id" class="sc-unit" :class="{ current: group.entries.some(e => e.id === panelKey) }">
          <div class="sc-grid">
            <div class="sc-id lib-flex">
              <input v-if="bulk" type="checkbox" :aria-label="'选择' + group.film.title"
                :disabled="!group.entries.some(eligible)" :checked="group.entries.some(eligible) && group.entries.filter(eligible).every(e => picks.has(e.id))"
                @change="pick(group.entries.filter(eligible).map(entry => ({ entry, film: group.film })))" />
              <button class="sc-name lib-flex inline-toggle" :aria-expanded="opened.has(group.id)" @click="toggle(group.id)">
                <Poster :src="group.film.image" />
                <span><strong>{{ group.film.title }} <em>{{ group.film.year }}</em> <ChevronDown /></strong>
                  <small v-if="subline(group)" class="sc-expanded">{{ subline(group) }}</small>
                  <small class="sc-compact">{{ tab === 'tasks' || group.entries.length > 1 ? subline(group) : [episodeName(group.entries[0]), tab === 'all' ? trackLabel(group.entries[0]) : [group.entries[0].version.resolution, group.entries[0].version.source].filter(Boolean).join(' · ')].filter(Boolean).join(' · ') }}</small>
                </span>
              </button>
            </div>
            <div class="sc-technical">
              <template v-if="group.entries.length === 1">
                <FilmListFormats :formats="listFormats(group.entries[0].version)" />
                <small>{{ [group.entries[0].version.source, group.entries[0].version.size].filter(Boolean).join(' · ') }}</small>
              </template>
              <small v-else>{{ group.entries.length }} 个文件</small>
            </div>
            <div class="sc-technical">
              <template v-if="group.entries.length === 1">
                {{ trackLabel(group.entries[0]) }}
                <small v-if="group.entries[0].track">{{ group.entries[0].track.external ? sourceLabel(group.entries[0].track.source || 'local') : '内嵌' }}</small>
              </template>
              <small v-else>{{ group.entries[0].state === 'missing' ? '缺少中文' : '中文外挂' }}</small>
            </div>
            <div class="sc-state" :data-state="group.entries[0].state">
              <component :is="group.entries[0].state === 'missing' ? CaptionsOff : group.entries[0].state === 'failed' ? CircleX : ['review','queued','running'].includes(group.entries[0].state) ? Clock3 : CheckCircle2" />
              {{ states[group.entries[0].state] }}<small v-if="offset(group.entries[0])">{{ offset(group.entries[0]) }}</small>
            </div>
            <button v-if="group.entries.length > 1" class="sc-action" :aria-expanded="opened.has(group.id)" @click="toggle(group.id)">
              {{ opened.has(group.id) ? '收起' : group.entries[0].episode ? '选择分集' : '选择版本' }}
            </button>
            <button v-else class="sc-action" :disabled="writing || !!running" @click="perform(group, group.entries[0], $event)">
              {{ action(group.entries[0]) }}
            </button>
          </div>
          <InlineReveal :open="opened.has(group.id)">
            <div class="sc-files">
              <div v-for="entry in [...group.entries, ...group.others]" :key="entry.id" class="sc-file lib-flex">
                <input v-if="bulk && group.entries.includes(entry) && eligible(entry)" type="checkbox" :checked="picks.has(entry.id)" :aria-label="'选择' + entry.version.file" @change="pick([{film: group.film, entry}])" />
                <div><strong>{{ [episodeName(entry),entry.version.resolution,entry.version.size].filter(Boolean).join(' · ') }}</strong>
                  <small>{{ entry.version.file }}</small><small>{{ entry.track?.file || trackLabel(entry) }} · {{ states[entry.state] }}</small>
                </div>
                <button class="sc-action" :disabled="writing || !!running" @click="show(group, entry, $event)">{{ entry.state === 'missing' && entry.writable ? '搜索字幕' : '查看字幕' }}</button>
              </div>
            </div>
          </InlineReveal>
        </article>
        <div v-if="data && data.pages > 1" class="sc-pager lib-flex">
          <button class="lib-icon" aria-label="上一页" :disabled="data.page <= 1 || !!running || writing" @click="close(); page = data.page - 1"><ChevronLeft /></button>
          {{ data.page }} / {{ data.pages }}
          <button class="lib-icon" aria-label="下一页" :disabled="data.page >= data.pages || !!running || writing" @click="close(); page = data.page + 1"><ChevronRight /></button>
        </div>
      </template>
    </div>
    <aside v-if="selected" ref="pane" tabindex="-1" aria-label="处理字幕" class="sc-pane">
      <button class="sc-close lib-flex" :disabled="writing" @click="close"><ArrowLeft />返回列表</button>
      <div class="sc-hero">
        <Art :item="selected.film" />
        <div><h2>{{ selected.film.title }}</h2>
          <FilmListFormats :formats="listFormats(selected.entry.version)" />
          <small>{{ [episodeName(selected.entry),selected.entry.version.source,selected.entry.version.size].filter(Boolean).join(' · ') }}</small>
        </div>
      </div>
      <small class="sc-filename">{{ selected.entry.version.file }}</small>
      <LibrarySubtitles :key="panelKey" :film="selected.film" :version="selected.entry.version"
        :episode="selected.entry.episode" :season="selected.entry.season" center
        :start-search="selected.entry.state === 'missing' && selected.entry.writable"
        :initial-file="selected.entry.state === 'missing' ? '' : selected.entry.track?.file"
        @writing="writing = $event" @changed="changed" />
    </aside>
  </section>
</template>
