<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { ChevronDown, FolderOpen, HardDrive, LockKeyhole } from '@lucide/vue'
import InlineReveal from './InlineReveal.vue'
import Poster from './Poster.vue'
import FilmListFormats from './FilmListFormats.vue'
import { useQueryClient } from '@tanstack/vue-query'
import { request } from './api'
import { formatBytes } from './fileSize'
import type { Holdings } from './filmDetail'
import { editionFormats, withoutEdition, type EditionTarget } from './library'
import LoadingStatus from './LoadingStatus.vue'
import ResourceModal from './ResourceModal.vue'

const props = defineProps<{ target: EditionTarget; server: string; title: string; poster?: string }>()
const emit = defineEmits<{ close: []; removed: [refreshed: boolean] }>()
const cache = useQueryClient()
// Keep the preview and commit bound to the same file even if the detail reloads.
const { target, server } = props
const fields = {
  kind: target.film.type, mid: target.film.tmdbid, item: target.film.item_id,
  key: target.version.file_key, season: target.season, episode: target.episode, server,
}
type Preview = {
  path: string; links: number; size: number; ticket: string
  download?: { path?: string; client?: string; name?: string; blocked?: string; ticket?: string }
}
const expanded = ref(false)
const both = ref(false)
const formats = editionFormats(target.version)
const preview = ref<Preview>()
const canDeleteBoth = computed(() => preview.value?.links === 2 && !!preview.value.download?.ticket && !preview.value.download.blocked)
const permanent = computed(() => both.value || preview.value?.links === 1)
const writing = ref(false)
const error = ref('')
async function check() {
  expanded.value = both.value = false
  error.value = ''
  try {
    preview.value = await request<Preview>('library/versions/preview', undefined, fields)
  } catch (e) {
    error.value = (e as Error).message
  }
}
onMounted(check)
async function remove() {
  if (!preview.value || writing.value || (both.value && !canDeleteBoth.value)) return
  const ticket = both.value ? preview.value.download?.ticket : preview.value.ticket
  if (!ticket) return
  writing.value = true
  try {
    const result = await request<{ removed: boolean; refreshed: boolean }>('library/versions/remove', undefined,
      { ...fields, ticket, confirmed: true, ...(both.value ? { scope: 'full' } : {}) })
    if (!result.removed) throw new Error('未能确认删除结果，请刷新片库。')
    const queryKey = ['film-library', fields.kind]
    const predicate = ({ queryKey: key }: { queryKey: readonly unknown[] }) =>
      (key[2] === fields.mid || key[3] === fields.item) && (!fields.episode || Number(key[4]) === fields.season)
    await cache.cancelQueries({ queryKey, predicate })
    cache.setQueriesData<Holdings>({ queryKey, predicate }, stock =>
      stock && (stock.media_server || stock.server) === server ? withoutEdition(stock, target) : stock)
    void cache.invalidateQueries({ queryKey: ['library'], refetchType: 'none' })
    if (both.value) {
      for (const key of ['manager', 'activity', 'activityCount', 'download-history'])
        void cache.invalidateQueries({ queryKey: [key] })
    }
    emit('removed', result.refreshed)
    emit('close')
  } catch (e) {
    preview.value = undefined
    error.value = (e as Error).message
  } finally {
    writing.value = false
  }
}
</script>
<template>
  <ResourceModal class="remove-version" title="删除此版本？" :busy="writing" @close="emit('close')">
    <template v-if="preview">
      <div class="summary">
        <div v-if="poster" class="art"><Poster :src="poster" /></div>
        <div>
          <strong>{{ title }}<template v-if="fields.episode"> · 第 {{ fields.season }} 季 第 {{ fields.episode }} 集</template></strong>
          <div class="specs"><FilmListFormats v-if="formats" :formats="formats" detail />{{ formatBytes(preview.size) }}</div>
          <small>{{ preview.path.split('/').pop() }}</small>
        </div>
      </div>
      <button class="paths inline-toggle" :aria-expanded="expanded" @click="expanded = !expanded">
        <FolderOpen />文件位置<span>{{ preview.links }} 个硬链接</span><ChevronDown />
      </button>
      <InlineReveal :open="expanded">
        <dl>
          <dt>片库文件<span class="warn">删除</span></dt>
          <dd>{{ preview.path }}</dd>
          <template v-if="preview.download?.path">
            <dt>下载源文件<span :class="{ warn: both }">{{ both ? '删除' : '保留' }}</span></dt>
            <dd>{{ preview.download.path }}</dd>
          </template>
          <template v-if="preview.download?.name">
            <dt>{{ preview.download.client }}<span :class="{ warn: both }">{{ both ? '删除' : '保留' }}</span></dt>
            <dd>{{ preview.download.name }}</dd>
          </template>
        </dl>
      </InlineReveal>
      <fieldset v-if="preview.links > 1" aria-label="删除范围" :disabled="writing">
        <label>
          <input v-model="both" type="radio" name="scope" :value="false" />
          <span>仅从片库移除<small>{{ canDeleteBoth ? '保留下载源文件和做种任务' : '保留其他硬链接和下载任务' }}</small></span>
        </label>
        <label v-if="preview.download">
          <input v-model="both" type="radio" name="scope" :value="true" :disabled="!canDeleteBoth" />
          <span>彻底删除此版本<small>{{ preview.download.blocked || '同时删除下载源文件和下载任务' }}</small></span>
          <LockKeyhole v-if="!canDeleteBoth" />
        </label>
      </fieldset>
      <p v-else class="warn">这是最后一个硬链接，删除后无法恢复。</p>
      <div class="space" aria-live="polite"><HardDrive />预计释放空间<strong>{{ formatBytes(permanent ? preview.size : 0) }}</strong></div>
    </template>
    <p v-else-if="error" role="alert">{{ error }}</p>
    <p v-else><LoadingStatus label="正在核对片库文件" /></p>
    <div class="controls">
      <button :disabled="writing" @click="emit('close')">取消</button>
      <button v-if="error" @click="check">重新核对</button>
      <button v-else-if="preview" class="confirm" :class="{ permanent }" :disabled="writing" @click="remove">
        <LoadingStatus v-if="writing" in-button label="正在删除" /><template v-else>{{ permanent ? '永久删除' : '从片库移除' }}</template>
      </button>
    </div>
  </ResourceModal>
