<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import { onBeforeRouteLeave, useRoute, useRouter } from 'vue-router'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import {
  ArrowLeft,
  ArrowRight,
  ChevronRight,
  RefreshCw,
  Search as Magnifier,
  Trash2,
  Layers,
  X,
} from '@lucide/vue'
import { allowed, request } from './api'
import ResourceModal from './ResourceModal.vue'
import ResourceReleaseName from './ResourceReleaseName.vue'
import Notice from './Notice.vue'
import LoadingStatus from './LoadingStatus.vue'
import { updateSearchResult } from './resourceSearch'

type Search = {
  search_id: string
  title: string
  keyword?: string
  search_time: string
  torrent_count: number
  site_count: number
}
type History = { page: number; pages: number; items: Search[]; indexer: string }
type PendingSearch = { search_id: string; title: string; started_at?: string }
const route = useRoute(),
  router = useRouter(),
  cache = useQueryClient()
const word = ref(''),
  operation = ref<'submit' | 'repeat' | 'delete'>(),
  message = ref(''),
  remove = ref<Search>()
const busy = computed(() => !!operation.value)
const repeating = ref('')
const input = ref<HTMLInputElement>()
let disposed = false
onUnmounted(() => (disposed = true))
watch(
  () => route.query.q,
  (q) => {
    word.value = typeof q === 'string' ? q.slice(0, 250) : ''
  },
  { immediate: true },
)
const page = computed(() => Math.max(1, Number(route.query.page) || 1))
const archive = ref<HTMLElement>()
// Keep the draft in this tab's query cache, not in the URL or persistent storage.
const draftKey = ['resource-search-draft']
function resultsLink(id: string) {
  return { path: '/resources/' + id, query: { page: String(page.value) }, state: { fromArchive: route.fullPath } }
}
onMounted(() => {
  onBeforeRouteLeave((to, from) => {
    if (to.path.startsWith('/resources/')) {
      cache.setQueryData(draftKey, { path: from.fullPath, word: word.value, repeat: repeating.value })
    }
  })
  const draft = cache.getQueryData<{ path: string; word: string; repeat: string }>(draftKey)
  cache.removeQueries({ queryKey: draftKey })
  const forward = router.options.history.state.forward
  if (typeof forward !== 'string') return
  const result = /^\/resources\/([A-Za-z0-9_-]+)(?:\?|$)/.exec(forward)?.[1]
  if (!result) return
  const restored = draft?.path === route.fullPath ? draft : undefined
  if (restored) word.value = restored.word
  const id = restored?.repeat || result
  const row = Array.from(archive.value?.querySelectorAll<HTMLElement>('[data-search]') ?? [])
    .find(link => link.dataset.search === id)
  row?.focus({ preventScroll: true })
})
const { data, error, isFetching, refetch } = useQuery({
  queryKey: ['searches', page],
  queryFn: ({ signal, queryKey }) => request<History>('searches?page=' + queryKey[1], signal),
  refetchOnWindowFocus: true,
  staleTime: 0,
})
// The active list contains no release data. Refresh the saved page only when
// a task leaves the list, keeping its waiting row visible during the handoff.
const taskKey = ['search-tasks']
const { data: running, error: taskError, refetch: refreshTasks, isPending: loadingTasks } = useQuery({
  queryKey: taskKey,
  queryFn: async ({ signal }) => {
    const { items } = await request<{ items: PendingSearch[] }>('search-tasks', signal)
    const previous = cache.getQueryData<PendingSearch[]>(taskKey)
    const activeIDs = new Set(items.map((item) => item.search_id))
    if (previous?.some((row) => !activeIDs.has(row.search_id)))
      await cache.invalidateQueries({ queryKey: ['searches'] })
    return items
  },
  refetchInterval: (query) => (query.state.data?.length ? 2500 : 12000),
  refetchOnWindowFocus: true,
  staleTime: 0,
})
const saved = computed(() => {
  const pending = new Set(running.value?.map((row) => row.search_id))
  return data.value?.items.filter((row) => !pending.has(row.search_id)) ?? []
})
const hasRecords = computed(() => !!saved.value.length || !!running.value?.length)
const historyError = computed(() => error.value || (taskError.value ? '无法更新搜索进度' : null))
const retrying = ref(false)
async function retryHistory() {
  if (retrying.value) return
  retrying.value = true
  try {
    await Promise.all([error.value && refetch(), taskError.value && refreshTasks()])
  } finally {
    retrying.value = false
  }
}
async function submit(item?: Search) {
  if (busy.value || (!item && !word.value.trim())) return
  const keyword = item?.keyword || item?.title || word.value.trim()
  const originalWord = word.value
  const startPath = route.fullPath
  operation.value = item ? 'repeat' : 'submit'
  repeating.value = item?.search_id || ''
  message.value = ''
  try {
    const result = await request<{ search_id: string }>(
      item ? 'searches/' + item.search_id + '/repeat' : 'searches/release',
      undefined,
      item ? {} : { keyword },
    )
    if (disposed) return
    if (!/^[A-Za-z0-9_-]{1,128}$/.test(result.search_id || '')) throw new Error('未能获取搜索任务')
    if (item) updateSearchResult(cache, item.search_id, result.search_id)
    await cache.cancelQueries({ queryKey: taskKey })
    if (disposed) return
    cache.setQueryData<PendingSearch[]>(taskKey, (old = []) => [
      { search_id: result.search_id, title: keyword },
      ...old.filter((row) => row.search_id !== result.search_id),
    ])
    // Continue straight to the requested search without stealing a later query.
    if (startPath === route.fullPath && word.value === originalWord) {
      await router.push(resultsLink(result.search_id))
    } else void refreshTasks()
  } catch (e) {
    message.value = (e as Error).message
  } finally {
    operation.value = undefined
    repeating.value = ''
  }
}
async function deleteRecord() {
  if (!remove.value || busy.value) return
  const id = remove.value.search_id
  operation.value = 'delete'
  message.value = ''
  try {
    await request('searches/' + id + '/delete', undefined, {})
    updateSearchResult(cache, id)
    cache.removeQueries({ queryKey: ['resources', id] })
    await Promise.all([
      cache.invalidateQueries({ queryKey: ['upgrades'] }),
      cache.invalidateQueries({ queryKey: ['searches'] }),
    ])
    if (!disposed && data.value && data.value.page < page.value)
      await router.replace({ query: { page: String(data.value.page) } })
    remove.value = undefined
  } catch (e) {
    message.value = (e as Error).message
  } finally {
    operation.value = undefined
  }
}
</script>
<template>
  <section ref="archive" class="inner search-archive">
    <div class="kicker">{{ data?.indexer || '索引器' }} · 按发布名查找</div>
    <div class="archive-head">
      <h1>资源搜索</h1>
      <RouterLink v-if="allowed('我的媒体库')" class="link" to="/upgrade"><Layers />版本升级</RouterLink>
    </div>
    <form class="release-search" @submit.prevent="submit()">
      <Magnifier />
      <input
        ref="input"
        type="text"
        aria-label="按发布名查找"
        autocomplete="off"
        maxlength="250"
        placeholder="片名或发布名"
        v-model="word"
      />
      <button
        type="button"
        v-if="word"
        aria-label="清除"
        @click="() => { word = ''; input?.focus() }"
      >
        <X />
      </button>
      <button class="go" :disabled="!word.trim() || busy">{{ operation === 'submit' ? '提交中…' : '搜索' }}</button>
    </form>
    <p role="alert" v-if="message && !remove">{{ message }}</p>
    <div class="archive-head">
      <h2>搜索历史</h2>
      <small>仅自己可见</small>
    </div>
    <article v-for="task in running" :key="task.search_id" class="spec pending">
      <RouterLink :to="resultsLink(task.search_id)" :data-search="task.search_id">
        <span>
          <strong :title="task.title"><ResourceReleaseName :name="task.title" /></strong>
          <small>搜索中<span v-if="task.started_at"> · {{ task.started_at }}</span></small>
        </span>
        <ChevronRight />
      </RouterLink>
    </article>
    <template v-if="saved.length || (data && data.pages > 1)">
      <article v-for="search in saved" :key="search.search_id" class="spec">
        <RouterLink :to="resultsLink(search.search_id)" :data-search="search.search_id">
          <span>
            <strong :title="search.keyword || search.title"><ResourceReleaseName :name="search.keyword || search.title" /></strong>
            <small class="counts">
              <span>{{ search.search_time }}</span>
              <span>{{ search.site_count }} 个站点 · {{ search.torrent_count }} 条资源</span>
            </small>
          </span>
          <ChevronRight />
        </RouterLink>
        <button
          class="small"
          :aria-label="(repeating === search.search_id ? '正在重新搜索 ' : '重新搜索 ') + search.title"
          title="重新搜索"
          :disabled="busy"
          @click="submit(search)"
        >
          <LoadingStatus v-if="repeating === search.search_id" icon-only label="正在重新搜索" />
          <RefreshCw v-else />
        </button>
        <button
          class="small"
          :aria-label="'删除记录 ' + search.title"
          title="删除记录"
          :disabled="busy"
          @click="() => { message = ''; remove = search }"
        >
          <Trash2 />
        </button>
      </article>
      <div class="pager" v-if="data && data.pages > 1">
        <RouterLink
          v-if="data.page > 1"
          class="small"
          aria-label="上一页"
          :to="{ query: { page: data.page - 1 } }"
        >
          <ArrowLeft />
        </RouterLink>
        {{ data.page }} / {{ data.pages }}
        <RouterLink
          v-if="data.page < data.pages"
          class="small"
          aria-label="下一页"
          :to="{ query: { page: data.page + 1 } }"
        >
          <ArrowRight />
        </RouterLink>
      </div>
    </template>
    <Notice
      v-if="historyError || !hasRecords"
      :class="{ compact: hasRecords }"
      loading-label="正在加载搜索记录"
      :busy="retrying || (!historyError && (isFetching || loadingTasks))"
      :error="historyError"
      empty="暂无搜索记录"
      @retry="retryHistory"
    />
    <ResourceModal v-if="remove" title="删除这条搜索记录？" @close="!busy && (remove = undefined)">
      <strong class="archive-name"><ResourceReleaseName :name="remove.keyword || remove.title" /></strong>
      <p>本次搜索的 {{ remove.torrent_count }} 条资源结果也会删除。下载任务和文件不受影响。</p>
      <p role="alert" v-if="message">{{ message }}</p>
      <div class="archive-head">
        <button class="link" :disabled="busy" @click="remove = undefined">取消</button>
        <button class="primary" :disabled="busy" @click="deleteRecord">{{ busy ? '删除中…' : '确认删除' }}</button>
      </div>
    </ResourceModal>
  </section>
