<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import InlineReveal from './InlineReveal.vue'
import { computed, onBeforeUnmount, ref, watch, nextTick } from 'vue'
import { useQueryClient } from '@tanstack/vue-query'
import {
  ArrowDownToLine,
  ArrowLeft,
  Check,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  CircleCheck,
  CircleHelp,
  Download,
  FileText,
  Files,
  Layers2,
  ListFilter,
  RefreshCw,
  Replace,
  Search,
  Timer,
  X,
} from '@lucide/vue'
import { request } from './api'
import SubtitlePreferences from './SubtitlePreferences.vue'
import { useSubtitlePreferences } from './useSubtitlePreferences'
import {
  defaults,
  initialChoice,
  filterCandidates,
  languages,
  mayWrite,
  type SaveChoice,
} from './subtitleChoices'
import type { ShelfItem, Edition } from './library'
import type { Holdings } from './filmDetail'
import {
  adjustmentText,
  candidateSources,
  canSync,
  filterTracks,
  language,
  matched,
  matchLabel,
  providerName,
  shiftText,
  syncing,
  syncLabel,
  trackNote,
  type Candidate,
  type Output,
  type SubtitleListing,
  type SubtitleSync,
  type Track,
} from './subtitles'

const props = defineProps<{
  film: Pick<ShelfItem, 'type' | 'tmdbid' | 'item_id'>
  version: Pick<Edition, 'file_key' | 'item_id' | 'file'>
  season: number
  episode: number
  startSearch?: boolean
  initialFile?: string
  center?: boolean
}>()
const emit = defineEmits<{ changed: []; writing: [busy: boolean] }>()
// The parent remounts this panel for every file, including a different episode of one video.
const target = {
  kind: props.film.type,
  mid: String(props.film.tmdbid || 'local'),
  item: props.version.item_id || props.film.item_id,
  season: props.season,
  episode: props.episode,
  key: props.version.file_key,
}
const cache = useQueryClient()
const { preferences, pending: loadingPrefs } = useSubtitlePreferences()
const duplicate = ref(defaults.duplicate)
const controller = new AbortController()
onBeforeUnmount(() => controller.abort())
const screens = { list: '字幕管理', detail: '字幕详情', search: '搜索字幕', review: '确认下载' }
const screen = ref<keyof typeof screens>('list')
const heading = ref<HTMLElement>()
const pending = ref('')
const error = ref('')
const notice = ref('')
const ready = ref(false)
const reason = ref('')
const known = ref(false)
const tracks = ref<Track[]>([])
const selected = ref<Track>()
const expanded = ref(false)
const adjustment = computed(() => adjustmentText(selected.value?.sync))
const segments = computed(() => selected.value?.sync?.state === 'synced'
  ? selected.value.sync.adjustment?.segments : undefined)
const shift = ref<number | ''>('')
const offset = computed(() => typeof shift.value === 'number' ? Math.round(shift.value * 1000) : 0)
function timestamp(ms: number) {
  if (ms < 0) return '超出范围'
  return [Math.floor(ms / 3600000), Math.floor(ms / 60000) % 60, Math.floor(ms / 1000) % 60]
    .map(part => String(part).padStart(2, '0')).join(':') + '.' + String(ms % 1000).padStart(3, '0')
}
const mode = ref(0)
const keyword = ref('')
const page = ref(1)
const pageSize = 6
const counts = computed(() => {
  const external = tracks.value.filter((t) => t.external).length
  return [tracks.value.length, external, tracks.value.length - external]
})
const filtered = computed(() => filterTracks(tracks.value, mode.value, keyword.value))
const pages = computed(() => Math.max(1, Math.ceil(filtered.value.length / pageSize)))
const start = computed(() => (page.value - 1) * pageSize)
watch([mode, keyword], () => (page.value = 1))
watch(screen, async () => {
  await nextTick()
  heading.value?.focus({ preventScroll: true })
})

