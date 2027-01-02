<script setup lang="ts">
import { computed, ref, onMounted, onUnmounted, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useQuery } from '@tanstack/vue-query'
import { ChevronLeft, ChevronRight, CircleMinus, MonitorPlay, Play, SlidersHorizontal } from '@lucide/vue'
import {
  allowed,
  badge,
  request,
  serverName,
  subtitle,
  title,
  type Film,
  type Discovery,
} from './api'
import { homeRows, lineupView, progressItems, shelfNames, withEpisodes, type ShelfId } from './discoverModel'
import DiscoverLineup from './DiscoverLineup.vue'
import DiscoverSectionLink from './DiscoverSectionLink.vue'
import { useDiscoveryLogos } from './discoveryLogos'
import { useDiscoverySettings } from './discoverySettings'
import { canUseWatchLater, useWatchLater } from './watchLater'
import { asFilm, removeRequest, type WatchEntry } from './watchLaterModel'
import WatchLaterDialog from './WatchLaterDialog.vue'
import DiscoveryCustomize from './DiscoveryCustomize.vue'
import DiscoverBrowse from './DiscoverBrowse.vue'
import FilmLayout from './FilmLayout.vue'
import FilmCollection from './FilmCollection.vue'
import { useFilmLayout } from './filmLayout'
import PosterShelf from './PosterShelf.vue'
import DiscoverStill from './DiscoverStill.vue'
import FestivalShelf from './FestivalShelf.vue'
import Notice from './Notice.vue'

const emit = defineEmits<{ details: [film: Film, section: string]; select: [film?: Film] }>()
const props = defineProps<{ preview?: boolean }>()
const route = useRoute(),
  router = useRouter()
const tabs = { today: '今日', ranking: '榜单' }
const tab = computed(() => {
  if (props.preview) return 'today'
  const key = route.query.tab
  if (key === 'sources') return 'ranking'
  return typeof key === 'string' && Object.hasOwn(tabs, key) ? key : 'today'
})
const custom = computed(() => !props.preview && route.query.customize === '1')
const mode = computed(() => {
  const id = route.query.list
  if (props.preview || typeof id !== 'string' || tab.value !== 'today') return
  if (id === 'top_picks' || (id === 'watch-later' && canUseWatchLater)) return id
  if (Object.hasOwn(shelfNames, id)) return id as ShelfId
})
const watchList = computed(() => mode.value === 'watch-later')
const savedList = computed(() => mode.value === 'saved')
const libraryList = useFilmLayout('personal')
// Use the old shared choice only as a starting point, including for hidden shelves.
const previousList = useFilmLayout('top-picks', false).value
const collectionList = useFilmLayout('recommendations', previousList)
const shelfLists = Object.fromEntries(
  ['top_picks', ...Object.keys(shelfNames)].map(id => [id, useFilmLayout('home.' + id, previousList)]),
)
const uniform = computed(() => Object.values(shelfLists).every(list => list.value === shelfLists.top_picks.value))
function setAllLists(list: boolean) {
  for (const choice of Object.values(shelfLists)) choice.value = list
}
const personal = computed(() => watchList.value || mode.value === 'continue' || mode.value === 'saved')
const selections = ref<Record<string, string>>({})
const railOffsets = new Map<string, number>()
const home = computed(() => tab.value === 'today' && !custom.value)
const fullLineup = computed(() => home.value && mode.value === 'top_picks')
const lineupList = computed({
  get: () => fullLineup.value ? collectionList.value : shelfLists.top_picks.value,
  set: (list: boolean) => {
    if (fullLineup.value) collectionList.value = list
    else setAllLists(list)
  },
})
const {
  settings,
  layout,
  busy,
  change,
  message,
  toggle,
  saved,
  refreshing,
  error: prefError,
  retry,
} = useDiscoverySettings()
watch(mode, () => { if (mode.value === 'saved') retry({ cancelRefetch: false }) }, { immediate: true })
const { data, isPending, error, refetch, isFetching } = useQuery({
  queryKey: ['discover'],
  queryFn: ({ signal }) => request<Discovery>('discover', signal),
  enabled: computed(() => (home.value && !watchList.value && !savedList.value) || custom.value),
})
const wantsContinue = computed(
  () => !!settings.value?.revision &&
    (custom.value ||
      (home.value &&
        (watchList.value || mode.value === 'continue' || (!mode.value && !layout.value.hidden.includes('continue'))))),
)
const wantsEpisodes = computed(() => !watchList.value && wantsContinue.value && !!data.value?.personalized)
const {
  state: watchState,
  busy: changingWatch,
  loading: readingWatch,
  readError: watchError,
  error: queueError,
  submit: submitWatch,
  refresh: retryWatch,
} = useWatchLater(wantsContinue)
type QueueRecord = { entry: WatchEntry; film: Film; revision: string }
const moving = ref<QueueRecord>()
const queue = computed(() => {
  const prefs = settings.value
  const state = watchState.value
  if (!prefs || !state?.enabled || state.revision !== prefs.revision) return []
  const local = new Map(prefs.queue?.map((film) => [film.item_id, film]))
  return state.items.map(entry => {
    const film = asFilm(entry, local.get(entry.series_id || entry.item_id))
    return { ...film, watchRecord: { film, entry, revision: state.revision } }
  })
})
const resumeSummary = (film: Film) => [film.year, remaining(film)].filter(Boolean).join(' · ')
const listSummary = (film: Film) => [film.year, mode.value === 'continue' ? remaining(film) : subtitle(film),
  film.pending ? '待入库同步' : ''].filter(Boolean).join(' · ')
