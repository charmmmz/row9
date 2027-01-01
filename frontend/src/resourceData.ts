import { computed, ref, type Ref, watch } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { allowed, request } from './api'
import type { Holdings } from './filmDetail'
import { defaults, librarySpecs, type Candidate, type Preferences } from './resourceScore'

export function usePreferences(enabled = true) {
  const client = useQueryClient()
  const key = ['resource-preferences']
  const saving = ref(false)
  const message = ref('')
  const query = useQuery({
    queryKey: key,
    queryFn: ({ signal }) => request<Preferences>(key[0], signal),
    refetchOnWindowFocus: true,
    staleTime: 10000,
    enabled: computed(() => enabled && !saving.value),
  })
  async function save(change: Partial<Preferences>) {
    if (saving.value) return false
    saving.value = true
    message.value = ''
    try {
      await client.cancelQueries({ queryKey: key })
      const data = await request<Preferences>(key[0], undefined, change)
      client.setQueryData(key, data)
      if (change.release !== undefined) {
        void client.invalidateQueries({ queryKey: ['resources'] })
      }
      if (change.weight !== undefined || change.release !== undefined) {
        // The next subscription form should start with the new search weight.
        for (const name of ['following-options', 'subscriptions']) {
          client.removeQueries({ queryKey: [name], type: 'inactive' })
          void client.invalidateQueries({ queryKey: [name], type: 'active' })
        }
      }
      return true
    } catch (e) {
      message.value = (e as Error).message
      return false
    } finally {
      saving.value = false
    }
  }
  return {
    preferences: computed(() => query.data.value || defaults),
    save,
    saving,
    message,
    ready: query.isSuccess,
    failed: query.isError,
    retry: query.refetch,
  }
}

export function useComparisonLibrary(item: Ref<Candidate | undefined>) {
  const granted = allowed('我的媒体库')
  const index = ref(0)
  const key = computed(
    () => ['film-library', item.value?.kind, item.value?.row.tmdbid, undefined, item.value?.season] as const,
  )
  const library = useQuery({
    queryKey: key,
    enabled: computed(() => granted && !!item.value?.valid),
    queryFn: ({ queryKey: [, kind, id, , season], signal }) =>
      request<Holdings>('films/' + kind + '/' + id + '/library?season=' + season, signal),
    // Recheck when returning from the list after Jellyfin has indexed a new version.
    staleTime: 0,
  })
  const versions = computed(() => {
    const target = item.value
    const data = library.data.value
    if (!granted || !target?.valid || !data) return []
    return target.kind === 'MOV' ? data.versions : data.episodes[target.episode] || []
  })
  watch(
    () => item.value?.target,
    () => {
      index.value = 0
    },
  )
  const shelf = computed(() => {
    const server = library.data.value?.server || ''
    const label = server.slice(0, 1).toUpperCase() + server.slice(1)
    const file = versions.value[index.value] || versions.value[0]
    let status = ''
    if (!granted) status = '无片库权限'
    else if (!item.value?.valid)
      status = item.value?.kind === 'TV' && !item.value?.episode ? '仅支持单集对照' : '无法匹配馆藏'
    else if (library.isError.value) status = '馆藏读取失败'
    else if (library.isPending.value) status = '核对中…'
    else if (!library.data.value?.local) status = '未入库'
    else if (!library.data.value.complete) status = '馆藏信息不全'
    else if (!file) status = '本集未入库'
    return {
      status,
      server: label,
      specs: file ? librarySpecs(file, label) : undefined,
      file: file?.file,
      version: file,
      inferred: file?.inference_note,
      versions: versions.value,
      failed: library.isError.value,
    }
  })
  return { shelf, index, retry: library.refetch }
}
export type Shelf = ReturnType<typeof useComparisonLibrary>['shelf']['value']
