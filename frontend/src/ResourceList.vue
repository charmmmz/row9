<script setup lang="ts">
import BackdropImage from './BackdropImage.vue'
import ExpandableTitle from './ExpandableTitle.vue'
import FilmListFormats from './FilmListFormats.vue'
import { releaseFormats } from './library'
import LoadingStatus from './LoadingStatus.vue'
import InlineReveal from './InlineReveal.vue'
import { computed, ref, watch, onMounted, onUnmounted, reactive } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { updateSearchResult } from './resourceSearch'
import {
  ArrowLeft,
  ArrowRight,
  Check,
  ChevronDown,
  ChevronRight,
  Download,
  ListFilter,
  RefreshCw,
  Search,
  TvMinimal,
  X,
} from '@lucide/vue'
import { allowed, imageUrl, request } from './api'
import { facets, filterValues, filterKeys, filterLabels, type Filter } from './resourceFilters'
import Notice from './Notice.vue'
import {
  evaluate,
  unknown,
  sortCandidates,
  rank,
  type Preferences,
  type Candidate,
  type Resource,
  type Profile,
} from './resourceScore'
import { useComparisonLibrary, usePreferences } from './resourceData'
import ResourceComparison from './ResourceComparison.vue'
import ResourceReleaseName from './ResourceReleaseName.vue'
import ResourceGrade from './ResourceGrade.vue'
import SourceDetails from './SourceDetails.vue'
import ResourceModal from './ResourceModal.vue'
import ResourceProfile from './ResourceProfile.vue'
import ResourceScore from './ResourceScore.vue'
import DownloadConfirm from './DownloadConfirm.vue'

type Results = {
  running: boolean
  can_stop?: boolean
  stopped?: boolean
  by_name?: boolean
  indexer?: string
  failed?: boolean
  expired?: boolean
  keyword?: string
  title?: string
  year?: string
  backdrop?: string
  items: Resource[]
}
const route = useRoute()
const router = useRouter()
const cache = useQueryClient()
const returnToWork = !!window.history.state?.returnToWork && window.history.state.returnToWork===window.history.state.back
const returnToArchive = !!window.history.state?.fromArchive && window.history.state.fromArchive === window.history.state.back
const id = computed(() => String(route.params.id))
const { data, error, isFetching, refetch } = useQuery({
  queryKey: ['resources', id],
  queryFn: ({ signal, queryKey }) => request<Results>('searches/' + queryKey[1], signal),
  refetchInterval: (q) => (!q.state.error && q.state.data?.running ? 2000 : false),
  staleTime: 0,
})
watch(data, (result) => {
  if (result?.expired || result?.stopped || result?.failed) updateSearchResult(cache, id.value)
}, { immediate: true })
const { preferences, save, saving, message, ready, failed, retry } = usePreferences()
const device = computed(() => {
  const p = preferences.value.profile
  return p ? p.device + ' · ' + p.player : '播放设备'
})
const keyword = ref(''),
  sort = ref('rank'),
  filtering = ref(false)
const filterButton = ref<HTMLButtonElement>()
const resultsButton = ref<HTMLButtonElement>()
const criteria = reactive<Partial<Record<Filter, string>>>({})
const selectedFilters = computed(() => filterKeys.filter((k) => criteria[k]))
const filterCount = computed(() => selectedFilters.value.length + Number(!!keyword.value))
const operation = ref<'repeat' | 'release' | 'stop'>()
const resubmitting = computed(() => !!operation.value)
const repeatError = ref(''),
  term = ref('')
let preserveFor = '',
  disposed = false
