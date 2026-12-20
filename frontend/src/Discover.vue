<script setup lang="ts">
import { computed, ref, onMounted, onUnmounted, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useQuery } from '@tanstack/vue-query'
import { ArrowRight, ChevronLeft, ChevronRight, Play, SlidersHorizontal } from '@lucide/vue'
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
import { homeRows, lineupView, progressItems, withEpisodes } from './discoverModel'
import DiscoverLineup from './DiscoverLineup.vue'
import { useDiscoveryLogos } from './discoveryLogos'
import { useDiscoverySettings } from './discoverySettings'
import { canUseWatchLater, useWatchLater } from './watchLater'
import { asFilm, modes, type WatchEntry } from './watchLaterModel'
import WatchLaterDialog from './WatchLaterDialog.vue'
import DiscoveryCustomize from './DiscoveryCustomize.vue'
import DiscoverBrowse from './DiscoverBrowse.vue'
import FilmLayout from './FilmLayout.vue'
import FilmCollection from './FilmCollection.vue'
import { useFilmLayout } from './filmLayout'
import PosterShelf from './PosterShelf.vue'
import DiscoverStill from './DiscoverStill.vue'
import Art from './Art.vue'
import Notice from './Notice.vue'

const emit = defineEmits<{ details: [film: Film, section: string]; select: [film?: Film] }>()
const props = defineProps<{ preview?: boolean }>()
const route = useRoute(),
  router = useRouter()
const tabs = { today: '今日', ranking: '榜单', upcoming: '即将上映', sources: '来源' }
const tab = computed(() =>
  !props.preview && Object.hasOwn(tabs, String(route.query.tab)) ? String(route.query.tab) : 'today',
)
const custom = computed(() => !props.preview && route.query.customize === '1')
const mode = computed(() => (props.preview ? undefined : route.query.list))
const watchList = computed(() => mode.value === 'watch-later' && canUseWatchLater)
const libraryList = useFilmLayout('personal')
const resumeList = useFilmLayout('resume', false)
const resumeSelection = ref('')
const home = computed(() => tab.value === 'today' && !custom.value)
const fullLineup = computed(() => home.value && mode.value === 'top_picks')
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
  enabled: computed(() => (home.value && !watchList.value) || custom.value),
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
  refresh: retryWatch,
} = useWatchLater(wantsContinue)
const managing = ref<{ entry: WatchEntry; film: Film; revision: string }>()
const watchNotice = ref('')
const queue = computed(() => {
  const prefs = settings.value
  const state = watchState.value
  if (!prefs || !state?.enabled || state.revision !== prefs.revision) return []
  const local = new Map(prefs.queue?.map((film) => [film.item_id, film]))
  return state.items.map((entry) => ({
    entry,
    film: asFilm(entry, local.get(entry.series_id || entry.item_id)),
    revision: state.revision,
  }))
})
const queueItems = computed(() => queue.value.map(record => record.film))
const resumeSummary = (film: Film) => [film.year, remaining(film)].filter(Boolean).join(' · ')
const listSummary = (film: Film) => [film.year, mode.value === 'continue' ? remaining(film) : subtitle(film),
  film.pending ? '待入库同步' : ''].filter(Boolean).join(' · ')
