<script setup lang="ts">
import FileActions from './FileActions.vue'
import { ref, computed, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { FileCheck2, ChevronRight, ListChecks, Search } from '@lucide/vue'
import { request, session } from './api'
import Notice from './Notice.vue'
import ResourceModal from './ResourceModal.vue'
type Transfer = {
  id: number
  title: string
  year?: string
  episode?: string
  filename?: string
  mode?: string
  date: string
}
const emit = defineEmits<{ total: [value: number] }>()
const bulk = ref(false),
  picked = ref<number[]>([])
const page = ref(1),
  word = ref(''),
  draft = ref(''),
  selected = ref<Transfer>(),
  confirm = ref(false),
  pending = ref(false),
  message = ref('')
const { data, error, isFetching, refetch } = useQuery({
  queryKey: computed(() => ['history', word.value, page.value] as const),
  queryFn: ({ signal, queryKey: [, q, n] }) =>
    request<{ items: Transfer[]; more: boolean; total: number }>(
      'history?page=' + n + '&q=' + encodeURIComponent(q),
      signal,
    ),
  staleTime: 0,
  refetchOnWindowFocus: true,
})
watch(data, (result) => {
  picked.value = []
  if (result && !word.value) emit('total', result.total)
}, { immediate: true })
function search() {
  page.value = 1
  word.value = draft.value.trim()
}
watch(draft, (_, __, cleanup) => {
  const timer = setTimeout(() => {
    if (draft.value.trim() !== word.value) search()
  }, 300)
  cleanup(() => clearTimeout(timer))
})
function toggleBulk() {
  bulk.value = !bulk.value
  picked.value = []
}
async function remove() {
  if (!selected.value || pending.value) return
  if (!confirm.value) {
    confirm.value = true
    return
  }
  pending.value = true
  try {
    const { id, date, filename } = selected.value
    await request('history/remove', undefined, { id, date, filename })
    selected.value = undefined
    if (data.value?.items.length === 1 && page.value > 1) page.value--
    else await refetch()
  } catch (e) {
    message.value = (e as Error).message
  } finally {
    pending.value = false
  }
}
</script>
<template>
  <section aria-label="整理记录">
    <div class="history-tools">
      <form class="history-search" @submit.prevent="search">
        <button type="submit" aria-label="搜索"><Search /></button>
        <input
          type="search"
          placeholder="搜索作品或源文件名"
          aria-label="搜索整理记录"
          v-model="draft"
          maxlength="100"
        />
      </form>
      <button
        v-if="session.admin"
        class="alternate"
        :aria-pressed="bulk"
        :disabled="!bulk && !data?.items.length"
        @click="toggleBulk"
      >
        <ListChecks />{{ bulk ? '取消批量' : '批量操作' }}
      </button>
    </div>
    <div v-if="bulk && data?.items.length" class="r9-line fm-selection-tools">
      <button class="link" @click="picked = picked.length === data.items.length ? [] : data.items.map(r => r.id)">
        {{ picked.length === data.items.length ? '取消全选' : '全选本页' }}
      </button>
      <small role="status">已选 {{ picked.length }} 项</small>
      <div v-if="picked.length" class="fm-selection-actions">
        <RouterLink
          class="alternate"
          :to="{ path: '/files', query: { from: 'history', ids: picked.join(',') } }"
          >重新识别</RouterLink
        >
        <FileActions
          :ids="picked"
          @updated="
            () => {
              picked = []
              bulk = false
              refetch()
            }
          "
        />
      </div>
    </div>
    <button
      v-for="item of data?.items"
      :key="item.id"
      class="r9-entry history-entry"
      :aria-pressed="bulk ? picked.includes(item.id) : undefined"
      @click="
        () => {
          if (bulk) {
            picked = picked.includes(item.id) ? picked.filter((x) => x !== item.id) : [...picked, item.id]
            return
          }
          selected = item
          confirm = false
          message = ''
        }
      "
    >
      <input
        v-if="bulk"
        type="checkbox"
        :checked="picked.includes(item.id)"
        tabindex="-1"
        style="pointer-events: none"
      /><FileCheck2 v-else />
      <span class="history-info">
        <span>
          <strong>{{ [item.title || '未命名', item.year, item.episode].filter(Boolean).join(' · ') }}</strong>
          <small v-if="item.filename">{{ item.filename }}</small>
        </span>
        <small class="history-meta">
          <span v-if="item.mode">{{ item.mode }}</span>
          <time>{{ item.date }}</time>
        </small>
      </span>
      <ChevronRight v-if="!bulk" />
    </button>
    <Notice
      loading-label="正在加载整理记录"
      v-if="!data?.items.length || error" :class="{ compact: data?.items.length }"
      :busy="isFetching && (!data || !!error)"
      :error="error"
      empty="未找到整理记录"
      @retry="refetch()"
    />
    <div v-if="data && (data.more || page > 1)" class="r9-line">
      <button class="link" :disabled="page === 1" @click="page--">上一页</button
      ><small>第 {{ page }} 页 · 共 {{ data.total }} 条</small
      ><button class="link" :disabled="!data.more" @click="page++">下一页</button>
    </div>
    <ResourceModal
      v-if="selected"
      :title="confirm ? '移除这条共享记录？' : '整理记录'"
      @close="selected = undefined"
    >
      <strong>{{ selected.title }} {{ selected.episode }}</strong>
      <p style="overflow-wrap: anywhere">{{ selected.filename }}</p>
      <small>{{ selected.mode }} · {{ selected.date }}</small>
      <p v-if="confirm">记录移除后无法恢复。片库文件和下载任务会保留。</p>
      <p v-if="message" role="alert">{{ message }}</p>
      <div v-if="session.admin" class="r9-line">
        <RouterLink
          v-if="!confirm"
          class="link"
          :to="{ path: '/files', query: { from: 'history', ids: selected.id } }"
          >重新识别</RouterLink
        >
        <FileActions
          v-if="!confirm"
          :ids="[selected.id]"
          @updated="
            () => {
              selected = undefined
              refetch()
            }
          "
        />
        <button class="link" @click="selected = undefined">取消</button
        ><button class="alternate" @click="remove" :disabled="pending">
          {{ confirm ? '确认移除' : '移除记录' }}
        </button>
      </div>
    </ResourceModal>
  </section>
</template>
<style scoped>
.history-tools,
.history-search,
.history-info {
  display: flex;
  align-items: center;
  min-width: 0;
}
.history-tools {
  justify-content: space-between;
  gap: 10px;
  margin-bottom: 10px;
}
.history-search {
  background: var(--wash);
  border-radius: 10px;
  flex: 1;
  max-width: 356px;
  color: var(--quiet);
}
.history-search button {
  min-width: 40px;
  height: 40px;
}
.history-tools .history-search input[type='search'] {
  flex: 1;
  min-height: 40px;
  padding: 0 10px 0 0;
  background: none;
  border: none;
  font-size: 14px;
}
.history-search input::placeholder {
  color: var(--quiet);
}
.history-tools .alternate {
  padding-inline: 14px;
  font-size: 13px;
  gap: 6px;
}
.history-tools [aria-pressed='true'] {
  background: var(--ink);
  color: var(--paper);
}
.history-entry {
  min-height: 76px;
  align-items: center;
}
.history-info {
  flex: 1;
  justify-content: space-between;
  gap: 16px;
}
.history-info small {
  display: block;
  font-size: 13px;
  color: var(--quiet);
}
.history-info > span {
  min-width: 0;
}
.history-info .history-meta {
  flex: none;
  text-align: right;
  font-size: 12px;
  font-variant-numeric: tabular-nums;
}
.history-meta time {
  display: block;
}
@media (max-width: 800px) {
  .history-tools .history-search input[type='search'] {
    font-size: 16px;
  }
}
@media (max-width: 580px) {
  .history-info {
    display: block;
  }
  .history-info .history-meta {
    text-align: left;
  }
  .history-meta time {
    display: inline;
  }
  .history-meta span::after {
    content: ' · ';
  }
  .history-tools .alternate {
    padding-inline: 10px;
  }
}
@media (max-width: 380px) {
  .history-tools .alternate svg {
    display: none;
  }
}
</style>
