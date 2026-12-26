<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { ArrowUpCircle, ArrowUpRight, ChevronDown, FileVideo, FolderOpen, Trash2 } from '@lucide/vue'
import { allowed, playLink, serverName, session, title, type Film } from './api'
import FilmListFormats from './FilmListFormats.vue'
import { editionFormats, editionSource, movieEdition, originalNameParts, type Edition, type EditionTarget, upgradeLocation } from './library'
import VersionRemoval from './VersionRemoval.vue'
import { streamPreferences, type Holdings } from './filmDetail'
import InlineReveal from './InlineReveal.vue'
import ProviderMark from './ProviderMark.vue'
import LibraryStreams from './LibraryStreams.vue'
import './library.css'

const props = defineProps<{
  film: Film
  versions: Edition[]
  index: number
  target?: EditionTarget
  stock?: Holdings
  targetKey: string
  insideTab?: boolean
  managing?: boolean
  canManage?: boolean
}>()
// The library's “查看文件” shortcut opens this file without changing the saved preference.
const revealFile = defineModel<boolean>('files', { default: false })
const fileOpen = streamPreferences.section('file')
const files = computed(() => revealFile.value || fileOpen.value)
function toggleFile() {
  fileOpen.value = !files.value
  revealFile.value = false
}
const emit = defineEmits<{ select: [index: number]; subtitles: []; removed: [refreshed: boolean] }>()
const active = computed(() => props.versions[props.index])
const removing = ref(false)
const server = computed(() => props.stock?.media_server || props.stock?.server)
const canRemove = computed(() => props.stock?.can_delete_versions && session.admin &&
  allowed('媒体整理') && !!active.value?.file)
const upgrade = computed(() => {
  const t = props.target
  if (!allowed('资源搜索') || !t || t.film.tmdbid === 'local') return
  return upgradeLocation(t.film.type + ':' + t.film.tmdbid, t.season, t.episode, t.version)
})
watch([server, () => props.target?.key], () => { removing.value = false })
const movie = computed(() => props.film.type !== 'TV')
const multiple = computed(() => props.versions.length > 1)
const movies = computed(() => props.versions.map((file, i) => movieEdition(file, i, multiple.value)))
const original = computed(() => originalNameParts(active.value))
const link = computed(() => !(movie.value && props.insideTab) && playLink({ ...props.film, media_server_url: active.value.url }))
const showHistory = computed(() => movie.value && allowed('媒体整理') && active.value.original_file !== undefined)
const folder = computed(() => allowed('媒体整理') && active.value.folder)
const expandable = computed(() => !movie.value || !!(showHistory.value || folder.value || link.value))
const options = computed(() => props.versions.map((v, i) => ({
  formats: editionFormats(v),
  description: [editionSource(v), v.codec].filter(Boolean).join(' · ') || '版本 ' + (i + 1),
})))
const fileSummary = computed(() => {
  const v = active.value
  return [!multiple.value && editionSource(v), v.size].filter(Boolean).join(' · ')
})
</script>

