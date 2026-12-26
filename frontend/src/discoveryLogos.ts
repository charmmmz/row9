import { watch } from 'vue'
import { allowed, request, session, type Film } from './api'
import { logoScope } from './tmdbPreferences'
import { preloadLogos } from './titleLogo'

export function useDiscoveryLogos(candidates: () => Film[]) {
  if (!session.logoPreload || !allowed('探索')) return
  watch([candidates, logoScope], ([films, scope], _, cleanup) => {
    const network = (navigator as Navigator & { connection?: { saveData?: boolean } }).connection
    if (!films.length || network?.saveData || !navigator.onLine) return
    const controller = new AbortController()
    const { signal } = controller
    const run = () => preloadLogos(films.slice(0, 16), scope, allowed('我的媒体库'), async items => {
      const data = await request<{ logos: (string | null)[] }>('discover/logos', signal, { items })
      return data.logos
    }, signal).catch(() => {})
    // Let the posters start first. Recheck once for artwork just prepared by the NAS.
    let timer = window.setTimeout(async () => {
      await run()
      if (!signal.aborted) timer = window.setTimeout(run, 1800)
    }, 100)
    cleanup(() => { window.clearTimeout(timer); controller.abort() })
  }, { immediate: true })
}
