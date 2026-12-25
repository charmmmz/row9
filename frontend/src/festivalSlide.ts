// Keep three consecutive films in view, including at the ends of the program.
// Each unit of x is one poster spacing. Mirror the layout in WeeklyFestival.swift.
function slot(i: number, focus: number, last: number) {
  const offset = i - Math.max(1, Math.min(focus, last - 1))
  if (Math.abs(offset) > 1) return { x: Math.sign(offset) * 1.48, opacity: 0 }
  const x = focus === 0 ? [-.965, .015, .97][offset + 1]
    : focus === last ? [-.97, -.015, .965][offset + 1] : offset
  return { x, opacity: 1 }
}

export function posterPosition(i: number, position: number, count: number) {
  const lower = Math.floor(position)
  const from = slot(i, lower, count - 1)
  const to = slot(i, Math.ceil(position), count - 1)
  const t = position - lower
  const distance = Math.min(2.2, Math.abs(i - position))
  const depth = Math.min(distance, 1) + Math.max(0, distance - 1) * .76
  return {
    x: from.x + (to.x - from.x) * t,
    opacity: from.opacity + (to.opacity - from.opacity) * t,
    depth,
    tilt: Math.sign(i - position) * depth * 5.72,
  }
}

interface WheelSample {
  delta: number // signed pixels
  time: number
  mode: number
  horizontal: boolean
  atEdge: boolean
}

// One step per trackpad swipe or mouse notch. Return zero for a partial swipe
// or its inertia, and undefined to leave the event to the page.
export function festivalWheel() {
  let distance = 0
  let previousTime = -Infinity
  let previousMode = -1
  let previousAmount = 0
  let peak = 0
  let decaying = false
  let previousNotch = false
  let steppedAt: number | undefined

  function reset() {
    distance = 0
    previousTime = -Infinity
    previousAmount = peak = 0
    decaying = previousNotch = false
    steppedAt = undefined
  }

  function step({ delta, time, mode, horizontal, atEdge }: WheelSample) {
    const amount = Math.abs(delta)
    const gap = time - previousTime
    const fresh = gap > 87 || delta * distance < 0 || mode !== previousMode
    previousMode = mode

    // Chromium also reports mouse wheels in pixels. Repeated, equally sized
    // ticks should advance immediately, even during a quick turn of the wheel.
    const sameTick = previousAmount > 0 && Math.abs(amount - previousAmount) < .75
    const notch = mode !== 0 || (!horizontal && amount >= 36 && (
      (fresh && amount >= 48)
      || (previousNotch && (sameTick || (gap > 38 && amount >= peak * .9)))
      || (sameTick && peak === previousAmount && !decaying && gap >= 30)
    ))
    // A new flick can accelerate while the previous one is still coasting.
    const impulse = steppedAt !== undefined && time - steppedAt > 65 && (
      (decaying && amount > previousAmount * 1.55 && amount >= 3)
      || (gap > 42 && amount >= Math.max(6, previousAmount * .94))
    )
    if (fresh || notch || impulse) reset()
    previousNotch = notch
    previousTime = time
    previousAmount = amount

    if (atEdge) {
      // Finish the swipe that reached the end without nudging the feed.
      if (steppedAt !== undefined && gap < 50 && time - steppedAt < 260 && amount < peak * 1.05) return 0
      reset()
      return undefined
    }
    peak = Math.max(peak, amount)
    if (amount < peak * .56) decaying = true
    if (steppedAt !== undefined) return 0
    distance += delta
    if (!notch && Math.abs(distance) < 12) return 0
    steppedAt = time
    return Math.sign(distance)
  }
  return { reset, step }
}
