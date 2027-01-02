<script setup lang="ts">
import FilmListFormats from './FilmListFormats.vue'
import { releaseFormats, upgradeIndex, upgradeLocation } from './library'
import { formatBytes } from './fileSize'
import LoadingStatus from './LoadingStatus.vue'
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { useRoute, useRouter } from 'vue-router'
import { ArrowLeft, ArrowRight, ChevronRight, Search, TvMinimal, RefreshCw, Check, Info } from '@lucide/vue'
import { allowed, request, title } from './api'
import type { Shelf as LibraryShelf, ShelfItem } from './library'
import type { Holdings } from './filmDetail'
import {
  evaluate,
  librarySpecs,
  labels,
  upgradeCandidates,
  type Candidate,
  type Profile,
  type Resource,
} from './resourceScore'
import { usePreferences, type Shelf } from './resourceData'
import DownloadConfirm from './DownloadConfirm.vue'
import ResourceComparison from './ResourceComparison.vue'
import ResourceScore from './ResourceScore.vue'
import ResourceProfile from './ResourceProfile.vue'
import ResourceModal from './ResourceModal.vue'
import Poster from './Poster.vue'
import Notice from './Notice.vue'

type Target = { key: string; search: string; date?: string; season: number; episode: number }
type Results = {
  items: Resource[]
  running: boolean
  failed?: boolean
  expired?: boolean
  stopped?: boolean
  backdrop?: string
}
const route = useRoute(),
  router = useRouter(),
  cache = useQueryClient()
const { preferences, ready, failed, save, message, saving, retry } = usePreferences()
const device = computed(() =>
  preferences.value.profile
    ? [preferences.value.profile.device, preferences.value.profile.player].join(' · ')
    : '播放设备',
)
const library = useQuery({
  queryKey: ['library', 'shelf'],
  queryFn: ({ signal }) => request<LibraryShelf>('library/shelf', signal),
})
const recent = useQuery({
  queryKey: ['upgrades'],
  queryFn: ({ signal }) => request<{ items: Target[] }>('upgrades', signal),
  staleTime: 0,
})
const targets = computed(() => {
  const byFilm = new Map<string, Target[]>()
  for (const t of recent.data.value?.items || []) {
    if (!byFilm.has(t.key)) byFilm.set(t.key, [])
    byFilm.get(t.key)!.push(t)
  }
  return byFilm
})
const text = ref(''),
  limit = ref(10),
  onlyRecent = ref(false)
const works = computed(() => {
  const normalized = text.value.trim().toLowerCase()
  const films = (library.data.value?.items || []).filter(
    (f) =>
      /^[1-9]\d{0,15}$/.test(String(f.tmdbid)) &&
      (!onlyRecent.value || targets.value.has(f.key)) &&
      [f.title, f.original_title, f.year].join(' ').toLowerCase().includes(normalized),
  )
  const priority = (f: ShelfItem) =>
    targets.value.has(f.key)
      ? 0
      : f.choices.some((c) => c.resolution === '1080p' || c.effect === 'sdr' || c.lossless_surround === false)
        ? 1
        : 2
  return films.sort((a, b) => priority(a) - priority(b))
})
const narrow = matchMedia('(max-width:800px)')
const mobile = ref(narrow.matches)
const missingTarget = computed(
  () => !!route.query.key && !library.data.value?.items.some((f) => f.key === route.query.key),
)
const selected = computed(() => {
  const exact = works.value.find((f) => f.key === route.query.key)
  if (exact || mobile.value || missingTarget.value || route.query.file) return exact
  return works.value[0]
})
const visibleWorks = computed(() => {
  const visible = works.value.slice(0, limit.value)
  if (selected.value && !visible.includes(selected.value)) visible.unshift(selected.value)
  return visible
})
const activeKey = computed(() => selected.value?.key)
const series = computed(() => selected.value?.type === 'TV')
const seriesSeasons = computed(() =>
  Object.keys(selected.value?.seasons || {})
    .map(Number)
    .filter((s) => s > 0 && s <= 999)
    .sort((a, b) => a - b),
)
const season = computed(() =>
  !series.value
    ? 1
    : activeKey.value === route.query.key && /^[1-9]\d{0,2}$/.test(String(route.query.season))
      ? Number(route.query.season)
      : targets.value.get(activeKey.value || '')?.find((t) => seriesSeasons.value.includes(t.season))
          ?.season ||
        seriesSeasons.value.at(-1) ||
        1,
)
const owner = computed(() => activeKey.value === route.query.key && typeof route.query.item === 'string'
  ? route.query.item : undefined)
