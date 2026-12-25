import { useQuery } from '@tanstack/vue-query'
import { allowed, request, session } from './api'

export function useActivityCount() {
  return useQuery({
    queryKey: ['activityCount'],
    queryFn: ({ signal }) => request<{ unread: number }>(session.releaseAlerts ? 'activity?count=1&alerts=1' : 'activity?count=1', signal),
    enabled: allowed('下载管理') || allowed('媒体整理') || allowed('订阅管理'),
    refetchInterval: 30000,
    refetchOnWindowFocus: true,
    staleTime: 10000,
  })
}
