<script setup lang="ts">
import { computed, type Ref } from 'vue'
import { ArrowDown, ArrowUp, Eye, EyeOff, ChevronLeft, RotateCcw } from '@lucide/vue'
import { session, title, type Section } from './api'
import { baseLayout, densities, moved, shelfNames, type Layout, type ShelfId } from './discoverModel'
import { useDiscoverySettings } from './discoverySettings'
import FilmLayout from './FilmLayout.vue'
import Poster from './Poster.vue'
import Notice from './Notice.vue'

const props = defineProps<{ picks?: Section; rows: Section[]; available: Section[]; lists: Record<string, Ref<boolean>> }>()
const emit = defineEmits<{ done: []; reset: [] }>()
const { settings, message, layout, change, busy, error, retry } = useDiscoverySettings()
const save = (layout: Layout) => change('layout', { layout })
async function reset() {
  if (await save(baseLayout())) emit('reset')
}
const picksTitle = computed(() => props.picks?.title || '片库精选')
const preview = computed(() => props.picks ? [props.picks, ...props.rows] : props.rows)
const available = computed(() => new Set(props.available.map((row) => row.id)))
const columns = computed(() => ({ spacious: 4, standard: 5, compact: 6 })[layout.value.density])
function toggle(key: ShelfId) {
  const current = layout.value
  const hidden = current.hidden.includes(key)
    ? current.hidden.filter((n) => n !== key)
    : [...current.hidden, key]
  save({ ...current, hidden })
}
</script>
<template>
  <section>
    <button class="link" @click="emit('done')"><ChevronLeft />发现</button>
    <div class="db-heading">
      <h1>定制首页</h1>
      <button class="link" :disabled="!settings || busy" @click="reset">
        <RotateCcw />恢复默认
      </button>
    </div>
    <Notice loading-label="正在读取首页设置" v-if="!settings" :busy="!error" :error="error" @retry="retry()" />
    <div v-else class="customize">
      <section class="dc-settings">
        <div class="dc-line">
          <small>{{ session.username }} · 个人设置</small>
          <small role="status">{{ busy ? '保存中…' : message ? '保存失败' : '自动保存' }}</small>
        </div>
        <p v-if="message" role="alert" class="error">{{ message }}</p>
        <div class="dc-row">
          <span>{{ picksTitle }}<small v-if="!picks">暂无内容</small></span>
          <FilmLayout show-both :inert="busy" :aria-label="picksTitle + '浏览方式'" v-model="lists.top_picks.value" />
        </div>
        <div v-for="(key, i) of layout.order" :key="key" class="dc-row">
          <span :class="{ dimmed: layout.hidden.includes(key) }"
            >{{ shelfNames[key] }}<small v-if="!available.has(key)">暂无内容</small></span
          >
          <FilmLayout show-both :inert="busy" :aria-label="shelfNames[key] + '浏览方式'" v-model="lists[key].value" />
          <button
            class="small"
            :aria-label="'上移' + shelfNames[key]"
            :disabled="busy || !i"
            @click="save(moved(layout, i, -1))"
          >
            <ArrowUp />
          </button>
          <button
            class="small"
            :aria-label="'下移' + shelfNames[key]"
            :disabled="busy || i === layout.order.length - 1"
            @click="save(moved(layout, i, 1))"
          >
            <ArrowDown />
          </button>
          <button
            class="small"
            :disabled="busy"
            :aria-pressed="!layout.hidden.includes(key)"
            :aria-label="(layout.hidden.includes(key) ? '显示' : '隐藏') + shelfNames[key]"
            @click="toggle(key)"
          >
            <EyeOff v-if="layout.hidden.includes(key)" /><Eye v-else />
          </button>
        </div>
        <h2>海报密度</h2>
        <div class="db-chips">
          <button
            v-for="(v, k) of densities"
            :key="k"
            :aria-pressed="layout.density === k"
            :disabled="busy"
            @click="save({ ...layout, density: k })"
          >
            {{ v }}
          </button>
        </div>
        <RouterLink v-if="Object.keys(settings.removed).length" class="link" to="/discover?list=continue"
          >管理已移除的续播记录</RouterLink
        >
        <button class="primary" :disabled="busy" @click="emit('done')">完成</button>
      </section>
      <section class="dc-preview">
        <h2>首页预览</h2>
        <div v-for="row of preview" :key="row.id">
          <strong>{{ row.title }}</strong>
          <small>{{ row.subtitle }}</small>
          <div v-if="lists[row.id].value" class="dc-list">
            <div v-for="item of row.items.slice(0, 3)" :key="item.key">
              <Poster :src="item.image" /><span>{{ title(item) }}</span>
            </div>
          </div>
          <div v-else class="dc-grid" :style="{ '--columns': columns }">
            <span v-for="item of row.items.slice(0, columns)" :key="item.key" :title="title(item)"
              ><Poster :src="item.image"
            /></span>
          </div>
        </div>
      </section>
    </div>
  </section>
</template>
<style scoped>
.customize {
  display: grid;
  grid-template-columns: minmax(340px, 40fr) minmax(0, 60fr);
  gap: clamp(32px, 6vw, 95px);
  max-width: 1180px;
  margin-top: 30px;
}
.customize h2 {
  font-size: 23px;
  margin: 24px 0 13px;
}
.dc-settings {
  container-type: inline-size;
}
.dc-line {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 4px;
  padding-bottom: 9px;
}
.dc-row {
  display: grid;
  grid-template-columns: minmax(0, 1fr) auto repeat(3, 44px);
  align-items: center;
  gap: 2px;
  min-height: 60px;
  border-bottom: 1px solid var(--line);
}
.dc-row > button {
  width: 44px;
  height: 44px;
}
.dc-row > button[aria-pressed='true'] {
  color: var(--signal);
  background: var(--warm);
}
.dc-row small {
  display: block;
  font-size: 12px;
}
.dimmed {
  color: var(--quiet);
  text-decoration: line-through;
}
.db-chips {
  margin-bottom: 18px;
}
.dc-preview h2 {
  margin-top: 0;
}
.dc-preview > div {
  margin-top: 22px;
}
.dc-preview small {
  padding-left: 10px;
}
.dc-grid {
  display: grid;
  grid-template-columns: repeat(var(--columns), minmax(0, 1fr));
  gap: 9px;
  margin-top: 10px;
}
.dc-list { margin-top: 10px }
.dc-list > div {
  display: flex;
  align-items: center;
  gap: 12px;
  padding-block: 6px;
  border-bottom: 1px solid var(--line);
  overflow-wrap: anywhere;
}
.dc-list :is(img, .placeholder) {
  flex: none;
  width: 32px;
  height: 48px;
  border-radius: 4px;
  object-fit: cover;
}
.dc-grid :is(img, .placeholder) {
  width: 100%;
  aspect-ratio: 2/3;
  border-radius: 7px;
  object-fit: cover;
}
.dc-preview .placeholder {
  display: grid;
  place-items: center;
  background: var(--wash);
  color: var(--quiet);
}
.customize button:disabled {
  opacity: 0.45;
}
.primary {
  border-radius: 25px;
  float: right;
}
@media (max-width: 800px) {
  .customize {
    grid-template-columns: minmax(0, 1fr);
  }
}
@container (width < 310px) {
  .dc-row {
    grid-template-columns: 1fr repeat(3, 44px);
    justify-items: start;
    padding-block: 8px;
  }
  .dc-row > span:first-child { grid-column: 1 / -1 }
  .dc-row small { display: inline; margin-left: 8px }
}
</style>