function canRemove(record: QueueRecord) {
  return !changingWatch.value && (record.entry.mode === 'local' || watchState.value?.available)
}
async function removeWatch(record: QueueRecord) {
  if (!canRemove(record)) return
  await submitWatch(removeRequest(record.entry), record.revision)
}
const presentation = computed(() => settings.value && { ...settings.value, queue: queue.value })
watch([mode, () => settings.value?.revision], () => {
  moving.value = undefined
  queueError.value = ''
})
const episodes = useQuery({
  enabled: wantsEpisodes,
  queryKey: computed(() => ['discover-episodes', settings.value?.revision] as const),
  queryFn: ({ signal, queryKey }) =>
    request<{ items: Film[] }>('discover/episodes?revision=' + encodeURIComponent(queryKey[1] || ''), signal),
  retry: false,
  staleTime: 30000,
  refetchOnWindowFocus: true,
})
const sections = computed(() =>
  withEpisodes(
    (data.value?.sections ?? []).filter((s) => s.items.length > 0),
    wantsEpisodes.value ? episodes.data.value?.items || [] : [],
  ),
)
const main = computed(() => sections.value.find((s) => s.id === 'top_picks'))
const shelves = computed(() => fullLineup.value ? [] : homeRows(sections.value, presentation.value))
const available = computed(() =>
  homeRows(sections.value, presentation.value && { ...presentation.value, layout: { ...layout.value, hidden: [] } }),
)
const activeList = computed(() => available.value.find((s) => s.id === mode.value))
const listTitle = computed(() => {
  const id = mode.value
  if (id === 'watch-later') return '我的待播'
  if (id && id !== 'top_picks') return activeList.value?.title || shelfNames[id]
})
const listItems = computed(() =>
  watchList.value ? [] : mode.value === 'continue'
    ? progressItems(sections.value.find((s) => s.id === 'continue')?.items || [], settings.value)
    : activeList.value?.items || [],
)
const watchUnavailable = computed(() => {
  const state = watchState.value
  return state?.enabled && state.mode === 'plugin' && !state.available
    ? state.reason || '跨端待播暂不可用' : ''
})
const listError = computed(() => {
  if (!personal.value) return error.value
  if (prefError.value) return prefError.value
  if (savedList.value) return settings.value?.favorites_error
  if (watchList.value) return watchError.value || watchUnavailable.value
  return error.value || watchError.value || (wantsEpisodes.value && episodes.error.value) || null
})
const listBusy = computed(() => {
  if (!personal.value) return isFetching.value
  if (savedList.value) return refreshing.value
  if (refreshing.value || readingWatch.value) return true
  return !watchList.value && (isFetching.value || (wantsEpisodes.value && episodes.isFetching.value))
})
const listEmpty = computed(() => {
  if (savedList.value) return '暂无收藏'
  if (watchList.value) return watchState.value && !watchState.value.enabled ? watchState.value.reason : '暂无待播'
  return mode.value === 'continue' ? '暂无播放记录' : '暂无内容'
})
function retryList() {
  if (personal.value && (prefError.value || (savedList.value && settings.value?.favorites_error))) void retry()
  if (!watchList.value && !savedList.value && error.value) void refetch()
  if ((watchList.value || mode.value === 'continue') && (watchError.value || watchUnavailable.value)) void retryWatch()
  if (wantsEpisodes.value && episodes.error.value) void episodes.refetch()
}
const resumeHidden = computed(() => Object.keys(settings.value?.removed || {}).length > 0)
const fullSelection = ref<string>()
watch(mode, (id) => {
  fullSelection.value = id ? selections.value[id] : undefined
})
const lineup = computed(() => lineupView(
  main.value?.items ?? [],
  fullLineup.value ? fullSelection.value : selections.value.top_picks,
  fullLineup.value,
))
const current = computed(() => lineup.value.current)
const homeError = computed(() => error.value || (prefError.value ? '未能读取首页设置' : settings.value?.favorites_error))
function retryHome() {
  if (error.value) void refetch()
  if (prefError.value || settings.value?.favorites_error) void retry()
}
useDiscoveryLogos(() => {
  if (!home.value || props.preview || watchList.value) return []
  if (mode.value && !fullLineup.value) return listItems.value.slice(0, 12)
  const picks = main.value?.items ?? []
  if (fullLineup.value) return picks
  const visible = shelves.value
  const first = ['continue', 'trending']
  return [
    ...picks.slice(0, 5),
    ...visible.filter(row => first.includes(row.id)).flatMap(row => row.items.slice(0, row.id === 'trending' ? 5 : 3)),
    ...visible.filter(row => !first.includes(row.id)).flatMap(row => row.items.slice(0, 3)),
  ]
})
function selectPick(film: Film) {
  if (fullLineup.value) fullSelection.value = film.key
  else selections.value.top_picks = film.key
}
const detailFor = (f: Film & { watchRecord?: QueueRecord }, id: string) =>
  emit('details', f.watchRecord?.film ?? f, ['saved', 'browse', 'continue'].includes(id) ? '' : id)
