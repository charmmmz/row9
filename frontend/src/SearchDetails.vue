<script setup lang="ts">
import FilmListFormats from './FilmListFormats.vue'
import { listFormats } from './library'
import { computed } from 'vue'
import { seasonNumber } from './filmDetail'
import {
  ArrowUpRight,
  Bookmark,
  BookmarkCheck,
  SlidersHorizontal,
  BookmarkPlus,
  CircleCheck,
  LibraryBig,
  Pause,
  Play,
  ChevronRight,
} from '@lucide/vue'
import { allowed, playLink, progress, serverName, subtitle, type Download } from './api'
import {
  collection,
  target,
  taskLabel,
  type FilmSubscription,
  type SearchFilm,
  type Specs,
} from './filmStatus'
import DownloadRing from './DownloadRing.vue'

const props = defineProps<{
  film: SearchFilm
  shownFormats?: string
  specs?: Specs
  tasks: Download[]
  submitted: ReadonlyMap<string, unknown>
  offline: boolean
}>()
const emit = defineEmits<{ control: [task: Download]; details: [film: SearchFilm]; manage: [film: SearchFilm] }>()
const season = computed(() => (props.film.type === 'TV' ? props.film.season || 1 : undefined))
const formats = computed(() => props.film.type === 'MOV' ? listFormats(props.specs ?? props.film) : undefined)
const version = computed(() => {
  const stock = collection(props.film, props.specs?.resolution)
  if (props.film.type === 'TV') return stock ? stock + ' 集' : '已入库'
  return [!formats.value && (stock || '画质未知'), props.specs?.codec, props.specs?.size].filter(Boolean).join(' · ')
})
function subscriptionName(sub?: FilmSubscription) {
  const n = sub ? Number(sub.season?.slice(1)) : season.value
  return n ? '第 ' + n + ' 季 · ' : ''
}
function change(sub?: FilmSubscription) {
  emit('manage', { ...props.film, season: seasonNumber(sub?.season) || season.value, episode: undefined })
}
</script>

<template>
  <section class="film-facts" aria-label="影片状态">
    <em v-if="subtitle(film)">{{ subtitle(film) }}</em>
    <div class="fact" v-if="film.local !== undefined">
      <CircleCheck v-if="film.local" class="collected" aria-label="已入库" /><LibraryBig v-else />
      <span v-if="film.local">
        <FilmListFormats v-if="formats?.label !== shownFormats" :formats="formats" />{{ version }}
        <small>{{ serverName(film) }}</small>
      </span>
      <span v-else>未入库</span>
      <a
        v-if="playLink(film)"
        class="small"
        :href="playLink(film)"
        target="_blank"
        rel="noopener noreferrer"
        :aria-label="'打开 ' + serverName(film)"
        :title="'打开 ' + serverName(film)"
        ><ArrowUpRight
      /></a>
    </div>
    <div class="fact" v-for="task in tasks" :key="task.id">
      <DownloadRing :task="task" />
      <span :title="task.name">
        {{
          [target(task, true), task.noprogress ? '' : progress(task.progress) + '%']
            .filter(Boolean)
            .join(' · ') || taskLabel(task)
        }}
        <small v-if="tasks.length > 1">{{ task.name }}</small>
        <small v-if="submitted.has(task.id)">等待下载器确认</small>
      </span>
      <button
        v-if="!task.nomenu"
        class="small"
        :disabled="offline || submitted.has(task.id)"
        :title="task.state === 'Stoped' ? '继续下载' : '暂停下载'"
        :aria-label="task.state === 'Stoped' ? '继续下载' : '暂停下载'"
        @click="$emit('control', task)"
      >
        <Play v-if="task.state === 'Stoped'" /><Pause v-else />
      </button>
    </div>
    <template v-if="film.subscriptions">
      <div class="fact" v-for="sub in film.subscriptions" :key="sub.id">
        <BookmarkCheck class="accent" />
        <span
          >{{ subscriptionName(sub) }}已订阅
          <small v-if="sub.missing?.length && sub.missing.length <= 5"
            >缺第 {{ sub.missing.join('、') }} 集</small
          >
          <small v-else-if="sub.lack">缺 {{ sub.lack }} 集</small>
        </span>
        <button
          class="small"
          title="管理订阅"
          :aria-label="subscriptionName(sub) + '管理订阅'"
          @click="change(sub)"
        >
          <SlidersHorizontal />
        </button>
      </div>
      <div v-if="!film.subscriptions.length" class="fact">
        <Bookmark /><span>{{ subscriptionName() }}未订阅</span>
        <button
          class="small"
          :aria-label="subscriptionName() + '订阅'"
          title="订阅"
          @click="change()"
        >
          <BookmarkPlus />
        </button>
      </div>
    </template>
    <div v-else-if="allowed('订阅管理') && film.tmdbid.startsWith('DB:')" class="fact">
      <Bookmark /><button @click="$emit('details', film)">查看关联订阅 <ChevronRight /></button>
    </div>
    <button class="more" @click="$emit('details', film)">影片详情 <ChevronRight /></button>
  </section>
</template>

<style scoped>
.film-facts {
  --ring-size: 18px;
  font-size: 13px;
  overflow-wrap: anywhere;
}
.fact,
.more {
  display: flex;
  align-items: center;
  min-height: 56px;
  gap: 12px;
  font-weight: 500;
}
.fact + .fact,
.fact + .more {
  border-top: 1px solid var(--line);
}
.fact > :first-child {
  color: var(--quiet);
  width: 22px;
  flex: none;
}
.fact > .collected {
  color: var(--shelf);
}
.fact > .accent {
  color: var(--signal);
}
.fact > :nth-child(2) {
  padding-block: 9px;
  flex: 1;
  min-width: 0;
  justify-content: start;
}
.fact small {
  display: block;
  font-size: 12px;
  font-weight: 400;
  line-height: 1.5;
}
.fact .small,
.more {
  color: var(--quiet);
}
.more {
  width: 100%;
  justify-content: space-between;
}
.more:hover {
  color: var(--signal);
}
.fact .small:disabled {
  opacity: 0.4;
}
.film-facts em {
  display: none;
}
@media (max-width: 800px) {
  .film-facts {
    border-top: 1px solid color-mix(in srgb, var(--quiet) 20%, transparent);
    padding: 8px 0 4px;
    margin: 0 12px;
  }
  .film-facts em {
    display: block;
    color: var(--quiet);
    font-size: 17px;
    margin-bottom: 4px;
  }
  .fact,
  .more {
    min-height: 47px;
    gap: 8px;
  }
  .fact + .fact,
  .fact + .more {
    border-color: color-mix(in srgb, var(--quiet) 15%, transparent);
  }
}
</style>
