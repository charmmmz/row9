<script setup lang="ts">
import { computed } from 'vue'
import { ArrowLeftRight, ChevronDown, ChevronRight, Info, TvMinimal } from '@lucide/vue'
import { labels, weights, scoreFields, unknown, type Candidate, type Preferences } from './resourceScore'
import type { Shelf } from './resourceData'
import ResourceModal from './ResourceModal.vue'
const props = defineProps<{
  item: Candidate
  other?: Candidate
  shelf: Shelf
  weight: Preferences['weight']
  device: string
  busy: boolean
  error: string
}>()
const emit = defineEmits<{
  close: []
  profile: []
  switch: [id: number]
  weight: [n: Preferences['weight']]
  retry: []
}>()
// Size is already in the header. Keep unscored fields when comparing real files.
const fields = computed(() => props.shelf.specs ? scoreFields : scoreFields.filter(k =>
  k !== 'size' && (k !== 'subs' || props.item.specs.subs !== unknown),
))
function change(event: Event) {
  const select = event.target as HTMLSelectElement
  const next = weights.find((w) => w === Number(select.value))
  // Keep the persisted value visible if saving fails.
  select.value = String(props.weight)
  if (next) emit('weight', next)
}
</script>
<template>
  <ResourceModal title="推荐分" class="breakdown" @close="emit('close')">
    <template #action>
      <label class="weight"
        >做种权重 <b>{{ weight }}%</b><ChevronDown />
        <select :value="weight" aria-label="做种权重" :disabled="busy" @change="change">
          <option v-for="w in weights" :value="w" :key="w">做种 {{ w }}% · 片源 {{ 25 - w }}%</option>
        </select>
      </label>
    </template>
    <div class="scorehead" aria-live="polite">
      <b>{{ item.grade }}</b>
      <div>
        <strong>{{ item.title }}</strong><small
          >{{ item.specs.site }} · {{ item.specs.size }}</small
        >
      </div>
      <button v-if="other" :aria-label="'对照 ' + other.title" @click="emit('switch', other.id)">
        <ArrowLeftRight /><span>{{ other.short }}</span>
      </button>
    </div>
    <div v-if="shelf.status || shelf.versions.length > 1" class="context" :class="{ failed: shelf.failed }">
      {{ shelf.status || '库内文件 · ' + (shelf.file || '版本 1') }}
      <button v-if="shelf.failed" @click="emit('retry')">重试</button>
    </div>
    <table :aria-label="shelf.specs ? '与库内版本对照' : '推荐分明细'">
      <colgroup>
        <col class="label" />
        <col v-if="shelf.specs" class="local" />
        <col />
        <col class="score" />
      </colgroup>
      <thead>
        <tr>
          <th scope="col">项目</th>
          <th scope="col" v-if="shelf.specs">库内版本</th>
          <th scope="col" class="candidate">候选版本</th>
          <th scope="col">得分</th>
        </tr>
      </thead>
      <tbody>
        <tr v-for="k in fields" :key="k">
          <th scope="row">{{ labels[k] }}</th>
          <td v-if="shelf.specs" class="muted">{{ shelf.specs[k] || '—' }}</td>
          <td class="candidate" :class="{ muted: item.specs[k] === unknown }">
            {{ item.specs[k] }}{{ k === 'seeds' && item.seeds !== null ? ' 人' : '' }}
          </td>
          <td>
            <span v-if="k === 'subs' || k === 'size'" aria-label="不计分" class="muted">—</span>
            <template v-else>{{ item.points[k] ?? '—' }}<small> / <span>{{ item.limits[k] }}</span></small></template>
          </td>
        </tr>
      </tbody>
    </table>
    <div class="notes"><span>做种达到 50 人得满分</span><span v-if="shelf.specs">字幕和大小不计分</span></div>
    <p v-if="item.missing">
      {{
        item.missing === 100 ? '暂无可计分的资料。' : '仅显示已确认得分，另有 ' + item.missing + ' 分待确认。'
      }}
    </p>
    <p v-if="error" role="alert">{{ error }}</p>
    <button class="player" :disabled="busy" @click="emit('profile')">
      <Info v-if="item.issues.length" class="accent" /><TvMinimal v-else />{{ device }}<ChevronRight />
    </button>
    <p v-if="item.issues.length">{{ item.issues.join('、') }} 的播放方式待确认，保留原分。</p>
  </ResourceModal>