</template>
<style scoped>
.remove-version { width: min(462px, calc(100% - 16px)); overflow-wrap: anywhere; line-height: 1.5 }
p { margin: 12px 0; color: var(--quiet) }
.summary, .specs, .paths, .space, dt, label { display: flex; align-items: center; gap: 9px }
.summary { gap: 14px; margin-bottom: 8px }
.summary strong { font-size: 17px }
.art { flex: 0 0 52px; height: 78px; border-radius: 6px; overflow: hidden }
.art :deep(img) { width: 100%; height: 100%; object-fit: cover }
.specs { flex-wrap: wrap; font-size: 13px; margin-block: 4px }
small { display: block; font-size: 13px; font-weight: 400; color: var(--quiet); margin-top: 3px }
.paths { width: 100%; min-height: 48px }
.paths span, dt span, .space strong, label svg { margin-left: auto }
.paths span, .paths svg, label svg, .space, dd { color: var(--quiet) }
.paths svg, .space svg, label svg { width: 17px; height: 17px; flex: none }
dl { margin: 0; font-size: 13px }
dd { margin: 2px 0 14px; user-select: text }
.warn { color: light-dark(#ae2d1e, #ff8680) }
fieldset { border: none; padding: 5px 0; margin: 0; min-width: 0; border-block: 1px solid var(--line) }
label { min-height: 68px; font-size: 15px; font-weight: 550; padding: 10px 0; gap: 13px; cursor: pointer }
label:has(input:disabled) { color: var(--quiet); cursor: default }
label input { width: 20px; height: 20px; accent-color: var(--signal); margin: 0; flex: none }
.space { margin: 16px 0 20px }
.space strong { color: var(--ink); font-size: 16px }
.controls { display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 10px }
.controls button { padding: 0 19px; min-height: 44px; border-radius: 24px; background: var(--wash); font-weight: 600 }
.controls .confirm { color: var(--paper); background: var(--ink) }
.controls .confirm.permanent { color: white; background: #b22a28 }
</style>
