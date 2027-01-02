<script setup lang="ts">
import { region } from './tmdbPreferences'
import LoadingStatus from './LoadingStatus.vue'
import InlineReveal from './InlineReveal.vue'
import ProviderMark from './ProviderMark.vue'
import FilmActions from './FilmActions.vue'
import FilmRatings from './FilmRatings.vue'
import FilmListFormats from './FilmListFormats.vue'
import { editionFormats, editionIndex, editionSummary, removalNotice, type Edition } from './library'
import { useQuery } from '@tanstack/vue-query'
import { detailScores, type Score } from './providerMarks'
import { computed, ref, watch } from 'vue'
import FilmSearchAction from './FilmSearchAction.vue'
import { searchTarget, useResourceSearch } from './resourceSearch'
import {
  ArrowLeft,
  ArrowUpRight,
  Bell,
  BellRing,
  ChevronDown,
  ChevronRight,
  CircleCheck,
  CircleDashed,
  FolderOpen,
  ListFilter,
  Maximize2,
  Minimize2,
  Minus,
  Pause,
  Play,
  RefreshCw,
  ThumbsDown,
  X,
} from '@lucide/vue'
import {
  allowed,
  filmRuntime,
  playLink,
  request,
  serverName,
  title,
  type Film,
} from './api'
import {
  useFilmFeed,
  useFilmRecords,
  episodeTask,
  seasonNumber,
  useFilmDetail,
  useMovieReleases,
  type FilmTab,
  type OverviewPosition,
  type FilmographyPosition,
} from './filmDetail'
import { taskLabel } from './filmStatus'
import Art from './Art.vue'
import { detailLogoOffset, type DetailShade } from './framing'
import FilmHeading from './FilmHeading.vue'
import FilmCollection from './FilmCollection.vue'
import FilmLayout from './FilmLayout.vue'
import { useFilmLayout } from './filmLayout'
import DownloadRing from './DownloadRing.vue'
import FilmSubscriptionEditor from './FilmSubscriptionEditor.vue'
import FilmRules from './FilmRules.vue'
import FilmReleaseTimeline from './FilmReleaseTimeline.vue'
import { releasePhase } from './following'
import FilmFiles from './FilmFiles.vue'
import FilmTasks from './FilmTasks.vue'
import DiscoveryCredits from './DiscoveryCredits.vue'
import DiscoveryActions from './DiscoveryActions.vue'

const props = defineProps<{
  seed: Film
  start?: FilmTab
  expanded: boolean
  half: boolean
  mobile: boolean
  hasBack: boolean
  backToSearch?: boolean
  restore?: OverviewPosition
  dismissible?: boolean
  pending?: boolean
  message?: string
}>()
const emit = defineEmits<{
  expand: [value: boolean]
  close: []
  previous: []
  related: [film: Film, works?: FilmographyPosition]
  dismiss: []
  resolution: [value: string]
  target:[film:Film]
}>()
const split = computed(() => props.expanded && !props.mobile)
const cover = ref<HTMLElement>()
const shade = ref<DetailShade>()
const tv = props.seed.type === 'TV'
const tag = props.seed.episode?.match(/^S(\d{1,3})(?:\s*E(\d{1,4}))?$/i)
const season = ref(props.restore?.season ?? (seasonNumber(tag?.[1] || props.seed.season) || 1))
const selected = ref(props.restore?.episode ?? (Number(tag?.[2]) || 0))
const onlyMissing = ref(props.restore?.missing ?? false)
const { key, id, numeric, valid, film, info, catalog, metadata, logo, library, subs, canLoad, canFollow, subscriptions, currentSub } =
  useFilmDetail(props.seed, season)
const logoOffset = ref(0)
watch([shade, logo], ([mask, mark]) => {
  const slot = cover.value?.querySelector('.film-heading')
  if (!cover.value || !slot || !mask || !mark) {
    logoOffset.value = 0
    return
  }
  const origin = cover.value.getBoundingClientRect()
  const { x, y, width, height } = slot.getBoundingClientRect()
  logoOffset.value = detailLogoOffset(mask.box, { x: x - origin.x, y: y - origin.y, width, height },
    mark.naturalWidth / mark.naturalHeight)
}, { flush: 'post' })
const { data: releaseData, error: releaseError, refetch: retryReleases, isFetching: loadingDates } =
  useMovieReleases(tv ? '' : id)