const destinations = computed(() => new Map(queue.value.map(({ film, entry }) => [film, modes[entry.mode]])))
const presentation = computed(() => settings.value && {
  ...settings.value,
  queue: queue.value.map(({ film }) => film),
})
function watchChanged(message: string) {
  managing.value = undefined
  watchNotice.value = message
}
watch([mode, () => settings.value?.revision], () => {
  managing.value = undefined
  watchNotice.value = ''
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
const listItems = computed(() =>
  watchList.value ? [] : mode.value === 'continue'
    ? progressItems(sections.value.find((s) => s.id === 'continue')?.items || [], settings.value)
    : activeList.value?.items || [],
)
const resumeHidden = computed(() => Object.keys(settings.value?.removed || {}).length > 0)
const homeSelection = ref<string>()
const fullSelection = ref<string>()
watch(fullLineup, (full) => {
  if (full) fullSelection.value = homeSelection.value
})
const lineup = computed(() => lineupView(
  main.value?.items ?? [],
  fullLineup.value ? fullSelection.value : homeSelection.value,
  fullLineup.value,
))
const current = computed(() => lineup.value.current)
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
  else homeSelection.value = film.key
}
const detailFor = (f: Film, id: string) =>
  emit('details', f, ['saved', 'browse', 'continue'].includes(id) ? '' : id)
const closeList = () => router.replace({ path: '/discover' })
function remaining(film: Film) {
  const destination = destinations.value.get(film)
  if (destination) return [film.episode, destination].filter(Boolean).join(' · ')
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
    <DiscoveryCustomize v-if="custom" :rows="shelves" :available="available" @done="closeList" />
    <template v-else-if="watchList || mode === 'festival' || mode === 'continue' || mode === 'saved'">
      <button class="link" @click="closeList"><ChevronLeft />返回发现</button>
      <div class="db-heading">
        <h1>{{ watchList ? '我的待播' : mode === 'festival' ? '本周影展' : mode === 'saved' ? '我的收藏' : '继续观看' }}</h1>
        <FilmLayout v-model="libraryList" />
        <button
          v-if="mode === 'continue' && resumeHidden"
          class="link"
          :disabled="busy"
          @click="change('restore')"
        >
          恢复已移除的记录
        </button>
      </div>
      <p v-if="mode === 'festival'" class="db-note">
        从片库推荐中选取至少三部同类型影片，每周轮换。{{ activeList?.subtitle }}
      </p>
      <template v-if="watchList || mode === 'continue'">
        <Notice
          v-if="watchList && !queue.length"
          :busy="refreshing || readingWatch"
          loading-label="正在读取待播"
          :error="prefError || watchError"
          :empty="watchState && !watchState.enabled ? watchState.reason : '暂无待播'"
          @retry="prefError ? retry() : retryWatch()"
        />
        <p v-else-if="prefError" class="error" role="alert">
          {{ prefError.message }} <button class="link" @click="retry()">重试</button>
        </p>
        <p v-else-if="watchError" class="error" role="alert">
          {{ watchError.message }} <button class="link" @click="retryWatch">重试</button>
        </p>
        <p v-else-if="watchState?.enabled && watchState.mode === 'plugin' && !watchState.available" class="db-note">
          {{ watchState.reason || '跨端待播暂不可用。' }} <button class="link" @click="retryWatch">重试</button>
        </p>
        <p v-if="watchNotice" class="db-note" role="status">{{ watchNotice }}</p>
        <template v-if="queue.length">
          <h2 v-if="!watchList">待播</h2>
          <p class="db-note">手动加入的影片和剧集。移出待播不会改变播放进度。</p>
          <FilmCollection :items="queueItems" :list="libraryList" :summary="resumeSummary"
            @details="detailFor($event, 'continue')">
            <template #actions="{ film }">
              <button class="link" :disabled="changingWatch" aria-haspopup="dialog"
                @click="managing = queue.find(record => record.film === film)">管理待播</button>
            </template>
          </FilmCollection>
          <h2 v-if="!watchList">播放记录</h2>
        </template>
        <WatchLaterDialog v-if="managing" v-bind="managing" start="manage"
          @close="managing = undefined" @done="watchChanged" />
        <p v-if="!watchList" class="db-note">仅显示绑定账号的续播记录。移除后保留播放进度，下次进度变化时重新显示。</p>
        <p
          v-if="!watchList && queue.length && !listItems.length && !isFetching && !episodes.isFetching.value"
          class="db-note"
        >
          暂无播放记录
        </p>
      </template>
      <p v-if="mode === 'continue' && episodes.error.value" class="error" role="alert">
        {{ episodes.error.value.message }} <button class="link" @click="episodes.refetch()">重试</button>
      </p>
      <p v-if="mode === 'saved' && settings?.favorites_error" role="alert" class="error">
        {{ settings.favorites_error }} <button class="link" @click="retry()">重试</button>
      </p>
      <p v-if="message" role="alert" class="error">{{ message }}</p>
      <FilmCollection v-if="listItems.length" :key="String(mode)" :items="listItems" :list="libraryList"
        :summary="listSummary" :ranked="mode === 'festival'" @details="detailFor($event, String(mode))">
        <template v-if="mode === 'continue' || mode === 'saved'" #actions="{ film }">
          <button v-if="mode === 'continue'" class="link" :disabled="busy"
            @click="change('remove', { key: film.key, progress: film.progress_percent || 0 })">移除</button>
          <button v-else class="link" :disabled="busy || refreshing || !!settings?.favorites_error"
            @click="toggle(film)">取消收藏</button>
        </template>
      </FilmCollection>
      <Notice
        :loading-label="mode === 'saved' ? '正在加载收藏' : mode === 'continue' ? '正在加载继续观看' : '正在获取片单'"
        v-if="!watchList && !activeList && !(mode === 'saved' && settings?.favorites_error)"
        :busy="isFetching || (mode === 'saved' && refreshing) || (mode === 'continue' && (episodes.isFetching.value || readingWatch))"
        :error="mode === 'saved' ? prefError : error"
        :empty="mode === 'saved' ? '暂无收藏' : '暂无内容'"
        @retry="
          () => {
            refetch()
            retry()
            if (wantsEpisodes) episodes.refetch()
          }
        "
      />
    </template>
    <template v-else>
      <button v-if="fullLineup" class="link" @click="closeList"><ChevronLeft />返回发现</button>
      <div v-else class="db-heading">
        <h1>发现</h1>
        <RouterLink class="db-edit" to="/discover?customize=1"><SlidersHorizontal />定制首页</RouterLink>
      </div>
      <div v-if="!fullLineup" class="db-tabs" aria-label="发现栏目">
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
        :tab="tab"
        @select="emit('select', $event)"
        @details="detailFor($event, 'browse')"
      />
      <template v-else>
        <p v-if="prefError" class="error" role="alert">
          未能读取首页设置 <button class="link" @click="retry()">重试</button>
        </p>
        <p v-if="settings?.favorites_error" class="error" role="alert">
          {{ settings.favorites_error }} <button class="link" @click="retry()">重试</button>
        </p>
        <p v-if="message" class="error" role="alert">{{ message }}</p>
        <DiscoverLineup
          v-if="main && current"
          :section="main"
          :lineup="lineup"
          :full="fullLineup"
          :preview="preview"
          :saved="saved"
          :busy="!settings || busy || refreshing || !!settings.favorites_error"
          @select="selectPick"
          @details="detailFor($event, main.id)"
          @save="toggle(current)"
        />
        <Notice
          loading-label="正在加载推荐"
          v-if="!current && (!shelves.length || error)"
          :busy="isPending || isFetching"
          :error="error"
          :empty="fullLineup ? '暂无推荐影片' : '暂无可展示的推荐，请查看榜单或调整首页栏目。'"
          @retry="refetch()"
        />
        <template v-for="row of shelves" :key="row.id">
          <section class="recents resume-shelf" v-if="row.id === 'continue'">
            <div class="block-title">
              <h2>
                {{ row.title }} <small>{{ serverName(row.items[0]) }}</small>
              </h2>
              <span class="shelf-tools">
                <RouterLink class="link" to="/discover?list=continue">管理 <ChevronRight /></RouterLink>
                <FilmLayout v-model="resumeList" />
              </span>
            </div>
            <FilmCollection v-if="resumeList" v-model:selected="resumeSelection" :items="row.items.slice(0, 3)"
              list continuous :summary="resumeSummary" @details="detailFor($event, row.id)" />
            <div v-else class="db-resume">
              <button v-for="f in row.items.slice(0, 3)" :key="f.key" type="button"
                :aria-label="[title(f), remaining(f), '查看详情'].filter(Boolean).join('，')"
                @click="resumeSelection = f.key; detailFor(f, row.id)">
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
          <section class="recents" v-else-if="row.id === 'festival'">
            <div class="block-title">
              <h2>{{ row.title }}</h2>
              <small>取自个人片库</small>
            </div>
            <RouterLink to="/discover?list=festival" class="db-special">
              <Art :item="row.items[0]" :key="row.items[0].key" />
              <span
                ><strong>{{ row.subtitle }}</strong
                ><small>片库 · {{ row.items.length }} 部</small></span
              >
              <span>展开片单 <ArrowRight /></span>
            </RouterLink>
          </section>
          <PosterShelf v-else :section="row" @details="detailFor($event, row.id)">
            <RouterLink v-if="row.id === 'trending'" to="/discover?tab=ranking" class="link"
              >完整榜单 <ChevronRight
            /></RouterLink>
            <RouterLink v-else-if="row.id === 'recent' && allowed('我的媒体库')" to="/library" class="link"
              >全部 <ChevronRight
            /></RouterLink>
            <RouterLink v-else-if="row.id === 'saved'" to="/discover?list=saved" class="link"
              >管理 <ChevronRight
            /></RouterLink>
          </PosterShelf>
        </template>
      </template>
    </template>
  </div>
</template>
<style src="./discover.css"></style>
