<script setup lang="ts">
import { computed, ref, reactive, watch, nextTick, onMounted, onBeforeUnmount } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import {
  ChevronDown,
  ChevronRight,
  ArrowLeft,
  ArrowRight,
  Search,
  Shapes,
  RefreshCw,
  SlidersHorizontal,
  ArrowDownWideNarrow,
  ListFilter,
  BookmarkPlus,
  Captions,
  FolderOpen,
  PanelsTopLeft,
  X,
  Check,
  Layers,
  Sparkles,
} from '@lucide/vue'
import { allowed, request, session, title, type Film } from './api'
import LoadingStatus from './LoadingStatus.vue'
import FilmSearchAction from './FilmSearchAction.vue'
import { resourceLabels } from './filmCommands'
import { seasonNumber, useFilmSubscriptions } from './filmDetail'
import { searchTarget, useResourceSearch } from './resourceSearch'
import {
  types,
  sorts,
  effects,
  fileChoices,
  formats,
  formatGroups,
  filterCount,
  emptyFilters,
  pick,
  subset,
  order,
  canIdentify,
  upgradeLocation,
  guideMarks,
  type Shelf,
  type ShelfItem,
  type Choice,
  type Kind,
  type Filters,
} from './library'
import LibraryTile from './LibraryTile.vue'
import LibraryDetail from './LibraryDetail.vue'
import LibraryDialog from './LibraryDialog.vue'
import LibrarySubscription from './LibrarySubscription.vue'
import FormatMark from './FormatMark.vue'
import Notice from './Notice.vue'
import { lookup, searchNotice, type LibraryHits } from './filmLookup'
import FilmLayout from './FilmLayout.vue'
import './library.css'
import './subtitles.css'

const emit = defineEmits<{ details: [film: Film]; select: [film: Film | undefined] }>()
const client = useQueryClient(),
  route = useRoute(),
  router = useRouter()
const media = matchMedia('(max-width:800px)')
const mobile = ref(media.matches)
const area = ref<HTMLElement>(),
  rail = ref<HTMLElement>(),
  filterButton = ref<HTMLButtonElement>(),
  field = ref<HTMLInputElement>()
const settingsKey =
  'nastool-library:' + document.querySelector<HTMLScriptElement>('script[data-version]')?.dataset.version
const display = reactive({ list: false, tags: true, copies: true, motion: true, density: '标准' })
try {
  const saved = JSON.parse(sessionStorage.getItem(settingsKey) || '{}')
  for (const k of ['list', 'tags', 'copies', 'motion'] as const)
    if (typeof saved[k] === 'boolean') display[k] = saved[k]
  if (['标准', '宽松', '紧凑'].includes(saved.density)) display.density = saved.density
} catch {}
watch(display, () => {
  try {
    sessionStorage.setItem(settingsKey, JSON.stringify(display))
  } catch {}
})
const defaults = {
  kind: 'all' as Kind,
  query: '',
  sort: 0,
  searchSort: 3,
  page: 1,
  filters: emptyFilters(),
  key: '',
  show: true,
  files: false,
  version: -1,
  offset: 0,
  part: undefined as Pick<Choice, 'season' | 'episode' | 'file_key' | 'item_id'> | undefined,
}
const ui = reactive({ ...defaults, ...client.getQueryData<typeof defaults>(['library-view']) })
const { data, error, isLoading, isFetching, refetch } = useQuery({
  queryKey: ['library', 'shelf'],
  queryFn: ({ signal }) => request<Shelf>('library/shelf', signal),
  staleTime: 30000,
  refetchOnWindowFocus: true,
})
const items = computed(() => data.value?.items || [])
const term = computed(() => ui.query.trim())
const settled = ref(term.value)
const searching = computed(() => !!term.value)
const activeSort = computed({
  get: () => searching.value ? ui.searchSort : ui.sort,
  set: (i: number) => {
    if (searching.value) ui.searchSort = i
    else ui.sort = i
  },
})
const sortOptions = computed(() => (searching.value ? [...sorts, '相关性'] : sorts))
watch(
  () => route.query.q,
  (q) => {
    if (typeof q === 'string') {
      router.replace({ path: '/library', query: { ...route.query, q: undefined } })
      ui.query = q
      ui.kind = 'all'
      ui.filters = emptyFilters()
      ui.page = 1
      ui.searchSort = 3
    }
  },
  { immediate: true },
)
watch(
  term,
  (q, old, cleanup) => {
    if (old === undefined && q === settled.value) return
    if (!old) ui.searchSort = 3
    settled.value = ''
    if (!q) return
    const wait = window.setTimeout(() => (settled.value = q), 200)
    cleanup(() => clearTimeout(wait))
  },
  { immediate: true },
)
const hits = useQuery({
  queryKey: ['library', 'matches', settled] as const,
  enabled: computed(() => !!settled.value),
  queryFn: ({ signal, queryKey: [, , q] }) =>
    lookup<Omit<LibraryHits, 'items'> & { keys: string[] }>('library', { q, view: 'keys' }, signal),
  staleTime: 0,
  gcTime: 30000,
})
const pendingSearch = computed(() => searching.value && (!settled.value || hits.isLoading.value))
const searchError = computed(() => searching.value && settled.value ? hits.error.value : null)
const loadError = computed(() => error.value || searchError.value)
const notice = computed(() => searching.value && !loadError.value ? searchNotice(hits.data.value) : '')
function retryRead() {
  if (error.value) void refetch()
  if (searchError.value) void hits.refetch()
}
const candidates = computed(() => {
  if (!searching.value) return items.value
  const keys = hits.data.value?.keys || []
  if (activeSort.value !== 3) {
    const included = new Set(keys)
    return items.value.filter((item) => included.has(item.key))
  }
  const byKey = new Map(items.value.map((item) => [item.key, item]))
  return keys.flatMap((key) => byKey.get(key) || [])
})
const matching = computed(() => subset(candidates.value, '', ui.filters))
const results = computed(() => order(matching.value, ui.kind, activeSort.value))
const count = (kind: Kind) =>
  kind === 'all' ? matching.value.length : matching.value.filter((f) => f.type === kind).length
