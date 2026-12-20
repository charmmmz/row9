<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { ArrowRight, ChevronLeft, Folder, Disc3, FileVideo } from '@lucide/vue'
import { allowed, request, session, type Film } from './api'
import { bytes } from './queue'
import Notice from './Notice.vue'
import Poster from './Poster.vue'
import { useRoute } from 'vue-router'
import FileActions from './FileActions.vue'
import UnknownFiles from './UnknownFiles.vue'
import RecentTransfers from './RecentTransfers.vue'
import { reviewEpisode, reviewQuery } from './reviewSelection'
type Entry = { name: string; key: string; kind: 'disc' | 'video' | 'folder'; size: number }
type Root = { id: string; name: string; free: number }
type Listing = {
  sources: Root[]
  source: string
  targets: Record<string, Root[]>
  folder: string
  entries: Entry[]
}
type Plan = {
  ticket: string
  mode: string
  required: number
  title: string
  year?: string
  entries: {
    source: string
    dest: string
    episode: string
    skipped: boolean
    count: number
    size: number
    conflict: boolean
  }[]
}
const route = useRoute()
const reviews = ref<Record<string,{id:number;revision:number}>>({})
const locating = ref(!!route.query.from && !!route.query.ids && session.admin)
const tabs = { files: '文件', history: '整理记录', unknown: '未识别' }
const tab = computed(() => {
  if (!session.admin) return 'history'
  const key = route.query.tab
  return key === 'unknown' || key === 'history' ? key : 'files'
})
const historyTotal = ref<number>()
const locateError = ref('')
const cache = useQueryClient()
const panel = ref<HTMLElement>()
const fields = ref<HTMLElement>()
const folder = ref('.'),
  source = ref(''),
  target = ref(''),
  chosen = ref<string[]>([]),
  q = ref('')
const kind = ref('TV'),
  season = ref(1),
  offset = ref(1),
  method = ref('link'),
  clash = ref('skip'),
  subtitles = ref(true)
const mid = ref(''),
  matches = ref<Film[]>([]),
  term = ref(''),
  title = ref(''),
  episodes = ref<Record<string, number>>({})
const pending = ref(false),
  plan = ref<Plan>(),
  message = ref(''),
  submitted = ref<{ submitted: number; task: number }>()
