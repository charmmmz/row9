import { computed, ref, type Ref } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { request, session } from './api'
import { region } from './tmdbPreferences'
import { calendarAddress, reminderID, type ReminderSettings } from './calendarReminders'
import type { CalendarEvent } from './following'

const endpoint = 'following/reminders'

export function useCalendarSync(available: Ref<boolean>, updated: Ref<string | undefined>) {
  const client = useQueryClient()
  const key = computed(() => ['following', 'reminders', session.scope, region.value, updated.value])
  const { data, error, refetch } = useQuery({
    queryKey: key,
    queryFn: ({ signal }) => request<ReminderSettings>(endpoint, signal),
    enabled: available,
    staleTime: 0,
    refetchOnWindowFocus: true,
    refetchInterval: 60000,
    retry: false,
  })
  const included = computed(() => new Set(data.value?.included))
  const has = (event: CalendarEvent) => included.value.has(reminderID(event))
  const hasSeason = (event: CalendarEvent) => data.value?.items.some(i => i.id === reminderID(event, true)) ?? false
  const busy = ref(false)
  const message = ref('')
  const problem = ref('')
  const showing = ref(false)
  const manualURL = ref('')
  function open() {
    message.value = problem.value = manualURL.value = ''
    showing.value = true
    if (!busy.value) refetch()
  }
  async function change(body: Record<string, unknown>, destination?: 'calendar' | 'clipboard') {
    if (busy.value) return false
    busy.value = true
    message.value = problem.value = manualURL.value = ''
    const queryKey = key.value
    try {
      await client.cancelQueries({ queryKey })
      const { path, ...settings } = await request<ReminderSettings & { path?: string }>(endpoint, undefined, body)
      // Do not store the bearer URL in query cache or account preferences.
      client.setQueryData(queryKey, settings)
      if (destination) {
        const link = calendarAddress(settings.domain, location.origin, path || '')
        if (!link) throw new Error('请使用 HTTPS 打开 Row 9，或设置服务器的 HTTPS 外网地址。')
        if (destination === 'calendar') {
          location.assign(link.webcal)
          message.value = '请在日历中确认订阅。未打开时可复制链接。'
        } else {
          try {
            await navigator.clipboard.writeText(link.https)
            message.value = '已复制私人订阅链接'
          } catch {
            manualURL.value = link.https
          }
        }
      }
      return true
    } catch (err) {
      problem.value = (err as Error).message
      return false
    } finally {
      busy.value = false
    }
  }
  async function toggle(event: CalendarEvent, season = false) {
    const enabled = !(season ? hasSeason(event) : has(event))
    if (!await change({ action: 'set', id: reminderID(event, season), enabled })) return false
    if (enabled && !data.value?.active) {
      open()
      message.value = '已保存提醒，请在系统日历中订阅一次。'
    }
    return true
  }
  return { data, busy, message, problem, manualURL, showing, error, refetch, has, hasSeason, open, change, toggle }
}