const libraryLookup = useQuery({
  queryKey: computed(
    () => ['film-library', selected.value?.type, selected.value?.tmdbid, owner.value, season.value] as const,
  ),
  enabled: computed(() => !!selected.value),
  queryFn: ({ queryKey: [, kind, id, item, s], signal }) =>
    request<Holdings>('films/' + kind + '/' + id + '/library?season=' + s +
      (item ? '&item=' + encodeURIComponent(item) : ''), signal),
  staleTime: 0,
})
const episodes = computed(() =>
  Object.keys(libraryLookup.data.value?.episodes || {})
    .map(Number)
    .filter((e) => e > 0 && e <= 9999)
    .sort((a, b) => a - b),
)
const episode = computed(() =>
  !series.value
    ? 0
    : activeKey.value === route.query.key && /^[1-9]\d{0,3}$/.test(String(route.query.episode))
      ? Number(route.query.episode)
      : targets.value
          .get(activeKey.value || '')
          ?.find((t) => t.season === season.value && episodes.value.includes(t.episode))?.episode ||
        episodes.value[0] ||
        0,
)
const previous = computed(() =>
  targets.value
    .get(activeKey.value || '')
    ?.find((t) => !series.value || (t.season === season.value && t.episode === episode.value)),
)
const versions = computed(() =>
  series.value
    ? libraryLookup.data.value?.episodes?.[episode.value] || []
    : libraryLookup.data.value?.versions || [],
)
const legacyIndex = ref(0)
const version = computed({
  get() {
    if (route.query.key !== activeKey.value || (route.query.item === undefined && route.query.file === undefined))
      return legacyIndex.value
    return upgradeIndex(versions.value, route.query.item, route.query.file)
  },
  set(index: number) {
    const v = versions.value[index]
    if (!v || !activeKey.value) return
    legacyIndex.value = index
    const s = series.value ? season.value : undefined
    router.replace(upgradeLocation(activeKey.value, s, episode.value, v))
  },
})
const file = computed(() => versions.value[version.value])
const shelf = computed<Shelf>(() => {
  const info = libraryLookup.data.value
  const server = info?.server || ''
  const label = server.slice(0, 1).toUpperCase() + server.slice(1)
  return {
    server: label,
    specs: file.value ? librarySpecs(file.value, label) : undefined,
    file: file.value?.file,
    version: file.value,
    inferred: file.value?.inference_note,
    status: !info?.complete ? '馆藏信息不全' : '',
    failed: libraryLookup.isError.value,
    versions: versions.value,
  }
})
const currentTarget = computed(() => [activeKey.value, season.value, episode.value].join('/'))
const started = ref<Record<string, string>>({})
const searchId = computed(() => started.value[currentTarget.value] || previous.value?.search)
const results = useQuery({
  queryKey: computed(() => ['resources', searchId.value] as const),
  enabled: computed(() => !!file.value && !!searchId.value),
  queryFn: ({ queryKey, signal }) => request<Results>('searches/' + queryKey[1], signal),
  refetchInterval: (q) => (q.state.data?.running && !q.state.error ? 2000 : false),
  staleTime: 0,
})
const startError = ref(''),
  busy = ref(false)
async function search() {
  const film = selected.value,
    target = currentTarget.value
  if (!film || busy.value || !file.value || !libraryLookup.data.value?.complete) return
  busy.value = true
  startError.value = ''
  try {
    const found = await request<{ search_id: string }>('searches', undefined, {
      type: film.type,
      id: String(film.tmdbid),
      title: title(film),
      ...(series.value ? { season: season.value, episode: episode.value } : {}),
    })
    started.value[target] = found.search_id
  } catch (e) {
    if (target === currentTarget.value) startError.value = (e as Error).message
  } finally {
    busy.value = false
  }
}
watch(
  () => results.data.value,
  (data) => {
    if (data && !data.running && started.value[currentTarget.value]) {
      cache.invalidateQueries({ queryKey: ['upgrades'] })
      cache.invalidateQueries({ queryKey: ['searches'] })
    }
  },
)
const candidates = computed(() =>
  file.value && ready.value && activeKey.value
    ? upgradeCandidates(
        (results.data.value?.items || []).map((row) => evaluate(row, preferences.value)),
        activeKey.value,
        season.value,
        episode.value,
        file.value,
      )
    : [],
)
const picks = ref<number[]>([]),
  choice = ref<number>(),
  score = ref<number>(),
  profile = ref(false),
  replace = ref(false)