const { data, isFetching, error, refetch } = useQuery({
  queryKey: computed(() => ['file-browser', source.value, folder.value] as const),
  queryFn: ({ signal, queryKey: [, source, folder] }) =>
    request<Listing>('files/browse', signal, { source, folder }),
  enabled: computed(() => tab.value === 'files' && !locating.value),
  staleTime: 0,
})
const items = computed(
  () => data.value?.entries.filter((r) => r.name.toLowerCase().includes(q.value.toLowerCase())) || [],
)
const selected = computed(() => data.value?.entries.filter((v) => chosen.value.includes(v.key)) || [])
const videos = computed(() => items.value.filter((i) => i.kind === 'video').map((v) => v.key))
const targets = computed(() => data.value?.targets[kind.value] || [])
const disk = computed(() => targets.value.find((r) => r.id === target.value) || targets.value[0])
const canSubmit = computed(() => !!plan.value?.entries.some((r) => !r.skipped))
watch(
  [plan, submitted],
  ([preview, done]) => {
    if (preview || done) panel.value?.scrollIntoView({ block: 'start' })
  },
  { flush: 'post' },
)
function remap() {
  episodes.value = Object.fromEntries(selected.value.map((t, i) => [t.key, Number(offset.value) + i]))
}
// A batch can be selected before the directory listing arrives.
watch([() => JSON.stringify(selected.value.map((entry) => entry.key)), offset], remap)
watch(kind, () => {
  matches.value = []
  mid.value = ''
  title.value = ''
  target.value = ''
})
function enter(path: string, root?: string) {
  reviews.value={}
  chosen.value = []
  folder.value = path
  q.value = ''
  message.value = ''
  mid.value = title.value = term.value = ''
  matches.value = []
  if (root) source.value = root
}
function select(t: Entry) {
  if (t.kind === 'folder') return enter(t.key)
  if (t.kind === 'disc') {
    kind.value = 'MOV'
    chosen.value = chosen.value.includes(t.key) ? [] : [t.key]
    return
  }
  if (chosen.value.length >= 80 && !chosen.value.includes(t.key)) {
    message.value = '每批最多整理 80 项'
    return
  }
  if (selected.value.some((r) => r.kind === 'disc')) chosen.value = []
  chosen.value = chosen.value.includes(t.key)
    ? chosen.value.filter((k) => k !== t.key)
    : [...chosen.value, t.key]
}
async function lookup() {
  if (!term.value.trim() || pending.value) return
  message.value = ''
  matches.value = []
  pending.value = true
  try {
    const res = await request<{ result: Film[] }>(
      'suggestions?source=tmdb&q=' + encodeURIComponent(term.value.trim()),
    )
    matches.value = res.result.filter(
      (t) => t.type === (kind.value === 'MOV' ? 'MOV' : 'TV') && /^\d+$/.test(String(t.tmdbid)),
    )
    if (!matches.value.length) message.value = '未找到匹配作品，可以输入 TMDB 编号。'
  } catch (e) {
    message.value = (e as Error).message
  } finally {
    pending.value = false
  }
}
const body = ref<Record<string, unknown>>({})
async function preview() {
  if (pending.value) return
  message.value = ''
  pending.value = true
  body.value = {
    source: data.value?.source,
    target: disk.value?.id,
    kind: kind.value,
    season: season.value,
    tmdbid: mid.value,
    method: method.value,
    clash: clash.value,
    subtitles: subtitles.value,
    files: selected.value.map((t) => ({ key: t.key, episode: episodes.value[t.key], review:reviews.value[t.key] })),
  }
  try {
    plan.value = await request<Plan>('files/preview', undefined, body.value)
  } catch (e) {
    message.value = (e as Error).message
  } finally {
    pending.value = false
  }
}
async function submit() {
  if (pending.value || !plan.value) return
  message.value = ''
  pending.value = true
  try {
    submitted.value = await request('files/commit', undefined, { ...body.value, ticket: plan.value.ticket })
    plan.value = undefined
    chosen.value = []
    cache.invalidateQueries({ queryKey: ['activity'] })
    cache.invalidateQueries({ queryKey: ['history'] })
  } catch (e) {
    message.value = (e as Error).message
  } finally {
    pending.value = false
  }
}
watch(
  () => route.fullPath,
  async (path) => {
    const { from, ids, revision } = route.query
    if (!session.admin) return
    if (tab.value !== 'files' || !ids || !from) {
      locating.value = false
      if (tab.value !== 'files') plan.value = submitted.value = undefined
      locateError.value = ''
      return
    }
    locateError.value = ''
    locating.value = true
    chosen.value = []
    plan.value = undefined
    try {
      const record = await request<{ folder: string; source: string; chosen: string[]; movie: boolean;reviews?:typeof reviews.value }>(
        'files/locate',
        undefined,
        { from, ids: String(ids).split(',').map(Number), revision: Number(revision), revisions:String(route.query.revisions||'').split(',').map(Number) },
      )
      if (route.fullPath !== path) return
      plan.value = submitted.value = undefined
      enter(record.folder, record.source)
      reviews.value=record.reviews||{}
      const episode = from === 'unknown' && reviewEpisode(record.chosen)
      kind.value = record.movie && !episode ? 'MOV' : 'TV'
      if (episode) {
        season.value = episode.season
        offset.value = episode.episode
      }
      chosen.value = record.chosen
    } catch (e) {
      if (route.fullPath === path) locateError.value = (e as Error).message
    } finally {
      if (route.fullPath === path) locating.value = false
    }
  },
  { immediate: true },
)
</script>
<template>
  <section class="r9-main fm" ref="panel">
    <RouterLink v-if="route.query.from === 'downloads' && allowed('下载管理')" class="link" to="/downloads">
      <ChevronLeft />返回下载管理
    </RouterLink>
    <RouterLink v-else-if="route.query.from === 'activity'" class="link" to="/activity">
      <ChevronLeft />返回动态
    </RouterLink>
    <RouterLink v-else-if="route.query.from === 'batch' && tab === 'files'" class="link"
      :to="{ path: '/files', query: { ...reviewQuery(route.query), issues: '1', tab: 'unknown' } }"
      ><ChevronLeft />返回勾选</RouterLink>
    <div class="r9-line fm-heading">
      <h1>{{ !session.admin ? '整理记录' : plan ? '核对整理' : '文件与整理' }}</h1>
      <RouterLink
        v-if="route.query.from === 'task'"
        class="link"
        :to="{ path:'/activity/issues',query:{...reviewQuery(route.query),task: route.query.ids} }"
        >返回原任务<ArrowRight
      /></RouterLink>
      <RouterLink v-else class="link" :to="{path:'/activity/issues',query:reviewQuery(route.query)}">{{route.query.issues || route.query.via === 'issues' ? '返回待处理' : '待处理'}}<ArrowRight /></RouterLink>
    </div>
    <div v-if="session.admin && !plan && !submitted" class="fm-tabs r9-section-tabs" role="group" aria-label="文件与整理">
      <button
        v-for="(name, key) in tabs"
        :key="key"
        :aria-pressed="tab === key"
        :disabled="pending || locating"
        @click="$router.push({ query: { ...route.query, tab: key === 'files' ? undefined : key } })"
      >
        {{ name }}
        <small v-if="key === 'history' && historyTotal != null">{{ historyTotal.toLocaleString('zh-CN') }}</small>
      </button>
    </div>
    <p role="alert" v-if="locateError">{{ locateError }}</p>
    <Notice loading-label="正在定位文件" v-if="locating" busy />
    <UnknownFiles v-else-if="tab === 'unknown'" />
    <RecentTransfers v-else-if="tab === 'history'" @total="historyTotal = $event" />
    <div v-else-if="submitted" class="r9-box">
      <h2>已提交 {{ submitted.submitted }} 项</h2>
      <p>下载源保留，整理结果和媒体库同步情况可在动态中查看。</p>
      <div class="r9-line">
        <button
          class="link"
          @click="
            () => {
              submitted = undefined
              refetch()
            }
          "
        >
          继续整理</button
        ><RouterLink class="primary" :to="{ path: '/activity', query: { task: submitted.task } }"
          >查看动态</RouterLink
        >
      </div>
    </div>
    <div class="r9-pair" v-else-if="plan">
      <section>
        <button
          class="link"
          :disabled="pending"
          @click="
            () => {
              plan = undefined
              message = ''
            }
          "
        >
          <ChevronLeft />返回修改
        </button>
        <h2>{{ plan.title }} {{ plan.year }}</h2>
        <div class="r9-box">
          <strong>{{ plan.mode === 'copy' ? '复制' : '硬链接' }}</strong>
          <p>
            {{
              plan.mode === 'copy' && method === 'link' ? '无法硬链接，改为复制。' : ''
            }}保留下载源，预计新增 {{ bytes(plan.required) }}。
          </p>
        </div>
      </section>
      <section>
        <div class="r9-line">
          <h2>目标文件</h2>
          <small>尚未写入</small>
        </div>
        <div class="r9-entry" v-for="r in plan.entries" :key="r.source">
          <span
            ><strong>{{ r.dest }}</strong
            ><br /><small>{{ r.source }} · {{ bytes(r.size) }} · {{ r.count }} 个文件</small></span
          ><b v-if="r.conflict">{{ r.skipped ? '跳过' : '另存' }}</b>
        </div>
        <p role="alert" v-if="message">{{ message }}</p>
        <button class="primary" :disabled="pending || !canSubmit" @click="submit">
          确认{{ plan.mode === 'copy' ? '复制' : '硬链接' }}
          {{ plan.entries.filter((i) => !i.skipped).length }} 项
        </button>
      </section>
    </div>
    <Notice
      loading-label="正在读取文件"
      v-else-if="!data || error || !data.sources.length"
      :busy="isFetching"
      :error="error"
      empty="没有可访问的下载或监控目录"
      @retry="
        () => {
          enter('.', '')
          source = ''
          refetch()
        }
      "
    />
    <div class="r9-pair" v-else>
      <section>
        <label
          >来源目录<select
            :value="data.source"
            @change="enter('.', ($event.target as HTMLSelectElement).value)"
          >
            <option v-for="r in data.sources" :key="r.id" :value="r.id">{{ r.name }}</option>
          </select></label
        >
        <button
          v-if="folder !== '.'"
          class="link"
          @click="enter(folder.split('/').slice(0, -1).join('/') || '.')"
        >
          <ChevronLeft />上一级
        </button>
        <p v-if="folder !== '.'">{{ folder }}</p>
        <input class="wide" aria-label="查找文件" type="search" placeholder="筛选当前目录" v-model="q" />
        <div class="r9-line fm-selection">
          <FileActions
            v-if="!selected.length && videos.length"
            :source="data.source"
            :file="data.folder"
            folder
            @updated="refetch()"
          />
          <FileActions
            v-if="selected.length === 1 && selected[0].kind === 'video'"
            :source="data.source"
            :file="selected[0].key"
            @updated="refetch()"
          />
          <small>{{ items.length }} 项</small
          ><button
            class="link fm-jump"
            v-if="selected.length"
            @click="fields?.scrollIntoView({ block: 'start' })"
          >
            整理 {{ selected.length }} 项<ArrowRight /></button
          ><button
            class="link"
            v-if="videos.length"
            @click="chosen = videos.slice(0, 80).every((k) => chosen.includes(k)) ? [] : videos.slice(0, 80)"
          >
            {{
              videos.slice(0, 80).every((k) => chosen.includes(k))
                ? '取消全选'
                : videos.length > 80
                  ? '选择前 80 项'
                  : '全选视频'
            }}
          </button>
        </div>
        <button
          class="r9-entry"
          v-for="r of items"
          :key="r.key"
          :aria-pressed="chosen.includes(r.key)"
          @click="select(r)"
        >
          <Folder v-if="r.kind === 'folder'" /><Disc3 v-else-if="r.kind === 'disc'" /><FileVideo v-else />{{
            r.name
          }}<small>{{ r.kind === 'folder' ? '打开' : r.kind === 'disc' ? '原盘' : bytes(r.size) }}</small>
        </button>
      </section>
      <section ref="fields">
        <div class="r9-line">
          <h2>整理 {{ selected.length || '' }}</h2>
          <div class="tabs">
            <button
              v-for="(v, k) of { MOV: '电影', TV: '剧集', ANIME: '动漫' }"
              :key="k"
              :aria-pressed="kind === k"
              @click="kind = k"
            >
              {{ v }}
            </button>
          </div>
        </div>
        <form class="r9-line" @submit.prevent="lookup" v-if="allowed('资源搜索')">
          <input
            v-model="term"
            type="search"
            placeholder="查找片名"
            aria-label="查找片名"
            maxlength="120"
          /><button class="alternate" :disabled="pending">查找</button>
        </form>
        <button
          class="r9-entry film"
          v-for="film of matches"
          :key="film.key"
          @click="
            () => {
              mid = String(film.tmdbid)
              title = film.title
              matches = []
            }
          "
        >
          <Poster :src="film.image" />{{ film.title }} {{ film.year }}
        </button>
        <label class="r9-entry"
          >{{ title || 'TMDB 编号'
          }}<input inputmode="numeric" maxlength="10" v-model.trim="mid" @input="title = ''"
        /></label>
        <div v-if="kind !== 'MOV'" class="r9-line">
          <label>季<input type="number" v-model="season" min="0" max="999" /></label>
          <label>起始集<input type="number" min="1" v-model="offset" max="9999" /></label>
        </div>
        <label v-for="(v, i) of selected" class="r9-entry" :key="v.key"
          >{{ v.name }}
          <input
            v-if="kind !== 'MOV'"
            type="number"
            min="1"
            max="9999"
            :aria-label="'第 ' + (i + 1) + ' 个文件的集号'"
            v-model="episodes[v.key]"
          />
        </label>
        <label
          >目标片库<select :value="disk?.id" @change="target = ($event.target as HTMLSelectElement).value">
            <option v-for="d in targets" :value="d.id" :key="d.id">{{ d.name }} · {{ bytes(d.free) }}</option>
          </select></label
        >
        <p v-if="!disk">未配置可用的目标片库</p>
        <label class="r9-entry"
          >整理方式<select v-model="method">
            <option value="link">优先硬链接</option>
            <option value="copy">复制</option>
          </select></label
        >
        <label class="r9-entry"
          >同名文件<select v-model="clash">
            <option value="skip">跳过</option>
            <option value="keep">另存新版本</option>
          </select></label
        >
        <label class="r9-entry">一并整理同名字幕<input type="checkbox" v-model="subtitles" /></label>
        <p role="alert" v-if="message">{{ message }}</p>
        <button class="primary" :disabled="!selected.length || !disk || pending || !mid" @click="preview">
          {{ pending ? '核对中…' : '预览整理' }}<ArrowRight />
        </button>
      </section>
    </div>
  </section>
