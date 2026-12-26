<script setup lang="ts">
import { ref } from 'vue'
import { Check, ChevronDown, Globe, Languages } from '@lucide/vue'
import { tmdb, regions, languages, useSaveTMDB } from './tmdbPreferences'
import InlineReveal from './InlineReveal.vue'

const rows = [
  { key: 'region', title: '地区', icon: Globe, options: regions },
  { key: 'language', title: '资料语言', icon: Languages, options: { inherit: '跟随服务器', ...languages } },
] as const
type Key = typeof rows[number]['key']
const open = ref<Key>()
const saving = ref(false)
const error = ref('')
const save = useSaveTMDB()
function summary(options: Record<string, string>, key: string) {
  return options[key] ?? key
}
async function select(key: Key, value: string) {
  if (saving.value) return
  error.value = ''
  saving.value = true
  try {
    if (tmdb.value?.[key] !== value) await save(key, value)
    open.value = undefined
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <div v-if="tmdb" class="tmdb-settings" :aria-busy="saving">
    <div v-for="row in rows" :key="row.key" class="preference">
      <button class="inline-toggle" :aria-expanded="open === row.key" :disabled="saving"
        @click="open = open === row.key ? undefined : row.key">
        <component :is="row.icon" />{{ row.title }}
        <span>{{ summary(row.options, tmdb[row.key]) }}<template v-if="tmdb[row.key] === 'inherit'"> · {{ summary(languages, tmdb.serverLanguage) }}</template></span>
        <ChevronDown />
      </button>
      <InlineReveal :open="open === row.key">
        <div class="choices" role="group" :aria-label="row.title">
          <button v-for="(label, code) in row.options" :key="code" :class="{ inherit: code === 'inherit' }"
            :aria-pressed="tmdb[row.key] === code" :disabled="saving" @click="select(row.key, String(code))">
            {{ label }}
            <span v-if="code === 'inherit'">{{ summary(languages, tmdb.serverLanguage) }}</span>
            <Check v-if="tmdb[row.key] === code" />
          </button>
        </div>
      </InlineReveal>
    </div>
    <p v-if="error" role="alert">{{ error }}</p>
  </div>
</template>

<style scoped>
.preference { border-bottom: 1px solid var(--line); }
button { display: flex; gap: 12px; align-items: center; min-height: 46px; padding: 0 12px; color: var(--ink); }
.inline-toggle { width: 100%; min-height: 62px; padding: 0; font-weight: 500; }
span { margin-left: auto; font-weight: 400; color: var(--quiet); }
svg { width: 18px; height: 18px; flex: none; }
.inline-toggle svg { color: var(--quiet); }
.choices { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 4px 12px; padding-bottom: 16px; }
.choices button { justify-content: space-between; border-radius: 10px; font-size: 15px; }
.choices button:hover { background: color-mix(in srgb, var(--ink) 5%, transparent); }
.choices button[aria-pressed=true] { color: var(--signal); background: color-mix(in srgb, var(--signal) 9%, transparent); }
.inherit { grid-column: 1 / -1; }
</style>
