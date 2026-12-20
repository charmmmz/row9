<script setup lang="ts">
import LibraryVersionFiles from './LibraryVersionFiles.vue'
import FilmListFormats from './FilmListFormats.vue'
import { editionFormats, editionIndex } from './library'
import { computed } from 'vue'
import { ChevronDown, Search } from '@lucide/vue'
import { serverName, type Download, type Film } from './api'
import type { Holdings } from './filmDetail'
import { taskLabel } from './filmStatus'
import DownloadRing from './DownloadRing.vue'

const props = defineProps<{
  film: Film
  stock?: Holdings
  season: number
  episode: number
  episodes: number[]
  task?: Download
  canSearch: boolean
  busy: boolean
}>()
const emit = defineEmits<{ select: [n: number]; find: []; tasks: [] }>()
const tv = computed(() => props.film.type === 'TV')
const versions = computed(() =>
  tv.value ? props.stock?.episodes[props.episode] || [] : props.stock?.versions || [],
)
const selection = defineModel<Film['initialVersion']>('selection')
const index = computed(() => editionIndex(versions.value, selection.value))
const current = computed(() => versions.value[index.value])
const formats = computed(() => versions.value.length === 1 && current.value ? editionFormats(current.value) : undefined)
function chooseVersion(i: number) {
  selection.value = { fileKey: versions.value[i]?.file_key, index: i }
}
</script>
<template>
  <section aria-label="版本与文件">
    <div class="fd-spread">
      <label v-if="tv && episodes.length" class="fd-select">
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
      <button v-if="canSearch" class="fd-link" :disabled="busy" @click="emit('find')">
        <Search />{{ tv && episode ? '查找本集' : '查找版本' }}
      </button>
    </div>
    <div v-if="current" class="lib fd-library">
      <FilmListFormats v-if="formats" :formats="formats" detail />
      <LibraryVersionFiles
        inside-tab
        :film="film"
        :versions="versions"
        :index="index"
        :target-key="[season, episode, current.file_key].join(':')"
        @select="chooseVersion"
      />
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
.lib.fd-library {
  container: edition / inline-size;
  min-height: 0;
  margin-top: 12px;
}
</style>
