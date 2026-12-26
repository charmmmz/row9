<script setup lang="ts">
import LibraryVersionFiles from './LibraryVersionFiles.vue'
import FilmListFormats from './FilmListFormats.vue'
import FilmSearchAction from './FilmSearchAction.vue'
import ProviderMark from './ProviderMark.vue'
import { editionFormats, editionIndex, editionSubtitles } from './library'
import { computed, defineAsyncComponent, ref, watch } from 'vue'
import { ChevronDown, FileVideo, Search } from '@lucide/vue'
import { allowed, playLink, serverName, title, type Download, type Film } from './api'
import type { Holdings } from './filmDetail'
import { taskLabel } from './filmStatus'
import DownloadRing from './DownloadRing.vue'
import ResourceModal from './ResourceModal.vue'
import './subtitles.css'

const LibrarySubtitles = defineAsyncComponent(() => import('./LibrarySubtitles.vue'))

const props = defineProps<{
  film: Film
  stock?: Holdings
  season: number
  episode: number
  episodes: number[]
  task?: Download
  canSearch: boolean
  busy: boolean
  searchId?: string
}>()
const emit = defineEmits<{ select: [n: number]; find: []; tasks: []; removed: [refreshed: boolean] }>()
const tv = computed(() => props.film.type === 'TV')
const versions = computed(() =>
  tv.value ? props.stock?.episodes[props.episode] || [] : props.stock?.versions || [],
)
const selection = defineModel<Film['initialVersion']>('selection')
const index = computed(() => editionIndex(versions.value, selection.value))
const current = computed(() => versions.value[index.value])
const playback = computed(() => current.value && playLink({ ...props.film, media_server_url: current.value.url }))
const formats = computed(() => tv.value && versions.value.length === 1 && current.value ? editionFormats(current.value) : undefined)
const target = computed(() => allowed('我的媒体库')
  ? editionSubtitles(props.film, props.stock, current.value, props.season, props.episode)
  : undefined)
const managing = ref(false)
const writing = ref(false)
// Never carry a search result or a download confirmation to a replacement file.
watch(() => target.value?.key, () => {
  managing.value = false
  writing.value = false
})
function chooseVersion(i: number) {
  selection.value = { fileKey: versions.value[i]?.file_key, index: i }
}
function openSubtitles() {
  if (!target.value) return
  // Pin the default edition too, so a library refresh can reorder the list safely.
  chooseVersion(index.value)
  managing.value = true
}
function subtitleBack(event: KeyboardEvent) {
  const back = (event.currentTarget as HTMLElement).querySelector<HTMLButtonElement>('[data-cc-back]')
  if (!back || event.isComposing || event.target instanceof HTMLSelectElement) return
  event.preventDefault()
  back.click()
}
</script>
<template>
  <section aria-label="版本与文件">
    <div :class="[!tv && current ? 'fd-section-head movie-head' : 'fd-spread', { 'search-head': canSearch }]">
      <h3 v-if="!tv && current" class="fd-heading">
        馆藏版本
        <component :is="playback ? 'a' : 'span'" class="movie-server" :href="playback || undefined"
          :title="playback ? '在 ' + serverName(film) + ' 中打开条目' : undefined" target="_blank" rel="noopener noreferrer">
          <ProviderMark :name="serverName(film)" />{{ serverName(film) }}
        </component>
      </h3>
      <label v-else-if="tv && episodes.length" class="fd-select">
        S{{ season }} · 第 {{ episode }} 集 <ChevronDown />
        <select
          aria-label="选择集数"
          :value="episode"
          @change="emit('select', Number(($event.target as HTMLSelectElement).value))"
        >
          <option v-for="n in episodes" :key="n" :value="n">第 {{ n }} 集</option>
        </select>
      </label>
      <small v-else>{{
        [stock ? serverName(film) : '', versions.length ? versions.length + ' 个版本' : '']
          .filter(Boolean)
          .join(' · ')
      }}</small>
      <FilmSearchAction
        v-if="canSearch && (!searchId || (tv && episode))"
        class="fd-link"
        :busy="busy"
        :search-id="searchId"
        result-label="本集结果"
        @find="emit('find')"
      >
        <Search />{{ tv && episode ? '查找本集' : '查找版本' }}
      </FilmSearchAction>
    </div>
    <div v-if="current" class="lib fd-library">
      <FilmListFormats v-if="formats" :formats="formats" detail />
      <LibraryVersionFiles
        inside-tab
        :film="film"
        :versions="versions"
        :index="index"
        :target-key="[season, episode, current.file_key].join(':')"
        :can-manage="!!target"
        @select="chooseVersion"
        @subtitles="openSubtitles"
        :target="target"
        :stock="stock"
        @removed="emit('removed', $event)"
      />
      <ResourceModal v-if="managing && target" class="file-subtitles" title="字幕管理"
        :busy="writing" @close="managing = false" @keydown.esc="subtitleBack">
        <template #title>
          {{ title(film) }}<template v-if="tv"> · 第 {{ target.season }} 季 第 {{ target.episode }} 集</template>
        </template>
        <div class="cc-file lib-flex"><FileVideo />{{ current.file || '未提供文件名' }}</div>
        <LibrarySubtitles :key="target.key" :film="target.film" :version="target.version"
          :season="target.season" :episode="target.episode" @writing="writing = $event" />
      </ResourceModal>
    </div>
    <div v-else-if="task" class="fd-row">
      <DownloadRing :task="task" /><span>{{ taskLabel(task) }}</span
      ><button @click="emit('tasks')" class="fd-link">查看任务</button>
    </div>
    <p v-else class="fd-muted">
      {{
        stock?.local === false
          ? '同步片库暂无匹配条目'
          : tv && stock?.complete && episode
            ? '本集尚未入库'
            : '暂无可核对的文件信息'
      }}
    </p>
  </section>
</template>

<style scoped>
/* The movie result lives in the cover. Keep the files still when its shortcut goes away. */
.search-head { min-height: 40px }
@media (pointer: coarse) {
  .search-head { min-height: 44px }
}
.film-detail .movie-head { margin-top: 0; gap: 10px; flex-wrap: wrap }
.movie-head .fd-heading { gap: 10px; white-space: nowrap }
.movie-head .fd-heading .movie-server {
  --provider-size: 14px;
  --mark-ink: currentColor;
  display: inline-flex;
  gap: 5px;
  align-items: center;
  color: var(--quiet);
  font: 600 13px/1.4 system-ui, sans-serif;
}
.movie-head .fd-heading a.movie-server:hover { color: var(--signal) }
.film-detail .movie-head .fd-link { color: var(--signal) }
.lib.fd-library {
  container: edition / inline-size;
  min-height: 0;
  margin-top: 12px;
}
.file-subtitles {
  width: min(640px, calc(100% - 16px));
  overflow-wrap: anywhere;
}
.file-subtitles :deep(header.centered h2) { padding-inline: 35px; font-size: 16px }
.file-subtitles .cc-file { padding-block: 12px; user-select: text; word-break: break-all }
.file-subtitles:has(.cc-lines) .cc-file { display: none }
.file-subtitles :deep(.cc-heading h1) { font-size: 24px }
</style>
