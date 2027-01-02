<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { request } from './api'
import { reviewSelection, reviewQuery } from './reviewSelection'
import Notice from './Notice.vue'
import FileActions from './FileActions.vue'

type Row = { id: number; path: string; task?: number; revision?: number }
const route = useRoute(),
  router = useRouter(),
  cache = useQueryClient()
const batch = computed(() => route.query.issues === '1')
const context = computed(() => reviewQuery(route.query))
const picked = ref<string[]>(batch.value ? reviewSelection(context.value.checked) : [])
const { data, error, isFetching, refetch } = useQuery({
  queryKey: computed(() => ['unidentified-files', batch.value, context.value.filter] as const),
  queryFn: ({ signal, queryKey: [, pending, q] }) =>
    request<{ items: Row[] }>(pending ? 'files/pending' : 'unknown', signal, pending ? { q } : undefined),
  gcTime: 0,
})
const key = (r: Row) => (batch.value ? r.task + '.' + r.revision : String(r.id))
const selected = computed(() => (data.value?.items || []).filter((r) => picked.value.includes(key(r))))
const ids = computed(() => selected.value.map((r) => r.id))
const reviews = computed(() =>
  batch.value ? selected.value.map((r) => ({ id: r.task!, revision: r.revision! })) : undefined,
)
const target = computed(() => ({
  path: '/files',
  query: batch.value
    ? {
        ...context.value,
        issues: '1',
        from: 'batch',
        checked: selected.value.map(key).join(','),
        ids: selected.value.map((r) => r.task).join(','),
        revisions: selected.value.map((r) => r.revision).join(','),
      }
    : { from: 'unknown', ids: ids.value.join(',') },
}))
watch(picked, (values) => {
  if (batch.value && route.query.tab === 'unknown')
    void router.replace({ query: { ...route.query, checked: values.join(',') || undefined } })
})
function updated() {
  picked.value = []
  cache.invalidateQueries({ queryKey: ['activity'] })
  cache.invalidateQueries({ queryKey: ['activityCount'] })
  void refetch()
}
</script>
<template>
  <section>
    <p v-if="batch" class="scope">
      来自动态 · 待处理{{ context.filter ? ' · ' + context.filter : '' }} · 只列出仍待识别的记录
    </p>
    <p v-if="data && picked.length !== selected.length" role="status">
      部分记录已变更或已处理，请重新核对勾选项。
    </p>
    <div v-if="data?.items.length" class="r9-line fm-selection-tools">
      <button class="link" @click="picked = selected.length ? [] : data!.items.slice(0, 80).map(key)">
        {{ selected.length ? '取消选择' : '全选（最多 80 条）' }}
      </button>
      <small v-if="selected.length" role="status">已选 {{ selected.length }} 项</small>
      <div v-if="selected.length" class="fm-selection-actions">
        <RouterLink class="alternate" :to="target">重新识别</RouterLink>
        <FileActions unknown :ids="ids" :reviews="reviews" @updated="updated" />
      </div>
    </div>
    <label v-for="row of data?.items" :key="key(row)" class="r9-entry">
      <input
        type="checkbox"
        :value="key(row)"
        v-model="picked"
        :disabled="selected.length >= 80 && !picked.includes(key(row))"
      />
      <span>{{ row.path }}</span>
    </label>
    <Notice
      loading-label="正在加载未识别文件"
      v-if="!data?.items.length || error" :class="{ compact: data?.items.length }"
      :error="error"
      :busy="isFetching && (!data || !!error)"
      empty="没有未识别的文件"
      @retry="refetch()"
    />
  </section>
</template>
<style scoped>
.r9-entry > span {
  margin-left: 0;
  overflow-wrap: anywhere;
}
.scope {
  color: var(--quiet);
  font-size: 14px;
  margin-block: 16px;
  overflow-wrap: anywhere;
}
</style>
