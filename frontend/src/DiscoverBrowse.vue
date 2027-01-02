<script setup lang="ts">
import { region } from './tmdbPreferences'
import { computed, ref, watch } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { useRoute, useRouter } from 'vue-router'
import { ChevronRight, ChevronLeft, Heart, ArrowUpRight, ChevronDown } from '@lucide/vue'
import { request, session, title, subtitle, type Film } from './api'
import { type BrowseResult, type BrowseFilm } from './discoverModel'
import { useDiscoverySettings } from './discoverySettings'
import Notice from './Notice.vue'
import FilmCollection from './FilmCollection.vue'
import FilmLayout from './FilmLayout.vue'
import { useFilmLayout } from './filmLayout'
import { useDiscoveryLogos } from './discoveryLogos'
const emit = defineEmits<{ details: [film: Film]; select: [film?: Film] }>()
const route = useRoute(),
  router = useRouter()
const { saved, toggle, busy, settings, message, refreshing, error: settingsError, retry } = useDiscoverySettings()
const charts = session.charts
const providers = [...new Set(charts.map(c => c.provider))]
const legacySources = computed(() => route.query.tab === 'sources')
const chart = computed(() => {
  const id = route.query.source || (legacySources.value ? 'tmdb' : 'week')
  return charts.find(c => c.id === id) || charts[0]
})
const options = computed(() => charts.filter(c => c.provider === chart.value.provider))
const source = computed(() => chart.value.id)
const kind = computed(() => {
  const { kinds, interleave } = chart.value
  const wasMixed = interleave && (legacySources.value || source.value === 'trakt')
  return kinds.find(k => k === route.query.kind) ?? (wasMixed ? 'all' : kinds[0])
})
const mixed = computed(() => chart.value.interleave && kind.value === 'all')
const kindLabels = computed(() => ({ all: chart.value.interleave ? '混排' : '全部', MOV: '电影', TV: '剧集' }))
const weekday = computed(() => /^[1-7]$/.test(String(route.query.weekday)) ? String(route.query.weekday) : '0')
const page = computed(() => {
  const n = Number(route.query.page)
  return Number.isInteger(n) && n >= 1 && n <= 500 ? n : 1
})
function filter(key: string, value: string) {
  const query = { ...route.query }
  delete query.page
  query.tab = 'ranking'
  query.source = source.value
  query.kind = kind.value
  if (key === 'source') {
    const target = charts.find(c => c.id === value)
    if (!target || target.id === source.value) return
    delete query.weekday
    delete query.region
    // A fixed-format chart should not force its type onto the next one.
    if (target.provider !== chart.value.provider || chart.value.kinds.length === 1 ||
        !target.kinds.includes(kind.value) || kind.value === 'all') delete query.kind
  }
  query[key] = value
  router.replace({ path: '/discover', query })
}
function selectProvider(provider: string) {
  const first = charts.find(c => c.provider === provider)
  if (first && provider !== chart.value.provider) filter('source', first.id)
}
function next(n: number) {
  router.push({ path: '/discover', query: { ...route.query, page: String(n) } })
}
const params = computed(() =>
  new URLSearchParams({
    source: source.value,
    kind: kind.value,
    page: String(page.value),
    ...(chart.value.regional ? { region: region.value } : {}),
    ...(source.value === 'bangumi' ? { weekday: weekday.value } : {}),
  }).toString(),
)
const { data, error, isFetching, refetch } = useQuery({
  queryKey: computed(() => ['discover-browse', params.value] as const),
  queryFn: ({ signal, queryKey }) => request<BrowseResult>('discover/browse?' + queryKey[1], signal),
  staleTime: 5 * 60 * 1000,
})
const list = useFilmLayout('browse')
const cache = useQueryClient()
const root = ref<HTMLElement>()
const selected = ref('')
const keyFor = (item: BrowseFilm) => item.event_id || item.key
const selectionKey = () => ['discover-browse-selection', params.value, router.options.history.state.position]
let restoring = false
watch(params, () => {
  selected.value = cache.getQueryData<string>(selectionKey()) || ''
  restoring = !!selected.value && !!router.options.history.state.scroll
}, { immediate: true })
function select(item: BrowseFilm) {
  selected.value = keyFor(item)
  cache.setQueryData(selectionKey(), selected.value)
}
useDiscoveryLogos(() => ['TMDB', 'Trakt'].includes(chart.value.provider)
  ? data.value?.items.slice(0, 12) ?? [] : [])
