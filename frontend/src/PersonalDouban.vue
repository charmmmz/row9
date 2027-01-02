<script setup lang="ts">
import { onBeforeUnmount, ref } from 'vue'
import { useQueryClient } from '@tanstack/vue-query'
import { ArrowUpRight, ChevronRight, RefreshCw } from '@lucide/vue'
import { request, type Film } from './api'
import DoubanConnection from './DoubanConnection.vue'
import LoadingStatus from './LoadingStatus.vue'
import Poster from './Poster.vue'

type Card = { id: string; title: string; date: string; image: string }
type Library = {
  version: number; account?: string; wishes: boolean; ratings: boolean
  updated?: number; items: Card[]; more: boolean
}
type Action = 'load' | 'wishes' | 'ratings' | 'refresh' | 'more'
const emit = defineEmits<{ details: [film: Film] }>()
const endpoint = 'activity/watched/douban/library'
const cache = useQueryClient()
const link = ref('')
const revision = ref(0)
const library = ref<Library>()
const busy = ref('')
const error = ref('')
const failed = ref('')
const switches = [
  { id: 'wishes', title: '同步想看', detail: '仅自己可见，不会自动订阅或下载。' },
  { id: 'ratings', title: '读取我的评分', detail: '打开最新票根时读取豆瓣评分，保留手动评分和短评。' },
] as const
let generation = 0
onBeforeUnmount(() => { generation++ })

function connected(value: string) {
  generation++
  link.value = value
  library.value = undefined
  busy.value = error.value = failed.value = ''
  if (value) void update('load')
  else void cache.invalidateQueries({ queryKey: ['activity'] })
}

async function update(action: Action) {
  if (busy.value || !link.value) return
  const stamp = generation
  const current = library.value
  const changing = action === 'wishes' || action === 'ratings'
  const body = { version: current?.version, connection: link.value }
  busy.value = action
  error.value = failed.value = ''
  try {
    const result = await request<Library>(endpoint, undefined, action === 'load' ? undefined :
      changing ? { ...body, action: 'settings', wishes: action === 'wishes' ? !current?.wishes : current?.wishes,
        ratings: action === 'ratings' ? !current?.ratings : current?.ratings } : { ...body, action })
    if (stamp !== generation) return
    library.value = result
    if (changing) void cache.invalidateQueries({ queryKey: ['activity'] })
    if (result.wishes && (action === 'wishes' || (action === 'load' &&
        (!result.updated || Date.now()/1000 - result.updated >= 21600)))) {
      busy.value = ''
      await update('refresh')
    }
  } catch (e) {
    if (stamp === generation) error.value = (e as Error).message
  } finally {
    if (stamp === generation) busy.value = ''
  }
}

async function open(card: Card) {
  if (busy.value) return
  const stamp = generation
  busy.value = card.id
  failed.value = error.value = ''
  try {
    const film = await request<Film>(endpoint + '/' + card.id)
    if (stamp === generation) emit('details', film)
  } catch (e) {
    if (stamp !== generation) return
    failed.value = card.id
    error.value = (e as Error).message
  } finally {
    if (stamp === generation) busy.value = ''
  }
}
</script>

<template>
  <section class="personal">
    <small v-if="library?.account">{{ library.account }}</small>
    <DoubanConnection settings :key="revision" @change="connected" />
    <LoadingStatus v-if="busy === 'load' && !library" label="正在读取同步设置" />
    <template v-if="link && library">
      <button v-for="option in switches" :key="option.id" role="switch" class="r9-entry"
        :aria-checked="library[option.id]" :aria-label="option.title" :disabled="!!busy" @click="update(option.id)">
        <span>{{ option.title }}<span class="hint">{{ option.detail }}</span></span>
        <small v-if="busy === option.id">保存中…</small><span class="switch" />
      </button>
    </template>
    <div v-if="error && !failed" role="alert" class="notice">
      {{ error }} <button class="link" @click="revision++">重新检查</button>
    </div>
    <template v-if="library?.wishes">
      <div class="title">
        <h3>我的想看</h3>
        <small v-if="library.updated">更新于 {{ new Date(library.updated * 1000).toLocaleString('zh-CN',
          { month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit' }) }}</small>
        <button class="link" :disabled="!!busy" @click="update('refresh')">
          <RefreshCw />{{ busy === 'refresh' ? '刷新中…' : '刷新' }}
        </button>
      </div>
      <div v-for="card in library.items" :key="card.id">
        <button :disabled="!!busy" class="wish" @click="open(card)">
          <Poster :src="card.image" />
          <span>{{ card.title }}<small v-if="card.date">{{ card.date }} 想看</small></span>
          <small v-if="busy === card.id">正在打开…</small><ChevronRight v-else />
        </button>
        <div v-if="failed === card.id" class="notice" role="alert">
          {{ error }} <a :href="'https://movie.douban.com/subject/' + card.id + '/'" target="_blank"
            rel="noopener noreferrer" class="link">豆瓣<ArrowUpRight /></a>
        </div>
      </div>
      <button v-if="library.more" class="link" :disabled="!!busy" @click="update('more')">
        {{ busy === 'more' ? '载入中…' : '载入更多' }}
      </button>
      <p v-else-if="!library.items.length && !busy && !error">暂时没有想看的影片</p>
    </template>
  </section>
</template>

<style scoped>
.personal {min-width:0}
.title,.wish,.link {display:flex;align-items:center;gap:10px}
.title {flex-wrap:wrap;margin:24px 0 10px}
.title h3 {margin:0;font-size:17px;color:var(--ink);display:flex;align-items:center;gap:8px}
.title .link,.switch {margin-left:auto}
.personal small,.personal p,.hint {color:var(--quiet);font-size:13px;line-height:1.6}
.hint {display:block;margin-top:4px;font-weight:400}
.personal p,.notice {margin:10px 0;font-size:14px;line-height:1.6}
.personal :deep(.connection) {padding:2px 0 12px}
.personal :deep(.connected) {margin-right:auto}
.link {display:inline-flex;min-height:40px;gap:5px;font-size:14px}
.personal svg {width:16px;height:16px;flex:none}
.wish {width:100%;padding:12px 0;gap:14px;border-bottom:1px solid var(--line);text-align:left}
.wish > :first-child {width:46px;height:68px;border-radius:6px;object-fit:cover;flex:none}
.wish > span:nth-child(2) {flex:1;min-width:0;overflow-wrap:anywhere;font-weight:600;line-height:1.35}
.wish small {display:block;font-weight:400;margin-top:4px}
.wish svg {color:var(--quiet)}
.wish:hover {color:var(--signal)}
</style>