</template>
<style scoped>
.fm-heading {
  margin-bottom: 4px;
}
.fm :deep(.fm-selection-tools) {
  justify-content: flex-start;
}
.fm :deep(.fm-selection-tools small) {
  font-size: 13px;
  color: var(--quiet);
}
.fm :deep(.fm-selection-actions) {
  margin-left: auto;
  display: flex;
  align-items: center;
  gap: 16px;
}
@media (max-width: 380px) {
  .fm :deep(.fm-selection-actions) {
    width: 100%;
    justify-content: space-between;
  }
}
.fm-heading .link {
  color: var(--signal);
  min-height: 40px;
}
.fm-tabs {
  gap: clamp(15px, 3vw, 26px);
}
.fm-tabs small {
  font-size: 12px;
  color: var(--quiet);
  font-variant-numeric: tabular-nums;
}
.fm label:not(.r9-entry) {
  display: grid;
  gap: 7px;
  flex: 1;
  min-width: 0;
  font-size: 13px;
  color: var(--quiet);
  margin-block: 14px;
}
.fm .wide,
.fm select {
  width: 100%;
}
.fm .r9-entry select,
.fm .r9-entry input:not([type='checkbox']) {
  width: 45%;
}
.fm [aria-pressed='true'].r9-entry {
  color: var(--signal);
  background: var(--warm);
  border-radius: 10px;
  padding-inline: 10px;
}
.fm .r9-entry small,
.fm b {
  flex: none;
  color: var(--quiet);
}
.fm form input {
  flex: 1;
}
.fm .film :deep(img) {
  width: 36px;
  border-radius: 5px;
}
.fm .primary {
  margin-top: 18px;
  float: right;
}
.fm,
.fm section {
  scroll-margin-top: 110px;
}
.fm .fm-jump {
  display: none;
}
@media (max-width: 800px) {
  .fm .fm-jump {
    display: inline-flex;
  }
  .fm-selection {
    position: sticky;
    top: 66px;
    z-index: 1;
    background: var(--paper);
  }
}
</style>
