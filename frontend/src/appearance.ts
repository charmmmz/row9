import { reactive } from 'vue'
import { session } from './api'
import { motionPreference } from './motion'
import { createAppearanceStore, defaults, type AppearanceSettings, type Mode } from './appearanceSettings'

export type { Mode } from './appearanceSettings'
export const families = [
  ['纸白', '雾蓝', '亚麻'],
  ['炭黑', '午夜', '琥珀'],
]
const store = createAppearanceStore(session.scope, {
  getItem: (key) => localStorage.getItem(key),
  setItem: (key, value) => localStorage.setItem(key, value),
})
motionPreference.value = store.initial.reduce
export const appearance = reactive({ ...store.initial, reduce: motionPreference, dark: false })

export function applyAppearance() {
  appearance.dark =
    appearance.theme === 'dark' ||
    (appearance.theme === 'auto' && matchMedia('(prefers-color-scheme:dark)').matches)
  document.documentElement.dataset.theme = appearance.dark ? 'dark' : 'light'
  document.documentElement.classList.toggle('row9-reduce', appearance.reduce)
  document.documentElement.classList.toggle('row9-compact', appearance.compact)
  document.documentElement.dataset.preset = String(
    appearance.dark ? appearance.darkPreset : appearance.lightPreset,
  )
}

function update(changes: Partial<AppearanceSettings>) {
  Object.assign(appearance, changes)
  applyAppearance()
  store.save(appearance)
}
export function setTheme(theme: Mode) {
  update({ theme })
}
export function preset(index: number) {
  if (![0, 1, 2].includes(index)) return
  update({ [appearance.dark ? 'darkPreset' : 'lightPreset']: index })
}
export function density() {
  update({ compact: !appearance.compact })
}
export function motion() {
  update({ reduce: !appearance.reduce })
}
export function resetAppearance() {
  const previous = { ...appearance }
  update(defaults)
  return () => update(previous)
}
export function beginAppearancePreview() {
  store.begin(appearance)
}
export function finishAppearancePreview(keep = false) {
  store.finish(appearance, keep)
  applyAppearance()
}