const schedule = computed(() => {
  if (tv) return
  const seed = props.seed.releaseSchedule
  const data = releaseData.value?.dates[region.value] ? releaseData.value : seed ?? releaseData.value
  if (data) return { ...data, region: region.value, status: seed?.status }
})
const releaseExpanded = ref(props.restore?.releases ?? false)
const timeline = computed(() => {
  const data = schedule.value
  if (!data) return
  const phase = releasePhase(data.dates, data.region, data.today)
  if (!phase) return
  return { schedule: data, phase, subscribed: followData.value ? !!currentSub.value : undefined,
    paused: currentSub.value?.state === 'P' || currentSub.value?.state === 'Q' }
})
const { error: metadataError, isFetching: reading } = info
const { data: stock, error: libraryError, isFetching: syncing } = library
const { data: followData, error: followError } = subs
const canSearch = allowed('资源搜索') && valid
const canEdit = canSearch && canFollow && numeric
const editingRules = ref(false)
const fullInfo = ref(props.restore?.details ?? false)
const clippedTitle = ref(false)
const allVersions = ref(props.restore?.versions ?? false)
const creditsExpanded = ref(props.restore?.credits ?? false)
const returningToWorks = ref(props.restore?.works)
const relatedSelection = ref(props.restore?.related ?? '')
const relatedList = useFilmLayout('related', false)
const selectedFile = ref<Film['initialVersion']>(props.restore ? props.restore.selection : props.seed.initialVersion)
const removedMessage = ref('')
function removed(refreshed: boolean) {
  selectedFile.value = undefined
  removedMessage.value = removalNotice(refreshed)
}
const canReadActivity = numeric && (allowed('订阅管理') || allowed('下载管理') || allowed('媒体整理'))
const canReadFiles = allowed('我的媒体库')
const canReadQueue = numeric && canSearch && allowed('下载管理')
const feed = useFilmFeed(() => canReadQueue)
const { submitted, failure, controlError, waiting, control } = feed
const tasks = computed(() => canReadQueue ? [...feed.tasks.values()].filter((t) => t.film_key === key) : [])
const active = computed(() => tasks.value.find((t) => !tv || t.season === season.value))
const fromDouban = id.startsWith('DB:')
function useScores(source: 'mdblist' | 'douban') {
  return useQuery({
    queryKey: computed(() => ['film-ratings', film.value.type, catalog.value?.imdb_id, source] as const),
    enabled: computed(() => !!catalog.value?.imdb_id && !(fromDouban && source === 'douban')),
    queryFn: ({ queryKey: [, kind, imdb], signal }) =>
      request<{ ratings: Score[] }>('films/' + kind + '/ratings/' + imdb + (source === 'douban' ? '?source=douban' : ''), signal),
    staleTime: 600000,
    retry: false,
  })
}
const externalScores = useScores('mdblist')
const douban = useScores('douban')
const scores = computed(() => detailScores({
  seed: metadata.value?.library_rating
    ? { label: '媒体库', source: 'library', display: metadata.value.library_rating.toFixed(1) }
    : film.value.rating,
  vote: catalog.value?.vote,
  extra: [...(metadata.value?.library_rating && film.value.rating ? [film.value.rating] : []),
    ...(fromDouban ? [] : douban.data.value?.ratings ?? []),
    ...(catalog.value?.tmdb_rating ? [catalog.value.tmdb_rating] : []),
    ...(externalScores.data.value?.ratings ?? [])],
  id: valid ? id : '',
  tv,
  media: playLink(film.value),
  server: film.value.media_server,
}))
const ratings = computed(() => scores.value.primary)
const editions = computed(() => {
  if (tv || !canReadFiles || !stock.value?.local) return []
  return (stock.value.versions ?? []).map((v: Edition, index) => ({
    selection: { fileKey: v.file_key, index },
    formats: editionFormats(v),
    notes: editionSummary(v),
  }))
})
const editionRows = computed(() => [editions.value.slice(0, 2), editions.value.slice(2)].filter(row => row.length))
const owned = computed(() =>
  Object.entries(stock.value?.episodes ?? {})
    .filter(([, files]) => files.length)
    .map(([number]) => Number(number))
    .sort((a, b) => a - b),
)
const hasFiles = computed(() => canLoad && !!stock.value?.local &&
  (tv ? owned.value.length > 0 : !!stock.value.versions?.length))
const incompleteLibrary = computed(() => !!libraryError.value || (stock.value?.local && !stock.value.complete))
const tab = ref<FilmTab>(props.start || '概览')
const manage = ref(false)
const onFiles = computed(() => tab.value === '版本与文件' && !props.half && !manage.value)
const onTasks = computed(() => tab.value === '任务记录' && !props.half && !manage.value)
const knownTask = computed(() => subscriptions.value.length > 0 || tasks.value.length > 0)
const checkingSubscriptions = computed(() => canFollow && subs.isPending.value)
// Delay the history lookup when a subscription, active download or origin already gives us a tab.
const activity = useFilmRecords(
  key,
  () => canReadActivity && !props.half && !manage.value &&
    (onTasks.value || (!props.seed.originTaskId && !knownTask.value && !checkingSubscriptions.value)),
  onTasks,
)
const checkingTasks = computed(() =>
  checkingSubscriptions.value || (canReadQueue && waiting.value) ||
  (canReadActivity && (activity.isPending.value || activity.isFetching.value)))
