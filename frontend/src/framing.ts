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

function origin(space: number, size: number, start: number, end: number, aim: number) {
  const ideal = space * aim - size * (start + end) / 2
  const covered = Math.max(Math.min(0, space - size), Math.min(Math.max(0, space - size), ideal))
  return Math.max(-start * size, Math.min(space - end * size, covered))
}

export function stillLayout(w: number, h: number, ratio: number, mode: StillMode, region?: Region) {
  if (mode === 'detail') {
    // Show the entire still, flush with the top. Extra width stays behind the title.
    const width = Math.min(w, h * ratio)
    return { width, height: width / ratio, x: w - width, y: 0,
      left: width < w - .5 ? .16 : 0, right: 0, top: 0, bottom: .21 }
  }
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
  const [l, t, r, b] = region ?? [.15, .06, .85, .92]
  const cover = Math.max(h, w / ratio)
  // Keep a sharp foreground over a soft extension when the subject cannot fit a full bleed crop.
  const height = Math.min(cover, h / (b - t), w / (ratio * (r - l)), lineup ? h * 3 / ratio : Infinity)
  const width = height * ratio
  const x = lineup && width <= w ? w - width
    : origin(w, width, l, r, lineup ? .68 : .5)
  const y = origin(h, height, t, b, mode === 'cover' ? .38 : .5)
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