let resultVersion = 0
watch(
  [id, () => data.value?.keyword],
  ([, value]) => {
    term.value = value || ''
  },
  { immediate: true },
)
const heading = computed(() => {
  const result = data.value
  return result?.running || !result?.title || (result.title === result.keyword && result.title.length > 45)
    ? '资源搜索'
    : result.title
})
async function repeat(byName = false) {
  if (resubmitting.value || data.value?.running) return
  const previous = id.value
  const version = resultVersion
  if (byName && !term.value.trim()) return
  const keyword = term.value.trim()
  operation.value = byName ? 'release' : 'repeat'
  repeatError.value = ''
  try {
    const result = await request<{ search_id: string }>(
      byName ? 'searches/release' : 'searches/' + previous + '/repeat',
      undefined,
      byName ? { keyword } : {},
    )
    if (!/^[A-Za-z0-9_-]{1,128}$/.test(result.search_id || '')) throw new Error('未能获取搜索任务')
    if (!byName) updateSearchResult(cache, previous, result.search_id)
    if (!disposed && version === resultVersion) {
      if (!byName || keyword === data.value?.keyword) preserveFor = result.search_id
      await router.replace({ path: '/resources/' + result.search_id, query: route.query })
    }
  } catch (e) {
    if (!disposed && version === resultVersion) repeatError.value = (e as Error).message
  } finally {
    if (version === resultVersion) operation.value = undefined
  }
}
async function stop() {
  if (resubmitting.value || !data.value?.can_stop) return
  const previous = id.value
  const version = resultVersion
  operation.value = 'stop'
  repeatError.value = ''
  try {
    await request('searches/' + previous + '/stop', undefined, {})
    updateSearchResult(cache, previous)
  } catch (e) {
    if (!disposed && version === resultVersion) repeatError.value = (e as Error).message
  } finally {
    if (!disposed && version === resultVersion) {
      await refetch()
      if (version === resultVersion) operation.value = undefined
    }
  }
}
const expanded = ref<number>()
const sourceItem = ref<Candidate>()
const limit = ref(30)
const rows = computed(() => data.value?.items.map((r) => evaluate(r, preferences.value)) || [])
const lookup = computed(() => new Map(rows.value.map((c) => [c.id, c])))
const values = computed(() => rows.value.map(facets))
const options = computed(
  () =>
    Object.fromEntries(filterKeys.map((k) => [k, filterValues(values.value, k)])) as Record<Filter, string[]>,
)
// Repeated searches can keep a filter that is no longer present in the new results.
const visibleFilters = computed(() => filterKeys.flatMap(k => {
  const selected = criteria[k]
  const choices = options.value[k]
  if (!selected && !values.value.some(row => new Set(row[k]).size < choices.length)) return []
  return [{ k, choices: selected && !choices.includes(selected) ? [selected, ...choices] : choices }]
}))
const matches = computed(() => {
  const words = keyword.value.toLowerCase().trim().split(/\s+/).filter(Boolean)
  const result = rows.value.filter((c, index) => {
    if (!selectedFilters.value.every((k) => values.value[index][k].includes(criteria[k]!))) return false
    if (!words.length) return true
    const r = c.row
    const text = [
      r.torrent_name,
      r.spec_title,
      r.media,
      r.episode,
      c.group,
      c.primary,
      ...Object.values(c.specs),
    ]
      .join(' ')
      .toLowerCase()
    return words.every((word) => text.includes(word))
  })
  return sortCandidates(result, sort.value)
})
const best = computed(() => {
  const first = rows.value.reduce<Candidate | undefined>(
    (best, item) => (!best || rank(item, best) < 0 ? item : best),
    undefined,
  )
  if (first && first.row.preference?.tier !== 0 && !first.missing && first.seeds) return first.id
})
function clearFilters(event?: MouseEvent) {
  keyword.value = ''
  for (const key of filterKeys) delete criteria[key]
  if (event) (filtering.value ? resultsButton : filterButton).value?.focus({ preventScroll: true })
}
function metadata(c: Candidate) {
  return [c.specs.codec, c.specs.subs].filter((v) => v !== unknown).join(' · ')
}