const hasRecords = computed(() => {
  const { tasks, history } = activity.records.value
  return canReadActivity && (tasks.length > 0 || history.length > 0 || !!activity.error.value ||
    (!!props.seed.originTaskId && !activity.isFetchedAfterMount.value))
})
const tabs = computed<FilmTab[]>(() => {
  const list: FilmTab[] = ['概览']
  if (tv) list.push('季集')
  // Preserve direct entries while checking them, without flashing empty tabs on overview.
  const checkingFiles = tab.value === '版本与文件' && (syncing.value || !stock.value)
  if (canLoad && (hasFiles.value || incompleteLibrary.value || checkingFiles)) list.push('版本与文件')
  if (knownTask.value || hasRecords.value || (tab.value === '任务记录' && checkingTasks.value)) list.push('任务记录')
  return list
})
watch(tabs, available => {
  if (!available.includes(tab.value)) tab.value = '概览'
}, { immediate: true })
watch([film,season,selected],([item,s,e])=>{
  emit('target',tv?{...item,season:s,episode:e?'S'+s+'E'+e:undefined}:item)
},{immediate:true})
const genres = computed(() => film.value.genres?.filter(Boolean).slice(0, 2).join(' / '))
const runtime = computed(() => filmRuntime(film.value.runtime_minutes))
const currentEdition = computed(() => {
  const versions = stock.value?.versions
  if (!tv && versions?.length) return versions[editionIndex(versions, selectedFile.value)]
})
const canPlay = computed(() => {
  if (!canReadFiles || stock.value?.local === false) return ''
  const url = currentEdition.value?.url
  return playLink(url ? { ...film.value, media_server_url: url } : film.value)
})
const server = computed(() => serverName(film.value))
const version = computed(() => currentEdition.value ? currentEdition.value.resolution : props.seed.resolution)
watch(
  () => stock.value?.versions?.[0]?.resolution || props.seed.resolution,
  (v) => {
    if (v) emit('resolution', v)
  },
  { immediate: true },
)
const seasons = computed(() => {
  const values = new Set([season.value])
  for (const n of catalog.value?.seasons || []) values.add(n.number)
  for (const item of subscriptions.value) if (seasonNumber(item.season)) values.add(seasonNumber(item.season))
  return [...values].sort((a, b) => a - b)
})
const currentSeason = computed(() => catalog.value?.seasons?.find((s) => s.number === season.value))
const total = computed(() => currentSeason.value?.total || currentSub.value?.total || 0)
const numbers = computed(() => {
  const all = new Set(owned.value)
  for (let n = 1; n <= Math.min(9999, total.value); n++) all.add(n)
  for (const t of tasks.value) {
    if (t.season === season.value && /^E\d+$/.test(t.target || '')) all.add(Number(t.target?.slice(1)))
  }
  return [...all].sort((a, b) => a - b)
})
const episodes = computed(() =>
  numbers.value.map((number) => {
    const have = !!stock.value?.episodes?.[number]?.length
    const task = episodeTask(tasks.value, season.value, number)
    const last = catalog.value?.last_aired
    const aired =
      last && (last.season > season.value || (last.season === season.value && last.episode >= number))
    const missing =
      !have &&
      number <= total.value &&
      (canLoad
        ? !!stock.value?.complete && !!aired
        : currentSub.value?.missing?.includes(number) === true && (!last || aired))
    return { number, have, task, missing }
  }),
)
const gaps = computed(() => episodes.value.filter((e) => e.missing))
const visible = computed(() => (tab.value === '季集' && onlyMissing.value && gaps.value.length ? gaps.value : episodes.value))
const picked = computed(
  () =>
    visible.value.find((e) => e.number === selected.value) ||
    (tab.value === '版本与文件' && visible.value.find((e) => e.have)) ||
    visible.value.find((e) => e.task) ||
    visible.value.find((e) => e.missing) ||
    visible.value[0],
)
const episode = computed(() => picked.value?.number || 0)
const episodeFile = computed(() => {
  const versions = stock.value?.episodes?.[episode.value]
  return versions?.[editionIndex(versions, selectedFile.value)]
})
const episodeLink = computed(() => playLink({ ...film.value, media_server_url: episodeFile.value?.url }))
const episodeSummary = computed(() => {
  const file = episodeFile.value
  if (!file) return ''
  const tracks = file.subtitles
  return [tracks?.length ? tracks.length + ' 条字幕' : ''].filter(Boolean).join(' · ')
})
const gapToFind = computed(() => gaps.value.find((e) => !e.task))
const showingGaps = computed(() => onlyMissing.value && !props.half && !manage.value && tab.value === '季集')
const primary = computed(() => {
  if (tv && gaps.value.length) return 'missing'
  if (active.value && tabs.value.includes('任务记录')) return 'task'
  if (canPlay.value) return 'play'
  if (hasFiles.value) return 'files'
  return ''
})
const searches = useResourceSearch()
const targetFor = (ep?: number) => searchTarget(film.value, tv ? season.value : undefined, ep)
const searchFor = (ep?: number) => searches.state(targetFor(ep))
const searchError = computed(() => searchFor().error || searchFor(episode.value).error || searchFor(gapToFind.value?.number).error)
const searchNotice = ref('')
const inset = ref<HTMLElement>()
// Keep the visible part of the drawer filled when a shorter tab would clamp its scroll position.
watch([tab, split, () => props.half], () => {
  const pane = inset.value
  const drawer = pane?.closest('dialog.drawer')
  if (!pane || !drawer) return
  const scrolled = !split.value && !props.half && drawer.scrollTop > 0
  pane.style.minHeight = scrolled
    ? `calc(100dvh - ${Math.max(0, pane.getBoundingClientRect().top - drawer.getBoundingClientRect().top)}px)`
    : ''
})
watch([tab, manage, editingRules, split, searchError], () => {
  if (inset.value) inset.value.scrollTop = 0
}, { flush: 'post' })
async function find(ep?: number) {
  if (!canSearch) return
  const target = targetFor(ep)
  searchNotice.value = ''
  const keyboard = document.activeElement?.matches('button:focus-visible')
  const id = await searches.find(target)
  if (id && !keyboard && target.season === targetFor(ep).season)
    searchNotice.value = '搜索已提交，' + (tv && ep ? '可查看本集结果' : '可在影片操作中查看结果')
}
function open(next: FilmTab) {
  if (!tabs.value.includes(next)) return
  manage.value = false
  tab.value = next
  if (props.half) emit('expand', true)
}
function missing() {
  onlyMissing.value = !showingGaps.value
  open('季集')
}
function follow() {
  editingRules.value = false
  manage.value = !manage.value
  if (props.half) emit('expand', true)
}
function openSubscription(number: number) {
  if (tv && number) season.value = number
  follow()
}
function back() {
  if (editingRules.value) { editingRules.value = false; return true }
  if (tab.value === '概览' && fullInfo.value && !manage.value) { fullInfo.value = false; return true }
  if (!manage.value) return false
  manage.value = false
  return true
}
function manageSubscription(){
  if(!canFollow)return
  manage.value=true
  editingRules.value=false
  if(props.half)emit('expand',true)
}
// Both the filmography and the related shelf originate from the overview.
function overviewPosition(works?: FilmographyPosition): OverviewPosition {
  return {
    season: season.value, episode: selected.value, selection: selectedFile.value, missing: onlyMissing.value,
    releases: releaseExpanded.value, versions: allVersions.value, details: fullInfo.value,
    credits: creditsExpanded.value, related: relatedSelection.value, works,
  }
}
function entry() {
  const number = (tab.value === '季集' || tab.value === '版本与文件') ? episode.value || selected.value : selected.value
  const film: Film = {
    ...props.seed,
    ...(tv && { season: season.value, episode: number ? 'S' + season.value + 'E' + number : undefined }),
    initialVersion: selectedFile.value,
    initialTab: tab.value,
  }
  return { film, tab: tab.value }
}
defineExpose({ back, manageSubscription, overviewPosition, entry })
function choose(value: number) {
  if (value !== episode.value) selectedFile.value = undefined
  selected.value = value
  if (!gaps.value.some((e) => e.number === value)) onlyMissing.value = false
}
watch(season, () => {
  editingRules.value = false
  selected.value = 0
  selectedFile.value = undefined
  onlyMissing.value = false
})
let touch: Touch | undefined
function startSwipe(e: TouchEvent) {
  if (props.mobile && e.touches.length === 1 && !(e.target as HTMLElement).closest('button,a'))
    touch = e.touches[0]
}
function finishSwipe(e: TouchEvent) {
  if (!touch) return
  const x = e.changedTouches[0].clientX - touch.clientX,
    y = e.changedTouches[0].clientY - touch.clientY
  touch = undefined
  if (Math.abs(y) < 56 || Math.abs(y) < Math.abs(x) * 1.5) return
  if (props.half && y < 0) emit('expand', true)
  else if (y > 0) props.half ? emit('close') : emit('expand', false)
}
</script>

