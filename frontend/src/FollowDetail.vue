<script setup lang="ts">
import FilmListFormats from './FilmListFormats.vue'
import BackdropImage from './BackdropImage.vue'
import { editionFormats } from './library'
import LoadingStatus from './LoadingStatus.vue'
import { computed, nextTick, ref } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import {
  ArrowLeft,
  ArrowRight,
  Bookmark,
  BookmarkCheck,
  BookmarkPlus,
  BookmarkMinus,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  CircleCheck,
  CircleDot,
  Ellipsis,
  FileVideo,
  History,
  Layers,
  LibraryBig,
  Pause,
  Play,
  Search,
  SlidersHorizontal,
} from '@lucide/vue'
import { allowed, imageUrl, request, playLink, serverName } from './api'
import type { Catalog } from './filmDetail'
import { taskLabel } from './filmStatus'
import DownloadRing from './DownloadRing.vue'
import Poster from './Poster.vue'
import FollowBadge from './FollowBadge.vue'
import FilmSubscriptionEditor from './FilmSubscriptionEditor.vue'
import FollowEditor from './FollowEditor.vue'
import FollowFinder from './FollowFinder.vue'
import type { Candidate } from './resourceScore'
import type { SeasonData } from './followData'
import {
  key,
  pad,
  code,
  states,
  shortDay,
  numbers,
  seasonLabel,
  logLabel,
  ruleLabel,
  pickEpisode,
  type Work,
  type Rules,
  type Board,
  type Sub,
} from './following'

