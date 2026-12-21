import { computed, ref, type Ref } from 'vue'
import type { Film } from './api'

export function imageUrl(url?: string) {
  if (!url) return ''
  if (/^\/(?:mediaserver|tmdb|douban|fanart)\/image\?/.test(url)) return url
  const fanart = /^https:\/\/assets\.fanart\.tv\/fanart\/([A-Za-z0-9_-]{1,255}\.(?:jpg|jpeg|png|webp))$/.exec(url)
  if (fanart) return '/fanart/image?file=' + fanart[1]
  if (/^https?:\/\/(?:image\.tmdb\.org|media\.themoviedb\.org)\//i.test(url)) return '/tmdb/image?url=' + encodeURIComponent(url)
  if (/^https?:\/\/[\w.-]+\.doubanio\.com\//i.test(url)) return '/douban/image?url=' + encodeURIComponent(url)
  return ''
}

export function firstBackdrop(failed: Set<string>, ...sources: (string | undefined)[]) {
  for (const source of sources) {
    const url = imageUrl(source)
    if (url && !failed.has(url)) return url
  }
  return ''
}

// Both sources are optional, authenticated Row 9 image routes. Only try the
// online lookup after the library has answered or its image failed.
export function titleLogo(local: string | undefined, online: string | undefined, failed: Set<string>) {
  if (local?.startsWith('/mediaserver/image?') && !failed.has(local)
    && new URLSearchParams(local.split('?')[1]).get('image_type') === 'Logo') return local
  return online?.startsWith('/tmdb/logo?') && !failed.has(online) ? online : ''
}

function serverBackdrop(item: Film) {
  if (item.local && ['jellyfin', 'emby'].includes(item.media_server || '') && item.item_id)
    return '/mediaserver/image?item_id=' + encodeURIComponent(item.item_id) + '&image_type=Backdrop'
  return ''
}

export function backdrop(item: Film) {
  return item.backdrop ? imageUrl(item.backdrop) : serverBackdrop(item)
}

// Request a list-size rendition through Row 9, leaving the detail URL unchanged.
export function previewBackdrop(item: Film) {
  const url = backdrop(item)
  if (!url || url === imageUrl(item.image)) return ''
  return url.startsWith('/tmdb/image?') ? url + '&size=w780' : url
}

// While holdings refresh, only reuse a versioned backdrop for this copy.
// The browser can reuse the image and its framing headers under the same URL.
export function cachedLibraryBackdrop(item: Film, version?: string) {
  const url = version || (item.media_server === 'jellyfin' && item.local && item.item_id && item.backdrop)
  if (!url || !url.startsWith('/mediaserver/image?')) return ''
  const params = new URLSearchParams(url.split('?')[1])
  const id = params.get('item_id')
  if (!id || (item.item_id && id !== item.item_id)) return ''
  if (params.get('image_type') !== 'Backdrop' || !params.get('tag')) return ''
  return url
}

// LibraryDetail is keyed by work. Keep the current image until it fails, even
// when the catalog fills in a different URL or the holdings query refreshes.
export function useLibraryBackdrop(item: Film, catalog: Ref<Film | undefined>,
  version?: Ref<string | undefined>, checking?: Ref<boolean>) {
  const primary = serverBackdrop(item)
  const failed = ref(new Set<string>())
  const art = computed<string>((current) => {
    if (current && !failed.value.has(current)) return current
    if (checking?.value && item.media_server === 'jellyfin') {
      const cached = cachedLibraryBackdrop(item, version?.value)
      return failed.value.has(cached) ? '' : cached
    }
    const candidates = [version?.value || primary, imageUrl(item.backdrop), imageUrl(catalog.value?.backdrop)]
    return candidates.find((url) => url && !failed.value.has(url)) || ''
  })
  function reject(url: string) {
    if (url) failed.value.add(url)
  }
  return { art, reject }
}
