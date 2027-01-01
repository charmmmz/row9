<script setup lang="ts">
import BackdropImage from './BackdropImage.vue'
import FilmListFormats from './FilmListFormats.vue'
import { releaseFormats } from './library'
import LoadingStatus from './LoadingStatus.vue'
import InlineReveal from './InlineReveal.vue'
import { computed, ref, watch, onMounted, onUnmounted, reactive } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useQuery } from '@tanstack/vue-query'
import {
  ArrowLeft,
  ArrowRight,
  ArrowUpFromLine,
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
const returnToWork = !!window.history.state?.returnToWork && window.history.state.returnToWork===window.history.state.back
const id = computed(() => String(route.params.id))
const { data, error, isFetching, refetch } = useQuery({
  queryKey: ['resources', id],
  queryFn: ({ signal, queryKey }) => request<Results>('searches/' + queryKey[1], signal),
  refetchInterval: (q) => (!q.state.error && q.state.data?.running ? 2000 : false),
  staleTime: 0,
})
const { preferences, save, saving, message, ready, failed, retry } = usePreferences()
const device = computed(() => {
  const p = preferences.value.profile
  return p ? p.device + ' · ' + p.player : '播放设备'
})
const keyword = ref(''),
  sort = ref('rank'),
  filtering = ref(false)
const criteria = reactive<Partial<Record<Filter, string>>>({})
const selectedFilters = computed(() => filterKeys.filter((k) => criteria[k]))
const resubmitting = ref(false),
  repeatError = ref(''),
  term = ref('')
let preserveFor = '',
  disposed = false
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
  if (byName && !term.value.trim()) return
  resubmitting.value = true
  repeatError.value = ''
  try {
    const result = await request<{ search_id: string }>(
      byName ? 'searches/release' : 'searches/' + previous + '/repeat',
      undefined,
      byName ? { keyword: term.value.trim() } : {},
    )
    if (!disposed && id.value === previous) {
      if (!byName || term.value.trim() === data.value?.keyword) preserveFor = result.search_id
      await router.replace({ path: '/resources/' + result.search_id, query: route.query })
    }
  } catch (e) {
    repeatError.value = (e as Error).message
  } finally {
    resubmitting.value = false
  }
}
async function stop() {
  if (resubmitting.value || !data.value?.can_stop) return
  const previous = id.value
  resubmitting.value = true
  repeatError.value = ''
  try {
    await request('searches/' + previous + '/stop', undefined, {})
  } catch (e) {
    repeatError.value = (e as Error).message
  } finally {
    resubmitting.value = false
    if (!disposed && id.value === previous) await refetch()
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
function clearFilters() {
  keyword.value = ''
  for (const key of filterKeys) delete criteria[key]
}
function releaseParts(name: string) {
  return name.split(/(?<=\.)(?!\d(?:\.|-|$)|26[45](?:\.|-|$))/)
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
const alternatives = computed(() =>
  rows.value.filter((c) => !ids.value.includes(c.id) && c.target === active.value?.target).sort(rank),
)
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
          <RouterLink v-else-if="!comparing" :to="{ path: '/resources', query: route.query }"
            ><ArrowLeft />搜索历史</RouterLink
          >
          <span v-else class="step">版本比较</span>
          <h1>
            {{ heading }} <small>{{ data?.year }}</small>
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
              <RefreshCw />重搜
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
      <p v-if="failed" class="error" role="alert">未能读取偏好设置 <button @click="retry()">重试</button></p>
      <p v-if="repeatError" class="error" role="alert">{{ repeatError }}</p>
      <ResourceComparison
        v-if="comparing && active"
        :active="active"
        :items="picks"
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
          v-if="data && !error && !data.running"
          @submit.prevent="repeat(true)"
        >
          <Search /><input
            type="search"
            maxlength="250"
            aria-label="按发布名查找"
            placeholder="输入片名、季集或完整发布名"
            v-model="term"
          />
          <button type="submit" class="link" :disabled="!term.trim() || resubmitting">
            {{ data.by_name && term.trim() === data.keyword ? '重新搜索' : '按发布名搜索' }}
          </button>
        </form>
        <div class="controls" v-show="rows.length">
          <resource-titles />
          <div class="filters">
            <select v-model="sort" aria-label="排序方式">
              <option value="rank">推荐优先</option>
              <option value="seeds">做种最多</option>
              <option value="small">体积最小</option>
              <option value="large">体积最大</option>
              <option value="original">原始顺序</option>
            </select>
            <button type="button" class="link" @click="filtering = true">
              <ListFilter />筛选{{
                selectedFilters.length || keyword ? ' · ' + (selectedFilters.length + Number(!!keyword)) : ''
              }}
            </button>
          </div>
        </div>
        <div v-if="selectedFilters.length || keyword" class="active-filters">
          <button v-if="keyword" @click="keyword = ''">关键词 · {{ keyword }}<X /></button>
          <button v-for="k of selectedFilters" :key="k" @click="delete criteria[k]">
            {{ filterLabels[k] }} · {{ criteria[k] }}<X />
          </button>
          <button class="link" @click="clearFilters">清空筛选</button>
        </div>
        <ResourceModal v-if="filtering" title="筛选资源" @close="filtering = false">
          <label class="find-release local-filter"
            ><Search /><input
              type="search"
              v-model="keyword"
              aria-label="在结果中搜索"
              placeholder="筛选发布名、制作组…"
          /></label>
          <div class="filter-grid">
            <label v-for="k in filterKeys" :key="k"
              >{{ filterLabels[k] }}
              <select :aria-label="filterLabels[k]" v-model="criteria[k]" :disabled="!options[k].length">
                <option :value="undefined">{{ options[k].length ? '全部' : '不适用' }}</option>
                <option v-for="s in options[k]" :key="s">{{ s }}</option>
              </select>
            </label>
          </div>
          <div class="filter-actions">
            <button class="link" @click="clearFilters">清空条件</button>
            <button class="primary" @click="filtering = false">查看 {{ matches.length }} 个结果</button>
          </div>
        </ResourceModal>
        <p v-if="data?.running && !error" class="notice">
          <LoadingStatus label="正在检索站点" /> <span class="waiting-title">{{ data.title }}</span>
          <RouterLink class="link" :to="{ path: '/resources', query: route.query }">返回列表，后台继续</RouterLink>
          <button v-if="data.can_stop" type="button" class="link" :disabled="resubmitting" @click="stop">
            停止搜索
          </button>
        </p>
        <div v-else-if="!isFetching && !error && data && !rows.length" class="notice" role="status">
          <span>{{
            data.stopped
              ? '搜索已停止，后续结果不会保存'
              : data.failed
                ? '搜索未完成，请检查索引器或重新搜索'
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
            <RefreshCw />重新搜索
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
        <div v-else-if="!matches.length" class="notice" role="status">
          没有符合条件的资源<button class="link" @click="clearFilters">清除筛选</button>
        </div>
        <template v-else>
          <div class="results headings">
            <span />
            <span
              ><span data-title="release">完整发布名</span><span data-title="specs">资源规格</span> ·
              {{ matches.length }} 条</span
            >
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
                <span data-title="release"
                  ><template v-for="(part, i) in releaseParts(c.row.torrent_name)" :key="i"
                    ><wbr v-if="i" />{{ part }}</template
                  ></span
                >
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
              <span class="sub"
                >{{ c.specs.site }} · {{ c.specs.size }} <ArrowUpFromLine />{{ c.specs.seeds }} 做种</span
              >
              <InlineReveal inline :open="expanded === c.id">
                <span class="reveal">
                  <span data-title="release">{{
                    c.row.spec_title === c.row.torrent_name ? '暂无解析规格' : c.row.spec_title
                  }}</span>
                  <span data-title="specs">{{ c.row.torrent_name }}</span>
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
        <div v-if="rows.length" class="rc-actions">
          <div class="picked" aria-live="polite">
            <small>已选 {{ picks.length }} / 2</small>
            <button v-for="c in picks" :key="c.id" :aria-label="'移除候选 ' + c.short" @click="toggle(c)">
              <span>{{ c.short }}</span
              ><X />
            </button>
          </div>
          <button class="rc-main" :disabled="!picks.length" @click="compare">比较版本<ArrowRight /></button>
        </div>
      </div>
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
      <p v-if="!alternatives.length">没有其他匹配的候选</p>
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
  font-size: 13px;
  padding: 7px 13px;
  border-radius: 20px;
  background: var(--warm);
  color: var(--signal);
}
.active-filters svg.lucide {
  width: 14px;
}
.filter-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 15px;
}
.filter-grid label {
  font-size: 13px;
  color: var(--quiet);
}
.filter-grid select {
  display: block;
  width: 100%;
  max-width: none;
  margin-top: 5px;
  min-height: 44px;
  font-size: 16px;
}
.filter-actions {
  margin-top: 26px;
  justify-content: space-between;
}
.filters .link {
  min-height: 44px;
  padding-inline: 6px;
  white-space: nowrap;
}
.summary button {
  font-size: 13px;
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
  font-size: 16px;
  min-width: 0;
}
.active-filters button {
  max-width: 100%;
  overflow-wrap: anywhere;
}
.new-release .link {
  font-size: 13px;
  white-space: nowrap;
  min-height: 42px;
}
.headline {
  position: relative;
  isolation: isolate;
  min-height: 132px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14px;
  color: var(--quiet);
  font-size: 13px;
  margin-bottom: 12px;
}
.headline img {
  position: absolute;
  inset: 0 0 0 auto;
  width: 74%;
  height: 100%;
  z-index: -1;
  object-position: 50% 19%;
  mask-image:
    linear-gradient(to right, transparent, #000 48%, transparent),
    linear-gradient(to bottom, transparent, #000 15%, #000 60%, transparent);
  mask-composite: intersect;
}
.headline > div {
  min-width: 0;
  text-shadow: 0 0 12px var(--paper);
}
.headline h1 {
  font: 600 clamp(30px, 3.2vw, 48px) / 1.2 var(--serif);
  margin: 10px 0;
  color: var(--ink);
  overflow-wrap: anywhere;
}
.headline h1 small {
  font: 400 14px system-ui;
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
.add:hover,
.download:hover,
.error {
  color: var(--signal);
}
.device {
  padding: 0 13px;
  min-height: 40px;
  color: var(--ink);
  border: 1px solid var(--line);
  border-radius: 24px;
  background: var(--panel);
  flex: none;
}
.controls {
  padding: 10px 0 16px;
  border-bottom: 1px solid var(--line);
}
.find-release,
select {
  border-radius: 10px;
  padding: 0 11px;
  height: 38px;
  color: var(--ink);
  background: var(--wash);
  font: inherit;
  font-size: 13px;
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
.find-release:focus-within {
  outline: 2px solid var(--signal);
}
.filters {
  order: 1;
  flex: 1;
  flex-wrap: nowrap;
  gap: 7px;
}
resource-titles {
  order: 2;
  margin-left: auto;
}
.source-actions {
  grid-column: 2 / -1;
}
.source-action {
  padding: 4px 0 12px;
  color: var(--signal);
  font-size: 13px;
}
.results {
  display: grid;
  grid-template-columns: 38px minmax(0, 1fr) 12% 88px 65px 76px 40px;
  gap: 10px;
  align-items: center;
  overflow-wrap: anywhere;
}
.headings {
  color: var(--quiet);
  height: 42px;
  font-size: 13px;
}
.num {
  justify-self: end;
}
article {
  border-top: 1px solid var(--line);
  transition: background 0.16s;
}
article.marked {
  background: color-mix(in srgb, var(--warm) 65%, var(--paper));
}
.add,
.download {
  align-self: stretch;
  min-height: 42px;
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
  font-size: 15px;
}
.identity:hover strong {
  color: var(--signal);
}
.episode,
.reveal,
.meta,
.sub {
  color: var(--quiet);
  font-size: 13px;
}
.meta {
  margin-top: 3px;
  gap: 6px;
}
.meta b {
  color: var(--signal);
  font-size: 12px;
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
  font-size: 13px;
  padding: 0 12px;
  background: var(--wash);
  border-radius: 20px;
  min-height: 34px;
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
  .filters {
    order: 3;
    flex-basis: 100%;
  }
  .filters select {
    flex: 1;
    max-width: none;
  }
  .results {
    grid-template-columns: 34px minmax(0, 1fr) 11% 78px 52px 62px 36px;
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
    font-size: 26px;
  }
  .headline {
    min-height: 114px;
    margin-bottom: 5px;
    flex-wrap: wrap;
  }
  .headline img {
    width: 80%;
    opacity: 0.55;
  }
  .device {
    font-size: 12px;
    padding: 0 10px;
    gap: 5px;
  }
  .controls {
    gap: 9px;
    border: 0;
    padding: 4px 0 12px;
  }
  .find-release,
  select {
    height: 42px;
  }
  .find-release {
    flex: 1 1 120px;
    padding-inline: 8px;
    gap: 6px;
  }
  .filters {
    gap: 5px;
  }
  .filters select {
    font-size: 12px;
    padding-inline: 5px;
  }
  .results {
    grid-template-columns: 33px minmax(0, 1fr) 58px;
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
    font-size: 13px;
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
    font-size: 14px;
  }
  .meta,
  .sub {
    font-size: 12px;
    gap: 4px;
  }
  .sub {
    display: flex;
    margin-top: 4px;
  }
  .sub svg {
    width: 13px;
    height: 13px;
    margin-left: 4px;
  }
  .picked {
    gap: 5px;
  }
  .picked button {
    font-size: 12px;
    min-height: 38px;
    gap: 3px;
    padding: 0 8px;
  }
}
@media (max-width: 530px) {
  .headline > div {
    max-width: 100%;
  }
  .headline {
    display: block;
    min-height: 100px;
  }
  .headline > div > a {
    min-height: 38px;
  }
  .headline h1 {
    margin-top: 6px;
  }
  .comparing .step {
    display: inline-flex;
    min-height: 34px;
    align-items: center;
  }
  .headline.comparing h1 {
    margin: 2px 0 4px;
  }
  .device {
    position: absolute;
    top: 0;
    right: 0;
    max-width: 65%;
    border: none;
    min-height: 38px;
  }
  .picked:has(button) small {
    display: none;
  }
}
@media (max-width: 385px) {
  .filters {
    display: grid;
    grid-template-columns: 1fr 1fr;
  }
  .filters select {
    width: 100%;
    padding-inline: 10px;
  }
  .find-release {
    max-width: none;
    flex-basis: 100%;
  }
  resource-titles {
    margin-left: 0;
  }
}
</style>
