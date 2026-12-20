// Normalized bounds include headroom. Keep the crop math aligned with StillLayout on iOS.
export type Region = [number, number, number, number]
export type StillMode = 'lineup' | 'ticket' | 'cover' | 'detail' | 'portrait'

export function readRegion(value: string | null): Region | undefined {
  if (!value) return
  try {
    const b = JSON.parse(value)
    if (Array.isArray(b) && b.length === 4 && b.every(n => Number.isFinite(n) && n >= 0 && n <= 1)
      && b[0] < b[2] && b[1] < b[3]) return b as Region
  } catch { /* Older proxies may strip or rewrite the optional header. */ }
}

// An actual group, including its headroom, must fit. Contrast and semantic
// regions can cover nearly the whole landscape. Use their upper center as a
// focus instead of reducing the entire backdrop to a thumbnail.
export function detailFocus(scene?: Region, faces?: Region): Region {
  if (faces) return faces
  if (!scene) return [.37, .23, .63, .63]
  const [l, t, r, b] = scene
  const dx = Math.max(0, r - l - .28)
  const dy = Math.max(0, b - t - .44)
  const center = (l + r) / 2
  return [l + dx * (1 - center), t + dy / 4, r - dx * center, b - dy * .75]
}

function origin(space: number, size: number, start: number, end: number, aim: number,
  safeStart = 0, safeEnd = space) {
  // Use the nearest full-bleed position, then shift onto the blurred extension
  // only when keeping the entire group clear of the title requires it.
  const ideal = space * aim - size * (start + end) / 2
  const covered = Math.max(Math.min(0, space - size), Math.min(Math.max(0, space - size), ideal))
  return Math.max(safeStart - start * size, Math.min(safeEnd - end * size, covered))
}

export function stillLayout(w: number, h: number, ratio: number, mode: StillMode, region?: Region) {
  if (mode === 'portrait') {
    // Portrait metadata describes the crop itself, not a group to fit inside a backdrop.
    const [l, t, r, b] = region ?? [0, 0, 0, 0]
    const side = (r - l) * ratio
    const crop = side >= .49 * Math.min(1, ratio) && Math.abs(side - (b - t)) < .01
    const height = crop ? Math.max(h / (b - t), w / side) : Math.max(h, w / ratio)
    const width = height * ratio
    const x = crop ? Math.max(w - width, -l * width) : (w - width) / 2
    const y = crop ? Math.max(h - height, -t * height) : (h - height) * .4
    return { width, height, x, y, left: 0, right: 0, top: 0, bottom: 0 }
  }
  const lineup = mode === 'lineup'
  const detail = mode === 'detail'
  const [l, t, r, b] = region ?? (detail ? detailFocus() : [.15, .06, .85, .92])
  const cover = Math.max(h, w / ratio)
  // Match the reserved title column and bottom action strip in filmDetail.css.
  const start = detail ? Math.min(w * .55, 328) + Math.min(8, w * .025) : 0
  const end = detail ? w * .97 : w
  const safeBottom = detail ? Math.max(h * .5, h - 96) : h
  const safeTop = detail ? Math.min(52, h * .18) : 0
  // Keep a sharp foreground over a soft extension when the subject cannot fit a full bleed crop.
  const height = Math.min(detail ? cover * 1.22 : cover, (safeBottom - safeTop) / (b - t),
    (end - start) / (ratio * (r - l)), lineup ? h * 3 / ratio : Infinity)
  const width = height * ratio
  const x = lineup && width <= w ? w - width
    : origin(w, width, l, r, detail ? .69 : lineup ? .68 : .5, start, end)
  const y = origin(h, height, t, b, detail || mode === 'cover' ? .38 : .5, safeTop, safeBottom)
  const fade = lineup ? Math.max(.07, Math.min(.36, l + x / width, l + .04)) : 0
  // Feather just the exposed seams without covering the subject.
  const left = fade || (x > .5 ? Math.min(.16, l + .025) : 0)
  const right = x + width < w - .5 ? Math.min(.16, 1 - r + .025) : 0
  const top = y > .5 ? Math.min(.12, t + .025) : 0
  const bottom = y + height < h - .5 ? Math.min(.12, 1 - b + .025) : 0
  return { width, height, x, y, left, right, top, bottom }
}

// Keep the gradient in row coordinates. The photo and its reflected edge
// must move together when smart framing makes a group shot narrower.
export function lineupLayout(w: number, h: number, ratio: number, region?: Region) {
  const tight = !!region && region[0] < .12
  const full = tight && region[2] - region[0] >= .98
  const space = w * (w <= 560 ? (tight ? .49 : .53) : (tight ? .41 : .465))
  const shot = stillLayout(space, h, ratio, 'lineup', region)
  return { ...shot, x: w - space + shot.x, tight, full }
}
