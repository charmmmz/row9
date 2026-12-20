<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { Copy, Check } from '@lucide/vue'
import { request } from './api'
import { labels, strategies, type Selection } from './following'
const props = defineProps<{ kind: string; rid: number; revision: string }>()
type Compatible = {
  title: string
  quality: string
  selection?: Selection
  keyword: string
  include: string
  exclude: string
  upgrade: boolean
  rss: string[]
  search: string[]
  source: string[]
  omitted: string[]
  season?: number
  first?: number
  last?: number
  group?: number
}
const args = { type: props.kind, id: props.rid, revision: props.revision }
const cache = useQueryClient()
const { data, isPending, error, refetch } = useQuery({
  queryKey: ['copy-conditions', args],
  queryFn: ({ signal }) => request<{ item: Compatible }>('subscriptions/clone-preview', signal, args),
  gcTime: 0,
  staleTime: Infinity,
})
const info = computed(() => data.value?.item)
const kept = computed(() => {
  const r = info.value
  if (!r) return []
  return [
    ['对象', props.kind === 'TV' ? (r.season ? '第 ' + r.season + ' 季' : '剧集 · 季号待核对') : '电影'],
    ['集数', r.last ? (r.first || 1) + '–' + r.last : ''],
    ['分辨率', r.quality],
    ['资源选择策略', r.selection && strategies[r.selection.mode]],
    ['片源', r.source.map((x) => labels[x] || x).join('、')],
    ['订阅站点', r.rss.join('、')],
    ['搜索站点', r.search.join('、')],
    ['搜索词', r.keyword],
    ['包含词', r.include],
    ['排除词', r.exclude],
    ['规则组', r.group === -1 ? '不使用' : r.group ? '#' + r.group : ''],
    ['洗版', r.upgrade ? '允许升级' : '关闭'],
  ].filter(([, v]) => !!v)
})
const busy = ref(false),
  failure = ref(''),
  copied = ref(false)
async function clone() {
  if (busy.value || !info.value) return
  busy.value = true
  failure.value = ''
  try {
    await request('subscriptions/clone', undefined, args)
    await cache.invalidateQueries({ queryKey: ['subscriptions', 'drafts'] })
    copied.value = true
  } catch (e) {
    failure.value = (e as Error).message
  } finally {
    busy.value = false
  }
}
</script>
<template>
  <section class="legacy-review">
    <p>部分条件无法完整编辑。原订阅保持只读，复制到个人草稿不会触发搜索或下载。</p>
    <p v-if="isPending"><LoadingStatus label="正在核对订阅条件" /></p>
    <p v-else-if="error" role="alert">
      {{ error.message }} <button class="link" @click="refetch()">重试</button>
    </p>
    <template v-else-if="info">
      <strong>可复制的条件</strong>
      <dl>
        <template v-for="[name, value] in kept" :key="name"
          ><dt>{{ name }}</dt>
          <dd>{{ value }}</dd></template
        >
      </dl>
      <p class="omitted" v-if="info.omitted.length">仅保留在原订阅中 · {{ info.omitted.join('、') }}</p>
      <p role="status" v-if="copied"><Check />草稿已保存并停用。<RouterLink class="link" to="/subscriptions?tab=drafts">查看草稿</RouterLink></p>
      <button v-else class="alternate" :disabled="busy" @click="clone">
        <Copy />{{ busy ? '复制中…' : '复制为草稿' }}
      </button>
      <p v-if="failure" role="alert">{{ failure }}</p>
    </template>
  </section>
</template>
<style scoped>
.legacy-review {
  display: grid;
  gap: 12px;
  min-width: 0;
  margin-block: 12px;
  font-size: 14px;
  line-height: 1.6;
}
.legacy-review dl {
  display: grid;
  grid-template-columns: auto minmax(0, 1fr);
  gap: 7px 18px;
  margin: 0;
}
.legacy-review dd {
  margin: 0;
  overflow-wrap: anywhere;
}
.legacy-review dt,
.legacy-review p {
  color: var(--quiet);
}
.legacy-review .omitted,
.legacy-review [role='alert'] {
  color: var(--signal);
}
.legacy-review button {
  justify-self: start;
}
.legacy-review svg {
  width: 16px;
  vertical-align: middle;
}
</style>
