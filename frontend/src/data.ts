import { useQuery } from '@tanstack/vue-query'
import { allowed, request, session } from './api'

export function useActivityCount() {
  const params = new URLSearchParams({ count: '1' })
  if (session.releaseAlerts) params.set('alerts', '1')
  if (session.watchedActivity) params.set('watched', '1')
  return useQuery({
    queryKey: ['activityCount'],
    queryFn: ({ signal }) => request<{ unread: number }>('activity?' + params, signal),
    enabled: allowed('下载管理') || allowed('媒体整理') || allowed('订阅管理'),
    refetchInterval: 30000,
    refetchOnWindowFocus: true,
    staleTime: 10000,
  })
}