watch(
  [data, selected],
  ([v, key]) => {
    emit('select', v?.items.find(item => keyFor(item) === key) || v?.items[0])
  },
  { immediate: true },
)
watch([root, data, selected], ([area, results, key]) => {
  if (!restoring || !area || !results) return
  restoring = false
  // The persistent navigation link can still have focus after browser Back.
  if (document.activeElement === document.body || document.activeElement?.matches('.mast nav a, .mast .brand'))
    area.querySelector<HTMLElement>('[data-collection-key="' + CSS.escape(key) + '"]')?.focus({ preventScroll: true })
}, { flush: 'post' })
function summary(item: BrowseFilm) {
  return [item.event_date, item.event_type_name || item.weekday, item.year, item.type === 'TV' ? '剧集' : '电影',
    item.local ? '已入库' : '', subtitle(item)].filter(Boolean).join(' · ')
}
</script>
<template>
  <section ref="root" class="discover-browse" :aria-label="data?.label">
    <div class="db-filters">
      <div class="db-chips providers" role="group" aria-label="来源">
        <button v-for="provider of providers" :key="provider"
          :aria-pressed="provider === chart.provider" @click="selectProvider(provider)">
          {{ provider }}
        </button>
      </div>
      <div class="chart-options">
        <label v-if="options.length > 1" class="chart-picker">
          <select aria-label="具体榜单" :value="source" @change="filter('source', ($event.target as HTMLSelectElement).value)">
            <option v-for="option of options" :key="option.id" :value="option.id">{{ option.title }}</option>
          </select>
          <ChevronDown aria-hidden="true" />
        </label>
        <strong v-else>{{ chart.title }}</strong>
        <div v-if="chart.kinds.length > 1" class="db-chips" role="group" aria-label="影视类型">
          <button v-for="value of chart.kinds" :key="value" :aria-pressed="kind === value" @click="filter('kind', value)">
            {{ kindLabels[value] }}
          </button>
        </div>
        <select v-if="source === 'bangumi'" aria-label="放送日" :value="weekday"
          @change="filter('weekday', ($event.target as HTMLSelectElement).value)">
          <option v-for="(day, index) of ['全部放送日', '周一', '周二', '周三', '周四', '周五', '周六', '周日']"
            :key="index" :value="index">{{ day }}</option>
        </select>
      </div>
      <FilmLayout v-model="list" class="chart-layout" />
    </div>
    <p v-if="settings?.favorites_error || settingsError" class="error" role="alert">
      {{ settings?.favorites_error || '未能读取收藏' }} <button class="link" @click="retry()">重试</button>
    </p>
    <p v-if="message" class="error" role="alert">{{ message }}</p>
    <p v-if="data?.items.length && error && !isFetching" role="alert" class="error">
      {{ error.message }} <button class="link" @click="refetch()">重试</button>
    </p>
    <Notice
      v-if="!data?.items?.length"
      :busy="isFetching"
      loading-label="正在获取片单"
      :error="error"
      :empty="source === 'trakt' ? '暂无推荐' : '这一页还没有内容'"
      @retry="refetch()"
    />
    <FilmCollection v-else :key="params" :items="data.items" :list="list" :offset="data.offset" :selected="selected"
      :ranked="!mixed && source !== 'bangumi'" continuous
      :identify="keyFor" :summary="summary"
      @select="select" @details="emit('details', $event)">
      <template #actions="{ film: item }">
        <a
          v-if="item.key.startsWith('TV:BG:')"
          class="small"
          :href="'https://bgm.tv/subject/' + item.key.slice(6)"
          target="_blank"
          rel="noopener noreferrer"
          aria-label="在 Bangumi 打开"
          ><ArrowUpRight
        /></a>
        <button
          class="small db-heart"
          :aria-pressed="saved(item)"
          :aria-label="(saved(item) ? '取消收藏' : '收藏') + title(item)"
          :disabled="busy || refreshing || !settings || !!settings.favorites_error || !!settingsError"
          @click="toggle(item)"
        >
          <Heart />
        </button>
      </template>
    </FilmCollection>
    <div class="pager" v-if="page > 1 || data?.more">
      <button class="small" aria-label="上一页" :disabled="page <= 1" @click="next(page - 1)">
        <ChevronLeft />
      </button>
      第 {{ page }} 页
      <button class="small" aria-label="下一页" :disabled="!data?.more" @click="next(page + 1)">
        <ChevronRight />
      </button>
    </div>
  </section>
</template>
<style scoped>
.db-filters {
  display: flex;
  align-items: center;
  gap: 14px;
  justify-content: space-between;
  flex-wrap: wrap;
  margin: 16px 0;
}
.chart-options {
  display: flex;
  gap: 10px;
  align-items: center;
  flex-wrap: wrap;
  max-width: 100%;
}
.chart-layout {
  margin-left: auto;
}
.chart-picker {
  position: relative;
  display: inline-flex;
  align-items: center;
  max-width: 100%;
}
.chart-picker svg {
  position: absolute;
  right: 14px;
  width: 16px;
  pointer-events: none;
}
.db-filters .chart-picker select {
  appearance: none;
  padding-inline: 17px 36px;
  font-weight: 600;
  min-height: 45px;
  cursor: pointer;
}
.db-filters h2 {
  font-size: 25px;
}
.db-filters select {
  background: var(--wash);
  border: 0;
  color: var(--ink);
  padding: 9px 14px;
  font: inherit;
  font-size: 14px;
  border-radius: 24px;
  max-width: 100%;
}
.db-heart[aria-pressed='true'] svg {
  fill: var(--signal);
  stroke: var(--signal);
}
.film-cards .db-heart {
  position: absolute;
  top: 6px;
  right: 6px;
  background: #121212b3;
  color: white;
}
.db-filters .link {
  font-size: 13px;
}
@media (max-width: 960px) {
  .chart-options {
    order: 1;
    width: 100%;
  }
}
@media (max-width: 560px) {
  .db-filters { gap: 10px 6px }
  .providers { flex: 1; min-width: 0 }
  .providers button { flex: 1; padding-inline: 7px }
  .chart-options { gap: 8px }
  .chart-options button { padding-inline: 10px }
  .db-filters .chart-picker select { padding-inline: 12px 30px }
  .chart-picker svg { right: 9px }
  .db-filters select {
    font-size: 16px;
    padding-inline: 6px;
    min-height: 44px;
  }

}
</style>