const shown = computed(() =>
  picks.value.map((id) => candidates.value.find((c) => c.id === id)).filter((c) => !!c),
)
const canChange = computed(() => candidates.value.length > shown.value.length)
watch(canChange, available => {
  if (!available) replace.value = false
})
const current = computed(() => shown.value.find((c) => c.id === choice.value) || shown.value[0])
const graded = computed(() => candidates.value.find((c) => c.id === score.value))
const best = computed(() => candidates.value.find((c) => !c.assessment.priority && !c.missing)?.id)
const changes = computed(() => Object.fromEntries(shown.value.map((c) => [c.id, c.assessment.changes])))
const confirm = computed(
  () =>
    allowed('下载管理') &&
    !!libraryLookup.data.value?.complete &&
    route.query.view === 'download' &&
    route.query.key === activeKey.value &&
    current.value &&
    Number(route.query.pick) === current.value.id,
)
const extra = computed(() => {
  const n = current.value?.assessment.extra
  if (n == null) return '库内或候选体积未知'
  if (!n) return '与库内版本同样大小'
  return '比当前文件' + (n > 0 ? '大 ' : '小 ') + formatBytes(n, 'difference')
})
watch([text, onlyRecent], () => {
  limit.value = 10
})
watch(currentTarget, () => {
  legacyIndex.value = 0
  startError.value = ''
})
watch([searchId, () => file.value?.file_key ?? version.value, () => preferences.value], () => {
  picks.value = []
  choice.value = undefined
})
watch(
  [candidates, picks],
  ([items, ids]) => {
    if (!ids.length || ids.some((id) => !items.some((c) => c.id === id))) {
      const next = items.slice(0, 2).map((c) => c.id)
      if (next.length || ids.length) picks.value = next
    }
  },
  { immediate: true },
)
function choose(film: ShelfItem, s?: number, e?: number) {
  const query = { key: film.key, season: s ? String(s) : undefined, episode: e ? String(e) : undefined }
  if (mobile.value && !route.query.key) router.push({ query })
  else router.replace({ query })
}
function change(id: number) {
  if (!current.value) return
  if (!picks.value.includes(id)) picks.value = picks.value.map((k) => (k === current.value!.id ? id : k))
  choice.value = id
  replace.value = false
}
function confirmCandidate(c: Candidate) {
  if (!activeKey.value || !file.value || !libraryLookup.data.value?.complete) return
  const s = series.value ? season.value : undefined
  router.push({
    query: {
      ...upgradeLocation(activeKey.value, s, episode.value, file.value).query,
      view: 'download',
      pick: String(c.id),
    },
  })
}
function back() {
  if (window.history.state?.back?.startsWith('/upgrade')) router.back()
  else router.replace({ query: {} })
}
function resize() {
  mobile.value = narrow.matches
}
function keys(e: KeyboardEvent) {
  if (e.key !== 'Escape' || e.defaultPrevented || document.querySelector('dialog[open]')) return
  if (confirm.value || (mobile.value && selected.value)) back()
}
onMounted(() => {
  narrow.addEventListener('change', resize)
  document.addEventListener('keydown', keys)
})
onUnmounted(() => {
  narrow.removeEventListener('change', resize)
  document.removeEventListener('keydown', keys)
})
async function update(value: Profile) {
  if (await save({ profile: value })) profile.value = false
}
function label(f: ShelfItem) {
  const target = targets.value.get(f.key)?.[0]
  return [
    f.year,
    f.type === 'TV' ? Object.keys(f.seasons).length + ' 季' : f.choices[0]?.resolution || '规格待核对',
    target ? '有搜索记录' : '',
  ]
    .filter(Boolean)
    .join(' · ')
}
</script>
<template>
  <section class="rc upgrades">
    <DownloadConfirm
      v-if="confirm && current && selected && searchId"
      :key="current.id"
      :item="current"
      :shelf="shelf"
      :search="searchId"
      :backdrop="results.data.value?.backdrop"
      :title="title(selected)"
      :year="String(selected.year || '')"
      :from-comparison="true"
      @back="back"
    />
    <template v-else>
      <div class="up-head">
        <button v-if="mobile && selected" class="link" @click="back"><ArrowLeft />全部作品</button>
        <RouterLink v-else class="link" to="/library"><ArrowLeft />片库</RouterLink>
      </div>
      <div class="up-head">
        <h1>版本升级</h1>
        <button class="alternate" :disabled="!ready" @click="profile = true">
          <TvMinimal />{{ device }}
        </button>
      </div>
      <p v-if="failed" class="up-alert" role="alert">
        播放偏好加载失败 <button class="link" @click="retry()">重试</button>
      </p>
      <p v-if="recent.error.value" class="up-alert" role="alert">
        搜索历史加载失败 <button class="link" @click="recent.refetch()">重试</button>
      </p>
      <Notice
        loading-label="正在加载片库"
        v-if="library.isPending.value || library.error.value || !library.data.value?.items.length"
        :busy="library.isFetching.value"
        :error="library.error.value"
        empty="片库暂无作品"
        @retry="library.refetch()"
      />
      <div v-else class="up-body">
        <section v-if="!mobile || !selected" class="up-list">
          <p class="up-alert" role="status" v-if="missingTarget">片库中已找不到原作品，请重新选择。</p>
          <label class="r9-search up-search"
            ><Search /><input
              v-model="text"
              type="search"
              placeholder="在片库中查找"
              aria-label="在片库中查找"
          /></label>
          <div class="up-head">
            <small>{{ works.length }} 部作品</small
            ><label><input type="checkbox" v-model="onlyRecent" />有搜索记录</label>
          </div>
          <button
            v-for="film in visibleWorks"
            :key="film.key"
            class="work"
            :aria-pressed="selected?.key === film.key"
            @click="choose(film)"
          >
            <Poster :src="film.image" />
            <span
              ><strong>{{ title(film) }}</strong
              ><small>{{ label(film) }}</small></span
            >
            <ChevronRight />
          </button>
          <button v-if="visibleWorks.length < works.length" class="link" @click="limit += 15">
            显示更多 <ArrowRight />
          </button>
          <p v-if="!works.length">没有匹配的作品，请检查筛选条件和片库编号。</p>
        </section>
        <section v-if="selected" class="up-inspector">
          <div class="up-head">
            <h2>{{ title(selected) }}</h2>
            <button
              class="link"
              :disabled="busy || results.data.value?.running || !file || !libraryLookup.data.value?.complete"
              @click="search"
            >
              <RefreshCw v-if="searchId" /><Search v-else />{{
                busy ? '提交中…' : searchId ? '重新搜索' : '查找版本'
              }}
            </button>
          </div>
          <div v-if="series" class="episode">
            <select
              :value="season"
              aria-label="季"
              @change="choose(selected, Number(($event.target as HTMLSelectElement).value))"
            >
              <option v-if="!seriesSeasons.includes(season)" :value="season" disabled>
                第 {{ season }} 季
              </option>
              <option v-for="s in seriesSeasons" :key="s" :value="s">第 {{ s }} 季</option>
            </select>
            <select
              :value="episode"
              aria-label="集"
              @change="choose(selected, season, Number(($event.target as HTMLSelectElement).value))"
            >
              <option v-if="!episodes.includes(episode)" :value="episode" disabled>
                {{ episode ? '第 ' + episode + ' 集' : '暂无可选集' }}
              </option>
              <option v-for="e in episodes" :key="e" :value="e">第 {{ e }} 集</option>
            </select>
          </div>
          <p v-if="startError" class="up-alert" role="alert">{{ startError }}</p>
          <Notice
            loading-label="正在核对馆藏"
            v-if="
              libraryLookup.isPending.value ||
              libraryLookup.error.value ||
              !libraryLookup.data.value?.complete ||
              !file
            "
            :busy="libraryLookup.isFetching.value"
            :error="libraryLookup.error.value"
            :empty="version < 0 ? '所选版本已变化，请返回影片详情重新选择' : '未能核实库内版本，请同步片库后再试'"
            :retry-empty="version >= 0"
            @retry="libraryLookup.refetch()"
          />
          <template v-else>
            <div v-if="!searchId || !current" class="up-baseline">
              <Poster :src="selected.image" />
              <div>
                <small>{{ shelf.server }} · 库内版本</small>
                <strong>{{ file.file || title(selected) }}</strong>
                <p>
                  {{ [shelf.specs?.res, shelf.specs?.hdr, shelf.specs?.size].filter(Boolean).join(' · ') }}
                </p>
                <small>{{ file.best_audio || shelf.specs?.audio }}</small>
              </div>
            </div>
            <p v-if="!searchId">暂时没有匹配的个人搜索记录。查找版本后，可在这里对照画质、音轨和大小。</p>
            <Notice v-else-if="results.error.value" :error="results.error.value" @retry="results.refetch()" />
            <p v-else-if="results.isPending.value || results.data.value?.running || !ready">
              <LoadingStatus label="正在核对候选版本" />
            </p>
            <p v-else-if="!current">
              {{
                results.data.value?.stopped
                  ? '搜索已停止。'
                  : results.data.value?.failed
                    ? '本次搜索失败，请重试。'
                    : results.data.value?.expired
                      ? '搜索结果已过期，请重新搜索。'
                      : series
                        ? '没有匹配本集的资源，整季包和多集资源请在搜索结果中查看。'
                        : '暂无同一影片的候选。'
              }}
            </p>
            <template v-else>
              <ResourceComparison
                upgrade
                :key="currentTarget"
                :items="shown"
                :can-change="canChange"
                :active="current"
                :shelf="shelf"
                :best="best"
                :changes="changes"
                v-model:version="version"
                @change="replace = true"
                @score="score = $event"
                @pick="choice = $event"
                @retry="libraryLookup.refetch()"
                @next="confirmCandidate(current)"
              >
                <section class="delta" aria-live="polite">
                  <strong
                    >{{ current.short }} ·
                    {{
                      current.assessment.gains.length
                        ? current.assessment.gains.map((k) => labels[k]).join('、') + ' 提升'
                        : '未确认规格提升'
                    }}</strong
                  >
                  <p v-if="current.assessment.loss.length">
                    降低 · {{ current.assessment.loss.map((k) => labels[k]).join('、') }}
                  </p>
                  <p v-if="current.assessment.missing.length">
                    待核对 · {{ current.assessment.missing.map((k) => labels[k]).join('、') }}
                  </p>
                  <p v-if="current.issues.length || !current.seeds" class="up-alert">
                    <Info />{{
                      current.issues.length
                        ? '设备能力待核对 · ' + current.issues.join('、')
                        : '暂无可确认的做种人数'
                    }}
                  </p>
                  <p>保留库内 {{ shelf.specs?.size }}，新文件 {{ current.specs.size }} · {{ extra }}</p>
                </section>
              </ResourceComparison>
            </template>
            <div v-if="searchId" class="up-head">
              <small
                >{{ started[currentTarget] ? '本次搜索' : previous?.date }} ·
                {{ candidates.length }} 个同版候选</small
              >
              <RouterLink class="link" :to="'/resources/' + searchId">全部资源 <ArrowRight /></RouterLink>
            </div>
          </template>
        </section>
      </div>
    </template>
    <ResourceModal v-if="replace" title="更换候选" @close="replace = false">
      <button v-for="item of candidates" :key="item.id" class="up-candidate" @click="change(item.id)">
        <Check v-if="shown.some((c) => c.id === item.id)" /><span
          ><strong>{{ item.sourceLabel }}</strong>
          <FilmListFormats :formats="releaseFormats(item.specs)" />
          <small>{{ item.specs.site }} · {{ item.specs.size }}</small></span
        >
        <b>{{ item.grade }}</b>
      </button>
    </ResourceModal>
    <ResourceScore
      v-if="graded"
      :item="graded"
      :other="shown.find((c) => c.id !== graded?.id)"
      :shelf="shelf"
      :busy="saving || !ready"
      :error="message"
      :weight="preferences.weight"
      :device="device"
      @close="score = undefined"
      @profile="profile = true"
      @switch="score = $event"
      @weight="save({ weight: $event })"
      @retry="libraryLookup.refetch()"
    />
    <ResourceProfile
      v-if="profile"
      :busy="saving || !ready"
      :profile="preferences.profile"
      :error="message"
      @close="profile = false"
      @save="update"
    />
  </section>
