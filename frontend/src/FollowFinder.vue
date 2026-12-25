<script setup lang="ts">
import FilmListFormats from './FilmListFormats.vue'
import { releaseFormats } from './library'
import LoadingStatus from './LoadingStatus.vue'
import { ref, computed, onBeforeUnmount, onMounted } from 'vue'
import { ArrowRight, CirclePlus, CirclePause, Copy, CircleHelp, RefreshCw } from '@lucide/vue'
import { useQuery } from '@tanstack/vue-query'
import { request } from './api'
import { usePreferences } from './resourceData'
import { evaluate, rank, type Candidate, type Resource } from './resourceScore'
import { matchesPart, numbers, code, type Work, type Episode } from './following'
const props = defineProps<{ work: Work; list: Episode[]; number: number }>()
const emit = defineEmits<{ review: [search: string, item: Candidate]; scope: [number: number] }>()
const pack = computed(() => props.work.type === 'TV' && !props.number)
const missing = computed(() => props.list.filter((ep) => ep.state === 'miss'))
const canPack = computed(
  () => props.list.length > 1 && props.list.every((e) => e.date && e.state !== 'later'),
)
const groups = computed(() => [
  { label: '可补', icon: CirclePlus, color: 'ok', list: missing.value },
  { label: '重复', icon: Copy, color: 'hot', list: props.list.filter((ep) => ep.state === 'have') },
  { label: '已有任务', icon: CirclePause, color: 'ice', list: props.list.filter((ep) => ep.state === 'job') },
  {
    label: '待核对',
    icon: CircleHelp,
    color: 'muted',
    list: props.list.filter((ep) => ep.state === 'unknown'),
  },
])
const search = ref(''),
  failure = ref(''),
  pick = ref<number>()
const { preferences } = usePreferences()
const controller = new AbortController()
async function run() {
  failure.value = ''
  search.value = ''
  pick.value = undefined
  const w = props.work
  try {
    const out = await request<{ search_id: string }>('searches', controller.signal, {
      id: w.tmdbid,
      type: w.type,
      title: w.title,
      season: w.season || undefined,
      episode: props.number || undefined,
    })
    search.value = out.search_id
  } catch (err) {
    failure.value = (err as Error).message
  }
}
onMounted(() => {
  if (!pack.value || canPack.value) run()
})
onBeforeUnmount(() => controller.abort())
const { data, error, refetch } = useQuery({
  queryKey: ['resources', search],
  enabled: () => !!search.value,
  queryFn: ({ signal }) =>
    request<{ items: Resource[]; running: boolean; failed?: boolean }>('searches/' + search.value, signal),
  refetchInterval: (q) => (q.state.data?.running && !q.state.error ? 2000 : false),
  staleTime: 0,
})
const candidates = computed(() =>
  (data.value?.items || [])
    .filter((row) => matchesPart(row, props.work, props.number, props.list.length))
    .map((row) => evaluate(row, preferences.value))
    .sort(rank),
)
const selected = computed(() => candidates.value.find((c) => c.id === pick.value) || candidates.value[0])
const single = computed(() => props.list.find((ep) => ep.n === props.number))
const blocked = computed(() =>
  pack.value ? !canPack.value : !!single.value?.task || single.value?.state === 'have',
)
</script>
<template>
  <div v-if="work.season" class="selects" role="group" aria-label="资源范围">
    <button :aria-pressed="!pack" :disabled="!pack || !missing.length" @click="emit('scope', missing[0].n)">
      单集
    </button>
    <button :aria-pressed="pack" :disabled="pack || !canPack" @click="emit('scope', 0)">整季包</button>
  </div>
  <template v-if="pack">
    <div>
      <template v-for="g in groups" :key="g.label">
        <div v-if="g.list.length || g.label === '重复'" class="info">
          <component :is="g.icon" :class="g.color" />
          <div class="grow">
            <b>{{ g.label }} {{ g.list.length }} 集</b>
            <div class="nums">{{ numbers(g.list) }}</div>
          </div>
        </div>
      </template>
    </div>
    <p class="note">
      按全季 {{ list.length }} 集核对，整包下载可能包含已有集。整理方式以下载确认页为准。
    </p>
  </template>
  <p v-if="blocked" class="footnote">分集状态有变化，请返回核对。</p>
  <button class="f-soft" v-else-if="failure || error || data?.failed" @click="error ? refetch() : run()">
    <RefreshCw />{{ failure || '资源搜索失败' }} · 重试
  </button>
  <p v-else-if="!data || data.running" class="blank">
    <LoadingStatus :label="'正在查找' + (pack ? '整季包' : number ? code(work, number) : '资源')" />
  </p>
  <template v-else>
    <p v-if="!candidates.length" class="blank">
      暂时没有匹配{{ pack ? '整季范围' : number ? '本集' : '本片' }}的资源
    </p>
    <div v-else class="choice">
      <button
        class="res"
        v-for="c in candidates"
        :key="c.id"
        :aria-pressed="selected?.id === c.id"
        @click="pick = c.id"
      >
        <span class="f-line f-spread"
          ><strong>{{ c.sourceLabel }}</strong
          ><span>{{ c.specs.size }}</span></span
        >
        <FilmListFormats :formats="releaseFormats(c.specs)" />
        <small>{{ [c.specs.site, c.specs.codec, c.specs.seeds + ' 做种'].join(' · ') }}</small>
        <small>{{ c.row.torrent_name }}</small>
      </button>
    </div>
    <RouterLink class="list-link" :to="'/resources/' + search">全部资源与版本比较 <ArrowRight /></RouterLink>
  </template>
  <div class="tail lastgap">
    <button class="f-soft" v-if="pack && missing.length" @click="emit('scope', missing[0].n)">
      改找单集
    </button>
    <button
      class="f-primary"
      v-if="selected && !blocked && !error && !data?.running"
      @click="emit('review', search, selected)"
    >
      下一步<ArrowRight />
    </button>
  </div>
</template>
