<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref, watch, nextTick } from 'vue'
import { useRouter, useRoute } from 'vue-router'
import { ArrowUpRight, Search, History } from '@lucide/vue'
import { allowed, session, title, validFilmId, type Film } from './api'
import { filmTarget, resourceLabels } from './filmCommands'
import { destinations, filmSearch, resourceHistory, shortcuts, recentPages } from './pages'
import { useQueue, destination, description, jobTitle } from './queue'
import { lookup, searchNotice, type LibraryHits } from './filmLookup'
import { searchFormats, type ListFormats } from './library'
import FilmListFormats from './FilmListFormats.vue'
import FilmEntry from './FilmEntry.vue'
import FilmLayout from './FilmLayout.vue'
import { useFilmLayout } from './filmLayout'
import { useResourceSearch } from './resourceSearch'

const props = defineProps<{ context?: Film }>()
const emit = defineEmits<{ close: []; theme: []; details: [item: Film];manage:[item:Film] }>()
const router = useRouter()
const route = useRoute()
const {
  rows,
  control,
  query: { error: queueError },
} = useQueue()
const value = ref(''),
  cursor = ref(0)
const word = computed(() => value.value.trim())
const source = ref(session.source)
try {
  const pref = localStorage.getItem('SearchSource')
  if (pref === 'tmdb' || pref === 'douban') source.value = pref
} catch {}
const results = ref<Film[]>([])
const matches = ref<HTMLElement>()
const list = useFilmLayout('quick-search')
const expanded = ref('')
const library = ref<LibraryHits>()
const canLibrary = allowed('我的媒体库')
const canOnline = allowed('资源搜索')
watch([word, source], () => {
  cursor.value = 0
  expanded.value = ''
})

// Changing TMDB/豆瓣 only invalidates online hits. A retry also keeps the other source intact.
function useQuickSource(scope: 'library' | 'online') {
  const online = scope === 'online'
  const loading = ref(false)
  const failure = ref('')
  const retries = ref(0)
  watch([word, () => online ? source.value : '', retries], ([term, provider, attempt], [, , previous], cleanup) => {
    if (online) results.value = []
    else library.value = undefined
    failure.value = ''
    loading.value = !!term && !term.startsWith('>') && (online ? canOnline && term.length >= 2 : canLibrary)
    if (!loading.value) return
    const controller = new AbortController()
    const { signal } = controller
    const timer = window.setTimeout(async () => {
      try {
        if (online) {
          const data = await lookup<{ items: Film[] }>('online', { q: term, source: provider }, signal)
          if (!signal.aborted) results.value = data.items.filter((i) => validFilmId(i.tmdbid))
        } else {
          const data = await lookup<LibraryHits>('library', { q: term, page_size: '4' }, signal)
          if (!signal.aborted) library.value = data
        }
      } catch (e) {
        if (!signal.aborted) failure.value = (e as Error).message
      } finally {
        if (!signal.aborted) loading.value = false
      }
    }, attempt === previous ? 200 : 0)
    cleanup(() => {
      clearTimeout(timer)
      controller.abort()
    })
  })
  return { loading, failure, retry: () => { if (failure.value) retries.value++ } }
}
const localSearch = useQuickSource('library')
const onlineSearch = useQuickSource('online')
const pending = computed(() => localSearch.loading.value || onlineSearch.loading.value)
const searchError = computed(() => {
  const local = localSearch.failure.value
  const online = onlineSearch.failure.value
  if (local === online) return local
  return [
    local && '片库 · ' + local,
    online && (source.value === 'tmdb' ? 'TMDB' : '豆瓣') + ' · ' + online,
  ].filter(Boolean).join('　')
})
function retrySearch() {
  localSearch.retry()
  onlineSearch.retry()
}