const ids = ref<number[]>([])
const activeId = ref<number>()
const scoreId = ref<number>()
const pendingId = ref<number>()
const profile = ref(false)
const replacing = ref(false)
const picks = computed(() => ids.value.map((n) => lookup.value.get(n)).filter((v): v is Candidate => !!v))
const active = computed(() => picks.value.find((c) => c.id === activeId.value) || picks.value[0])
const pending = computed(() => lookup.value.get(pendingId.value!))
const scored = computed(() => lookup.value.get(scoreId.value!))
const other = computed(() =>
  picks.value.length === 2 && ids.value.includes(scoreId.value!)
    ? picks.value.find((c) => c.id !== scoreId.value)
    : undefined,
)
const confirming = computed(() =>
  allowed('下载管理') && route.query.view === 'download'
    ? lookup.value.get(Number(route.query.pick))
    : undefined,
)
const fromComparison = computed(() => route.query.origin === 'compare' && !!active.value)
const comparing = computed(
  () => (route.query.view === 'compare' || (!!confirming.value && fromComparison.value)) && !!active.value,
)
function confirmDownload(c: Candidate) {
  router.push({
    path: route.path,
    query: {
      ...route.query,
      view: 'download',
      pick: String(c.id),
      origin: comparing.value ? 'compare' : 'list',
    },
  })
}
const {
  shelf,
  index,
  retry: retryLibrary,
} = useComparisonLibrary(
  computed(() => confirming.value || scored.value || (comparing.value ? active.value : undefined)),
)
const canReplace = (c: Candidate) => !ids.value.includes(c.id) && c.target === active.value?.target
const canChange = computed(() => comparing.value && rows.value.some(canReplace))
const alternatives = computed(() => rows.value.filter(canReplace).sort(rank))
watch(canChange, available => {
  if (!available) replacing.value = false
})
function toggle(c: Candidate) {
  if (ids.value.includes(c.id)) {
    ids.value = ids.value.filter((n) => n !== c.id)
    if (activeId.value === c.id) activeId.value = ids.value[0]
  } else if (picks.value.length === 2 || (active.value && c.target !== active.value.target)) {
    pendingId.value = c.id
  } else {
    ids.value.push(c.id)
    activeId.value ??= c.id
  }
}
function startOver(c: Candidate) {
  ids.value = [c.id]
  activeId.value = c.id
  closeSwap()
}
function replace(old: number, c: Candidate) {
  ids.value = ids.value.map((n) => (n === old ? c.id : n))
  if (activeId.value === old) activeId.value = c.id
  closeSwap()
}
function closeSwap() {
  pendingId.value = undefined
  replacing.value = false
}
function compare() {
  if (!active.value) return
  router.push({ path: route.path, query: { ...route.query, view: 'compare' } })
}
function back() {
  closeSwap()
  router.back()
}
function keydown(e: KeyboardEvent) {
  if (
    e.key === 'Escape' &&
    (comparing.value || confirming.value) &&
    !e.defaultPrevented &&
    !document.querySelector('dialog[open]')
  )
    back()
}
onMounted(() => {
  // A fresh tab has no selection. Do not put it into comparison mode on
  // the first checkbox click or let Back navigate to an unrelated page.
  if (route.query.view === 'compare' || route.query.view === 'download')
    router.replace({ query: { ...route.query, view: undefined, pick: undefined, origin: undefined } })
  document.addEventListener('keydown', keydown)
})
onUnmounted(() => {
  disposed = true
  document.removeEventListener('keydown', keydown)
})
watch(id, () => {
  resultVersion++
  operation.value = undefined
  sourceItem.value = undefined
  if (id.value !== preserveFor) {
    clearFilters()
    sort.value = 'rank'
  }
  preserveFor = ''
  closeSwap()
  ids.value = []
  scoreId.value = activeId.value = undefined
  profile.value = false
  filtering.value = false
  repeatError.value = ''
})
watch([id, keyword, criteria, sort], () => {
  expanded.value = undefined
  limit.value = 30
})
watch(
  () => route.query.view,
  () => {
    scoreId.value = undefined
    profile.value = false
    closeSwap()
  },
)
function showScore(n: number) {
  message.value = ''
  scoreId.value = n
}
function showProfile() {
  message.value = ''
  profile.value = true
}
async function saveProfile(value: Profile) {
  if (await save({ profile: value })) profile.value = false
}
function weight(n: Preferences['weight']) {
  save({ weight: n })
}
</script>
<template>
  <section class="rc" data-resource-list>
    <DownloadConfirm
      v-if="confirming"
      :key="confirming.id"
      :search="id"
      :item="confirming"
      :shelf="shelf"
      :backdrop="data?.backdrop"
      :title="data?.title"
      :year="data?.year"
      :from-comparison="fromComparison"
      @back="back"
    />
    <div v-show="!confirming">
      <div class="headline" :class="{ comparing }">
        <BackdropImage
          v-if="imageUrl(data?.backdrop)"
          :key="data?.backdrop"
          :src="imageUrl(data?.backdrop)"
          @error="($event.target as HTMLImageElement).hidden = true"
        />
        <div>
          <button v-if="!comparing&&returnToWork" class="link" @click="router.back()"><ArrowLeft/>返回原作品</button>
          <button v-else-if="!comparing && returnToArchive" class="link" @click="router.back()"><ArrowLeft />搜索历史</button>
          <RouterLink v-else-if="!comparing" :to="{ path: '/resources', query: route.query }"
            ><ArrowLeft />搜索历史</RouterLink
          >
          <span v-else class="step">版本比较</span>
          <h1>
            <ExpandableTitle :text="heading"><small v-if="data?.year"> {{ data.year }}</small></ExpandableTitle>
          </h1>
          <div
            class="summary"
            v-if="comparing && active"
            :class="{ count: !(active.row.media || active.row.episode) }"
          >
            {{
              [active.row.media, active.row.episode].filter(Boolean).join(' ') ||
              '已选 ' + picks.length + ' 个候选'
            }}
          </div>
          <div class="summary" role="status" v-else-if="rows.length">
            {{ data?.indexer ? data.indexer + ' · ' : '' }}{{ options.site.length }} 个站点 ·
            {{ rows.length }} 条资源
            <button v-if="!data?.by_name" class="link" :disabled="resubmitting" @click="repeat()">
              <RefreshCw />{{ operation === 'repeat' ? '提交中…' : '重新搜索' }}
            </button>
            <RouterLink v-if="returnToWork" to="/resources">搜索历史 <ArrowRight /></RouterLink>
          </div>
        </div>
        <button
          v-if="rows.length"
          class="device"
          :disabled="!ready"
          @click="showProfile"
          aria-label="播放设备与播放器"
        >
          <TvMinimal />{{ device }}<ChevronDown />
        </button>
      </div>
      <p v-if="failed && rows.length" class="error" role="alert">未能读取偏好设置 <button @click="retry()">重试</button></p>
      <p v-if="repeatError" class="error" role="alert">{{ repeatError }}</p>
      <ResourceComparison
        v-if="comparing && active"
        :active="active"
        :items="picks"
        :can-change="canChange"
        :best="best"
        @next="confirmDownload(active)"
        :shelf="shelf"
        v-model:version="index"
        @back="back"
        @change="replacing = true"
        @score="showScore"
        @pick="activeId = $event"
        @retry="retryLibrary()"
      />
      <div v-show="!comparing">
        <form
          class="find-release new-release"
          v-if="data && !data.running"
          @submit.prevent="repeat(true)"
        >
          <Search /><input
            type="search"
            maxlength="250"
            aria-label="按发布名查找"
            placeholder="片名或发布名"
            v-model="term"
          />
          <button type="submit" class="link" :disabled="!term.trim() || resubmitting">
            {{ operation === 'release' ? '提交中…' : data.by_name && term.trim() === data.keyword ? '重新搜索' : '按发布名搜索' }}
          </button>
        </form>
        <div class="controls" v-show="rows.length">
          <div class="filters">
            <select v-model="sort" aria-label="排序方式">
              <option value="rank">推荐优先</option>
              <option value="seeds">做种最多</option>
              <option value="small">体积最小</option>
              <option value="large">体积最大</option>
              <option value="original">原始顺序</option>
            </select>
            <button ref="filterButton" type="button" class="link" aria-haspopup="dialog" @click="filtering = true">
              <ListFilter />筛选{{ filterCount ? ' · ' + filterCount : '' }}
            </button>
          </div>
          <resource-titles />
        </div>
        <div v-if="filterCount" class="active-filters">
          <button v-if="keyword" :aria-label="'清除关键词 · ' + keyword" @click="keyword = ''; filterButton?.focus({ preventScroll: true })">
            关键词 · {{ keyword }}<X />
          </button>
          <button v-for="k of selectedFilters" :key="k" :aria-label="'清除' + filterLabels[k] + ' · ' + criteria[k]"
            @click="delete criteria[k]; filterButton?.focus({ preventScroll: true })">
            {{ filterLabels[k] }} · {{ criteria[k] }}<X />
          </button>
          <button v-if="filterCount > 1" class="link" @click="clearFilters">清除筛选</button>
        </div>
        <ResourceModal v-if="filtering" title="筛选资源" @close="filtering = false">
          <label class="find-release local-filter"
            ><Search /><input
              type="search"
              v-model="keyword"
              aria-label="在结果中搜索"
              placeholder="筛选发布名、制作组…"
          /></label>
          <div v-if="visibleFilters.length" class="filter-grid">
            <label v-for="{ k, choices } in visibleFilters" :key="k"
              >{{ filterLabels[k] }}
              <select :aria-label="filterLabels[k]" v-model="criteria[k]">
                <option :value="undefined">全部</option>
                <option v-for="s in choices" :key="s" :value="s">{{ s }}</option>
              </select>
            </label>
          </div>
          <div class="filter-actions">
            <button v-if="filterCount" class="link" @click="clearFilters">清除筛选</button>
            <button ref="resultsButton" class="primary" @click="filtering = false">查看 {{ matches.length }} 个结果</button>
          </div>
        </ResourceModal>
        <p v-if="data?.running && !error" class="notice">
          <LoadingStatus :label="operation === 'stop' ? '正在停止搜索' : '正在检索站点'" />
          <span class="waiting-title">{{ data.title }}</span>
          <RouterLink v-if="returnToWork" class="link" :to="{ path: '/resources', query: route.query }">搜索历史</RouterLink>
          <button v-if="data.can_stop" type="button" class="link" :disabled="resubmitting" @click="stop">
            停止搜索
          </button>
        </p>
        <div v-else-if="data && !error && !rows.length" class="notice" role="status">
          <span>{{
            data.stopped
              ? '搜索已停止，后续结果不会保存'
              : data.failed
                ? '搜索未完成'
                : data.expired
                  ? '搜索记录已过期或已删除'
                  : '没有匹配的资源'
          }}</span>
          <button
            class="link"
            v-if="!data.by_name && !data.expired && !data.failed && !data.stopped"
            :disabled="resubmitting"
            @click="repeat()"
          >
            <RefreshCw />{{ operation === 'repeat' ? '提交中…' : '重新搜索' }}
          </button>
        </div>
        <Notice
          loading-label="正在读取搜索结果"
          v-else-if="!rows.length"
          :busy="isFetching"
          :error="error"
          empty="暂无搜索结果"
          @retry="refetch()"
        />
        <div v-else-if="!matches.length && !error" class="notice" role="status">
          没有符合条件的资源
        </div>
        <template v-else-if="matches.length">
          <div class="results headings">
            <span />
            <span>
              <span data-title="release">完整发布名</span><span data-title="specs">资源规格</span>
              <template v-if="matches.length !== rows.length"> · {{ matches.length }} 条</template>
            </span>
            <span>站点</span><span class="num">大小</span><span class="num">做种</span
            ><span class="num">推荐分</span>
          </div>
          <article
            v-for="c in matches.slice(0, limit)"
            :key="c.id"
            class="results"
            :class="{ marked: ids.includes(c.id) }"
          >
            <button
              class="add"
              :aria-pressed="ids.includes(c.id)"
              :aria-label="(ids.includes(c.id) ? '移除 ' : '加入对比 ') + c.title"
              @click="toggle(c)"
            >
              <i class="rc-radio"><Check v-if="ids.includes(c.id)" /></i>
            </button>
            <button
              class="identity inline-toggle"
              :aria-expanded="expanded === c.id"
              @click="expanded = expanded === c.id ? undefined : c.id"
            >
              <span v-if="c.row.media || c.row.episode" class="episode"
                >{{ c.row.media }} {{ c.row.episode }}</span
              >
              <strong>
                <span data-title="release"><ResourceReleaseName :name="c.row.torrent_name" /></span>
                <span data-title="specs">{{ c.specs.source !== unknown ? c.specs.source : c.group || c.short }}</span>
              </strong>
              <FilmListFormats :formats="releaseFormats(c.specs)" />
              <span class="meta">
                <b v-if="c.row.downloadvalue != null && c.row.downloadvalue < 1">{{
                  c.row.downloadvalue === 0 ? '免费' : Math.round(c.row.downloadvalue * 100) + '%'
                }}</b>
                <span data-title="release">{{ metadata(c) }}</span>
                <span data-title="specs">{{
                  [c.specs.source !== unknown && c.group, c.specs.codec, c.specs.subs].filter((v) => v && v !== unknown).join(' · ')
                }}</span>
              </span>
              <span class="sub">
                <span>{{ c.specs.site }}</span><span>{{ c.specs.size }}</span><span>{{ c.specs.seeds }} 做种</span>
              </span>
              <InlineReveal inline :open="expanded === c.id">
                <span class="reveal">
                  <span data-title="release">{{
                    c.row.spec_title === c.row.torrent_name ? '暂无解析规格' : c.row.spec_title
                  }}</span>
                  <span data-title="specs"><ResourceReleaseName :name="c.row.torrent_name" /></span>
                </span>
              </InlineReveal>
            </button>
            <span class="wide">{{ c.specs.site }}</span
            ><span class="num wide">{{ c.specs.size }}</span
            ><span class="num wide">{{ c.specs.seeds }}</span>
            <ResourceGrade class="num" :item="c" :best="best" @click="showScore(c.id)" />
            <button
              v-if="allowed('下载管理') && c.row.available !== false"
              class="download"
              :class="{ open: expanded === c.id }"
              @click="confirmDownload(c)"
              :aria-label="'确认下载 ' + c.row.torrent_name"
              title="确认下载"
            >
              <Download /><span>确认下载</span>
            </button>
            <InlineReveal :open="expanded === c.id" class="source-actions">
              <button class="source-action link" @click="sourceItem = c">
                种子详情 <ChevronRight />
              </button>
            </InlineReveal>
          </article>
          <SourceDetails v-if="sourceItem" :key="sourceItem.id" :search="id" :item="sourceItem" @close="sourceItem = undefined" />
          <button v-if="matches.length > limit" class="more link" @click="limit += 30">
            显示更多 · 还有 {{ matches.length - limit }} 条 <ChevronDown />
          </button>
        </template>
        <div v-if="picks.length" class="rc-actions">
          <div class="picked" aria-live="polite">
            <small>已选 {{ picks.length }} / 2</small>
            <button v-for="c in picks" :key="c.id" :aria-label="'移除候选 ' + c.short" @click="toggle(c)">
              <span>{{ c.short }}</span
              ><X />
            </button>
          </div>
          <button class="rc-main" @click="compare">比较版本<ArrowRight /></button>
        </div>
      </div>
      <Notice v-if="rows.length && error" class="compact" loading-label="正在刷新搜索结果"
        :error="error" :busy="isFetching" @retry="refetch()" />
    </div>
    <ResourceScore
      v-if="scored"
      :item="scored"
      :shelf="shelf"
      :other="other"
      :busy="saving || !ready"
      :error="failed ? '偏好加载失败' : message"
      :weight="preferences.weight"
      :device="device"
      @close="scoreId = undefined"
      @profile="showProfile"
      @switch="showScore"
      @weight="weight"
      @retry="retryLibrary()"
    />
    <ResourceProfile
      v-if="profile"
      :profile="preferences.profile"
      :busy="saving || !ready"
      :error="message"
      @close="profile = false"
      @save="saveProfile"
    />
    <ResourceModal v-if="pending && active" title="替换哪个版本？" @close="closeSwap">
      <p>加入 {{ pending.title }} · {{ pending.specs.size }}</p>
      <template v-if="pending.target === active.target">
        <button v-for="c in picks" class="option" :key="c.id" @click="replace(c.id, pending)">
          <span
            >{{ c.sourceLabel }}<FilmListFormats :formats="releaseFormats(c.specs)" /><small>{{ c.specs.site }} · {{ c.specs.size }}</small></span
          ><ChevronRight />
        </button>
      </template>
      <template v-else>
        <p>仅可比较同一影片或相同季集范围的版本。</p>
        <button class="rc-main" @click="startOver(pending)">清空已选并加入</button>
      </template>
    </ResourceModal>
    <ResourceModal v-if="replacing && active" :title="'替换 ' + active.short" @close="closeSwap">
      <button
        v-for="c in alternatives.slice(0, 30)"
        :key="c.id"
        class="option"
        @click="replace(active.id, c)"
      >
        <span
          >{{ c.sourceLabel }}
          <FilmListFormats :formats="releaseFormats(c.specs)" />
          <small>{{ c.specs.site }} · {{ c.specs.size }}</small></span
        >
        <b>{{ c.grade }}</b
        ><ChevronRight />
      </button>
      <button class="more" @click="back">查看全部资源<ArrowRight /></button>
    </ResourceModal>
  </section>
