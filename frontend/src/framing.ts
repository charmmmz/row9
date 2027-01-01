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

// X-Row9-Faces includes the crop's headroom. Remove it before projecting onto
// the actual right-aligned photo, retaining any edge clipped by the source.
function detailFaces(shot: ReturnType<typeof stillLayout>, faces: Region) {
  const [l, t, r, b] = faces
  const left = shot.x + (l === 0 ? 0 : l + .05) * shot.width
  const right = shot.x + (r === 1 ? 1 : r - .05) * shot.width
  const top = shot.y + (t === 0 ? 0 : t + .10) * shot.height
  const bottom = shot.y + (b === 1 ? 1 : b - .08) * shot.height
  if (right > left && bottom > top) return { left, right, top, bottom }
}

export type DetailShade = {
  box: NonNullable<ReturnType<typeof detailFaces>>
  style: { '--fd-shade': string; '--fd-divider'?: string }
}

// Only use spare space inside the fixed heading when it can clear the faces.
export function detailLogoOffset(box: DetailShade['box'], slot: Pick<DOMRect, 'x' | 'y' | 'width' | 'height'>, ratio: number) {
  const height = slot.width / ratio
  const room = (slot.height - height) / 2
  if (room <= 0 || box.left >= slot.x + slot.width || box.right <= slot.x
    || box.bottom <= slot.y + room || box.top < slot.y + height) return 0
  return Math.max(-room, Math.min(0, box.top - 6 - (slot.y + room + height)))
}

// Keep these soft edges in sync with DetailShade on iOS. The horizontal
// and vertical masks add, so only the area near the faces becomes lighter.
export function detailShade(w: number, h: number, ratio: number, faces?: Region): DetailShade | undefined {
  if (!faces || !w || !h) return
  const shot = stillLayout(w, h, ratio, 'detail')
  const box = detailFaces(shot, faces)
  const bar = h - 96 // .fd-cover --bar
  if (!box || box.top >= bar + 3) return
  const { left, right, top } = box
  const scale = Math.min(1, shot.width / 580, shot.height / 326)
  // Restore the dark background before the action icons.
  const bottom = Math.min(box.bottom, bar + 3)
  const clearTop = Math.min(top + 6 * scale, bottom)
  const gradient = (angle: number, stops: [number, number][], inset = false) =>
    'linear-gradient(' + angle + 'deg,' + stops.map(([x, a]) =>
      `#000${a.toString(16)} ${inset ? 'calc(' + x + 'px - var(--gutter))' : x + 'px'}`).join(',') + ')'
  const masks = [
    gradient(90, [
      [left - 146 * scale, 15], [left - 113 * scale, 14], [left - 66 * scale, 7],
      [left - 18 * scale, 1], [left + 4 * scale, 0], [right + 14 * scale, 0],
      [right + 56 * scale, 1], [right + 118 * scale, 5], [right + 212 * scale, 12], [right + 308 * scale, 15],
    ]),
    gradient(180, [
      [top - 97 * scale, 15], [top - 62 * scale, 14], [top - 40 * scale, 11], [top - 12 * scale, 6],
      [clearTop, 3], [Math.max(clearTop, bottom - 5 * scale), 3], [bottom, 4],
      [bottom + 17 * scale, 11], [bottom + 29 * scale, 14], [bottom + 43 * scale, 15],
    ]),
  ]
  // Preserve contrast under the title when it overlaps a face on narrow covers.
  const title = Math.min(.55 * w, 328)
  const ink = Math.min(8, Math.round((bar - top - 26) / 6))
  if (ink > 0) masks.push(gradient(90, [[title * .8, ink], [title + 50, 0]]))
  const style: DetailShade['style'] = { '--fd-shade': masks.join(',') }
  if (box.bottom >= bar - 12 * scale) {
    style['--fd-divider'] = gradient(90, [
      [left - 76 * scale, 15], [left - 4 * scale, 0], [right + 24 * scale, 0], [right + 102 * scale, 15],
    ], true)
  }
  return { box, style }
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