</template>
<style src="./resourceControls.css"></style>
<style scoped>
.up-head,
.work,
.up-candidate,
.up-baseline,
.episode {
  display: flex;
  gap: 12px;
  align-items: center;
}
.up-head {
  justify-content: space-between;
  flex-wrap: wrap;
  margin-bottom: 14px;
}
.up-head h1 {
  font-size: clamp(30px, 3vw, 45px);
}
.up-head h2 {
  font-size: clamp(23px, 2.2vw, 32px);
  min-width: 0;
  overflow-wrap: anywhere;
}
.up-head .alternate {
  border-radius: 28px;
  background: var(--wash);
  border: 0;
  min-height: 40px;
  max-width: 100%;
  white-space: normal;
}
.up-body {
  display: grid;
  grid-template-columns: minmax(200px, 28fr) minmax(0, 72fr);
  gap: clamp(24px, 4vw, 76px);
  margin-block: 28px;
}
.up-inspector,
.up-list {
  min-width: 0;
}
.up-search {
  margin-bottom: 14px;
}
.up-list input[type='checkbox'] {
  vertical-align: middle;
  margin-right: 7px;
  accent-color: var(--signal);
}
.up-head label {
  font-size: 13px;
  color: var(--quiet);
}
.work,
.up-candidate {
  width: 100%;
  text-align: left;
  justify-content: flex-start;
  padding: 10px;
  border-radius: 12px;
}
.work[aria-pressed='true'] {
  background: var(--warm);
  color: var(--signal);
}
.work:hover,
.up-candidate:hover {
  background: var(--wash);
}
.work span,
.up-candidate span {
  min-width: 0;
  flex: 1;
  overflow-wrap: anywhere;
}
.work small,
.up-candidate small {
  display: block;
  margin-top: 4px;
}
.work > :is(.placeholder, img),
.up-baseline > :is(.placeholder, img) {
  flex: none;
  width: 42px;
  height: 63px;
  border-radius: 6px;
}
.up-baseline > :is(.placeholder, img) {
  width: 70px;
  height: 105px;
}
.up-baseline,
.delta {
  padding: 16px 18px;
  background: var(--wash);
  border-radius: 14px;
  overflow-wrap: anywhere;
}
.up-baseline strong {
  display: block;
  margin-top: 5px;
}
.up-inspector p,
.up-list p {
  color: var(--quiet);
  margin-block: 9px;
}
.up-inspector p.up-alert,
.up-alert,
.up-candidate b,
.up-candidate svg {
  color: var(--signal);
}
.episode {
  margin-bottom: 14px;
}
.episode select {
  background: var(--wash);
  border: 0;
  border-radius: 10px;
  padding: 10px;
  font: inherit;
  color: inherit;
}
.delta {
  margin: 14px 0;
  font-size: 13px;
}
.delta p {
  margin: 5px 0 0;
}
.delta svg {
  vertical-align: middle;
  margin-right: 6px;
}
.upgrades :deep(.version select) {
  max-width: min(42vw, 470px);
}
@media (max-width: 800px) {
  .up-body {
    display: block;
    margin-top: 14px;
  }
  .up-head .link {
    min-height: 44px;
  }
  .upgrades :deep(.rc-actions) {
    position: static;
  }
  .upgrades :deep(.rc-actions:after) {
    display: none;
  }
  .up-head .alternate {
    font-size: 13px;
    padding-inline: 12px;
  }
}
@media (max-width: 1020px) and (min-width: 801px) {
  .upgrades :deep(td),
  .upgrades :deep(th) {
    padding-inline: 5px;
    font-size: 13px;
  }
  .upgrades :deep(.legend) {
    width: 17%;
  }
  .upgrades :deep(th > svg) {
    display: none;
  }
}
</style>