const props = defineProps<{
  work: Work
  board: Board
  data: SeasonData
  pane: string
  ep?: number
  pack: boolean
  adding: boolean
  busy: boolean
  draft?: Sub
}>()
const emit = defineEmits<{
  open: [pane: string]
  back: []
  home: []
  season: [n: number]
  select: [n: number]
  find: [n: number]
  details: [film: Work]
  change: [rules?: Rules]
  saving: [busy: boolean]
  saved: [operation: string]
  review: [search: string, item: Candidate]
}>()
const w = computed(() => props.work)
const sub = computed(() => props.board.items.find((s) => key(s) === key(w.value)))
const tv = computed(() => w.value.type === 'TV')
const numeric = computed(() => /^[1-9]\d*$/.test(w.value.tmdbid))
const meta = useQuery({
  queryKey: computed(() => ['film-info', w.value.type + ':' + w.value.tmdbid]),
  enabled: () => !!w.value.tmdbid,
  queryFn: ({ signal }) => request<Catalog>('films/' + w.value.type + '/' + w.value.tmdbid + '/info', signal),
  staleTime: 600000,
})
const poster = computed(() => w.value.image || meta.data.value?.image)
const art = computed(() => imageUrl(tv.value ? poster.value : meta.data.value?.backdrop || poster.value))
const original = computed(() => meta.data.value?.original_title || w.value.original_title)
const seasons = computed(() =>
  [
    ...new Set([
      w.value.season,
      ...(meta.data.value?.seasons || []).map((s) => s.number),
      ...props.board.items
        .filter((s) => s.type === 'TV' && s.tmdbid && s.tmdbid === w.value.tmdbid)
        .map((s) => s.season),
    ]),
  ]
    .filter(Boolean)
    .sort((a, b) => a - b),
)
const info = computed(() => props.data.entries.value.get(key(w.value)))
const stock = computed(() => info.value?.stock)
const list = computed(() => info.value?.list || [])
const have = computed(() => list.value.filter((e) => e.state === 'have').length)
const missing = computed(() => list.value.filter((e) => e.state === 'miss'))
const canPack = computed(
  () =>
    list.value.length > 1 && missing.value.length && list.value.every((e) => e.date && e.state !== 'later'),
)
const ep = computed(
  () => list.value.find((e) => e.n === props.ep) || pickEpisode(list.value, props.board.today),
)
const task = computed(() => ep.value?.task)
function showTask() {
  if (!ep.value) return
  emit('select', ep.value.n)
  emit('open', 'job')
}
const feed = props.data.feed
const files = computed(() => (tv.value ? stock.value?.episodes[ep.value?.n || 0] : stock.value?.versions))
const history = computed(() => props.board.history.filter((h) => key(h) === key(w.value)))
const paused = computed(() => sub.value?.state === 'P')
const status = computed(() =>
  sub.value
    ? states[sub.value.state] || '已订阅'
    : history.value[0]?.action === 'finished'
      ? '已完成'
      : '未订阅',
)
const canSearch = computed(() => numeric.value && allowed('资源搜索') && (!tv.value || !!w.value.season))
const canEdit = computed(() => !!sub.value || canSearch.value)
const hint = computed(() => {
  const e = ep.value
  if (!e) return info.value?.loading ? '' : '暂无分集资料'
  if (e.state === 'job' && e.task) return taskLabel(e.task)
  if (e.state === 'have')
    return [files.value?.[0]?.resolution, serverName({ ...w.value, media_server: stock.value?.server })]
      .filter(Boolean)
      .join(' · ')
  return [
    e.date ? shortDay(e.date) + (tv.value ? '播出' : e.name) : '日期待定',
    e.state === 'miss' ? '尚未入库' : e.state === 'unknown' ? '馆藏或任务待核对' : '',
  ]
    .filter(Boolean)
    .join(' · ')
})
const title = computed(() =>
  !tv.value
    ? w.value.title
    : ep.value
      ? [code(w.value, ep.value.n), ep.value.name].filter(Boolean).join(' · ')
      : seasonLabel(w.value),
)
const titles: Record<string, string> = {
  menu: '订阅管理',
  log: '执行记录',
  edit: '订阅条件',
  cancel: '取消订阅',
  pause: '暂停订阅',
  resume: '恢复订阅',
  find: '查找资源',
  file: '入库文件',
  job: '下载进度',
}
const heading = computed(() => {
  if (props.pane === 'edit' && !props.draft) return '新增订阅'
  if (props.pane === 'find' && tv.value) return props.pack ? '查找本季' : '查找本集'
  return titles[props.pane]
})
const description: Record<string, string> = {
  cancel: '取消后将停止自动查找。已有下载和片库文件会保留。',
  pause: '暂停后不再查找新资源，已有下载会继续。可以随时恢复。',
  resume: '恢复后将按原有条件自动查找新资源。',
}
const grid = ref<HTMLElement>()
function keys(event: KeyboardEvent, index: number) {
  const step: Record<string, number> = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -5, ArrowDown: 5 }
  if (!step[event.key]) return
  event.preventDefault()
  event.stopPropagation()
  const item = list.value[index + step[event.key]]
  if (!item) return
  emit('select', item.n)
  nextTick(() => grid.value?.querySelector<HTMLButtonElement>('[aria-pressed=true]')?.focus())
}
const label = { miss: '已播缺集', have: '已入库', later: '未播出', job: '下载中', unknown: '待核对' }
</script>
<template>
  <template v-if="pane === 'main'">
    <div class="f-hero" :class="{ cover: tv }">
      <BackdropImage
        v-if="art && !tv && meta.data.value?.backdrop"
        :key="art"
        :src="art"
        @error="($event.target as HTMLImageElement).style.visibility = 'hidden'"
      />
      <img v-else-if="art" :key="art" :src="art" alt="" @error="($event.target as HTMLImageElement).style.visibility = 'hidden'" />
      <button class="ico return" aria-label="返回日历" @click="emit('home')"><ChevronLeft /></button>
      <button class="ico" aria-label="订阅管理" @click="emit('open', 'menu')"><Ellipsis /></button>
      <Poster v-if="tv" :src="poster" class="pict" />
      <div class="hero-caption">
        <div class="k" v-if="original && original !== work.title">{{ original }}</div>
        <h2>
          <button class="title-link" @click="emit('details', work)">{{ work.title }}</button>
        </h2>
        <div class="f-line tag">
          <BookmarkCheck v-if="sub" /><CircleCheck v-else-if="status === '已完成'" /><Bookmark v-else />{{
            [status, work.year].filter(Boolean).join(' · ')
          }}
        </div>
      </div>
    </div>
    <div class="inside">
      <template v-if="tv">
        <div class="f-line f-spread">
          <label class="season"
            >{{ seasonLabel(work) }}<ChevronDown v-if="seasons.length > 1" />
            <select
              aria-label="选择季"
              :value="work.season"
              :disabled="seasons.length < 2"
              @change="emit('season', Number(($event.target as HTMLSelectElement).value))"
            >
              <option v-for="s in seasons" :key="s" :value="s">
                第 {{ s }} 季{{
                  board.items.some((v) => v.type === 'TV' && v.tmdbid === work.tmdbid && v.season === s)
                    ? ' · 已订阅'
                    : ''
                }}
              </option>
            </select>
          </label>
          <span v-if="stock?.complete" class="sub">已入库 {{ have }} / {{ list.length }} 集</span>
          <LoadingStatus v-else-if="info?.loading" label="正在核对分集" />
          <span v-else class="sub">馆藏待核对</span>
        </div>
        <div ref="grid" class="episodes" role="group" aria-label="分集进度" v-if="list.length">
          <button
            v-for="(item, i) of list"
            :key="item.n"
            class="episode"
            :class="{ hot: item.state === 'miss', muted: item.state === 'later' || item.state === 'unknown' }"
            :aria-label="
              '第 ' +
              item.n +
              ' 集，' +
              (item.state === 'job' && item.task ? taskLabel(item.task) : label[item.state])
            "
            :aria-pressed="item.n === ep?.n"
            @click="emit('select', item.n)"
            @keydown="keys($event, i)"
          >
            {{ pad(item.n) }}<FollowBadge compact :ep="item" />
          </button>
        </div>
      </template>
      <div class="f-line f-spread one">
        <span class="grow"
          ><strong>{{ title }}</strong
          ><small>{{ hint }}</small></span
        >
        <button v-if="ep?.state === 'have'" class="f-soft" @click="emit('open', 'file')">
          <LibraryBig />查看文件
        </button>
        <button v-else-if="task" class="f-soft" aria-label="查看下载" @click="showTask">
          <DownloadRing :task="task" />查看下载
        </button>
        <button
          v-else-if="canSearch && ep && ep.state !== 'later'"
          class="f-primary"
          @click="emit('find', ep.n)"
        >
          <Search />{{ tv ? '查找本集' : '查找资源' }}
        </button>
        <button v-else-if="canEdit" class="f-soft" @click="emit('open', 'edit')">
          <SlidersHorizontal />{{ sub ? '订阅条件' : '订阅' }}
        </button>
      </div>
      <div class="under">
        <button class="detailrow" v-if="canPack && canSearch" @click="emit('find', 0)">
          <Layers />核对整季包<span class="grow">缺 {{ numbers(missing) }}</span
          ><span class="end"><ChevronRight /></span>
        </button>
        <button class="detailrow" v-if="canEdit && ep && ep.state !== 'later'" @click="emit('open', 'edit')">
          <SlidersHorizontal v-if="sub" /><BookmarkPlus v-else />{{
            sub ? '订阅条件' : tv ? '订阅本季' : '新增订阅'
          }}<span class="grow">{{ sub ? ruleLabel(sub.rules) : seasonLabel(work) }}</span
          ><span class="end"><ChevronRight /></span>
        </button>
        <button class="detailrow" @click="emit('open', 'log')">
          <History />执行记录<span class="grow">{{ history[0]?.time?.slice(11, 16) }}</span
          ><span class="end"><ChevronRight /></span>
        </button>
        <button class="detailrow hot" v-if="paused" @click="emit('open', 'resume')">
          <Play />恢复订阅<span class="grow"></span><ChevronRight />
        </button>
      </div>
    </div>
  </template>
  <div v-else class="subpage" :key="pane">
    <div class="backbar">
      <button class="ico" aria-label="返回" :disabled="busy" @click="emit('back')"><ArrowLeft /></button>
      <h3>{{ heading }}</h3>
    </div>
    <div class="idblock">
      <Poster :src="poster" /><span class="grow"
        ><strong>{{ work.title }}</strong>
        <small>{{
          pane === 'find' && pack
            ? seasonLabel(work) + '整季 · ' + list.length + ' 集'
            : ['find', 'job', 'file'].includes(pane)
              ? title
              : [seasonLabel(work), work.year].filter(Boolean).join(' · ')
        }}</small></span
      >
    </div>
    <div v-if="pane === 'menu'">
      <button v-if="canEdit" class="detailrow" @click="emit('open', 'edit')">
        <SlidersHorizontal />{{ sub ? '编辑订阅条件' : '新增订阅'
        }}<span class="grow">{{ sub ? ruleLabel(sub.rules) : '' }}</span
        ><ChevronRight />
      </button>
      <button class="detailrow" @click="emit('open', 'log')">
        <History />执行记录<span class="grow"></span><ChevronRight />
      </button>
      <template v-if="sub">
        <button class="detailrow" @click="emit('open', paused ? 'resume' : 'pause')">
          <Play v-if="paused" /><Pause v-else />{{ paused ? '恢复订阅' : '暂停订阅'
          }}<span class="grow"></span><ChevronRight />
        </button>
        <button class="detailrow danger" @click="emit('open', 'cancel')">
          <BookmarkMinus />取消订阅<span class="grow"></span><ChevronRight />
        </button>
      </template>
    </div>
    <template v-else-if="pane === 'log'">
      <div>
        <div v-for="h in history" :key="h.key" class="log">
          <CircleCheck v-if="h.action === 'finished'" class="ok" /><CircleDot v-else class="muted" />
          <span class="grow"
            ><strong>{{ logLabel(h) }}</strong
            ><small>{{ h.time.slice(0, 10) }}</small></span
          ><span class="sub">{{ h.time.slice(11, 16) }}</span>
        </div>
        <p class="blank" v-if="!history.length">暂无近期执行记录</p>
      </div>
      <button class="f-soft full" @click="emit('open', 'main')">
        查看{{ tv ? '季集' : '影片' }}<ArrowRight />
      </button>
    </template>
    <FilmSubscriptionEditor
      v-else-if="pane === 'edit' && canSearch"
      :key="key(work)" :kind="work.type" :mid="work.tmdbid" :season="work.season"
      @busy="emit('saving', $event)" @saved="emit('saved', $event)"
    />
    <FollowEditor
      v-else-if="pane === 'edit'"
      :key="key(work)"
      :work="work"
      :sub="draft"
      :busy="busy"
      :seasons="seasons"
      :adding="adding"
      @season="emit('season', $event)"
      @back="emit('back')"
      @save="emit('change', $event)"
    />
    <template v-else-if="description[pane]">
      <h3>{{ heading }}《{{ work.title }}》{{ tv ? seasonLabel(work) : '' }}？</h3>
      <p class="footnote">{{ description[pane] }}<br />此操作会影响其他使用者的共享订阅。</p>
      <div class="tail">
        <button class="f-soft" :disabled="busy" @click="emit('back')">返回</button>
        <button
          class="f-primary"
          :class="{ critical: pane === 'cancel' }"
          :disabled="busy"
          @click="emit('change')"
        >
          {{ busy ? '更新中…' : '确认' + heading.slice(0, 2) }}
        </button>
      </div>
    </template>
    <FollowFinder
      v-else-if="pane === 'find'"
      :key="pack ? 0 : props.ep"
      :work="work"
      :list="list"
      :number="pack ? 0 : props.ep || 0"
      @scope="emit('find', $event)"
      @review="(s, c) => emit('review', s, c)"
    />
    <template v-else-if="pane === 'file'">
      <div v-for="f in files" :key="f.file" class="info">
        <FileVideo /><span class="grow"
          ><strong>{{ f.file || '已入库' }}</strong
          ><FilmListFormats :formats="editionFormats(f)" /><small>{{ [f.codec, f.size].filter(Boolean).join(' · ') }}</small>
          <a
            class="list-link"
            v-if="playLink({ ...work, media_server_url: f.url })"
            :href="f.url"
            target="_blank"
            rel="noopener noreferrer"
            >在 {{ serverName({ ...work, media_server: stock?.server }) }} 中打开<ArrowRight /></a
        ></span>
      </div>
      <p v-if="!files?.length" class="blank">暂无文件详情</p>
      <button class="f-soft full" @click="emit('details', work)">影片详情<ArrowRight /></button>
    </template>
    <template v-else-if="pane === 'job'">
      <template v-if="task">
        <div class="f-line">
          <DownloadRing :task="task" /><strong>{{ taskLabel(task) }}</strong>
        </div>
        <p>{{ task.name }}</p>
        <small>{{ [task.download_speed, task.eta_text].filter(Boolean).join(' · ') }}</small>
        <p class="danger" v-if="feed.failure.value || feed.controlError.value">
          {{ feed.controlError.value || '下载器暂时不可用' }}
        </p>
        <button
          v-if="!task.nomenu"
          class="f-soft"
          :disabled="!!feed.failure.value || feed.submitted.has(task.id)"
          @click="feed.control(task)"
        >
          <Play v-if="task.state === 'Stoped'" /><Pause v-else />{{
            task.state === 'Stoped' ? '继续下载' : '暂停下载'
          }}
        </button>
      </template>
      <p v-else>任务已离开下载队列，请在动态中核对结果。</p>
      <button class="f-primary" @click="emit('open', 'main')">返回{{ tv ? '季集' : '影片' }}</button>
    </template>
  </div>
</template>