</template>
<style scoped>
.breakdown {
  width: min(612px, calc(100% - 16px));
  font-size: var(--text-secondary);
  font-variant-numeric: tabular-nums;
}
.breakdown :deep(header > button) {
  flex: none;
  width: 44px;
  min-height: 44px;
}
.weight,
.player {
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: var(--text-meta);
}
.weight {
  position: relative;
  min-height: 44px;
  border-radius: 8px;
  padding: 0 12px;
  color: var(--quiet);
}
.weight b {
  color: var(--ink);
}
.weight select {
  position: absolute;
  inset: 0;
  width: 100%;
  opacity: 0;
  cursor: pointer;
  font-size: max(1rem, 16px);
}
.weight:focus-within {
  outline: 2px solid var(--focus);
  outline-offset: 2px;
}
.weight:hover b, .player:enabled:hover { color: var(--signal) }
.weight svg {
  width: 14px;
}
.scorehead {
  display: flex;
  align-items: center;
  gap: 16px;
  margin: 4px 0 19px;
  overflow-wrap: anywhere;
}
.scorehead > b {
  font: 650 clamp(2.375rem, 6vw, 3rem)/1 Arial;
  white-space: nowrap;
  letter-spacing: -0.035em;
  color: var(--ink);
}
.scorehead > div {
  flex: 1;
  min-width: 0;
}
.scorehead strong {
  display: block;
  font-size: var(--text-title);
  font-weight: 600;
  line-height: 1.32;
  margin-bottom: 3px;
}
.scorehead button {
  max-width: 30%;
  font-size: var(--text-meta);
  min-width: 44px;
  min-height: 44px;
}
.scorehead button span {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.context,
p,
.notes {
  font-size: var(--text-meta);
  color: var(--quiet);
  overflow-wrap: anywhere;
}
.context {
  margin: 0 0 8px;
}
.context button {
  min-height: 44px;
  min-width: 44px;
  margin-left: 8px;
  color: var(--ink);
  text-decoration: underline;
  text-underline-offset: .22em;
}
table {
  width: 100%;
  border-collapse: collapse;
  table-layout: fixed;
  text-align: left;
  line-height: 1.36;
}
.label {
  width: 18%;
}
.local {
  width: 30%;
}
.score {
  width: 15%;
}
th,
td {
  height: 41px;
  padding: 8px 8px 8px 0;
  overflow-wrap: anywhere;
}
th,
.muted {
  color: var(--quiet);
  font-weight: 450;
}
th {
  font-size: var(--text-meta);
  text-wrap: balance;
}
thead th {
  height: 39px;
  font-weight: 550;
  border-bottom: 1px solid var(--line);
}
.candidate {
  font-weight: 550;
}
thead th.candidate {
  color: var(--ink);
}
:is(td, th):last-child {
  text-align: right;
  padding-right: 0;
  font-weight: 600;
  white-space: nowrap;
}
td small {
  font-size: var(--text-meta);
  font-weight: 400;
}
td small span {
  display: inline-block;
  min-width: 2ch;
}
.notes {
  display: flex;
  flex-wrap: wrap;
  justify-content: space-between;
  gap: 5px;
  margin: 13px 0;
}
.player {
  width: 100%;
  border-top: 1px solid var(--line);
  padding-top: 8px;
  min-height: 50px;
  font-size: var(--text-secondary);
  margin-top: 13px;
}
.player svg:last-child {
  margin-left: auto;
}
p {
  margin-top: 9px;
}
.context.failed, p[role='alert'] { color: var(--danger) }
@media (max-width: 550px) {
  .scorehead {
    gap: 10px;
    margin-bottom: 14px;
  }
  .scorehead strong { font-size: var(--text-body) }
  .weight {
    padding-inline: 8px;
    gap: 5px;
  }
  th,
  td {
    padding-right: 6px;
    height: 40px;
  }
  .label {
    width: 21%;
  }
  .local {
    width: 27%;
  }
  .score { width: 3.4em }
}
@media (max-width: 380px) {
  .scorehead button span {
    display: none;
  }
  .scorehead button {
    width: 44px;
  }
}
</style>
