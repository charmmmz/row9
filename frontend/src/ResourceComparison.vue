<script setup lang="ts">
import InlineReveal from './InlineReveal.vue'
import { computed, ref, onMounted, onUnmounted } from 'vue'
import {
  ArrowLeft,
  ArrowLeftRight,
  ArrowRight,
  Check,
  ChevronDown,
  CircleCheck,
  Equal,
  FileText,
} from '@lucide/vue'
import { labels, unknown, type Field, type Candidate, type Delta } from './resourceScore'
import { allowed } from './api'
import type { Shelf } from './resourceData'
import ResourceGrade from './ResourceGrade.vue'
const props = defineProps<{
  items: Candidate[]
  active: Candidate
  canChange: boolean
  best?: number
  shelf: Shelf
  upgrade?: boolean
  changes?: Record<number, Partial<Record<Field, Delta>>>
}>()
const emit = defineEmits<{
  pick: [id: number]
  score: [id: number]
  change: []
  back: []
  retry: []
  next: []
}>()
const version = defineModel<number>('version', { required: true })
const narrow = window.matchMedia('(max-width: 800px)')
const phone = ref(narrow.matches)
function resize() {
  phone.value = narrow.matches
}
onMounted(() => narrow.addEventListener('change', resize))
onUnmounted(() => narrow.removeEventListener('change', resize))
const diffChoice = ref<boolean>()
const names = ref(false)
const columns = computed(() => (phone.value ? [props.active] : props.items))
const pair = computed(() => columns.value.length === 2)
const comparable = computed(() => pair.value || !!props.shelf.specs)
const fields = Object.keys(labels) as Field[]
const differences = computed(() => {
  const [first, second] = columns.value
  const other = second?.specs || props.shelf.specs
  if (!other) return fields
  // Two missing release claims do not establish a match.
  return fields.filter(k =>
    first.specs[k] === unknown || first.specs[k] !== other[k] ||
    (props.upgrade && first.specs[k] !== props.shelf.specs?.[k]),
  )
})
const diff = computed(() => diffChoice.value ?? (
  pair.value && !props.upgrade && !props.shelf.specs &&
  differences.value.length < fields.length &&
  fields.some(k => columns.value[0].specs[k] !== columns.value[1].specs[k])
))
const visible = computed(() => diff.value ? differences.value : fields)
</script>
<template>
  <div class="rc-toolbar">
    <strong v-if="upgrade">版本对照</strong>
    <button v-else @click="emit('back')"><ArrowLeft />{{ phone ? '返回结果' : '返回资源结果' }}</button>
    <div>
      <button v-if="comparable" class="rc-switch" role="switch" :aria-checked="diff" @click="diffChoice = !diff">
        {{ pair && !upgrade ? '只看候选差异' : '只看差异' }}<i />
      </button>
      <button v-if="canChange" @click="emit('change')"><ArrowLeftRight />{{ phone ? '换选' : '更换候选' }}</button>
    </div>
  </div>
  <div v-if="phone && items.length > 1" class="pair" role="group"
    :aria-label="shelf.specs ? '选择与片库对比的版本' : '选择候选版本'">
    <button v-for="c in items" :key="c.id" :aria-pressed="c.id === active.id" @click="emit('pick', c.id)">
      <i class="rc-radio"><Check v-if="c.id === active.id" /></i>{{ c.short
      }}{{ items[0].short === items[1].short ? ' · ' + c.specs.size : '' }}
    </button>
  </div>
  <div v-if="!shelf.specs && shelf.status" class="shelf-status" :class="{ failed: shelf.failed }" role="status">
    {{ shelf.status }}
    <button v-if="shelf.failed" class="accent" @click="emit('retry')">重试</button>
  </div>
  <div v-if="shelf.versions.length > 1" class="version">
    <label
      >库内版本<select aria-label="库内版本" v-model="version">
        <option v-for="(v, index) in shelf.versions" :key="index" :value="index">
          {{ index + 1 }} · {{ v.resolution }} {{ v.size }} {{ v.file }}
        </option>
      </select></label
    >
  </div>
  <table aria-label="版本比较">
    <colgroup>
      <col class="legend" />
      <col v-if="shelf.specs" />
      <col v-for="c in columns" :key="c.id" :class="{ live: pair && c.id === active.id }" />
    </colgroup>
    <thead>
      <tr>
        <th scope="col">版本</th>
        <th v-if="shelf.specs" scope="col">
          <div class="shelf">
            <div>
              <strong
                >库内{{ shelf.specs.res !== unknown ? ' ' + shelf.specs.res : '版本' }}</strong
              >
              <small :class="{ failed: shelf.failed }"
                >{{ shelf.status || shelf.server }}{{ shelf.inferred ? ' · 推断 ' + shelf.inferred : '' }}
                <button v-if="shelf.failed" class="accent" @click="emit('retry')">重试</button></small
              >
            </div>
            <CircleCheck aria-label="已入库" />
          </div>
        </th>
        <th v-for="c in columns" :key="c.id" scope="col" :class="{ chosen: pair && c.id === active.id }">
          <button
            :aria-pressed="c.id === active.id"
            :aria-label="'选用 ' + c.title + '，发布标注'"
            class="pick"
            @click="emit('pick', c.id)"
          >
            <span
              ><strong>{{ phone ? c.short : c.title }}</strong
              ><small>发布标注 · {{ c.specs.site }} · {{ c.specs.size }}</small></span
            >
            <i class="rc-radio" v-if="!phone"><Check v-if="c.id === active.id" /></i>
          </button>
        </th>
      </tr>
    </thead>
    <tbody>
      <tr>
        <th scope="row">推荐分</th>
        <td v-if="shelf.specs" class="muted">当前版本</td>
        <td v-for="c in columns" :key="c.id" class="score-cell">
          <ResourceGrade :item="c" :best="best" @click="emit('score', c.id)" />
        </td>
      </tr>
      <tr v-for="k in visible" :key="k">
        <th scope="row">{{ labels[k] }}</th>
        <td v-if="shelf.specs" :class="{ muted: shelf.specs[k] === unknown }">
          {{ shelf.specs[k] || '—' }}
        </td>
        <td
          v-for="c in columns"
          :key="c.id"
          :class="[{ muted: c.specs[k] === unknown }, changes?.[c.id]?.[k]]"
        >
          {{ c.specs[k] }}
          <span v-if="changes?.[c.id]?.[k] === 'up'" aria-label="提升"> ↑</span>
          <span v-else-if="changes?.[c.id]?.[k] === 'down'" aria-label="降低"> ↓</span>
        </td>
      </tr>
      <tr class="original" :aria-hidden="!names">
        <th scope="row">
          <InlineReveal :open="names"><div class="release-text">{{ phone ? '原名' : shelf.specs ? '文件与发布名' : '发布名' }}</div></InlineReveal>
        </th>
        <td v-if="shelf.specs"><InlineReveal :open="names"><div class="release-text">{{ shelf.file || '—' }}</div></InlineReveal></td>
        <td v-for="c in columns" :key="c.id">
          <InlineReveal :open="names"><div class="release-text">{{ c.row.torrent_name }}</div></InlineReveal>
        </td>
      </tr>
    </tbody>
  </table>
  <div class="summary" v-if="!visible.length">
    <Equal />规格相同
  </div>
  <slot />
  <div class="rc-actions">
    <button class="inline-toggle" :aria-expanded="names" @click="names = !names">
      <FileText />{{ names ? '收起发布名' : phone ? '发布名' : '完整发布名'
      }}<ChevronDown />
    </button>
    <div v-if="!phone" class="selected">{{ active.title }}　{{ active.specs.size }}</div>
    <button
      v-if="allowed('下载管理') && active.row.available !== false"
      class="rc-main"
      :aria-label="'下一步 ' + active.title + '，确认下载'"
      @click="emit('next')"
    >
      {{ phone ? active.specs.size + ' · ' : '' }}下一步<ArrowRight />
    </button>
    <small v-else>{{ allowed('下载管理') ? '缺少下载地址' : '仅查看 · 无下载权限' }}</small>
  </div>
