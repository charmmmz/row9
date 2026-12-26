<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { useQueryClient } from '@tanstack/vue-query'
import { request } from './api'
import { formatBytes } from './fileSize'
import type { Holdings } from './filmDetail'
import { withoutEdition, type EditionTarget } from './library'
import LoadingStatus from './LoadingStatus.vue'
import ResourceModal from './ResourceModal.vue'

const props = defineProps<{ target: EditionTarget; server: string; title: string }>()
const emit = defineEmits<{ close: []; removed: [refreshed: boolean] }>()
const cache = useQueryClient()
// Keep the preview and commit bound to the same file even if the detail reloads.
const { target, server } = props
const fields = {
  kind: target.film.type, mid: target.film.tmdbid, item: target.film.item_id,
  key: target.version.file_key, season: target.season, episode: target.episode, server,
}
type Preview = { path: string; links: number; size: number; ticket: string }
const preview = ref<Preview>()
const writing = ref(false)
const error = ref('')
async function check() {
  error.value = ''
  try {
    preview.value = await request<Preview>('library/versions/preview', undefined, fields)
  } catch (e) {
    error.value = (e as Error).message
  }
}
onMounted(check)
async function remove() {
  if (!preview.value?.ticket || writing.value) return
  writing.value = true
  try {
    const result = await request<{ removed: boolean; refreshed: boolean }>('library/versions/remove', undefined,
      { ...fields, ticket: preview.value.ticket, confirmed: true })
    if (!result.removed) throw new Error('未能确认删除结果，请刷新片库。')
    const queryKey = ['film-library', fields.kind]
    const predicate = ({ queryKey: key }: { queryKey: readonly unknown[] }) =>
      (key[2] === fields.mid || key[3] === fields.item) && (!fields.episode || Number(key[4]) === fields.season)
    await cache.cancelQueries({ queryKey, predicate })
    cache.setQueriesData<Holdings>({ queryKey, predicate }, stock =>
      stock && (stock.media_server || stock.server) === server ? withoutEdition(stock, target) : stock)
    void cache.invalidateQueries({ queryKey: ['library'], refetchType: 'none' })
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
    <strong>{{ title }}<template v-if="fields.episode"> · 第 {{ fields.season }} 季 第 {{ fields.episode }} 集</template></strong>
    <template v-if="preview">
      <p class="path">{{ preview.path }}</p>
      <p>{{ formatBytes(preview.size) }} · {{ preview.links > 1
        ? '此文件有 ' + preview.links + ' 个硬链接，删除这个路径不会释放视频占用的空间。'
        : '这是最后一个硬链接，删除后无法恢复。' }}</p>
      <p>只移除此片库视频，保留其他版本、下载源文件、外挂字幕和整理记录。</p>
    </template>
    <p v-else-if="error" role="alert">{{ error }}</p>
    <p v-else><LoadingStatus label="正在核对片库文件" /></p>
    <div class="controls">
      <button :disabled="writing" @click="emit('close')">取消</button>
      <button v-if="error" @click="check">重新核对</button>
      <button v-else-if="preview" class="delete" :disabled="writing" @click="remove">
        <LoadingStatus v-if="writing" label="正在删除" /><template v-else>永久删除此版本</template>
      </button>
    </div>
  </ResourceModal>
</template>
<style scoped>
.remove-version { width: min(480px, calc(100% - 16px)); overflow-wrap: anywhere; line-height: 1.6 }
p { margin: 12px 0; color: var(--quiet) }
.path { color: inherit; padding: 12px; background: var(--wash); border-radius: 10px; user-select: text }
.controls { display: flex; flex-wrap: wrap; justify-content: flex-end; margin-top: 18px; gap: 10px }
.controls button { padding: 0 16px; min-height: 44px; border-radius: 10px; background: var(--wash); font-weight: 600 }
.controls .delete { color: white; background: #b22a28 }
</style>
