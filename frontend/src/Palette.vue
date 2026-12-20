<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref, watch, nextTick, onUnmounted } from 'vue'
import { useRouter, useRoute } from 'vue-router'
import { ArrowUpRight, Command, Search, ArrowUp, ArrowDown, History } from '@lucide/vue'
import { allowed, request, session, title, validFilmId, type Film } from './api'
import {filmTarget} from './filmCommands'
import { destinations, filmSearch, resourceHistory, shortcuts, recentPages } from './pages'
import { useQueue, destination, description, jobTitle } from './queue'
import { lookup, searchNotice, type LibraryHits } from './filmLookup'
import { searchFormats, type ListFormats } from './library'
import FilmListFormats from './FilmListFormats.vue'
import FilmEntry from './FilmEntry.vue'
import FilmLayout from './FilmLayout.vue'
import { useFilmLayout } from './filmLayout'
import ResourceSubmitted from './ResourceSubmitted.vue'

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
  cursor = ref(0),
  libraryError = ref(''),
  onlineError = ref(''),
  pending = ref(0)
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
let timer: number
let controller: AbortController | undefined
function cancel() {
  clearTimeout(timer)
  controller?.abort()
}
watch([word, source], ([term, provider]) => {
  cancel()
  cursor.value = 0
  expanded.value = ''
  libraryError.value = onlineError.value = ''
  library.value = undefined
  results.value = []
  pending.value = 0
  if (!term || term.startsWith('>')) return
  const online = canOnline && term.length >= 2
  pending.value = Number(canLibrary) + Number(online)
  const { signal } = (controller = new AbortController())
  timer = window.setTimeout(() => {
    const done = () => {
      if (!signal.aborted) pending.value--
    }
    if (canLibrary) {
      lookup<LibraryHits>('library', { q: term, page_size: '4' }, signal)
        .then((data) => {
          if (!signal.aborted) library.value = data
        })
        .catch((e) => {
          if (!signal.aborted) libraryError.value = e.message
        })
        .finally(done)
    }
    if (online) {
      lookup<{ items: Film[] }>('online', { q: term, source: provider }, signal)
        .then((data) => {
          if (!signal.aborted) results.value = data.items.filter((i) => validFilmId(i.tmdbid))
        })
        .catch((e) => {
          if (!signal.aborted) onlineError.value = e.message
        })
        .finally(done)
    }
  }, 200)
})
const looking=ref(false),findError=ref(''),submittedSearch=ref('')
onUnmounted(cancel)
async function find(item:Film){
  const params=filmTarget(item)
  if(!canOnline||!params||looking.value)return
  looking.value=true
  findError.value=''
  submittedSearch.value=''
  try {
    const result=await request<{search_id:string}>('searches',undefined,params)
    submittedSearch.value=result.search_id
  }catch(e){findError.value=(e as Error).message}
  finally{looking.value=false}
}
type Choice = {
  group?: string
  name: string
  sub: string
  item?: Film
  number?: number
  formats?: ListFormats
  search?: boolean
  run: () => void
}
const choices = computed<Choice[]>(() => {
  const needle = word.value.replace(/^>/, '').trim().toLowerCase()
  const context = props.context
  const target=filmTarget(context)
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
  const commands: Choice[] = [
    ...(context ? [{ name: '影片详情', sub: title(context), run: () => emit('details', context) }] : []),
    ...(context&&target&&allowed('订阅管理')?[{name:'管理订阅',sub:scope,run:()=>emit('manage',context)}]:[]),
    ...(context&&target&&canOnline?[{name:'查找资源',sub:scope+(target.episode?' · 第 '+target.episode+' 集':''),run:()=>find(context)}]:[]),
    ...(context?.tmdbid && allowed('资源搜索') && allowed('我的媒体库') && context.local
      ? [{ name: '版本升级', sub: title(context), run: jump('/upgrade', { key: context.key }) }]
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
      ? [{ name: '下载管理', sub: '队列、做种和下载历史', run: jump('/downloads') }]
      : []),
    ...queueItems.map((t) => ({
      name: jobTitle(t),
      sub: description(t) + ' · ' + t.name,
      run: () => {
        emit('close')
        router.push(destination(t))
      },
    })),
    ...(!word.value ? recentPages().map((p) => ({ name: p.name, sub: '最近访问', run: jump(p.path) })) : []),
    ...(allowed('探索')
      ? [{ name: '定制首页', sub: '栏目与海报密度', run: jump('/discover', { customize: '1' }) }]
      : []),
    ...destinations.map((page) => ({
      name: page.name,
      sub: '前往页面',
      run: () => {
        emit('close')
        router.push(page.path)
      },
    })),
    {
      name: '切换明暗主题',
      sub: '外观',
      run: () => {
        emit('theme')
        emit('close')
      },
    },
    ...shortcuts.map(([, name, path]) => ({
      name, sub: '快捷入口',
      run: () => { emit('close'); router.push(path) },
    })),
  ]
  const filtered = commands.filter(
    (x) =>
      (x.name + x.sub).toLowerCase().includes(needle) &&
      (x.sub !== '前往页面' || !commands.some((c) => c.name === x.name && c.sub === '最近访问')),
  )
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
function select(choice: Choice, index: number) {
  cursor.value = index
  if (!choice.item || !list.value || expanded.value === choice.item.key) choice.run()
  else expanded.value = choice.item.key
}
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
        :placeholder="canLibrary || canOnline ? '搜影片，> 查命令' : '搜索页面和命令'"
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
      <p v-if="looking" class="result-note"><LoadingStatus label="正在提交资源搜索" /></p>
      <ResourceSubmitted :id="submittedSearch" inline />
      <p v-if="findError" class="result-note" role="alert">{{findError}}</p>
      <p v-if="!looking && !pending && !choices.length && !libraryError && !onlineError" class="empty">没有匹配的结果</p>
      <p v-if="libraryError || searchNotice(library)" class="result-note" role="status">
        {{ libraryError || searchNotice(library) }}
      </p>
      <template v-for="(choice, n) in choices" :key="choice.item?.key || choice.name">
        <div v-if="choice.group" class="result-group">
          {{ choice.group }}
          <FilmLayout v-if="n === 0 && choice.item" v-model="list" />
        </div>
        <FilmEntry v-if="choice.item" :film="choice.item" :number="choice.number || 1"
          :summary="choice.sub" :aria-description="choice.formats?.label" :cards="!list"
          :active="list ? expanded === choice.item.key : cursor === n"
          :data-current="cursor === n || undefined" @click="select(choice, n)" @pointermove="cursor = n">
          <template v-if="choice.formats" #marks>
            <FilmListFormats :formats="choice.formats" />
          </template>
        </FilmEntry>
        <button v-else class="hint" :class="{ active: cursor === n }" :data-current="cursor === n || undefined"
          @click="choice.run" @pointermove="cursor = n">
          <Search v-if="choice.search" /><Command v-else />
          <strong>{{ choice.name }}</strong>
          <small>{{ choice.sub }}</small>
          <ArrowUpRight />
        </button>
      </template>
      <p v-if="onlineError" class="result-note" role="status">{{ onlineError }}</p>
      <p v-if="!looking && pending" class="result-note"><LoadingStatus label="正在搜索影片" /></p>
    </div>
    <div class="shortcuts"><ArrowUp /><ArrowDown /> 选择 <kbd>Enter</kbd> 打开</div>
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
.result-group:not(:first-child) {
  margin-top: 6px;
  border-top: 1px solid var(--line);
}
</style>