function closeList() {
  // Use the original history entry so the router can restore the shelf's scroll position.
  if (mode.value && router.options.history.state.back === '/discover') router.back()
  else router.replace({ path: '/discover' })
}
function remaining(film: Film & { watchRecord?: QueueRecord }) {
  const record = film.watchRecord
  if (record) return [film.episode, record.entry.mode === 'local' ? 'Row 9' : 'Jellyfin'].filter(Boolean).join(' · ')
  if (film.episode) return film.episode
  const minutes =
    film.runtime_minutes && film.progress_percent
      ? Math.ceil((film.runtime_minutes * (100 - film.progress_percent)) / 100)
      : 0
  return minutes ? '剩余 ' + minutes + ' 分钟' : badge(film)
}
watch([current, home, mode], () => emit('select', home.value && (!mode.value || fullLineup.value) ? current.value : undefined), {
  immediate: true,
})
function keys(e: KeyboardEvent) {
  if (
    e.isComposing ||
    e.defaultPrevented ||
    e.metaKey ||
    e.ctrlKey ||
    e.altKey ||
    document.querySelector('dialog[open]')
  )
    return
  if (e.key === 'Escape' && (mode.value || custom.value)) {
    e.preventDefault()
    closeList()
    return
  }
}
onMounted(() => {
  if (!props.preview) document.addEventListener('keydown', keys)
})
onUnmounted(() => document.removeEventListener('keydown', keys))
</script>
<template>
  <div class="r9-discover" :data-density="layout.density" :inert="preview">
    <DiscoveryCustomize v-if="custom" :picks="main" :rows="shelves" :available="available" :lists="shelfLists"
      @reset="setAllLists(false)" @done="closeList" />
    <template v-else-if="listTitle">
      <button class="link" @click="closeList"><ChevronLeft />返回发现</button>
      <div class="db-heading">
        <h1>{{ listTitle }} <small v-if="!personal && listItems.length">共 {{ listItems.length }} 部</small></h1>
        <FilmLayout v-if="personal" v-model="libraryList" />
        <FilmLayout v-else v-model="collectionList" />
        <button
          v-if="mode === 'continue' && resumeHidden"
          class="link"
          :disabled="busy"
          @click="change('restore')"
        >
          恢复隐藏的记录
        </button>
      </div>
      <p v-if="!personal && activeList?.subtitle" class="db-note">{{ activeList.subtitle }}</p>
      <template v-if="watchList || mode === 'continue'">
        <p v-if="queueError" class="error" role="alert">{{ queueError }}</p>
        <p v-else-if="!watchList && !listError && watchUnavailable" class="db-note">
          {{ watchUnavailable }} <button class="link" @click="retryWatch">重试</button>
        </p>
        <template v-if="queue.length">
          <h2 v-if="!watchList">待播</h2>
          <FilmCollection direct class="personal-queue" :items="queue" :list="libraryList"
            :identify="f => f.watchRecord.entry.mode + ':' + f.watchRecord.entry.entry_id" :summary="resumeSummary"
            @details="detailFor($event, 'continue')">
            <template #actions="{ film }">
              <button v-if="film.watchRecord.entry.mode === 'local' && watchState?.available"
                class="queue-action" :disabled="changingWatch" aria-haspopup="dialog"
                :aria-label="'转入跨端待播 · ' + title(film)" title="转入跨端待播" @click="moving = film.watchRecord">
                <MonitorPlay aria-hidden="true" />
              </button>
              <button class="queue-action" :disabled="!canRemove(film.watchRecord)" title="移出待播"
                :aria-label="'移出待播 · ' + title(film) + ' · ' + remaining(film)" @click="removeWatch(film.watchRecord)">
                <CircleMinus aria-hidden="true" />
              </button>
            </template>
          </FilmCollection>
          <h2 v-if="!watchList">播放记录</h2>
        </template>
        <WatchLaterDialog v-if="moving" v-bind="moving" start="move" @close="moving = undefined" />
      </template>
      <p v-if="message" role="alert" class="error">{{ message }}</p>
      <FilmCollection v-if="mode && listItems.length" :key="mode" v-model:selected="fullSelection"
        :items="listItems" :direct="personal" :list="personal ? libraryList : collectionList"
        :summary="listSummary" :ranked="!personal" @details="detailFor($event, mode)">
        <template v-if="mode === 'continue' || mode === 'saved'" #actions="{ film }">
          <button v-if="mode === 'continue'" class="link" :disabled="busy"
            title="进度更新后会再显示" aria-description="进度更新后会再显示"
            @click="change('remove', { key: film.key, progress: film.progress_percent || 0 })">隐藏续播记录</button>
          <button v-else class="link" :disabled="busy || refreshing || !!settings?.favorites_error || !!prefError"
            @click="toggle(film)">取消收藏</button>
        </template>
      </FilmCollection>
      <Notice
        v-if="listError || (watchList ? !queue.length && !queueError : !listItems.length)"
        :class="{ compact: listItems.length || queue.length }"
        :loading-label="watchList ? '正在读取待播' : savedList ? '正在加载收藏' : mode === 'continue' ? '正在加载继续观看' : '正在获取片单'"
        :busy="listBusy" :error="listError" :empty="listEmpty" @retry="retryList"
      />
    </template>
    <template v-else>
      <button v-if="fullLineup" class="link" @click="closeList"><ChevronLeft />返回发现</button>
      <div v-else class="db-heading">
        <h1>发现</h1>
        <FilmLayout v-if="home && uniform && !current && shelves.length" v-model="lineupList" class="home-layout" />
        <RouterLink class="db-edit" to="/discover?customize=1" aria-label="定制首页" title="定制首页">
          <SlidersHorizontal aria-hidden="true" />
        </RouterLink>
      </div>
      <div v-if="!fullLineup" class="db-tabs r9-section-tabs" aria-label="发现栏目">
        <RouterLink
          v-for="(label, k) of tabs"
          :key="k"
          :to="{ path: '/discover', query: k === 'today' ? {} : { tab: k } }"
          :class="{ chosen: tab === k }"
          >{{ label }}</RouterLink
        >
      </div>
      <DiscoverBrowse
        v-if="!home"
        @select="emit('select', $event)"
        @details="detailFor($event, 'browse')"
      />
      <template v-else>
        <p v-if="message" class="error" role="alert">{{ message }}</p>
        <DiscoverLineup
          v-if="main && current"
          v-model="lineupList"
          :show-layout="fullLineup || uniform"
          :section="main"
          :lineup="lineup"
          :full="fullLineup"
          :preview="preview"
          :saved="saved"
          :busy="!settings || busy || refreshing || !!settings.favorites_error || !!prefError"
          @select="selectPick"
          @details="detailFor($event, main.id)"
          @save="toggle(current)"
        />
        <template v-for="row of shelves" :key="row.id">
          <section class="recents resume-shelf" v-if="row.id === 'continue'" :aria-label="row.title">
            <div class="block-title">
              <h2>
                <DiscoverSectionLink :section="row" /> <small>{{ serverName(row.items[0]) }}</small>
              </h2>
            </div>
            <FilmCollection v-if="shelfLists.continue.value" v-model:selected="selections[row.id]" :items="row.items.slice(0, 3)"
              list continuous :summary="resumeSummary" @details="detailFor($event, row.id)" />
            <div v-else class="db-resume">
              <button v-for="f in row.items.slice(0, 3)" :key="f.key" type="button"
                :aria-label="[title(f), remaining(f), '查看详情'].filter(Boolean).join('，')"
                @click="selections[row.id] = f.key; detailFor(f, row.id)">
                <DiscoverStill :film="f" />
                <span class="resume-copy">
                  <span class="resume-icon" aria-hidden="true"><Play /></span>
                  <span>
                    <strong :title="title(f)">{{ title(f) }}</strong>
                    <small>{{ remaining(f) }}</small>
                  </span>
                </span>
                <progress v-if="f.progress_percent && f.progress_percent > 0" :value="f.progress_percent" max="100"
                  :aria-label="title(f) + ' 的观看进度'"></progress>
              </button>
            </div>
          </section>
          <FestivalShelf v-else-if="row.id === 'festival'" :section="row" :list="shelfLists.festival.value"
            v-model:selected="selections[row.id]"
            :saved="saved" :busy="!settings || busy || refreshing || !!settings.favorites_error || !!prefError"
            @save="toggle" @details="detailFor($event, row.id)" />
          <PosterShelf v-else :section="row" :list="shelfLists[row.id].value" v-model:selected="selections[row.id]"
            :offset="railOffsets.get(row.id)" @leave="railOffsets.set(row.id, $event)"
            @details="detailFor($event, row.id)">
            <RouterLink v-if="row.id === 'trending'" to="/discover?tab=ranking&source=week&kind=MOV" class="link"
              >完整榜单 <ChevronRight
            /></RouterLink>
            <RouterLink v-else-if="row.id === 'recent' && allowed('我的媒体库')" to="/library" class="link"
              >全部 <ChevronRight
            /></RouterLink>
          </PosterShelf>
        </template>
        <Notice
          loading-label="正在加载推荐"
          v-if="homeError || (!current && !shelves.length)"
          :class="{ compact: current || shelves.length }"
          :busy="isPending || isFetching || (!error && (refreshing || (!fullLineup && (readingWatch || episodes.isFetching.value))))"
          :error="homeError"
          empty="暂无推荐"
          @retry="retryHome"
        />
      </template>
    </template>
  </div>
</template>
<style src="./discover.css"></style>
