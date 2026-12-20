type Ref = { id: number; revision: number }

function singleEpisode(name: string) {
  const codes = [...name.matchAll(/(?:^|[^a-z0-9])s(\d{1,2})e(\d{1,4})(?![a-z0-9])/gi)]
  if (codes.length !== 1 || !Number(codes[0][2])) return
  const code = codes[0]
  const tail = name.slice(code.index + code[0].length)
  if (/^[ ._]*[-+&–~][ ._]*(?:e|s\d+e)?\d|^[ ._-]+e\d/i.test(tail)) return
  return code
}

// Keep the episode number at the start of the second line even on small screens.
export function reviewFilename(path: string) {
  const name = path.split('/').pop() || path
  const code = singleEpisode(name)
  const title = code && name.slice(0, code.index).replace(/[ ._-]+$/, '')
  if (!title || !code) return { name, title: name, detail: '' }
  return { name, title, detail: name.slice(code.index).replace(/^[ ._-]+/, '') }
}

export function reviewEpisode(chosen: string[]) {
  if (chosen.length !== 1) return
  const code = singleEpisode(chosen[0].split('/').pop() ?? '')
  if (code) return { season: Number(code[1]), episode: Number(code[2]) }
}

export function reviewRef({ id, revision }: Ref) {
  return id + '.' + revision
}
export function reviewSelection(raw: unknown) {
  if (typeof raw !== 'string') return []
  return [...new Set(raw.split(',').filter((s) => /^[1-9]\d{0,15}\.[1-9]\d{0,15}$/.test(s)))].slice(0, 80)
}
export function reviewQuery(query: Record<string, unknown>) {
  const filter = typeof query.filter === 'string' ? query.filter.slice(0, 120).trim() : ''
  const focus =
    typeof query.focus === 'string' && /^[1-9]\d{0,15}$/.test(query.focus) ? query.focus : undefined
  const checked = reviewSelection(query.checked).join(',')
  return { filter: filter || undefined, focus, checked: checked || undefined }
}