<template>
  <div v-if="movie" class="movie-versions" :class="{ multiple }">
    <component
      :is="multiple ? 'button' : 'div'"
      v-for="(row, i) in movies"
      :key="versions[i].file_key || i"
      class="cut-row"
      :aria-pressed="multiple ? i === index : undefined"
      @click="multiple && emit('select', i)"
    >
      <span v-if="multiple" class="lib-radio" aria-hidden="true"></span>
      <span class="cut-name">
        <strong>{{ row.title }}</strong>
        <em v-if="row.version">{{ row.version }}</em>
      </span>
      <small v-if="row.description">{{ row.description }}</small>
      <span class="cut-size">{{ versions[i].size }}</span>
    </component>
  </div>
  <div v-else-if="multiple" class="lib-versions">
    <button v-for="(v, i) in versions" :key="i" :aria-pressed="i === index" @click="emit('select', i)">
      <span class="lib-radio"></span>
      <span>
        <FilmListFormats :formats="options[i].formats" detail />
        <small>{{ options[i].description }}</small>
      </span>
      <small>{{ v.size }}</small>
    </button>
  </div>
  <div v-if="managing" class="cc-file lib-flex">
    <FileVideo />{{ active.file || '未提供文件名' }}
  </div>
  <template v-else>
    <component
      v-if="movie"
      :is="expandable ? 'button' : 'div'"
      class="movie-name inline-toggle"
      :aria-expanded="expandable ? files : undefined"
      @click="expandable && toggleFile()"
    >
      <FileVideo /><span>{{ active.file || '未提供文件名' }}</span><ChevronDown v-if="expandable" />
    </component>
    <button
      v-else
      class="lib-action lib-file-toggle inline-toggle"
      :aria-expanded="files"
      @click="toggleFile"
    >
      <FolderOpen />{{ versions.length === 1 && !insideTab ? '版本与文件' : '查看文件' }}<small>{{ fileSummary }}</small
      ><ChevronDown />
    </button>
    <InlineReveal :open="expandable && files" :key="targetKey">
      <div class="lib-path">
        <strong v-if="!movie">{{ active.file || '未提供本地文件名' }}</strong>
        <template v-if="showHistory">
          <small>整理前文件名</small>
          <span v-if="active.original_file">{{ original.before }}<mark v-if="original.marker">{{ original.marker }}</mark>{{ original.after }}</span>
          <span v-else>未找到可核对的整理记录</span>
        </template>
        <template v-if="folder">
          <small v-if="movie">所在目录</small>
          <span>{{ folder }}</span>
        </template>
        <a
          v-if="link"
          :href="link"
          target="_blank"
          rel="noopener noreferrer"
          ><ProviderMark :name="serverName(film)" />在 {{ serverName(film) }} 中打开条目<ArrowUpRight
        /></a>
      </div>
    </InlineReveal>
    <div v-if="target && (upgrade || canRemove)" class="edition-actions">
      <RouterLink v-if="upgrade" :to="upgrade"><ArrowUpCircle />升级此版本</RouterLink>
      <button v-if="canRemove" @click="emit('select', index); removing = true"><Trash2 />删除此版本</button>
    </div>
    <VersionRemoval v-if="removing && target && canRemove && server" :key="target.key"
      :target="target" :server="server" :title="title(film)"
      @close="removing = false" @removed="emit('removed', $event)" />
    <LibraryStreams
      :key="targetKey + ':' + index"
      :version="active"
      :can-manage="!!canManage"
      @subtitles="emit('subtitles')"
    />
  </template>
</template>

<style scoped>
.edition-actions { display: flex; flex-wrap: wrap; column-gap: 24px; align-items: center; padding-block: 3px }
.edition-actions :is(a, button) {
  min-height: 44px; font-size: 13px; color: var(--signal); display: inline-flex; gap: 6px; align-items: center
}
.edition-actions button { color: light-dark(#b22a28, #ff8882) }
.edition-actions svg { width: 16px; height: 16px }
.movie-versions { display: grid; gap: 2px }
.lib-inside .movie-versions { margin-top: 9px }
.movie-versions .cut-row {
  display: grid;
  align-items: center;
  grid-template-columns: minmax(0, 1fr) auto auto;
  gap: 3px 13px;
  min-height: 34px;
  color: var(--ink);
  font-size: 14px;
}
.movie-versions.multiple .cut-row {
  grid-template-columns: 16px minmax(0, 1fr) minmax(125px, 29%) auto;
  min-height: 48px;
  padding: 10px 11px;
}
.cut-row[aria-pressed='true'] { background: var(--warm) }
.cut-row[aria-pressed='true'] .lib-radio {
  border: 1.5px solid var(--signal);
  background: var(--signal);
  box-shadow: inset 0 0 0 2.5px var(--warm);
}
.cut-row[aria-pressed='false']:hover { background: var(--wash) }
.cut-name { display: flex; flex-wrap: wrap; align-items: baseline; gap: 1px 9px }
.cut-name strong { font-size: 15px }
.cut-name em { color: var(--quiet); font: italic 15px/1.2 var(--serif) }
.cut-size { grid-column: -2; justify-self: end; white-space: nowrap }
.multiple .cut-size { min-width: 68px; text-align: right }
.lib .movie-name {
  width: 100%;
  display: flex;
  align-items: center;
  gap: 10px;
  min-height: 46px;
  padding-block: 8px;
  color: var(--quiet);
  font-size: 13.5px;
  font-weight: 400;
}
.movie-name span { text-align: left; min-width: 0; flex: 1; user-select: text }
.movie-name svg { flex: none }
.lib-path { user-select: text }
.lib-path mark { background: none; color: var(--signal); font-weight: 650 }
.lib-path span + small { margin-top: 4px }
.movie-name ~ .lib-info { border-top: 1px solid var(--line) }
@container edition (max-width: 490px) {
  .movie-versions .cut-row { grid-template-columns: minmax(0, 1fr) auto; column-gap: 9px }
  .movie-versions.multiple .cut-row { grid-template-columns: 16px minmax(0, 1fr) auto }
  .cut-name { grid-column: -3 }
  .cut-row small { grid-column: -3; grid-row: 2 }
  .cut-row .lib-radio, .cut-size { grid-row: 1 / span 2 }
  .cut-name strong { font-size: 14px }
}
</style>