const searches = useResourceSearch()
const contextTarget = computed(() => filmTarget(props.context))
const contextSearch = computed(() => contextTarget.value && searches.state(contextTarget.value))
type Choice = {
  key?: string
  command?: string
  disabled?: boolean
  group?: string
  name: string
  sub?: string
  item?: Film
  number?: number
  formats?: ListFormats
  search?: boolean
  run: () => void
}
const choices = computed<Choice[]>(() => {
  const needle = word.value.replace(/^>/, '').trim().toLowerCase()
  const context = props.context
  const target = contextTarget.value
  const result = contextSearch.value
  const labels = resourceLabels(context?.season ? target?.season : undefined, target?.episode)
  const scope=target?[target.title,target.season?'第 '+target.season+' 季':''].filter(Boolean).join(' · '):''
  const jump = (path: string, query?: Record<string, string>) => () => {
    emit('close')
    router.push({ path, query })
  }
  const queueItems =
    allowed('下载管理') && needle
      ? rows.value
          .filter((t) => [t.name, t.title, t.episode].join(' ').toLowerCase().includes(needle))
          .slice(0, 4)
      : []
  const active = route.path === '/downloads' ? rows.value.find((t) => t.id === route.query.id) : undefined
  const recent = !word.value ? recentPages() : []
  const pageCommand = (page: (typeof destinations)[number]) => ({
    key: page.path, name: page.name, command: page.alias, run: jump(page.path),
  })
  const commands: Choice[] = [
    ...(context ? [{ name: '影片详情', sub: title(context), run: () => emit('details', context) }] : []),
    ...(context&&target&&allowed('订阅管理')?[{name:'管理订阅',sub:scope,run:()=>emit('manage',context)}]:[]),
    ...(target && canOnline ? [{
      command: '查找资源',
      name: result?.id ? labels.result : result?.busy ? '提交中…' : labels.action,
      sub: scope + (target.episode ? ' · 第 ' + target.episode + ' 集' : ''),
      disabled: result?.busy,
      run: result?.id ? jump('/resources/' + result.id) : () => searches.find(target),
    }] : []),
    ...(context?.tmdbid && allowed('资源搜索') && allowed('我的媒体库') && context.local
      ? [{ key: 'upgrade:' + context.key, name: '版本升级', sub: title(context), run: jump('/upgrade', { key: context.key }) }]
      : []),
    ...(active &&
    !active.nomenu &&
    !queueError.value &&
    ['Stoped', 'Seeding', 'Downloading'].includes(active.state)
      ? [
          {
            name: active.state === 'Stoped' ? '继续任务' : '暂停任务',
            sub: jobTitle(active),
            run: () => {
              emit('close')
              control(active)
            },
          },
        ]
      : []),
    ...(allowed('下载管理')
      ? [{ name: '下载管理', command: '正在下载、队列、做种和下载历史', run: jump('/downloads') }]
      : []),
    ...queueItems.map((t) => ({
      key: 'job:' + t.id,
      name: jobTitle(t),
      sub: description(t) + ' · ' + t.name,
      run: () => {
        emit('close')
        router.push(destination(t))
      },
    })),
    ...recent.map(pageCommand),
    ...(allowed('探索')
      ? [{ name: '定制首页', command: '栏目与海报密度', run: jump('/discover', { customize: '1' }) }]
      : []),
    ...destinations.filter(page => !recent.some(p => p.path === page.path)).map(pageCommand),
    {
      name: '切换明暗主题',
      command: '外观',
      run: () => {
        emit('theme')
        emit('close')
      },
    },
    ...shortcuts.map(([, name, path]) => ({
      name,
      run: () => { emit('close'); router.push(path) },
    })),
  ]
  const filtered = commands.filter(x => ((x.command || '') + x.name + (x.sub || '')).toLowerCase().includes(needle))
  if (!word.value || word.value.startsWith('>')) return filtered
  const film = (item: Film, index: number): Choice => ({
    number: index + 1,
    name: title(item),
    sub: [
      item.type === 'TV' ? '剧集' : '电影',
      item.year,
      item.spec_episode && 'E' + String(item.spec_episode).padStart(2, '0'),
    ].filter(Boolean).join(' · '),
    formats: searchFormats(item),
    item,
    run: () => emit('details', item),
  })
  const owned = library.value?.items || []
  const entries = owned.map(film)
  if (entries.length && library.value) {
    entries[0].group = library.value.total == null ? '我的片库' : '我的片库 · ' + library.value.total
    entries.push({
      name: '查看全部馆藏结果',
      sub: '片库',
      search: true,
      run: () => {
        emit('close')
        router.push({ path: '/library', query: { q: word.value } })
      },
    })
  }
  if (filmSearch.visible) {
    const seen = new Set(owned.map((i) => i.key))
    const online = results.value
      .filter((i) => !seen.has(i.key))
      .slice(0, 5)
      .map(film)
    online.push({
      name: '查看全部影视结果',
      sub: source.value === 'tmdb' ? 'TMDB' : '豆瓣',
      search: true,
      run: () => {
        emit('close')
        router.push({ path: filmSearch.path, query: { q: word.value, source: source.value } })
      },
    })
    online[0].group = '探索更多'
    entries.push(...online)
    entries.push({
      name: '按发布名查找资源',
      sub: '索引器 · ' + word.value,
      run: jump('/resources', { q: word.value }),
    })
  }
  return [...entries, ...filtered]
})
watch(choices, (list) => {
  if (cursor.value >= list.length) cursor.value = 0
})
function key(e: KeyboardEvent) {
  if (e.isComposing || e.keyCode === 229) return
  if (e.key === 'Enter') {
    e.preventDefault()
    choices.value[cursor.value]?.run()
  }
  if (choices.value.length && ['ArrowDown', 'ArrowUp'].includes(e.key)) {
    e.preventDefault()
    cursor.value =
      (cursor.value + choices.value.length + (e.key === 'ArrowDown' ? 1 : -1)) % choices.value.length
    if (list.value) expanded.value = choices.value[cursor.value].item?.key ?? ''
    nextTick(() => matches.value?.querySelector('[data-current]')?.scrollIntoView({ block: 'nearest' }))
  }
}
</script>
<template>
  <div class="palette">
    <div class="query">
      <Search /><input
        v-model="value"
        type="search"
        maxlength="120"
        aria-label="搜索与命令"
        :placeholder="canLibrary || canOnline ? '搜影片或命令' : '搜索页面和命令'"
        @keydown="key"
      />
      <button
        v-if="allowed('资源搜索')"
        class="provider"
        aria-label="切换来源"
        @click="source = source === 'tmdb' ? 'douban' : 'tmdb'"
      >
        {{ source === 'tmdb' ? 'TMDB' : '豆瓣' }}
      </button>
      <button v-if="canOnline" class="small" aria-label="资源搜索历史" title="资源搜索历史"
              @click="emit('close'); router.push(resourceHistory.path)"><History /></button>
      <button aria-label="关闭搜索" @click="emit('close')"><kbd>esc</kbd></button>
    </div>
    <div class="matches" ref="matches" :class="{ 'film-cards': !list && choices[0]?.item }">
      <p v-if="contextSearch?.error" class="result-note" role="alert">{{ contextSearch.error }}</p>
      <p v-if="!pending && !choices.length && !searchError && !searchNotice(library)" class="empty">没有匹配的结果</p>
      <template v-for="(choice, n) in choices" :key="choice.item?.key || choice.key || choice.command || choice.name">
        <div v-if="choice.group" class="result-group">
          {{ choice.group }}
          <FilmLayout v-if="n === 0 && choice.item" v-model="list" />
        </div>
        <FilmEntry v-if="choice.item" direct :film="choice.item" :number="choice.number || 1"
          :summary="choice.sub" :aria-description="choice.formats?.label" :cards="!list"
          :active="list ? expanded === choice.item.key : cursor === n"
          :data-current="cursor === n || undefined" @click="choice.run" @pointermove="cursor = n">
          <template v-if="choice.formats" #marks>
            <FilmListFormats :formats="choice.formats" />
          </template>
        </FilmEntry>
        <button v-else class="hint" :disabled="choice.disabled" :class="{ active: cursor === n }" :data-current="cursor === n || undefined"
          @click="choice.run" @pointermove="cursor = n">
          <Search v-if="choice.search" />
          <strong>{{ choice.name }}</strong>
          <small v-if="choice.sub">{{ choice.sub }}</small>
          <ArrowUpRight />
        </button>
      </template>
      <p v-if="pending" class="result-note"><LoadingStatus label="正在搜索影片" /></p>
      <p v-else-if="searchError" class="result-note" role="status">
        {{ searchError }} <button class="link" @click="retrySearch">重试</button>
      </p>
      <p v-else-if="searchNotice(library)" class="result-note" role="status">{{ searchNotice(library) }}</p>
    </div>
  </div>
</template>

<style scoped>
.matches.film-cards { row-gap: 10px; padding-inline: 14px }
.matches.film-cards > :not(.entry-wrap) { grid-column: 1 / -1 }
.matches > .entry-wrap:has(.pick-trigger[data-current]) { background: var(--wash) }
.result-group,
.result-note {
  padding: 10px 14px 5px;
  color: var(--quiet);
  font-size: 13px;
}
.result-group {
  display: flex;
  justify-content: space-between;
  align-items: center;
  font-weight: 650;
}
.result-note .link {
  color: var(--signal);
  margin-inline-start: 6px;
  font-size: inherit;
}
.result-group:not(:first-child) {
  margin-top: 6px;
  border-top: 1px solid var(--line);
}
</style>