const pageSize = 30
const pages = computed(() => Math.max(1, Math.ceil(results.value.length / pageSize)))
const visible = computed(() => results.value.slice((ui.page - 1) * pageSize, ui.page * pageSize))
const phoneDetail = computed(() => mobile.value && typeof route.query.item === 'string')
const editing = computed(() => items.value.find((f) => f.key === route.query.subtitles))
const selected = computed(() => {
  if (editing.value) return editing.value
  return phoneDetail.value
    ? items.value.find((f) => f.key === route.query.item)
    : visible.value.find((f) => f.key === ui.key) || visible.value[0]
})
const showing = computed(
  () => !!editing.value || (!!selected.value && (mobile.value ? phoneDetail.value : ui.show)),
)
const one = computed(() => mobile.value && showing.value)
const live = ref<Choice>()
const choice = (item: ShelfItem) =>
  item.key === selected.value?.key && live.value ? live.value : pick(item, ui.filters)
const activeMarks = computed(() =>
  guideMarks(showing.value && selected.value ? choice(selected.value) : undefined),
)
const epoch = ref(0)
function resetPick() {
  live.value = undefined
  ui.version = -1
  ui.files = false
  ui.part = undefined
  epoch.value++
}
watch(
  () => selected.value?.key,
  (key, old) => {
    if (old !== undefined && key !== old) resetPick()
  },
  { flush: 'sync' },
)
watch([selected,showing,live],([film,visible])=>{
  if(!film||!visible)return emit('select',undefined)
  const part=choice(film)
  emit('select',part?.season?{...film,season:part.season,episode:part.episode?'S'+part.season+'E'+part.episode:undefined}:film)
},{immediate:true})
watch([pages, pendingSearch, isLoading, loadError], ([n, pending, loading, failure]) => {
  if (!pending && !loading && !failure && ui.page > n) ui.page = n
}, { immediate: true })
watch(
  () => [ui.query, ui.kind, activeSort.value, ui.filters],
  () => {
    ui.page = 1
    resetPick()
  },
)
function edition(value: Choice | undefined, index: number) {
  live.value = value
  ui.version = index
  if (value) ui.part = {
    season: value.season, episode: value.episode, file_key: value.file_key, item_id: value.item_id,
  }
}
function move(page: number) {
  ui.page = page
  window.scrollTo({ top: 0 })
}
const popup = ref<'筛选' | '显示设置' | '影音规格图例' | '同步片库' | '快捷操作' | '订阅条件'>()
const anchor = ref<{ x: number; y: number }>()
const target = ref<ShelfItem>()
const subSeason = ref(0)
const draft = ref<Filters>(emptyFilters())
const draftTotal = computed(
  () =>
    subset(candidates.value, '', draft.value).filter((f) => ui.kind === 'all' || ui.kind === f.type).length,
)
const filtersActive = computed(() => filterCount(ui.filters))
const combined = computed(() => [filtersActive.value, searching.value, ui.kind !== 'all'].filter(Boolean).length > 1)
function filters() {
  draft.value = { ...ui.filters }
  popup.value = '筛选'
}
function apply() {
  ui.filters = { ...draft.value }
  popup.value = undefined
}
function clearFilters() {
  ui.filters = emptyFilters()
  filterButton.value?.focus({ preventScroll: true })
}
function quick(f: ShelfItem, el: HTMLElement, x: number, y: number) {
  el.focus({ preventScroll: true })
  target.value = f
  anchor.value = { x, y }
  popup.value = '快捷操作'
}
function subscribe(f: ShelfItem, season: number) {
  target.value = f
  subSeason.value = season
  popup.value = '订阅条件'
}
function returnToItem() {
  const el = area.value?.querySelector<HTMLButtonElement>('[data-film="' + CSS.escape(selected.value?.key || '') + '"]')
  el?.focus({ preventScroll: true })
}
// A returning search may populate the wall after the router's first scroll restoration.
const returning = router.options.history.state.scroll
if (returning && typeof returning === 'object' && 'top' in returning && typeof returning.top === 'number') {
  const top = returning.top
  const stop = watch([area, visible], ([el, cards]) => {
    if (!el || !cards.length || one.value || editing.value) return
    stop()
    if (document.activeElement !== document.body && !document.activeElement?.matches('.mast nav a, .mast .brand')) return
    if (top > 0) window.scrollTo({ top, behavior: 'instant' })
    if (ui.key && cards.some(film => film.key === ui.key)) returnToItem()
  }, { flush: 'post' })
}
function chooseFilm(item: ShelfItem) {
  if (display.list) {
    if (mobile.value && ui.key !== item.key) {
      ui.key = item.key
      return
    }
    if (!mobile.value && showing.value && selected.value?.key === item.key) {
      emit('details', item)
      return
    }
  }
  open(item)
}
function open(f: ShelfItem, files = false) {
  ui.key = f.key
  ui.files = files
  ui.show = true
  popup.value = undefined
  if (mobile.value && !phoneDetail.value) {
    ui.offset = window.scrollY
    router.push({ path: '/library', query: { ...route.query, item: f.key }, state: { fromShelf: true } })
  } else if (files) {
    nextTick(() => rail.value?.querySelector<HTMLElement>('.lib-path')?.scrollIntoView({ block: 'nearest' }))
  }
}
function subtitles(f: ShelfItem) {
  popup.value = undefined
  ui.key = f.key
  ui.show = true
  router.push({ path: '/library', query: { ...route.query, subtitles: f.key }, state: { fromLibrary: true } })
}
function leaveSubtitles() {
  if (history.state?.fromLibrary) router.back()
  else router.replace({ path: '/library', query: { ...route.query, subtitles: undefined } })
}
watch(editing, async (next, previous) => {
  await nextTick()
  if (next) area.value?.querySelector<HTMLElement>('.cc-back')?.focus({ preventScroll: true })
  else if (previous) {
    const button = area.value?.querySelector<HTMLElement>('[data-subtitles]')
    if (button) button.focus({ preventScroll: true })
    else returnToItem()
  }
})
function close() {
  if (editing.value) return leaveSubtitles()
  if (mobile.value) {
    if (history.state?.fromShelf) router.back()
    else router.replace('/library')
  } else {
    ui.show = false
    nextTick(returnToItem)
  }
}
watch(one, (now, was) => {
  if (now)
    nextTick(() => area.value?.querySelector<HTMLElement>('.lib-return')?.focus({ preventScroll: true }))
  else if (was && mobile.value)
    nextTick(() => {
      window.scrollTo({ top: ui.offset })
      returnToItem()
    })
})
async function resize() {
  // Keep an open episode picker mounted when the sidebar becomes a full page.
  if (media.matches && !editing.value && selected.value && rail.value?.querySelector('.film-queue[aria-expanded="true"]')) {
    ui.offset = window.scrollY
    await router.replace({ path: '/library', query: { ...route.query, item: selected.value.key } })
  }
  if (!media.matches && typeof route.query.item === 'string' && !editing.value) {
    ui.key = selected.value?.key || ''
    ui.show = true
    router.replace('/library')
  }
  mobile.value = media.matches
}
function focusSearch() {
  if (one.value) close()
  else field.value?.focus()
}
function keys(e: KeyboardEvent) {
  if (e.defaultPrevented || e.isComposing || popup.value || document.querySelector('dialog[open]')) return
  if (e.target instanceof HTMLSelectElement) return
  if (editing.value) {
    if (e.key === 'Escape') {
      const back = area.value?.querySelector<HTMLButtonElement>('[data-cc-back]')
      if (back) back.click()
      else leaveSubtitles()
    }
    return
  }
  if (e.key === 'Escape') {
    if (e.target === field.value) {
      if (ui.query) ui.query = ''
      else field.value.blur()
    } else if (showing.value) close()
    else return
    e.preventDefault()
    return
  }
  if ((e.target as HTMLElement).closest('input,select,textarea,[contenteditable]')) return
  if (e.key === '/' && !e.metaKey && !e.ctrlKey) {
    e.preventDefault()
    focusSearch()
    return
  }
  const el = (e.target as HTMLElement).closest<HTMLElement>('[data-film]')
  const list = el?.closest('[data-view]')
  if (!list || !el) return
  const columns = display.list ? 1 : getComputedStyle(list).gridTemplateColumns.split(' ').length
  const step: Record<string, number> = { ArrowRight: 1, ArrowLeft: -1, ArrowDown: columns, ArrowUp: -columns }
  if (!step[e.key]) return
  const index = visible.value.findIndex((f) => f.key === el.dataset.film) + step[e.key]
  const next = visible.value[index]
  if (!next) return
  e.preventDefault()
  if (!mobile.value) open(next)
  nextTick(() => list.querySelectorAll<HTMLButtonElement>('[data-film]')[index]?.focus())
}
function switchView(list: boolean) {
  if (display.list === list) return
  const at = Array.from(area.value?.querySelectorAll<HTMLElement>('[data-film]') || []).find(
    (el) => el.getBoundingClientRect().bottom > 110,
  )
  const before = at?.getBoundingClientRect().top
  const key = at?.dataset.film
  display.list = list
  if (key && before != null && window.scrollY > 100)
    nextTick(() => {
      const next = area.value?.querySelector<HTMLElement>('[data-film="' + CSS.escape(key) + '"]')
      if (next) window.scrollBy(0, next.getBoundingClientRect().top - before)
    })
}
function clearQuery() {
  ui.query = ''
  field.value?.focus()
}
function clearAll() {
  ui.filters = emptyFilters()
  ui.kind = 'all'
  ui.query = ''
}
function checkSync() {
  syncError.value = ''
  sync.refetch()
}
let syncTimer = 0
onMounted(() => {
  media.addEventListener('change', resize)
  document.addEventListener('keydown', keys)
})
onBeforeUnmount(() => {
  clearTimeout(syncTimer)
  media.removeEventListener('change', resize)
  document.removeEventListener('keydown', keys)
  client.setQueryData(['library-view'], {
    ...ui,
    part: ui.part ? { ...ui.part } : undefined,
    filters: { ...ui.filters },
  })
})
const searches = useResourceSearch()
const quickTarget = computed(() => {
  const item = target.value
  if (popup.value !== '快捷操作' || !item || !allowed('资源搜索') || !canIdentify(item)) return
  return searchTarget(item, choice(item)?.season)
})
const quickSearch = computed(() => quickTarget.value && searches.state(quickTarget.value))
const quickLabels = computed(() => resourceLabels(quickTarget.value?.season))
const quickSubs = useFilmSubscriptions(() =>
  popup.value === '快捷操作' && target.value && canIdentify(target.value) ? target.value : undefined,
)
const quickSeason = computed(() => target.value?.type === 'TV' ? choice(target.value)?.season || 1 : 0)
const quickSubscribed = computed(() =>
  quickSubs.data.value?.items.some((sub) => !quickSeason.value || seasonNumber(sub.season) === quickSeason.value),
)
const syncResult = ref<'done' | 'failed'>()