</template>
<style scoped>
.search-archive {
  font-size: var(--text-body);
  font-variant-numeric: tabular-nums;
}
.archive-head h1 { font: var(--page-heading); margin: 0 }
.archive-head,
.release-search,
.spec a {
  display: flex;
  align-items: center;
  gap: 12px;
  justify-content: space-between;
}
.archive-head {
  flex-wrap: wrap;
  margin-bottom: 14px;
}
h2 {
  font-size: 1.5rem;
}
.release-search {
  border-radius: 14px;
  background: var(--wash);
  padding: 5px 16px;
  color: var(--quiet);
  margin: 18px 0 clamp(24px, 3vw, 36px);
}
.release-search:focus-within {
  outline: 2px solid var(--focus);
  outline-offset: 2px;
}
.release-search input {
  flex: 1;
  min-width: 0;
  font: inherit;
  font-size: max(1rem, 16px);
  color: var(--ink);
  outline: none;
}
.release-search button {
  min-height: 44px;
  min-width: 44px;
  flex: none;
}
.release-search input::placeholder {
  color: var(--quiet);
  opacity: 1;
}
.release-search .go {
  color: var(--ink);
  font-weight: 600;
}
.release-search .go:disabled {
  color: var(--quiet);
  opacity: 1;
  font-weight: 400;
}
[role='alert'] { color: var(--danger) }
.spec {
  display: flex;
  align-items: center;
  gap: 3px;
  padding-block: 12px;
}
.spec a {
  flex: 1;
  min-height: 44px;
  min-width: 0;
  text-align: left;
}
.spec a:hover,
.spec button:enabled:hover,
.release-search button:enabled:hover {
  color: var(--signal);
}
.spec button:last-child:enabled:hover { color: var(--danger) }
.search-archive .small {
  width: 44px;
  height: 44px;
}
.spec button {
  color: var(--quiet);
}
.spec strong {
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
  font-size: var(--text-title);
  line-height: 1.4;
  font-weight: 600;
}
.pending small,
.counts {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 2px 12px;
}
.pending small {
  color: var(--signal);
}
.pending small span {
  color: var(--quiet);
}
.archive-name {
  overflow-wrap: anywhere;
}
p {
  font-size: var(--text-secondary);
  color: var(--quiet);
  margin-block: 18px;
}
.archive-head .primary {
  background: var(--danger);
  color: var(--paper);
}
.archive-head .link {
  min-height: 44px;
}
@media (max-width: 600px) {
  .spec strong { font-size: var(--text-body) }
  .spec a > svg {
    display: none;
  }
  .release-search {
    gap: 7px;
    padding-inline: 10px;
  }
}
.spec span {
  min-width: 0;
  overflow-wrap: anywhere;
}
small {
  display: block;
  font-size: var(--text-meta);
  margin-top: 4px;
  font-weight: 400;
}
</style>