</template>

<style scoped>
.up {
  color: var(--success);
  font-weight: 550;
}
.down {
  color: var(--danger);
  font-weight: 550;
}
td {
  white-space: pre-line;
}

table {
  width: 100%;
  table-layout: fixed;
  border-collapse: collapse;
  text-align: left;
  font-size: var(--text-secondary);
  line-height: 1.4;
}
.legend { width: 16% }
th,
td {
  padding: 7px clamp(10px, 1.35vw, 23px);
  height: 40px;
  font-weight: 450;
  overflow-wrap: anywhere;
}
tr > th:first-child,
.muted {
  font-size: var(--text-meta);
  color: var(--quiet);
}
tr > th:first-child {
  padding-inline: 2px;
  text-wrap: balance;
}
thead th {
  border-bottom: 1px solid var(--line);
}
.live {
  background: var(--selected);
}
.chosen strong {
  font-weight: 700;
}
@media (hover: hover) {
  tbody tr:hover {
    background: color-mix(in srgb, var(--ink) 4%, transparent);
  }
  .pick:hover strong, .pair button:hover {
    color: var(--signal);
  }
}
.shelf,
.pick {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  width: 100%;
  min-height: 58px;
  text-align: left;
}
.shelf svg {
  color: var(--success);
}
.shelf-status {
  color: var(--quiet);
  font-size: var(--text-meta);
  margin-bottom: 10px;
}
.shelf-status.failed, .shelf .failed { color: var(--danger) }
.shelf-status button,
.shelf button {
  min-height: 44px;
  padding-inline: 10px;
  color: var(--ink);
  text-decoration: underline;
  text-underline-offset: .22em;
}
strong,
small {
  display: block;
}
strong {
  font-size: var(--text-body);
}
small {
  margin-top: 4px;
  font-size: var(--text-meta);
  font-weight: 400;
  line-height: 1.45;
}
.score-cell {
  padding-block: 0;
}
.score-cell .grade {
  justify-content: flex-start;
  padding: 0;
  min-height: 44px;
}
.original > :is(th, td) {
  height: 0;
  padding-block: 0;
  border: 0;
}
.original td {
  font: var(--text-meta)/1.65 var(--mono);
}
.original .release-text {
  padding-block: 12px;
}
.summary {
  display: flex;
  align-items: center;
  gap: 6px;
  font-size: var(--text-meta);
  color: var(--quiet);
  padding: 17px 0;
}
.selected {
  text-align: right;
  flex: 1;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.version {
  display: flex;
  justify-content: flex-end;
  margin: 0 0 14px;
}
.version label {
  display: flex;
  align-items: center;
  min-width: 0;
  gap: 10px;
  white-space: nowrap;
  font-size: var(--text-meta);
}
.version select {
  color: inherit;
  font: inherit;
  min-width: 0;
  min-height: 44px;
  max-width: 60vw;
  background: var(--wash);
  border: 0;
  border-radius: 8px;
  padding: 9px;
}
.pair {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 8px;
  margin: 2px 0 14px;
}
.pair button {
  color: var(--quiet);
  border-radius: 8px;
  min-height: 44px;
  padding: 6px;
  overflow-wrap: anywhere;
}
.pair button[aria-pressed='true'] {
  font-weight: 600;
  color: var(--ink);
}
@media (max-width: 800px) {
  .rc-toolbar {
    padding-block: 0 4px;
  }
  .pair {
    margin: 0 0 4px;
  }
  .shelf,
  .pick {
    min-height: 46px;
  }
  .legend {
    width: 4.65em;
  }
  th,
  td {
    padding: 6px clamp(5px, 1.5vw, 10px);
    height: 35px;
  }
  th:last-child, td:last-child { padding-inline-end: 0 }
  .version select { font-size: max(1rem, 16px) }
  .shelf svg {
    display: none;
  }
}
@media (max-width: 365px) {
  .rc-actions button svg:first-child,
  .rc-toolbar > div > button:last-child svg {
    display: none;
  }
}
</style>