const candidates = ref<Candidate[]>([])
const sources = ref<string[]>(['assrt'])
const sourceFilter = ref('')
const sourceChoices = computed(() => candidateSources(sources.value, candidates.value))
const searchWarnings = ref<string[]>([])
const candidate = ref<Candidate>()
const lang = ref('all')
const format = ref('')
function resetFilters() {
  sourceFilter.value = ''
  lang.value = 'all'
  format.value = ''
}
const results = computed(() =>
  filterCandidates(candidates.value, sourceFilter.value, lang.value, format.value),
)
const options = ref<Output[]>([])
const slot = ref(0)
function candidateSummary(row: Candidate) {
  const code = target.episode
    ? 'S' + String(target.season).padStart(2, '0') + 'E' + String(target.episode).padStart(2, '0')
    : ''
  return [providerName(row.source), code, row.release || row.name, row.rate || (row.release && '帧率未知')]
    .filter(Boolean)
    .join(' · ')
}
const plan = computed(() => options.value[slot.value])
const choice = ref<SaveChoice>('copy')
const replace = computed(() => choice.value === 'replace')
const confirmed = ref(false)
const checkAgain = ref(false)
const autoSync = ref(true)
watch(
  plan,
  (value) => {
    choice.value = initialChoice(value, duplicate.value)
    confirmed.value = false
  },
  { flush: 'sync' },
)
watch(
  choice,
  () => {
    confirmed.value = false
  },
  { flush: 'sync' },
)
function inspect(track: Track) {
  expanded.value = false
  selected.value = track
  const suggested = track.sync?.offset_ms
  shift.value = suggested == null ? '' : suggested / 1000
  screen.value = 'detail'
  notice.value = ''
}
function recheck() {
  selected.value = undefined
  screen.value = 'list'
  ready.value = false
  load()
}
function back() {
  if (pending.value) return
  error.value = ''
  if (screen.value === 'review') screen.value = 'search'
  else if (screen.value === 'search' && selected.value) screen.value = 'detail'
  else {
    selected.value = undefined
    screen.value = 'list'
  }
}
async function action<T>(operation: string, extra: Record<string, unknown> = {}) {
  if (pending.value) return
  pending.value = operation
  error.value = ''
  try {
    return await request<T>('library/subtitles/' + operation, controller.signal, { ...target, ...extra })
  } catch (e) {
    if (!controller.signal.aborted) error.value = (e as Error).message
  } finally {
    pending.value = ''
  }
}
watch(pending, (op) => emit('writing', ['adjust', 'sync', 'save'].includes(op)), { flush: 'sync' })
async function load(keepPage = false, initial = false) {
  const listing = await action<SubtitleListing>('list')
  if (!listing) return
  applyListing(listing, keepPage)
  if (!initial) return
  if (props.startSearch && listing.chinese === false && !listing.reason) {
    if (loadingPrefs.value) {
      const stop = watch(loadingPrefs, (loading) => {
        if (loading) return
        stop()
        if (!controller.signal.aborted && screen.value === 'list' && !pending.value) search()
      })
      controller.signal.addEventListener('abort', stop, { once: true })
    } else await search()
  } else if (props.initialFile) {
    const track = listing.tracks.find(t => t.external && t.file === props.initialFile)
    if (track) inspect(track)
  }
}

function applyListing(listing: SubtitleListing, keepPage: boolean) {
  ready.value = true
  tracks.value = listing.tracks
  known.value = listing.known
  reason.value = listing.reason
  sources.value = listing.sources ?? ['assrt']
  page.value = keepPage ? Math.min(page.value, pages.value) : 1
  if (screen.value === 'detail' && selected.value?.external) {
    selected.value = listing.tracks.find((t) => t.external && t.file === selected.value?.file)
    if (!selected.value) screen.value = 'list'
  }
  // Keep the file view in sync while the media server still has its previous index.
  const subs = listing.known || listing.tracks.length
    ? listing.tracks.map(({ sync_ticket, ...track }) => track)
    : null
  cache.setQueriesData<Holdings>({
    queryKey: ['film-library', target.kind, target.mid],
    predicate: ({ queryKey }) => !target.episode || Number(queryKey[4]) === target.season,
  }, (stock) => {
    if (!stock) return stock
    const update = (versions: Holdings['versions']) =>
      versions.map((v) => {
        if (v.file_key !== target.key || (v.item_id && v.item_id !== target.item)) return v
        return { ...v, subtitles: subs, chinese: listing.chinese === undefined ? v.chinese : listing.chinese }
      })
    if (!target.episode) return { ...stock, versions: update(stock.versions) }
    const list = stock.episodes[target.episode]
    if (!list) return stock
    return { ...stock, episodes: { ...stock.episodes, [target.episode]: update(list) } }
  })
}