<template>
  <div class="fd-layout" :class="{ 'fd-split': split }">
    <span role="status" class="fd-search-notice">{{ searchNotice }}</span>
    <div class="fd-corners">
      <button v-if="hasBack || backToSearch" class="fd-icon fd-left"
        :aria-label="hasBack ? '返回上一部' : '返回搜索'" @click="emit('previous')">
        <ArrowLeft />
      </button>
      <button
        class="fd-icon"
        :class="{ 'fd-left': mobile && !hasBack && !backToSearch }"
        :aria-label="expanded ? (mobile ? '收起至半屏' : '回到分栏') : '展开为整页'"
        @click="emit('expand', !expanded)"
      >
        <ChevronDown v-if="mobile && expanded" /><Minimize2 v-else-if="expanded" /><Maximize2 v-else />
      </button>
      <button class="fd-icon fd-exit close" aria-label="关闭影片详情" @click="emit('close')"><X /></button>
    </div>
    <section
      class="fd-hero"
      aria-label="影片"
      @touchstart.passive="startSwipe"
      @touchend.passive="finishSwipe"
      @touchcancel.passive="touch = undefined"
    >
      <div ref="cover" class="fd-cover" :style="shade?.style">
        <Art detail :item="seed" :library="metadata" :fallback="info.data.value"
          @shade="shade = $event"
          :checking="syncing && (seed.media_server === 'jellyfin' || !!metadata)" />
        <div class="fd-title">
          <div class="fd-kicker">
            <strong>{{ tv ? '剧集' : '电影' }}</strong>
            <span v-if="film.year">{{ film.year }}</span>
          </div>
          <FilmHeading :film="film" :logo="logo" :style="{ '--fd-logo-offset': logoOffset + 'px' }"
            @clipped="clippedTitle = $event" />
          <div class="fd-metadata">
            <em v-if="genres" :title="genres">{{ genres }}</em>
            <span v-if="runtime">{{ runtime }}</span>
          </div>
        </div>
        <div class="fd-actions">
          <button v-if="primary === 'missing'" class="fd-pill focused"
            :aria-label="showingGaps ? '全部 ' + numbers.length + ' 集' : '缺 ' + gaps.length + ' 集'" @click="missing">
            <ListFilter /><span>{{ showingGaps ? '全部 ' + numbers.length + ' 集' : '缺 ' + gaps.length + ' 集' }}</span>
          </button>
          <button v-else-if="primary === 'files'" class="fd-pill focused" @click="open(onFiles ? '概览' : '版本与文件')">
            <template v-if="onFiles"><ArrowLeft />回到概览</template>
            <template v-else><FolderOpen />查看文件</template>
          </button>
          <button
            v-else-if="primary === 'task' && active"
            class="fd-pill focused"
            :title="taskLabel(active)"
            :aria-label="onTasks ? '回到概览' : '查看下载进度'"
            @click="open(onTasks ? '概览' : '任务记录')"
          >
            <DownloadRing :task="active" /><span>{{
              [active.target, active.noprogress ? '' : Math.round(active.progress || 0) + '%']
                .filter(Boolean)
                .join(' · ') || '查看任务'
            }}</span>
          </button>
          <FilmActions
            :season="tv ? season : undefined"
            :season-search="tv && !half && !manage && (tab === '季集' || tab === '版本与文件')"
            :number="tv ? selected : undefined"
            :film="film"
            :can-search="canSearch"
            :can-follow="canFollow"
            :subscribed="!!currentSub"
            :subscription-error="!!followError"
            :busy="!!searchFor().busy"
            :search-id="searchFor().id"
            @find="find()"
            @subscribe="follow"
          >
            <a v-if="canPlay" class="fd-play" :href="canPlay" target="_blank" rel="noopener noreferrer"
              :title="'在 ' + server + ' 中打开'" :aria-label="'在 ' + server + ' 中打开'">
              <ProviderMark v-if="film.media_server === 'jellyfin' || film.media_server === 'emby'" :name="server" />
              <Play v-else aria-hidden="true" />
              {{ server }}
            </a>
          </FilmActions>
        </div>
      </div>
      <FilmReleaseTimeline v-if="split && timeline" v-show="!manage && tab === '概览'"
        v-model="releaseExpanded" class="fd-release" v-bind="timeline" />
      <section v-if="split && ratings.length" class="fd-ratings">
        <h3>影片评分</h3>
        <FilmRatings :ratings="ratings" show-all />
      </section>
    </section>
    <div ref="inset" class="fd-inset">
      <div v-if="!half && !manage && tabs.length > 1" class="fd-tabs" role="group" aria-label="详情栏目">
        <button v-for="t of tabs" :key="t" :aria-pressed="tab === t" @click="open(t)">
          {{ t }}<i v-if="t === '任务记录' && tasks.length"></i>
        </button>
      </div>
      <div v-else-if="manage" class="fd-spread fd-management-head">
        <button class="fd-link" @click="back"><ArrowLeft />{{ editingRules ? '返回订阅' : '返回详情' }}</button>
        <label v-if="tv && !canEdit && !editingRules" class="fd-select"
          >第 {{ season }} 季<ChevronDown /><select aria-label="选择订阅季" v-model.number="season">
            <option v-for="n in seasons" :key="n" :value="n">第 {{ n }} 季</option>
          </select></label
        >
      </div>
      <p v-if="searchError || controlError" role="alert" class="fd-warning">
        {{ searchError || controlError }}
      </p>
      <FilmReleaseTimeline v-if="!split && !half && timeline" v-show="!manage && tab === '概览'"
        v-model="releaseExpanded" v-bind="timeline" />
      <p v-else-if="!schedule && seed.calendarNote && !manage && (half || tab === '概览' || tab === '季集')
        && (!tv || (season === seed.season && selected === seed.spec_episode))" class="fd-story">
        {{ seed.calendarNote }}
      </p>
      <div v-else-if="!tv && !schedule && !manage && (half || tab === '概览') && (loadingDates || releaseError)" class="fd-story">
        <LoadingStatus v-if="loadingDates" label="正在查询发行日程" />
        <button v-else class="fd-link" @click="retryReleases()">发行日程暂不可用，重试</button>
      </div>
      <template v-if="half && !manage">
        <button v-if="hasFiles" class="fd-row" @click="open('版本与文件')">
          <CircleCheck class="fd-green" />
          <span>
            <FilmListFormats v-if="editions[0]?.formats" :formats="editions[0].formats" />
            <strong v-else>{{
              tv && stock?.complete && total
                ? 'S' + season + ' · ' + owned.length + '/' + total + ' 集'
                : version || '已入库'
            }}</strong>
            <small v-if="film.local">{{ server }}</small></span
          ><FolderOpen />
        </button>
        <div v-if="active" class="fd-row">
          <DownloadRing :task="active" /><span>{{ taskLabel(active) }}</span>
          <button
            v-if="!active.nomenu"
            class="fd-icon"
            :disabled="!!failure || submitted.has(active.id)"
            :aria-label="active.state === 'Stoped' ? '继续下载' : '暂停下载'"
            @click="control(active)"
          >
            <Play v-if="active.state === 'Stoped'" /><Pause v-else />
          </button>
          <button class="fd-icon" aria-label="任务记录" @click="open('任务记录')"><ChevronRight /></button>
        </div>
        <button v-if="currentSub" class="fd-row" @click="follow">
          <BellRing class="fd-saved" /><span>{{ tv ? '已订阅第 ' + season + ' 季' : '已订阅' }}</span
          ><ChevronRight />
        </button>
        <button v-else-if="tv" class="fd-row" @click="open('季集')">
          <ListFilter /><span>第 {{ season }} 季 {{ total ? '· ' + total + ' 集' : '' }}</span
          ><ChevronRight />
        </button>
        <FilmReleaseTimeline v-if="timeline" v-model="releaseExpanded" v-bind="timeline" />
        <div class="fd-spread">
          <FilmRatings :ratings="ratings" compact /><button
            class="fd-link"
            @click="emit('expand', true)"
          >
            完整详情<ChevronRight />
          </button>
        </div>
      </template>
      <template v-else-if="manage">
        <FilmSubscriptionEditor v-if="canEdit" :key="id + ':' + season" :kind="tv ? 'TV' : 'MOV'"
          :mid="id" :season="tv ? season : 0" @saved="manage = false" />
        <p v-else-if="followError" role="alert">
          无法读取订阅 <button class="fd-link" @click="subs.refetch()">重试</button>
        </p>
        <p v-else-if="!followData"><LoadingStatus label="正在核对订阅" /></p>
        <FilmRules v-else-if="editingRules && currentSub" :key="currentSub.id" :kind="tv ? 'TV' : 'MOV'"
          :mid="followData.mid || id" :season="tv ? season : 0" :rid="currentSub.id"
          @close="editingRules = false" />
        <p v-else-if="!numeric && !followData.mid" class="fd-muted">未找到可核对的关联编号，订阅状态未知。</p>
        <template v-else>
          <dl class="fd-data">
            <dt>订阅</dt>
            <dd>{{ currentSub ? '已订阅' : '未订阅' }}</dd>
            <dt>画质</dt>
            <dd>{{ currentSub?.resolution || '默认规则' }}</dd>
            <template v-if="currentSub"
              ><dt>洗版</dt>
              <dd>{{ currentSub.upgrade ? '开启' : '关闭' }}</dd></template
            >
          </dl>
          <div class="fd-spread">
            <button v-if="currentSub" class="fd-link" @click="editingRules = true">订阅管理 <ChevronRight /></button>
            <span v-else-if="!numeric" class="fd-muted">仅查看关联订阅 · TMDB {{ followData.mid }}</span>
          </div>
        </template>
      </template>
      <template v-else>
        <template v-if="tab === '概览'">
          <FilmRatings v-if="!split" :ratings="ratings" />
          <section v-if="editions.length" class="fd-editions">
            <div class="fd-section-head">
              <h3 class="fd-heading">馆藏版本</h3>
              <button v-if="editionRows.length > 1" class="inline-toggle" :aria-expanded="allVersions"
                @click="allVersions = !allVersions">
                {{ allVersions ? '收起' : '全部 ' + editions.length + ' 个版本' }}<ChevronDown />
              </button>
            </div>
            <InlineReveal v-for="(row, i) in editionRows" :key="i" :open="!i || allVersions">
              <button v-for="edition in row" :key="edition.selection.index" class="fd-edition"
                @click="selectedFile = edition.selection; open('版本与文件')">
                <span><ProviderMark :name="server" />{{ server }}</span>
                <span v-if="edition.formats" class="fd-marks">
                  <FilmListFormats :formats="edition.formats" detail />
                </span>
                <small v-if="edition.notes">{{ edition.notes }}</small>
                <ChevronRight />
              </button>
            </InlineReveal>
          </section>
          <DiscoveryActions v-if="allowed('探索') && film.media_server === 'emby'" :film="film" />
          <div v-if="film.overview || valid || metadata" class="fd-section-head">
            <h3 class="fd-heading">简介</h3>
            <button v-if="valid || metadata" class="inline-toggle" :aria-expanded="fullInfo" @click="fullInfo = !fullInfo">
              {{ fullInfo ? '收起资料' : '完整资料' }} <ChevronDown />
            </button>
          </div>
          <p v-if="film.overview" class="fd-story">{{ film.overview }}</p>
          <p v-else class="fd-muted">
            <LoadingStatus v-if="reading || (syncing && !stock)" label="正在读取简介" />
            <template v-else>暂无简介</template>
          </p>
          <InlineReveal :open="fullInfo">
            <dl class="fd-data" aria-label="作品资料">
              <dt>来源</dt>
              <dd>
                <template v-if="metadata">Jellyfin{{ valid ? ' · ' : '' }}</template>
                <template v-if="valid">{{ numeric ? 'TMDB' : '豆瓣' }} · {{ numeric ? id : id.slice(3) }}</template>
              </dd>
              <template v-for="score in scores.facts" :key="score.name">
                <dt>{{ score.label }}</dt>
                <dd><a v-if="score.href" :href="score.href" target="_blank" rel="noopener noreferrer">{{ score.display }}</a>
                  <template v-else>{{ score.display }}</template></dd>
              </template>
              <template v-for="[label, value] of [
                ['片名',clippedTitle && title(film) !== film.original_title ? title(film) : ''],
                ['原名',film.original_title], ['首映',tv ? catalog?.premiere || film.year : ''],
                ['制片地区',catalog?.countries?.join('、')], ['语言',catalog?.languages?.join('、')],
                ['类型',film.genres?.join('、')], [tv?'主创':'导演',catalog?.directors?.join('、')],
                ['演员',catalog?.cast?.join('、')], ['片长',film.runtime_minutes ? film.runtime_minutes+' 分钟' : '']
              ]" :key="String(label)">
                <template v-if="value"><dt>{{ label }}</dt><dd>{{ value }}</dd></template>
              </template>
            </dl>
          </InlineReveal>
          <DiscoveryCredits
            v-if="catalog?.directors?.length || catalog?.cast?.length || catalog?.people?.length"
            v-model:expanded="creditsExpanded"
            :restore="returningToWorks"
            @vue:mounted="returningToWorks = undefined"
            :catalog="catalog"
            :tv="tv"
            @related="(film, works) => emit('related', film, works)"
          />
          <div v-if="catalog?.related?.length" class="fd-recs">
            <div class="fd-recs-head">
              <h3 class="fd-heading">相似作品</h3>
              <FilmLayout v-model="relatedList" show-both />
            </div>
            <FilmCollection v-model:selected="relatedSelection" :items="catalog.related"
              :list="relatedList" year-only @details="emit('related', $event)" />
          </div>
          <p v-if="metadataError" class="fd-muted" role="status">
            {{ metadataError.message }}
            <button class="fd-link" @click="info.refetch()"><RefreshCw />重试</button>
          </p>
          <div v-if="dismissible" class="fd-bottom">
            <button :disabled="pending" @click="emit('dismiss')">
              <ThumbsDown />不感兴趣
            </button>
          </div>
          <p v-if="message" role="alert">{{ message }}</p>
        </template>
        <FilmTasks
          v-else-if="tab === '任务记录'"
          :activity="activity"
          :subscriptions="subscriptions"
          :tv="tv"
          :origin-task-id="seed.originTaskId"
          :tasks="tasks"
          :busy="checkingTasks"
          :submitted="submitted"
          :offline="canReadQueue && !!failure"
          @manage="openSubscription"
          @control="control"
          @close="emit('close')"
        />
        <template v-else>
          <p v-if="syncing && !stock" class="fd-muted"><LoadingStatus label="正在核对馆藏" /></p>
          <p v-else-if="incompleteLibrary" class="fd-muted" role="status">
            馆藏信息不完整 <button class="fd-link" @click="library.refetch()"><RefreshCw />重试</button>
          </p>
          <p v-if="removedMessage" class="fd-muted" role="status">{{ removedMessage }}</p>
          <FilmFiles
            v-if="tab === '版本与文件' && hasFiles"
            :film="film"
            :stock="stock"
            v-model:selection="selectedFile"
            :season="season"
            :episode="episode"
            :episodes="numbers"
            :task="picked?.task"
            :busy="!!searchFor(episode).busy"
            :search-id="searchFor(episode).id"
            :can-search="canSearch"
            @removed="removed"
            @select="choose"
            @find="find(episode)"
            @tasks="open('任务记录')"
          />
          <template v-else-if="tab === '季集'">
            <div class="fd-spread">
              <label class="fd-select"
                >第 {{ season }} 季 <ChevronDown /><select v-model.number="season" aria-label="选择季">
                  <option v-for="n of seasons" :key="n" :value="n">第 {{ n }} 季</option>
                </select></label
              >
              <small v-if="stock?.complete && total">{{ owned.length }} / {{ total }} 集</small>
              <small v-else-if="total">共 {{ total }} 集</small>
              <button
                v-if="gaps.length"
                class="fd-text"
                :aria-pressed="onlyMissing"
                @click="onlyMissing = !onlyMissing"
              >
                <ListFilter />只看缺集
              </button>
            </div>
            <div v-if="visible.length" class="fd-episodes">
              <button
                v-for="e of visible"
                :key="e.number"
                :aria-pressed="episode === e.number"
                @click="selected = e.number"
                :aria-label="
                  '第 ' +
                  e.number +
                  ' 集，' +
                  (e.task ? taskLabel(e.task) : e.have ? '已入库' : e.missing ? '缺集' : '待核对')
                "
              >
                {{ String(e.number).padStart(2, '0') }}
                <DownloadRing v-if="e.task" :task="e.task" /><CircleCheck
                  v-else-if="e.have"
                  class="fd-green"
                />
                <Minus v-else-if="e.missing" /><CircleDashed v-else />
              </button>
            </div>
            <div v-if="picked" class="fd-row">
              <DownloadRing v-if="picked.task" :task="picked.task" />
              <CircleCheck v-else-if="picked.have" class="fd-green" />
              <CircleDashed v-else />
              <span
                ><strong>第 {{ episode }} 集</strong
                ><FilmListFormats v-if="picked.have && episodeFile && !picked.task" :formats="editionFormats(episodeFile)" />
                <small>{{
                  picked.task
                    ? taskLabel(picked.task)
                    : picked.have
                      ? episodeSummary || '已入库'
                      : picked.missing
                        ? '尚未入库'
                        : '馆藏待核对'
                }}</small></span
              >
              <button v-if="picked.have" class="fd-icon" aria-label="本集文件" @click="open('版本与文件')">
                <FolderOpen />
              </button>
              <a
                v-if="episodeLink"
                class="fd-icon"
                :aria-label="'在 ' + server + ' 打开本集'"
                :href="episodeLink"
                target="_blank"
                rel="noopener noreferrer"
                ><Play
              /></a>
              <button
                v-if="picked.task && !picked.task.nomenu"
                class="fd-icon"
                :disabled="!!failure || submitted.has(picked.task.id)"
                :aria-label="picked.task.state === 'Stoped' ? '继续下载' : '暂停下载'"
                @click="control(picked.task)"
              >
                <Play v-if="picked.task.state === 'Stoped'" /><Pause v-else />
              </button>
              <button v-if="picked.task" class="fd-icon" aria-label="查看本集任务" @click="open('任务记录')">
                <ChevronRight />
              </button>
              <FilmSearchAction
                v-else-if="canSearch && !picked.have"
                class="fd-link"
                :busy="!!searchFor(episode).busy"
                :search-id="searchFor(episode).id"
                result-label="本集结果"
                @find="find(episode)"
              >
                {{ searchFor(episode).busy ? '提交中…' : '查找本集' }}
              </FilmSearchAction>
            </div>
            <p v-else class="fd-muted">暂无可核对的集数</p>
            <div class="fd-bottom">
              <button v-if="canFollow" @click="follow">
                <BellRing v-if="currentSub" class="fd-saved" /><Bell v-else />{{
                  currentSub ? '已订阅' : '订阅本季'
                }}
              </button>
              <FilmSearchAction
                v-if="gapToFind && gapToFind.number !== episode && canSearch"
                :busy="!!searchFor(gapToFind.number).busy"
                :search-id="searchFor(gapToFind.number).id"
                :result-label="'第 ' + gapToFind.number + ' 集结果'"
                class="fd-link"
                @find="find(gapToFind.number)"
              >
                {{ searchFor(gapToFind.number).busy ? '提交中…' : '查找第 ' + gapToFind.number + ' 集' }} <ArrowUpRight />
              </FilmSearchAction>
            </div>
          </template>
        </template>
      </template>
    </div>
  </div>
</template>