</template>

<style src="./resourceControls.css"></style>
<style scoped>
.active-filters,
.filter-actions {
  display: flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
  margin: 12px 0;
}
.active-filters button:not(.link) {
  font-size: var(--text-meta);
  padding: 0 10px;
  min-height: 44px;
  color: var(--ink);
  font-weight: 550;
}
.active-filters button:first-child { padding-inline-start: 0 }
.active-filters svg.lucide {
  width: 14px;
  color: var(--quiet);
}
.active-filters button:hover svg { color: var(--signal) }
.filter-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 15px;
}
.filter-grid label {
  font-size: var(--text-meta);
  color: var(--quiet);
}
.filter-grid select {
  display: block;
  width: 100%;
  max-width: none;
  margin-top: 5px;
  min-height: 44px;
  font-size: var(--text-title);
}
.filter-actions {
  margin-top: 26px;
  justify-content: space-between;
}
.filter-actions .primary { margin-left: auto }
.filters .link {
  min-height: 44px;
  padding-inline: 4px;
  font-size: var(--text-secondary);
  white-space: nowrap;
}
.summary :is(button, a), .headline > div > :is(button, a) {
  font-size: var(--text-meta);
  min-height: 44px;
}
.waiting-title {
  max-width: 60%;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.controls ~ .notice {
  flex-wrap: wrap;
}
.rc .new-release,
.rc .local-filter {
  width: 100%;
  max-width: none;
  min-height: 48px;
  flex-wrap: nowrap;
  margin-bottom: 5px;
  padding: 0 16px;
}
.rc .local-filter {
  margin-bottom: 16px;
}
.rc .find-release input {
  font-size: max(1rem, 16px);
  min-width: 0;
}
.active-filters button {
  max-width: 100%;
  overflow-wrap: anywhere;
}
.new-release .link {
  color: var(--ink);
  font-weight: 600;
  font-size: var(--text-meta);
  white-space: nowrap;
  min-height: 44px;
}
.new-release .link:disabled {
  color: var(--quiet);
  font-weight: 400;
  opacity: 1;
}
.new-release .link:enabled:hover { color: var(--signal) }
.headline {
  position: relative;
  isolation: isolate;
  min-height: 132px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14px;
  color: var(--quiet);
  font-size: var(--text-meta);
  margin-bottom: 12px;
  overflow-wrap: anywhere;
}
.headline img {
  position: absolute;
  inset: 0 0 0 auto;
  width: 74%;
  height: 100%;
  z-index: -1;
  object-position: 50% 19%;
  mask-image:
    linear-gradient(to right, transparent, #0001 20%, #000 58%, transparent),
    linear-gradient(to bottom, transparent, #000 28%, #000 56%, transparent 94%);
  mask-composite: intersect;
}
.headline > div {
  min-width: 0;
  text-shadow: 0 0 2px var(--paper), 0 0 10px var(--paper);
}
.headline h1 {
  font: var(--page-heading);
  margin: 4px 0;
  color: var(--ink);
  overflow-wrap: anywhere;
}
.headline h1 small {
  font: 400 var(--text-secondary) system-ui;
  white-space: nowrap;
  margin-inline-start: 0.45em;
}
.summary,
.controls,
.find-release,
.filters,
.picked,
.meta,
.sub {
  display: flex;
  align-items: center;
  gap: 10px;
  flex-wrap: wrap;
}
.headline a:hover,
.option:hover,
.download:hover {
  color: var(--signal);
}
.add[aria-pressed='false']:hover .rc-radio { border-color: var(--ink) }
.error { color: var(--danger) }
.device {
  padding: 0 13px;
  min-height: 44px;
  color: var(--ink);
  border-radius: 10px;
  flex: none;
  max-width: 45%;
}
.headline:has(img) .device {
  background: color-mix(in srgb, var(--paper) 94%, transparent);
}
.device:enabled:hover,
.picked button:hover {
  color: var(--signal);
}
.controls {
  padding: 6px 0;
  justify-content: space-between;
  gap: 6px 10px;
}
.find-release,
select {
  border-radius: 10px;
  padding: 0 11px;
  min-height: 44px;
  color: var(--ink);
  background: var(--wash);
  font: inherit;
  font-size: var(--text-meta);
  min-width: 0;
  border: 0;
}
select {
  max-width: 160px;
  cursor: pointer;
}
.find-release {
  flex: 1 1 162px;
  max-width: 370px;
  color: var(--quiet);
  flex-wrap: nowrap;
}
.find-release input {
  flex: 1;
  color: var(--ink);
  outline: none;
}
.find-release input::placeholder {
  color: var(--quiet);
  opacity: 1;
}
.find-release:focus-within {
  outline: 2px solid var(--focus);
  outline-offset: 2px;
}
.filters {
  gap: 4px;
}
.filters select {
  font-size: var(--text-secondary);
  padding-inline: 0 4px;
  background: transparent;
}
resource-titles {
  max-width: 100%;
}
.source-actions {
  grid-column: 2 / -1;
}
.source-action {
  min-height: 44px;
  color: var(--ink);
  font-size: var(--text-meta);
}
.results {
  display: grid;
  grid-template-columns: 44px minmax(0, 1fr) 12% 88px 65px 76px 44px;
  gap: 10px;
  align-items: center;
  overflow-wrap: anywhere;
}
.headings {
  color: var(--quiet);
  min-height: 42px;
  font-size: var(--text-meta);
}
.num {
  justify-self: end;
  text-align: end;
}
.results .grade {
  justify-content: flex-end;
  padding-inline-end: 0;
  min-height: 44px;
}
article {
  border-top: 1px solid color-mix(in srgb, var(--line) 65%, transparent);
  transition: background-color var(--switch-motion);
}
article.marked {
  background: var(--selected);
}
.add,
.download {
  align-self: stretch;
  min-height: 44px;
}
.download {
  color: var(--quiet);
}
.download span,
.sub {
  display: none;
}
.identity {
  display: block;
  text-align: left;
  padding: 14px 0;
  line-height: 1.5;
}
.identity strong {
  display: block;
  font-size: var(--text-title);
  line-height: 1.4;
  font-weight: 600;
  margin-bottom: 3px;
}
.identity:hover strong {
  color: var(--signal);
}
.episode,
.reveal,
.meta,
.sub {
  color: var(--quiet);
  font-size: var(--text-meta);
}
.meta {
  margin-top: 3px;
  gap: 6px;
}
.meta b {
  color: var(--ink);
  font-weight: 600;
}
.episode,
.reveal {
  display: block;
}
.reveal {
  padding-top: 8px;
  color: var(--ink);
}
.more {
  margin: 18px auto;
  display: flex;
}
.picked {
  min-width: 0;
  flex-wrap: nowrap;
}
.picked small {
  flex: none;
}
.picked button {
  font-size: var(--text-meta);
  padding: 0 12px;
  min-height: 44px;
  min-width: 44px;
}
.picked button span {
  overflow: hidden;
  white-space: nowrap;
  text-overflow: ellipsis;
}
.picked button svg {
  width: 14px;
}
.option {
  display: flex;
  justify-content: space-between;
  width: 100%;
  border-top: 1px solid var(--line);
  padding: 14px 0;
  text-align: left;
  overflow-wrap: anywhere;
}
.option span {
  flex: 1;
}
.option small {
  display: block;
  margin-top: 3px;
}
dialog p {
  margin: 14px 0;
  overflow-wrap: anywhere;
}
@media (max-width: 1080px) {
  .results {
    grid-template-columns: 44px minmax(0, 1fr) 11% 78px 52px 62px 44px;
  }
}
@media (max-width: 800px) {
  .headline.comparing {
    min-height: 68px;
    margin-bottom: 0;
  }
  .comparing .count,
  .comparing .step {
    display: none;
  }
  .comparing h1 {
    font-size: 1.75rem;
    line-height: 1.2;
  }
  .headline {
    min-height: 114px;
    margin-bottom: 5px;
    flex-wrap: wrap;
  }
  .headline img {
    width: 80%;
    opacity: 0.46;
  }
  .device {
    font-size: var(--text-meta);
    padding: 0 10px;
    gap: 5px;
  }
  .controls {
    padding: 2px 0 8px;
  }
  .rc .new-release {
    padding-inline: 10px;
    gap: 6px;
  }
  .results {
    grid-template-columns: 44px minmax(0, 1fr) max(54px, 3.65rem);
    column-gap: 6px;
    row-gap: 0;
    padding-right: 4px;
  }
  .headings,
  .wide,
  .download {
    display: none;
  }
  .download.open {
    grid-column: 2/-1;
    display: flex;
    justify-self: start;
    font-size: var(--text-meta);
    color: var(--signal);
    margin-bottom: 6px;
  }
  .download span {
    display: inline;
  }
  .identity {
    padding-block: 13px;
  }
  .identity strong {
    font-size: var(--text-body);
  }
  .sub {
    display: flex;
    gap: 0 9px;
    margin-top: 2px;
  }
  .picked {
    gap: 5px;
  }
  .picked button {
    font-size: var(--text-meta);
    gap: 3px;
    padding: 0 8px;
  }
}
@media (max-width: 530px) {
  .headline {
    display: grid;
    grid-template-columns: auto minmax(0, 1fr);
    gap: 0 8px;
    min-height: 100px;
  }
  .headline > div { display: contents }
  .headline > div > :is(a, button) { justify-self: start }
  .headline h1, .headline .summary { grid-column: 1 / -1 }
  .comparing .step {
    display: inline-flex;
    min-height: 44px;
    align-items: center;
  }
  .headline.comparing h1 {
    margin: 2px 0 4px;
  }
  .device {
    grid-area: 1 / 2;
    justify-self: end;
    max-width: 100%;
  }
  .picked:has(button) small {
    display: none;
  }
}
@media (max-width: 365px) {
  .new-release > svg { display: none }
}
</style>
