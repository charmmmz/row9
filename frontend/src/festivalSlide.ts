// Keep three consecutive films in view, including at the ends of the program.
// Positions are measured in poster widths. Mirror the layout in WeeklyFestival.swift.
function slot(i: number, focus: number, last: number) {
  const offset = i - Math.max(1, Math.min(focus, last - 1))
  if (Math.abs(offset) > 1) return { x: Math.sign(offset) * 1.48, opacity: 0 }
  const x = focus === 0 ? [-.61, .37, 1.06][offset + 1]
    : focus === last ? [-1.06, -.37, .61][offset + 1] : offset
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

// Accumulate small trackpad deltas, then ignore inertia from the same swipe.
export function festivalWheel() {
  let previous = -Infinity
  let lastStep = -Infinity
  let distance = 0
  function reset() {
    distance = 0
    previous = -Infinity
  }
  function step(delta: number, time: number, discrete: boolean) {
    if (delta * distance < 0 || time - previous > (discrete ? 85 : 155)
      || (discrete && Math.abs(distance) >= 28 && time - lastStep > 220)) reset()
    previous = time
    if (Math.abs(distance) >= 28) return 0
    distance += delta
    if (Math.abs(distance) < 28) return 0
    lastStep = time
    return Math.sign(distance)
  }
  return { reset, step }
}