type Sync = {
  state: 'running' | 'done' | 'idle' | 'failed'
  time?: string
  percent: number
  auto_writeback?: boolean
  export?: { written: number; skipped: number; failed: number }
}
const cloudDrive = computed(() => data.value?.server === 'CloudDrive')
const unmatched = computed(() => items.value.filter((item) => !item.tmdbid).length)
const writeChoice = ref<boolean>()
watch([popup, cloudDrive], () => {
  writeChoice.value = undefined
})
const starting = ref(false),
  syncError = ref(''),
  submitted = ref(false)
const sync = useQuery({
  queryKey: ['library-sync'],
  queryFn: ({ signal }) => request<Sync>('library/sync', signal),
  staleTime: 0,
  refetchOnWindowFocus: true,
  refetchInterval: (q) => (q.state.data?.state === 'running' && !q.state.error ? 1300 : false),
})
const status = sync.data
const exportMissing = computed({
  get: () => cloudDrive.value && session.admin && (writeChoice.value ?? status.value?.auto_writeback ?? false),
  set: (checked: boolean) => { writeChoice.value = checked },
})
const syncing = computed(() => starting.value || status.value?.state === 'running')
const synced = computed(() => syncResult.value === 'done' && !error.value && !isFetching.value)
const retryingRead = computed(() => !!((error.value && isFetching.value) || (searchError.value && hits.isFetching.value)))
watch(status, (value, old) => {
  if (!value) return
  if (value.state === 'running') {
    syncResult.value = undefined
    return
  }
  if (submitted.value || old?.state === 'running' || (old && value.time !== old.time)) {
    submitted.value = false
    if (value.state === 'done') {
      resetPick()
      for (const k of ['library', 'film-library', 'films', 'discover', 'activity'])
        client.invalidateQueries({ queryKey: [k] })
    }
    if (value.state === 'done' || value.state === 'failed') {
      clearTimeout(syncTimer)
      syncResult.value = value.state
      syncTimer = window.setTimeout(() => (syncResult.value = undefined), 4200)
    }
  }
})
async function startSync() {
  if (syncing.value) return
  starting.value = true
  syncResult.value = undefined
  syncError.value = ''
  try {
    await request('library/sync', undefined, exportMissing.value ? { export_missing: true } : {})
    submitted.value = true
    const res = await sync.refetch()
    if (res.data?.state === 'done' && submitted.value) await refetch()
  } catch (e) {
    syncError.value = (e as Error).message
  } finally {
    starting.value = false
  }
}
const panelTitle = computed(() =>
  popup.value === '快捷操作' && target.value ? title(target.value) : popup.value || '',
)
const options = [
  { key: 'tags', name: '影音规格图标', icon: Shapes },
  { key: 'copies', name: '多版本标记', icon: Layers },
  { key: 'motion', name: '交互动效', icon: Sparkles },
] as const
</script>
<template>
  <section
    ref="area"
    class="lib"
    :class="{ 'lib-reduce': !display.motion, 'lib-single': one }"
    :data-density="display.density"
  >
    <Teleport v-if="!editing" to="#library-tools">
      <button
        class="small lib-tool"
        title="影音规格图例"
        aria-label="影音规格图例"
        @click="popup = '影音规格图例'"
      >
        <Shapes />
      </button>
      <button class="small lib-tool" title="显示设置" aria-label="显示设置" @click="popup = '显示设置'">
        <SlidersHorizontal />
      </button>
    </Teleport>
    <div v-if="editing" class="cc-breadcrumb lib-flex">
      <button class="cc-back" @click="leaveSubtitles"><ArrowLeft />片库</button>
      <ChevronRight />
      <span>{{ title(editing) }}</span>
      <ChevronRight />字幕
    </div>
    <button v-else-if="one" class="lib-return" @click="close"><ArrowLeft />片库</button>
    <template v-else>
      <div class="lib-head">
        <h1>片库</h1>
        <div class="lib-flex lib-sync">
          <RouterLink v-if="session.subtitleCenter && !cloudDrive" class="lib-icon" title="字幕管理" aria-label="字幕管理" to="/library/subtitles"><Captions /></RouterLink>
          <RouterLink v-if="allowed('媒体整理')" class="lib-icon" title="文件与整理" aria-label="文件与整理" to="/files"><FolderOpen/></RouterLink>
          <RouterLink v-if="allowed('资源搜索')" class="lib-icon" title="版本升级" aria-label="版本升级" to="/upgrade"><Layers/></RouterLink>
          <small v-if="status?.state === 'running' && status.percent && popup !== '同步片库'" role="progressbar" aria-label="片库同步进度" :aria-valuenow="status.percent">
            {{ status.percent }}%
          </small>
          <button class="lib-icon" :title="synced ? '片库已同步' : '同步片库'"
            :aria-label="synced ? '片库已同步，可再次同步' : '同步片库'" @click="popup = '同步片库'">
            <Check v-if="synced" aria-hidden="true" />
            <RefreshCw v-else :class="{ 'lib-spinning': syncing }" />
          </button>
        </div>
        <div class="lib-type-row">
          <div class="lib-types r9-section-tabs" role="group" aria-label="片库分类">
            <button
              v-for="(name, k) in types"
              :key="k"
              :aria-label="name"
              :aria-pressed="ui.kind === k"
              @click="ui.kind = k"
            >
              {{ name }}<small v-if="data && !pendingSearch && (!searchError || hits.data.value)">{{ count(k).toLocaleString('zh-CN') }}</small>
            </button>
          </div>
          <button v-if="loadError && visible.length && !pendingSearch" class="link lib-update"
            :title="loadError.message" :aria-description="loadError.message" aria-live="polite"
            :disabled="retryingRead" @click="retryRead">
            <LoadingStatus v-if="retryingRead" in-button label="正在刷新" />
            <template v-else>更新失败，重试</template>
          </button>
        </div>
      </div>
      <div class="lib-bar lib-flex">
        <div class="lib-input r9-search">
          <Search /><input
            v-model="ui.query"
            ref="field"
            :placeholder="mobile ? '搜索' : '在片库中搜索'"
            aria-label="搜索片名"
            maxlength="120"
          />
          <button v-if="ui.query" class="lib-icon" aria-label="清空搜索" @click="clearQuery">
            <X />
          </button>
        </div>
        <div class="lib-filters" :class="{ applied: filtersActive }">
          <button ref="filterButton" aria-label="筛选" class="lib-filter" aria-haspopup="dialog"
            :aria-description="filtersActive ? '已选 ' + filtersActive + ' 项' : undefined" @click="filters">
            <ListFilter /><span v-if="!mobile">筛选</span><b v-if="filtersActive">{{ filtersActive }}</b>
          </button>
          <button v-if="filtersActive" class="lib-filter" aria-label="清空筛选" title="清空筛选" @click="clearFilters">
            <X />
          </button>
        </div>
        <label class="lib-filter lib-sort">
          <ArrowDownWideNarrow />
          <template v-if="!mobile"><span aria-hidden="true">{{ sortOptions[activeSort] }}</span><ChevronDown /></template>
          <select aria-label="排序" v-model.number="activeSort">
            <option v-for="(name, i) in sortOptions" :key="name" :value="i">{{ name }}</option>
          </select>
        </label>
        <FilmLayout :model-value="display.list" @update:model-value="switchView" />
      </div>
      <button v-if="data?.needsIndex && !syncing" class="lib-hint lib-index" aria-label="部分影音规格待补全，打开同步片库" @click="popup = '同步片库'">
        <RefreshCw />部分影音规格待补全
      </button>
    </template>
    <div class="lib-body" :class="{ 'lib-split': showing && !mobile && !editing }">
      <div v-if="!one && !editing" class="lib-browser">
        <div v-if="isLoading || pendingSearch" class="lib-wall" role="status" aria-label="正在加载片库">
          <div class="lib-skeleton lib-skeleton-poster" v-for="i in 6" :key="i"></div>
        </div>
        <div v-else-if="!loadError && !visible.length && !notice" class="lib-empty">
          <p>{{ items.length ? '没有符合条件的作品' : '暂无同步条目' }}</p>
          <button v-if="!items.length" @click="popup = '同步片库'">同步片库</button>
          <button v-else-if="combined" @click="clearAll">显示全部作品</button>
        </div>
        <template v-else-if="visible.length">
          <div :class="display.list ? 'lib-list' : 'lib-wall'" :data-view="display.list ? 'list' : 'wall'">
            <LibraryTile
              v-for="(item, i) in visible"
              :number="(ui.page - 1) * pageSize + i + 1"
              :key="item.key"
              :film="item"
              :choice="choice(item)"
              :list="display.list"
              :copies="display.copies"
              :show-tags="display.tags"
              :selected="display.list && mobile ? ui.key === item.key : showing && item.key === selected?.key"
              @select="chooseFilm(item)"
              @more="(el, x, y) => quick(item, el, x, y)"
            />
          </div>
          <div v-if="pages > 1" class="pager">
            <button class="small" :disabled="ui.page <= 1" aria-label="上一页" @click="move(ui.page - 1)">
              <ArrowLeft />
            </button>
            {{ ui.page }} / {{ pages }}
            <button class="small" :disabled="ui.page >= pages" aria-label="下一页" @click="move(ui.page + 1)">
              <ArrowRight />
            </button>
          </div>
        </template>
        <p v-if="notice && !isLoading && !pendingSearch" class="lib-hint" role="status">{{ notice }}</p>
        <Notice v-if="loadError && !visible.length && !isLoading && !pendingSearch"
          :error="loadError" :busy="retryingRead"
          :loading-label="error ? '正在读取片库' : '正在搜索影片'" @retry="retryRead" />
      </div>
      <aside v-if="showing && selected" ref="rail" :class="editing ? 'cc-board' : 'lib-railbox'">
        <LibraryDetail
          :key="selected.key + ':' + epoch"
          :item="selected"
          :filters="ui.filters"
          :mobile="mobile"
          :managing="!!editing"
          :searches="searches"
          v-model:files="ui.files"
          :version="ui.version"
          :start="live"
          :part="ui.part"
          @close="close"
          @subtitles="subtitles(selected!)"
          @overview="emit('details', $event)"
          @more="(e) => quick(selected!, e.currentTarget as HTMLElement, e.clientX, e.clientY)"
          @subscribe="(n) => subscribe(selected!, n)"
          @guide="popup = '影音规格图例'"
          @change="edition"
        />
      </aside>
    </div>
    <div v-if="syncResult === 'failed' && !popup" class="toast" role="alert">同步失败，保留上次馆藏</div>
    <LibraryDialog
      v-if="popup"
      :key="popup"
      :title="panelTitle"
      :motion="display.motion"
      :anchor="popup === '快捷操作' ? anchor : undefined"
      :class="{ 'lib-guide': popup === '影音规格图例', 'lib-conditions': popup === '订阅条件' }"
      @close="popup = undefined"
    >
      <template v-if="popup === '快捷操作' && target">
        <button v-if="allowed('资源搜索')&&canIdentify(target)" class="lib-action" @click="router.push(upgradeLocation(target.key, choice(target)?.season, choice(target)?.episode, choice(target)))"><Layers/>版本升级</button>
        <button class="lib-action" @click="open(target)"><PanelsTopLeft />查看详情</button>
        <button class="lib-action" @click="open(target, true)"><FolderOpen />查看文件</button>
        <button
          v-if="target.item_id && ['jellyfin', 'emby'].includes(target.media_server || '')"
          class="lib-action"
          @click="subtitles(target)"
        >
          <Captions />字幕管理
        </button>
        <FilmSearchAction v-if="quickTarget" class="lib-action" :busy="!!quickSearch?.busy"
          :search-id="quickSearch?.id" :result-label="quickLabels.result"
          @find="searches.find(quickTarget)">
          <Search />{{ quickSearch?.busy ? '提交中…' : quickLabels.action }}
        </FilmSearchAction>
        <p v-if="quickSearch?.error" role="alert">{{ quickSearch.error }}</p>
        <button
          class="lib-action"
          v-if="allowed('订阅管理') && canIdentify(target)"
          @click="subscribe(target, quickSeason)"
        >
          <Check v-if="quickSubscribed" /><BookmarkPlus v-else />
          {{ quickSubscribed ? '管理订阅' : quickSubs.error.value ? '核对订阅状态' : allowed('资源搜索') ? '订阅' : '订阅条件' }}
        </button>
      </template>
      <template v-if="popup === '显示设置'">
        <small>海报间距</small>
        <div class="lib-options">
          <button
            v-for="v in ['宽松', '标准', '紧凑']"
            :key="v"
            :aria-pressed="v === display.density"
            @click="display.density = v"
          >
            {{ v }}
          </button>
        </div>
        <button
          class="lib-action"
          v-for="o of options"
          :key="o.key"
          role="switch"
          :aria-checked="display[o.key]"
          @click="display[o.key] = !display[o.key]"
        >
          <component :is="o.icon" />{{ o.name }}<span class="switch" aria-hidden="true" />
        </button>
      </template>
      <template v-if="popup === '筛选'">
        <small>分辨率</small>
        <div class="lib-options">
          <button
            v-for="v in ['4K', '1080p']"
            :key="v"
            :aria-pressed="draft.resolution === v"
            @click="draft.resolution = draft.resolution === v ? '' : v"
          >
            {{ v }}
          </button>
        </div>
        <small>动态范围</small>
        <div class="lib-options">
          <button
            v-for="(name, k) in effects"
            :key="k"
            :aria-pressed="draft.effect === k"
            @click="draft.effect = draft.effect === k ? '' : k"
          >
            {{ name }}
          </button>
        </div>
        <small>文件</small>
        <div class="lib-options">
          <button :aria-pressed="draft.lossless" @click="draft.lossless = !draft.lossless">无损环绕声</button>
          <button :aria-pressed="draft.copies" @click="draft.copies = !draft.copies">多版本</button>
          <button
            v-for="(name, k) in fileChoices"
            :key="k"
            :aria-pressed="draft.subtitles === k"
            @click="draft.subtitles = draft.subtitles === k ? '' : k"
          >
            {{ name }}
          </button>
        </div>
        <p v-if="draft.lossless" class="lib-hint">同一音轨须为无损编码且至少 6 声道，可为非默认音轨。</p>
        <p v-if="draft.subtitles" class="lib-hint">字幕信息不明确的版本不参与筛选。</p>
        <div class="lib-done lib-flex">
          <button @click="draft = emptyFilters()">清空</button
          ><button class="lib-primary" @click="apply">显示 {{ draftTotal }} 部</button>
        </div>
      </template>
      <template v-if="popup === '同步片库'">
        <p v-if="sync.error.value || syncError" role="alert">
          {{ syncError || '无法读取同步进度' }}
          <button @click="checkSync">重新核对</button>
        </p>
        <LoadingStatus
          v-else-if="syncing && (starting || !status?.percent)"
          :label="cloudDrive ? '正在读取挂载目录' : '正在同步片库'"
        />
        <template v-else-if="syncing">
          <progress max="100" :value="status?.percent" aria-label="片库同步进度"></progress>
          <p aria-hidden="true">正在同步 · {{ status?.percent }}%</p>
        </template>
        <template v-else>
          <p v-if="status?.state === 'failed'" role="alert">
            {{ cloudDrive ? '同步失败，请检查挂载目录和 TMDB 连接。' : '同步失败，请检查媒体服务器后重试。' }}
          </p>
          <p v-if="status?.time">上次同步 · {{ status.time }}</p>
          <template v-if="cloudDrive">
            <p v-if="status?.export">
              上次写回 · 挂载目录新增 {{ status.export.written }} 个文件 · 跳过 {{ status.export.skipped }} 项 · 失败 {{ status.export.failed }} 项
            </p>
            <p v-if="status?.export?.failed" role="alert">部分资料未能写入，请检查挂载目录的写权限和 TMDB 连接。</p>
            <p>读取 CloudDrive 挂载目录，用文件名匹配影片和剧集。原视频保持不变。</p>
            <p v-if="unmatched">
              {{ unmatched }} 项未匹配，不会写入资料。可在文件名或作品目录名里加上 TMDB 编号，如 {tmdb-13}，再同步。
            </p>
            <label v-if="session.admin" class="lib-flex">
              <input v-model="exportMissing" type="checkbox" />
              本次在网盘视频目录补齐 NFO 和图片
            </label>
            <p v-if="exportMissing">保留已有文件。上传进度请在 CloudDrive 中查看。</p>
            <p v-else-if="session.admin">本次只更新 Row 9 片库，不写入网盘。</p>
            <p v-if="status?.auto_writeback">定时同步已开启自动写回。</p>
          </template>
          <p v-else>更新共享片库{{ data?.server === 'Plex' ? '' : '和影音规格' }}，不修改媒体文件。</p>
          <div class="lib-done lib-flex">
            <button @click="popup = undefined">关闭</button
            ><button class="lib-primary" @click="startSync"><RefreshCw />{{ exportMissing ? '同步并写入' : '开始同步' }}</button>
          </div>
        </template>
      </template>
      <template v-if="popup === '影音规格图例'">
        <div v-for="(marks, category) in formatGroups" :key="category" class="lib-key">
          <small>{{ category }}</small>
          <div v-for="k in marks" :key="k" :class="{ marked: activeMarks.has(k) }">
            <FormatMark :name="k" /><small>{{ formats[k][1] }}</small>
          </div>
        </div>
        <small v-if="activeMarks.size && selected" class="lib-key-title"
          >{{ title(selected) }} · 当前版本</small
        >
      </template>
      <LibrarySubscription
        v-if="popup === '订阅条件' && target"
        :film="target"
        :season="subSeason"
        @close="popup = undefined"
      />
    </LibraryDialog>
  </section>
</template>
