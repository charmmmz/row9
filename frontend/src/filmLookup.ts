import { request, type Film } from './api'

export type LibraryHits = {
  items: Film[]
  total: number
  partial: boolean
  fallback: boolean
}

export function lookup<T>(scope: 'library' | 'online', params: Record<string, string>, signal?: AbortSignal) {
  return request<T>('/api/v1/search/films?' + new URLSearchParams({ ...params, scope }), signal)
}

export function searchNotice(data?: Partial<Pick<LibraryHits, 'partial' | 'fallback'>>) {
  if (data?.fallback) return '多语言搜索暂不可用'
  if (data?.partial) return '搜索结果不完整'
  return ''
}
