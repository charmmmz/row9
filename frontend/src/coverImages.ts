// Revisions, progress and episode numbers do not change a work's artwork.
export function coverIdentity(row: {
  type?: string; tmdbid?: string; id: string | number; backdrop?: string; image?: string
}) {
  return JSON.stringify([row.type, row.tmdbid || row.id, row.backdrop || row.image])
}

// Keep the high-resolution request running when a slow connection needs a
// preview. A late preview or a superseded selection can never replace it.
export function prepareCover(
  url: string, preview: string, show: (src: string) => void, fail: () => void, saveData = false,
) {
  let stopped = false
  let misses = 0
  let small: HTMLImageElement | undefined
  let timer: ReturnType<typeof setTimeout> | undefined
  const full = new Image()

  function stop() {
    stopped = true
    clearTimeout(timer)
    if (!full.complete) full.removeAttribute('src')
    if (small && !small.complete) small.removeAttribute('src')
  }
  function missed() {
    if (!stopped && ++misses === 2) fail()
  }
  function fallback() {
    if (stopped || small) return
    small = new Image()
    small.src = preview
    small.decode().then(() => { if (!stopped) show(preview) }, missed)
  }
  function ready() {
    if (stopped) return
    stop()
    show(url)
  }
  full.fetchPriority = 'high'
  full.src = url
  if (full.complete && full.naturalWidth) ready()
  else {
    if (!saveData) timer = setTimeout(fallback, 150)
    full.decode().then(ready, () => {
      if (stopped) return
      missed()
      clearTimeout(timer)
      fallback()
    })
  }
  return stop
}

export function savingData() {
  return !!(navigator as Navigator & { connection?: { saveData?: boolean } }).connection?.saveData
}
