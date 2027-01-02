<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { onBeforeRouteLeave, onBeforeRouteUpdate } from 'vue-router'
import { useQuery } from '@tanstack/vue-query'
import {
  ChevronLeft,
  ChevronDown,
  Clock3,
  Check,
  Clapperboard,
  TvMinimal,
  CircleCheck,
  CircleMinus,
  Monitor,
  ListChecks,
  LibraryBig,
  ArrowDown,
  Film,
  Sun,
  Volume2,
} from '@lucide/vue'
import { request, session } from './api'
import LoadingStatus from './LoadingStatus.vue'
import coast from './assets/wish-coast.svg'
import SettingRow from './SettingRow.vue'
import { useSettingsRows } from './settingsRows'
const { mobile, expanded } = useSettingsRows()
const symbols = { source: Film, hdr: Sun, audio: Volume2 }

type Kind = 'film' | 'tv'
const categories = { source: '片源', hdr: '动态范围', audio: '音轨' }
type Category = keyof typeof categories
type Rule = Record<Category, string[]> & {
  target: '2160' | '1080' | '0'
  fallback: 'wait' | 'lower'
  library: 'skip' | 'upgrade'
}
type Preferences = Record<Kind, Rule> & { enabled: boolean }
type Snapshot = {
  revision: string
  preferences: Preferences
  configured: boolean
  warning: string
  days: string
  interval: string
  choices: Record<Category, string[]>
}
type Preview = {
  status: 'take' | 'skip' | 'wait'
  title: string
  reason: string
  items: { title: string; details: string; size: string; chosen: boolean }[]
}
const kinds = { film: '电影', tv: '剧集' }
const targets = { '2160': '4K', '1080': '1080p', '0': '不限' }
const kind = ref<Kind>('film')
watch(kind, () => {
  expanded.value = ''
})
const scene = ref('all')
const draft = ref<Preferences>()
const rule = computed(() => draft.value?.[kind.value])
const message = ref('')
const error = ref('')
const saving = ref(false)
const endpoint = 'douban-wish'
const { data, isPending, isError, refetch } = useQuery({
  queryKey: [endpoint, session.scope],
  queryFn: ({ signal }) => request<Snapshot>(endpoint, signal),
  refetchOnWindowFocus: false,
  refetchOnReconnect: false,
  gcTime: 0,
  retry: false,
})
const saved = ref<Snapshot>()
function reset() {
  expanded.value = ''
  if (saved.value) draft.value = JSON.parse(JSON.stringify(saved.value.preferences))
  message.value = error.value = ''
}
watch(
  data,
  (value) => {
    saved.value = value
    reset()
  },
  { immediate: true },
)
const changed = computed(() => JSON.stringify(saved.value?.preferences) !== JSON.stringify(draft.value))
function leave() {
  return !saving.value && (!changed.value || window.confirm('放弃未保存的想看偏好？'))
}
onBeforeRouteLeave(leave)
onBeforeRouteUpdate(leave)
const {
  data: match,
  isError: previewError,
  refetch: retry,
} = useQuery({
  queryKey: ['wish-preview', session.scope, kind, scene, computed(() => JSON.stringify(draft.value))],
  enabled: computed(() => !!draft.value),
  queryFn: ({ signal }) =>
    request<Preview>(endpoint, signal, {
      action: 'preview',
      preferences: draft.value,
      kind: kind.value,
      scene: scene.value,
    }),
  retry: false,
  staleTime: Infinity,
  gcTime: 30000,
})
function toggle(category: Category, option: string) {
  if (!rule.value) return
  const selected = rule.value[category]
  rule.value[category] = selected.includes(option)
    ? selected.filter((v) => v !== option)
    : [...selected, option]
}
async function save() {
  if (saving.value || !saved.value || !draft.value) return
  saving.value = true
  error.value = message.value = ''
  try {
    saved.value = await request<Snapshot>(endpoint, undefined, {
      action: 'save',
      confirm: true,
      revision: saved.value.revision,
      preferences: draft.value,
    })
    reset()
    message.value = '已保存'
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <section class="wish">
    <RouterLink class="link" to="/manage?item=douban"><ChevronLeft />豆瓣</RouterLink>
    <LoadingStatus v-if="isPending" label="正在读取想看偏好" />
    <button v-else-if="isError" class="link" @click="refetch()">读取失败，重新读取</button>
    <template v-else-if="saved && draft && rule">
      <header>
        <div class="headline">
          <h1>想看自动追更</h1>
          <button
            class="switch"
            role="switch"
            aria-label="启用想看自动追更"
            :aria-checked="draft.enabled"
            :disabled="saving"
            @click="draft.enabled = !draft.enabled"
          ></button>
        </div>
        <div v-if="!mobile || (!expanded && (changed || !saved.configured))" class="controls">
          <button class="link" :disabled="saving || !changed" @click="reset">还原</button>
          <button class="primary" :disabled="saving || (!changed && saved.configured)" @click="save">
            <Check />{{ saving ? '保存中…' : !changed && message ? message : '保存偏好' }}
          </button>
        </div>
        <div class="schedule">
          <Clock3 /><span v-if="saved.interval && saved.days"
            >{{ saved.interval === '1' ? '每小时' : '每 ' + saved.interval + ' 小时' }}检查近
            {{ saved.days }} 天的想看记录 · </span
          >新增共享追更 · {{ draft.enabled ? '自动搜索并下载' : '仅记录' }}
        </div>
        <p v-if="saved.warning" class="accent">{{ saved.warning }}</p>
        <p v-if="!saved.configured">首次保存后，「想看」单独按本页设置执行。</p>
        <p v-if="error" role="alert" class="accent">
          {{ error }} <button class="link" @click="leave() && refetch()">重新读取</button>
        </p>
      </header>
      <div class="columns">
        <fieldset :disabled="saving" aria-label="追更条件">
          <div class="kind" role="group" aria-label="媒体类型">
            <button v-for="(title, key) in kinds" :key="key" :aria-pressed="kind === key" @click="kind = key">
              <Clapperboard v-if="key === 'film'" /><TvMinimal v-else />{{ title }}
            </button>
          </div>
          <SettingRow
            label="目标分辨率"
            :icon="Monitor"
            :summary="targets[rule.target]"
            :value="rule.target"
            :changed="rule.target !== saved.preferences[kind].target"
            @restore="rule.target = $event"
          >
            <div class="setting">
              <span v-if="!mobile">目标分辨率</span>
              <div class="rail" role="group" aria-label="目标分辨率">
                <button
                  v-for="key in ['2160', '1080', '0'] as const"
                  :key="key"
                  :aria-pressed="rule.target === key"
                  @click="rule.target = key"
                >
                  {{ targets[key] }}
                </button>
              </div>
            </div>
          </SettingRow>
          <SettingRow
            v-if="rule.target !== '0'"
            :label="'没有 ' + targets[rule.target] + ' 时'"
            :icon="ArrowDown"
            :summary="
              rule.fallback === 'wait' ? '继续等待' : '接受 ' + (rule.target === '2160' ? '1080p' : '720p')
            "
            :value="rule.fallback"
            :changed="rule.fallback !== saved.preferences[kind].fallback"
            @restore="rule.fallback = $event"
          >
            <div class="setting">
              <span v-if="!mobile">没有 {{ targets[rule.target] }} 时</span>
              <div class="rail" role="group" aria-label="无目标分辨率时">
                <button :aria-pressed="rule.fallback === 'wait'" @click="rule.fallback = 'wait'">
                  继续等待
                </button>
                <button :aria-pressed="rule.fallback === 'lower'" @click="rule.fallback = 'lower'">
                  接受 {{ rule.target === '2160' ? '1080p' : '720p' }}
                </button>
              </div>
            </div>
          </SettingRow>
          <SettingRow
            label="已入库作品"
            :icon="LibraryBig"
            :summary="rule.library === 'skip' ? '跳过' : '升级到更高分辨率'"
            :value="rule.library"
            :changed="rule.library !== saved.preferences[kind].library"
            @restore="rule.library = $event"
          >
            <div class="setting">
              <span v-if="!mobile">已入库作品</span>
              <div class="rail" role="group" aria-label="已入库作品">
                <button :aria-pressed="rule.library === 'skip'" @click="rule.library = 'skip'">跳过</button>
                <button :aria-pressed="rule.library === 'upgrade'" @click="rule.library = 'upgrade'">
                  升级到更高分辨率
                </button>
              </div>
            </div>
          </SettingRow>
          <div class="heading">
            <h2>版本偏好</h2>
            <small>可多选，未命中也能下载</small>
          </div>
          <SettingRow
            v-for="(name, key) in categories"
            :key="key"
            :label="name"
            :icon="symbols[key]"
            :value="rule[key]"
            :summary="
              rule[key].length > 2 ? '已选 ' + rule[key].length + ' 项' : rule[key].join('、') || '不限'
            "
            :changed="rule[key].join() !== saved.preferences[kind][key].join()"
            @restore="rule[key] = $event"
          >
            <div class="setting multi">
              <span v-if="!mobile">{{ name }}</span>
              <div class="picks" role="group" :aria-label="name">
                <button
                  v-for="option in saved.choices[key]"
                  :key="option"
                  :aria-pressed="rule[key].includes(option)"
                  @click="toggle(key, option)"
                >
                  <Check v-if="rule[key].includes(option)" />{{ option }}
                </button>
              </div>
            </div>
          </SettingRow>
          <small v-if="rule.library === 'upgrade'" class="wish-note"
            >原画质未知时跳过。{{ kind === 'film' ? '' : '缺集时先补齐。' }}</small
          >
        </fieldset>
        <SettingRow label="匹配示例" :icon="ListChecks" :summary="match?.title">
          <aside>
            <div class="heading">
              <h2 v-if="!mobile">匹配示例</h2>
              <label>
                <select v-model="scene" aria-label="模拟资源情况">
                  <option value="all">全部版本</option>
                  <option value="hd">仅有 1080p</option>
                  <option value="in">已入库 1080p</option></select
                ><ChevronDown />
              </label>
            </div>
            <div class="still">
              <img :src="coast" alt="" />
              <h2>{{ kind === 'film' ? '灯塔以南' : '海岸来信' }}</h2>
              {{ kind === 'film' ? '电影 · 2025' : '剧集 · 第 1 季第 1 集' }}
            </div>
            <div>
              <button v-if="previewError" class="link" @click="retry()">预览失败，重试</button>
              <template v-else-if="match">
                <div
                  v-for="edition in match.items"
                  :key="edition.title"
                  class="edition"
                  :class="{ chosen: edition.chosen }"
                >
                  <span><Check v-if="edition.chosen" /></span>
                  <div>
                    <strong>{{ edition.title }}</strong
                    ><small>{{ edition.details }}</small>
                  </div>
                  <small>{{ edition.size }}</small>
                </div>
                <div class="result" role="status">
                  <CircleCheck v-if="match.status === 'take'" /><Clock3
                    v-else-if="match.status === 'wait'"
                  /><CircleMinus v-else />
                  <div>
                    <strong>{{ match.title }}</strong
                    ><small>{{ match.reason }}</small>
                  </div>
                </div>
              </template>
              <LoadingStatus v-else label="正在匹配示例资源" />
            </div>
          </aside>
        </SettingRow>
      </div>
    </template>
  </section>
</template>
<style scoped>
.wish {
  container-type: inline-size;
}
header {
  display: grid;
  grid-template-columns: 1fr auto;
  gap: 10px;
  margin: 14px 0 28px;
  color: var(--quiet);
  font-size: 14px;
}
.headline,
.controls,
.schedule,
.kind,
.setting,
.rail,
.picks,
.heading,
.edition,
.result,
.wish-note {
  display: flex;
  align-items: center;
  gap: 12px;
}
.headline {
  color: var(--ink);
  gap: 17px;
}
.headline h1 {
  font-size: clamp(30px, 4cqi, 44px);
  margin: 0;
}
.switch {
  background: var(--quiet);
  width: 42px;
  height: 25px;
  border-radius: 20px;
  justify-content: start;
  padding: 3px;
  position: relative;
}
.switch:after {
  content: '';
  position: absolute;
  inset: -9px 0;
}
.switch:before {
  content: '';
  width: 19px;
  height: 19px;
  background: var(--paper);
  border-radius: 50%;
  transition: transform 0.18s;
}
.switch[aria-checked='true'] {
  background: var(--signal);
}
.switch[aria-checked='true']:before {
  transform: translateX(17px);
}
.controls .primary {
  border-radius: 24px;
  min-height: 40px;
}
.controls {
  justify-self: end;
  gap: 18px;
}
.schedule,
header p {
  grid-column: 1/-1;
}
.schedule {
  gap: 5px;
  flex-wrap: wrap;
}
.schedule svg {
  width: 15px;
}
.columns {
  display: grid;
  grid-template-columns: minmax(0, 1.32fr) minmax(0, 1fr);
  gap: 5.6cqi;
}
fieldset {
  margin: 0;
  border: 0;
  padding: 0;
  min-width: 0;
}
.kind {
  gap: 25px;
  border-bottom: 1px solid var(--line);
  margin-bottom: 5px;
}
.kind button {
  height: 46px;
  padding-bottom: 8px;
  color: var(--quiet);
  border-bottom: 2px solid transparent;
}
.kind button[aria-pressed='true'] {
  color: var(--ink);
  font-weight: 600;
  border-color: var(--signal);
}
.setting,
.heading {
  justify-content: space-between;
}
.setting,
.edition {
  min-height: 64px;
  border-bottom: 1px solid var(--line);
  padding: 10px 0;
  font-size: 14px;
}
.rail {
  width: clamp(224px, 30cqi, 300px);
  max-width: 68%;
  background: var(--wash);
  padding: 3px;
  gap: 3px;
  border-radius: 11px;
}
.rail button,
.picks button {
  min-height: 33px;
  border-radius: 8px;
  color: var(--quiet);
  font-size: 13px;
}
.rail button {
  flex: 1;
}
.rail[aria-label='已入库作品'] button:last-child {
  flex: 2;
}
.rail button[aria-pressed='true'] {
  background: var(--ink);
  color: var(--paper);
  font-weight: 600;
}
.heading {
  min-height: 47px;
  flex-wrap: wrap;
  padding-bottom: 8px;
}
.heading h2 {
  font-size: 22px;
  margin: 0;
}
fieldset .heading {
  padding-top: 28px;
}
.picks {
  justify-content: end;
  flex-wrap: wrap;
  gap: 6px;
  max-width: 81%;
}
.picks button {
  gap: 5px;
  padding: 4px 10px;
  border: 1px solid var(--line);
}
.picks button[aria-pressed='true'] {
  background: var(--warm);
  color: var(--signal);
  border-color: transparent;
}
.picks button:hover {
  border-color: var(--signal);
}
.picks svg,
.edition svg {
  width: 14px;
}
aside label {
  position: relative;
}
.wish aside label select {
  appearance: none;
  padding: 5px 24px 5px 4px;
  background: var(--paper);
  border: none;
  color: var(--quiet);
  font-size: 14px;
  text-align-last: right;
  min-height: 36px;
}
aside label svg {
  position: absolute;
  right: 0;
  top: 50%;
  transform: translateY(-50%);
  pointer-events: none;
  color: var(--quiet);
}
.still img {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  z-index: -1;
}
.still {
  position: relative;
  isolation: isolate;
  overflow: hidden;
  display: flex;
  flex-direction: column;
  justify-content: end;
  width: 100%;
  aspect-ratio: 2.63;
  min-height: 120px;
  max-height: 210px;
  border-radius: 14px;
  background: #29252b center/cover;
  color: #fffaf0;
  padding: 5%;
  font-size: 13px;
  margin-bottom: 7px;
}
.still h2 {
  font-size: clamp(24px, 3cqi, 32px);
  margin: 0 0 4px;
  letter-spacing: 0.06em;
}
.edition > span {
  display: grid;
  place-items: center;
  width: 18px;
  height: 18px;
  border-radius: 50%;
  flex: none;
}
.edition > span:empty:before {
  content: '';
  background: var(--line);
  width: 6px;
  height: 6px;
  border-radius: 50%;
}
.chosen span {
  color: var(--paper);
  background: var(--signal);
}
.chosen strong,
.result svg {
  color: var(--signal);
}
.edition > small {
  margin-left: auto;
  white-space: nowrap;
}
.result {
  align-items: start;
  background: var(--panel);
  padding: 15px 16px;
  border-radius: 12px;
  margin-top: 16px;
  font-size: 14px;
}
.result svg {
  margin-top: 2px;
}
.wish .wish-note {
  display: flex;
  gap: 7px;
  align-items: start;
  margin-top: 18px;
}
@container (max-width:720px) {
  .columns {
    grid-template-columns: minmax(0, 1fr);
    gap: 28px;
  }
  .headline {
    justify-content: space-between;
  }
  header {
    grid-template-columns: 1fr;
    margin-bottom: 8px;
  }
  .headline {
    margin: 10px 0;
  }
  .schedule,
  header p {
    font-size: 13px;
    margin-bottom: 12px;
  }
  .controls {
    grid-column: 1/-1;
    order: 1;
  }
  .columns {
    margin-top: 10px;
  }
}
@container (max-width:540px) {
  .multi {
    flex-direction: column;
    align-items: start;
    gap: 8px;
  }
  .picks {
    max-width: 100%;
    justify-content: start;
  }
  .setting {
    font-size: 13px;
    gap: 6px;
  }
  .rail button {
    font-size: 12px;
  }
  .heading {
    gap: 6px;
  }
  .picks button {
    padding-inline: 8px;
  }
}
@media (pointer: coarse) {
  .rail button,
  .picks button {
    min-height: 44px;
  }
}
@media (max-width: 760px) {
  .setting-row .setting {
    border: 0;
    padding: 0;
    min-height: 44px;
  }
  .setting-row .rail,
  .setting-row .picks {
    width: 100%;
    max-width: none;
  }
  .setting-row .picks {
    justify-content: start;
  }
  .columns {
    gap: 0;
  }
  .setting-row .heading {
    padding-top: 0;
  }
}
@media (prefers-reduced-motion: reduce) {
  .switch:before {
    transition: none;
  }
}
</style>