let pollDelay = 4000
watch([tracks, screen, pending, error], (_, __, cleanup) => {
  if (!tracks.value.some(syncing)) {
    pollDelay = 4000
    return
  }
  if (pending.value || error.value || !['list', 'detail'].includes(screen.value)) return
  const refresh = new AbortController()
  let timer = window.setTimeout(poll, pollDelay)
  cleanup(() => {
    clearTimeout(timer)
    refresh.abort()
  })
  async function poll() {
    if (document.hidden) {
      timer = window.setTimeout(poll, pollDelay)
      return
    }
    try {
      const listing = await request<SubtitleListing>('library/subtitles/list', refresh.signal, target)
      if (refresh.signal.aborted) return
      pollDelay = Math.min(15000, pollDelay * 2)
      applyListing(listing, true)
    } catch (e) {
      if (!refresh.signal.aborted) error.value = (e as Error).message
    }
  }
})

async function syncTrack(manual = false) {
  const track = selected.value
  if (!track || !canSync(track) || pending.value || error.value) return
  const result = await action<{ sync: SubtitleSync }>(manual ? 'adjust' : 'sync', {
    ticket: track.sync_ticket, ...(manual ? { confirmed: true, offset_ms: offset.value } : {}),
  })
  if (!result) return
  if (result.sync.state === 'failed') {
    error.value = '校准未启动，原字幕已保留。请重新核对后再试。'
    return
  }
  emit('changed')
  await load(true)
}
async function search() {
  notice.value = ''
  const first = screen.value !== 'search'
  screen.value = 'search'
  if (first) {
    resetFilters()
    lang.value = preferences.value?.language || defaults.language
    candidates.value = []
  }
  duplicate.value = preferences.value?.duplicate || defaults.duplicate
  searchWarnings.value = []
  const data = await action<{
    results: Candidate[]
    warnings?: string[]
    sources?: string[]
  }>('search')
  if (data) {
    candidates.value = data.results
    sources.value = data.sources ?? sources.value
    if (!sourceChoices.value.includes(sourceFilter.value)) sourceFilter.value = ''
    searchWarnings.value = data.warnings ?? []
    if (!data.results.some((row) => row.format === format.value)) format.value = ''
    if (lang.value.startsWith('exact:') && !data.results.some((row) => row.language === lang.value.slice(6))) {
      lang.value = 'all'
    }
  }
}
async function review(row: Candidate) {
  candidate.value = row
  const data = await action<{ options: Output[] }>('preview', { candidate: row.candidate })
  if (!data) return
  options.value = data.options
  autoSync.value = true
  slot.value = 0
  choice.value = initialChoice(plan.value, duplicate.value)
  confirmed.value = checkAgain.value = false
  screen.value = 'review'
}
async function save() {
  if (!plan.value || checkAgain.value || !mayWrite(plan.value, choice.value, confirmed.value)) return
  const saved = await action<{ file: string; replaced: boolean; sync?: SubtitleSync }>('save', {
    ticket: plan.value.ticket,
    mode: replace.value ? 'replace' : 'copy',
    confirmed: replace.value && confirmed.value,
    ...(plan.value.can_sync && autoSync.value ? { sync: true } : {}),
  })
  if (!saved) {
    checkAgain.value = true
    return
  }
  notice.value = (saved.replaced ? '已替换外挂字幕' : '已添加外挂字幕') + ' · ' + saved.file
  emit('changed')
  if (saved.sync?.state === 'failed') notice.value += ' · 校准未启动，可稍后手动校准'
  mode.value = 1
  keyword.value = ''
  selected.value = undefined
  screen.value = 'list'
  ready.value = false
  await load()
  const index = filtered.value.findIndex((track) => track.file === saved.file)
  if (index >= 0) page.value = Math.floor(index / pageSize) + 1
}
load(false, true)
</script>
<template>
  <section class="cc-panel" aria-label="字幕管理" :aria-busy="!!pending">
    <header class="cc-heading lib-flex">
      <button
        v-if="screen !== 'list'"
        data-cc-back
        class="lib-icon"
        aria-label="返回"
        :disabled="!!pending"
        @click="back"
      >
        <ArrowLeft />
      </button>
      <h1 ref="heading" tabindex="-1">{{ screens[screen] }}</h1>
      <button
        v-if="screen === 'list' && ready && !reason"
        class="lib-primary"
        :disabled="!!pending || loadingPrefs"
        @click="search"
      >
        <Search />搜索字幕
      </button>
      <em v-if="screen === 'search' && sourceChoices.length === 1">{{ providerName(sourceChoices[0]) }}</em>
    </header>
    <div v-if="notice" class="cc-toast lib-flex" role="status">
      <CircleCheck /><span>{{ notice }}</span
      ><button class="lib-icon" aria-label="关闭提示" @click="notice = ''"><X /></button>
    </div>
    <p v-if="error" class="lib-hint cc-warn" role="alert">
      {{ error }}
      <button v-if="screen === 'list' || screen === 'detail'" @click="load(true)"><RefreshCw />重新核对</button>
      <button v-if="screen === 'search'" @click="search"><RefreshCw />重新搜索</button>
    </p>
    <LoadingStatus
      v-if="pending && pending !== 'save' && pending !== 'sync' && pending !== 'adjust' && !(pending === 'list' && ready) && !(pending === 'search' && candidates.length)"
      class="cc-busy"
      :label="pending === 'search' ? '正在搜索字幕' : pending === 'preview' ? '正在核对字幕文件' : '正在读取字幕'"
    />
    <template v-else-if="screen === 'list' && ready">
      <SubtitlePreferences :video="version.file" />
      <div class="cc-tabs r9-section-tabs" role="group" aria-label="字幕来源">
        <button
          v-for="(name, i) of ['全部', '外挂', '内嵌']"
          :key="i"
          :aria-pressed="mode === i"
          @click="mode = i"
        >
          {{ name }}<small>{{ counts[i] }}</small>
        </button>
      </div>
      <div class="lib-input r9-search cc-input">
        <ListFilter /><input
          v-model="keyword"
          type="search"
          aria-label="筛选已有字幕"
          placeholder="筛选语言、格式或文件名"
          maxlength="100"
        />
      </div>
      <p v-if="!known" class="lib-hint">媒体服务器尚未提供完整的字幕信息。</p>
      <p v-if="reason" class="lib-hint">{{ reason }}</p>
      <div aria-live="polite">
        <button
          v-for="(track, i) in filtered.slice(start, start + pageSize)"
          :key="start + i"
          class="cc-row"
          @click="inspect(track)"
        >
          <span class="cc-name"
            ><strong>{{ language(track) }}</strong
            ><small>{{ trackNote(track) }}</small>
            <span v-if="syncLabel(track)" class="cc-sync-state">{{ syncLabel(track) }}</span>
            <span v-else-if="canSync(track)" class="cc-sync-state">可校准时间轴</span></span
          >
          <span class="cc-format">{{ track.format || '未知' }}</span>
          <span class="cc-type" :class="{ 'cc-out': track.external }"
            ><FileText v-if="track.external" /><Layers2 v-else />{{ track.external ? '外挂' : '内嵌' }}</span
          >
          <ChevronRight />
        </button>
        <p v-if="!filtered.length && (known || keyword)" class="cc-empty">
          {{
            keyword
              ? '没有匹配的字幕'
              : mode
                ? '没有' + (mode === 1 ? '外挂' : '内嵌') + '字幕'
                : '这个版本还没有字幕'
          }}
        </p>
      </div>
      <div v-if="pages > 1" class="cc-pages lib-flex">
        <small
          >{{ start + 1 }} – {{ Math.min(start + pageSize, filtered.length) }} /
          {{ filtered.length }} 条</small
        >
        <button class="lib-icon" aria-label="上一页字幕" :disabled="page === 1" @click="page--">
          <ChevronLeft />
        </button>
        <small>{{ page }} / {{ pages }}</small>
        <button class="lib-icon" aria-label="下一页字幕" :disabled="page === pages" @click="page++">
          <ChevronRight />
        </button>
      </div>
      <p v-if="!reason && sources.length" class="lib-hint">可用来源 · {{ sources.map(providerName).join('、') }}</p>
    </template>
    <template v-else-if="screen === 'detail' && selected">
      <dl v-if="center && selected.sync?.state === 'review' && canSync(selected)" class="cc-lines cc-review-file">
        <div>
          <dt>待核对</dt>
          <dd>{{ language(selected) }} · {{ selected.format }}
            <small>{{ selected.file }}</small>
            <small>{{ adjustment }}</small>
            <small v-if="selected.sync.confidence != null">置信度 {{ (selected.sync.confidence * 100).toFixed(1) }}%</small>
          </dd>
        </div>
      </dl>
      <dl v-else class="cc-lines">
        <div>
          <dt>语言</dt>
          <dd>
            {{ language(selected) }}<small>{{ trackNote(selected) }}</small>
          </dd>
        </div>
        <div>
          <dt>来源</dt>
          <dd>{{ selected.external ? '外挂文件' : '内嵌轨道 · 只读' }}</dd>
        </div>
        <div>
          <dt>格式</dt>
          <dd>{{ selected.format || '未知' }}</dd>
        </div>
        <div v-if="selected.label !== selected.file">
          <dt>轨道</dt>
          <dd>{{ selected.label }}</dd>
        </div>
        <div>
          <dt>视频文件</dt>
          <dd>{{ version.file || '未提供' }}</dd>
        </div>
        <div v-if="selected.file">
          <dt>字幕文件</dt>
          <dd>{{ selected.file }}<small v-if="selected.indexed === false">已保存，等待媒体库更新</small></dd>
        </div>
        <div v-if="syncLabel(selected) || canSync(selected)">
          <dt>时间轴</dt>
          <dd aria-live="polite">
            {{ syncLabel(selected, true) || '未校准' }}
            <template v-if="segments?.length">
              <button class="cc-adjustment inline-toggle" :aria-expanded="expanded" @click="expanded = !expanded">
                {{ adjustment }}<ChevronDown />
              </button>
              <InlineReveal :open="expanded">
                <table class="cc-segments" aria-label="分段校准明细">
                  <thead><tr><th>原字幕起点</th><th>条数</th><th>调整量</th></tr></thead>
                  <tbody>
                    <tr v-for="segment in segments" :key="segment.first">
                      <td>{{ timestamp(segment.start_ms) }}</td>
                      <td>{{ segment.count }}</td>
                      <td>{{ shiftText(segment.offset_ms) }}</td>
                    </tr>
                  </tbody>
                </table>
              </InlineReveal>
            </template>
            <span v-else-if="adjustment" class="cc-adjustment">{{ adjustment }}</span>
            <small v-if="selected.sync?.confidence != null">置信度 {{ (selected.sync.confidence * 100).toFixed(1) }}%</small>
            <small v-if="selected.sync?.output">{{ selected.sync.output }}</small>
            <small v-if="canSync(selected)">校准后另存一份，保留原字幕。</small>
          </dd>
        </div>
      </dl>
      <div v-if="center && selected.sync?.state === 'review' && canSync(selected)" class="cc-offset">
        <label>手动调整（秒）<input v-model.number="shift" type="number" min="-600" max="600" step="0.01" placeholder="0" /></label>
        <small>正数延后，负数提前。请先核对实际对白。</small>
        <div v-if="selected.cue_ms?.length" class="cc-cues">
          <div><small>原字幕</small><small>调整后</small></div>
          <div v-for="ms in selected.cue_ms" :key="ms"><span>{{ timestamp(ms) }}</span><span>{{ timestamp(ms + offset) }}</span></div>
        </div>
        <button class="lib-primary" :disabled="!!pending || !!error || !offset || Math.abs(offset) > 600000" @click="syncTrack(true)">
          <Check />{{ pending === 'adjust' ? '提交中…' : '另存校时版' }}
        </button>
      </div>
      <div v-if="!reason || canSync(selected)" class="cc-confirm lib-flex">
        <button v-if="!reason" :class="canSync(selected) ? 'cc-cancel' : 'lib-primary'" :disabled="loadingPrefs || !!pending" @click="search">
          <Search />搜索其他字幕
        </button>
        <button v-if="canSync(selected)" class="lib-primary" :disabled="!!pending || !!error" @click="syncTrack()">
          <Timer />{{ pending === 'sync' ? '正在提交校准' : selected.sync ? '重新校准' : '校准时间轴' }}
        </button>
      </div>
    </template>
    <template v-else-if="screen === 'search'">
      <p v-if="searchWarnings.length && !error" class="lib-hint cc-warn" role="status">
        {{ searchWarnings.join('。') }}
        <button @click="search"><RefreshCw />重新搜索</button>
      </p>
      <div class="cc-filters lib-flex" :class="{ 'cc-multi-source': sourceChoices.length > 1 }">
        <select v-if="sourceChoices.length > 1" v-model="sourceFilter" aria-label="搜索来源">
          <option value="">全部来源</option>
          <option v-for="source in sourceChoices" :key="source" :value="source">{{ providerName(source) }}</option>
        </select>
        <select v-model="lang" aria-label="字幕语言">
          <option v-for="(label, value) of languages" :key="value" :value="value">{{ label }}</option>
          <option
            v-for="name of new Set(
              candidates.map((c) => c.language).filter((name) => !Object.values(languages).includes(name)),
            )"
            :key="name"
            :value="'exact:' + name"
          >
            {{ name }}
          </option>
        </select>
        <select v-model="format" aria-label="字幕格式">
          <option value="">全部格式</option>
          <option v-for="name of new Set(candidates.map((c) => c.format))" :key="name">{{ name }}</option>
        </select>
        <small>{{ results.length }}<template v-if="results.length !== candidates.length"> / {{ candidates.length }}</template> 条</small>
      </div>
      <LoadingStatus v-if="pending === 'search'" class="cc-busy" label="正在搜索字幕" />
      <button v-for="row of results" :key="row.candidate" class="cc-row cc-candidate" :disabled="!!pending" @click="review(row)">
        <span class="cc-name">
          <span class="lib-flex"
            ><strong>{{ row.language }} · {{ row.format }}</strong
            ><span :class="matched(row) ? 'cc-match' : 'cc-type'"
              ><Check v-if="matched(row)" /><CircleHelp v-else />{{ matchLabel(row) }}</span
            ></span
          >
          <small>{{ candidateSummary(row) }}</small>
          <small v-if="row.release">{{ row.name }}</small
          > </span
        ><span class="cc-get"><ArrowDownToLine /></span>
      </button>
      <p v-if="!results.length && !error && !pending" class="cc-empty">
        {{ candidates.length ? '没有符合条件的字幕' : '没有找到可用字幕' }}
        <button
          v-if="candidates.length"
          @click="resetFilters"
        >
          清空筛选
        </button>
        <button v-else @click="search"><RefreshCw />重新搜索</button>
      </p>
      <p v-if="results.length" class="lib-hint">片源规格根据发布名判断，时间轴可能有偏差。</p>
    </template>
    <template v-else-if="screen === 'review' && plan && candidate">
      <dl class="cc-lines">
        <div>
          <dt>视频文件</dt>
          <dd>{{ version.file }}</dd>
        </div>
        <div>
          <dt>字幕</dt>
          <dd>
            {{ [candidate.language, candidate.format, candidate.rate].filter(Boolean).join(' · ') }}
            <small>{{ providerName(candidate.source) }} · {{ candidate.name }}</small>
          </dd>
        </div>
        <div>
          <dt>字幕文件</dt>
          <dd>
            <select v-if="options.length > 1" v-model="slot" aria-label="选择字幕文件" :disabled="!!pending">
              <option v-for="(o, i) of options" :key="i" :value="i">{{ o.file }}</option></select
            ><span v-else>{{ plan.file }}</span>
          </dd>
        </div>
        <div v-if="!plan.replace">
          <dt>保存为</dt>
          <dd>{{ plan.copy }}<small>与视频保存在同一目录</small></dd>
        </div>
      </dl>
      <p v-if="candidate.rate_mismatch" class="cc-warn lib-flex">
        <CircleHelp />视频 {{ candidate.video_rate }}，字幕 {{ candidate.rate }}，播放时可能逐渐不同步。
      </p>
      <p v-else-if="!matched(candidate)" class="cc-warn lib-flex"><CircleHelp />请核对字幕和视频的版本。</p>
      <p v-else class="lib-hint">{{ matchLabel(candidate) }}</p>
      <template v-if="plan.replace">
        <p class="cc-warn lib-flex"><Files />已有同名外挂字幕</p>
        <div class="lib-versions" role="group" aria-label="处理同名文件">
          <button :aria-pressed="choice === 'copy'" :disabled="!!pending" @click="choice = 'copy'">
            <span class="lib-radio" /><span
              ><strong>另存一份</strong><small>{{ plan.copy }}</small></span
            >
          </button>
          <button :aria-pressed="choice === 'skip'" :disabled="!!pending" @click="choice = 'skip'">
            <span class="lib-radio" /><span
              ><strong>跳过</strong><small>返回搜索结果，不写入文件</small></span
            >
          </button>
          <button
            v-if="plan.can_replace"
            :aria-pressed="replace"
            :disabled="!!pending"
            @click="choice = 'replace'"
          >
            <span class="lib-radio" /><span
              ><strong>替换已有外挂</strong><small>{{ plan.replace }}</small></span
            >
          </button>
        </div>
        <label v-if="replace" class="cc-ack lib-flex"
          ><input v-model="confirmed" type="checkbox" :disabled="!!pending" />我确认覆盖这个字幕文件</label
        >
      </template>
      <p v-if="!choice" class="lib-hint">请选择同名文件的处理方式。</p>
      <p v-else-if="choice === 'copy'" class="lib-hint">保留已有字幕，视频和内嵌轨道不变。</p>
      <label v-if="plan.can_sync && (choice === 'copy' || replace)" class="cc-ack lib-flex">
        <input v-model="autoSync" type="checkbox" :disabled="!!pending" />下载后自动校准
      </label>
      <p v-if="plan.can_sync && autoSync && (choice === 'copy' || replace)" class="lib-hint">
        服务器在后台核对时间轴。需要调整且匹配可靠时另存校时版，保留下载的字幕。
      </p>
      <div class="cc-confirm lib-flex">
        <button class="cc-cancel" :disabled="!!pending" @click="back">取消</button>
        <button v-if="checkAgain" class="lib-primary" @click="recheck">重新核对文件</button>
        <button v-else-if="choice === 'skip'" class="lib-primary" :disabled="!!pending" @click="back">
          跳过该文件
        </button>
        <button
          v-else
          class="lib-primary"
          :class="{ 'cc-danger': replace }"
          :disabled="!!pending || !mayWrite(plan, choice, confirmed)"
          @click="save"
        >
          <RefreshCw v-if="pending" class="lib-spinning" /><Replace v-else-if="replace" /><Download v-else />
          {{ pending ? '保存中…' : replace ? '确认替换' : '确认下载' }}
        </button>
      </div>
    </template>
  </section>
</template>
