import { computed, shallowRef } from 'vue'

// Share one live system preference across all cards and open dialogs.
const media = typeof matchMedia === 'function' ? matchMedia('(prefers-reduced-motion: reduce)') : undefined
const systemReduced = shallowRef(!!media?.matches)
const onChange = (event: MediaQueryListEvent) => { systemReduced.value = event.matches }
media?.addEventListener?.('change', onChange)
import.meta.hot?.dispose(() => media?.removeEventListener?.('change', onChange))

// The appearance store binds to this ref. Standalone controls don't need a login session.
export const motionPreference = shallowRef(false)
const reduced = computed(() => motionPreference.value || systemReduced.value)

export function useReducedMotion() {
  return reduced
}

export function prefersReducedMotion() {
  return reduced.value
}
