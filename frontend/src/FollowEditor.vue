<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import InlineReveal from './InlineReveal.vue'
import { computed, nextTick, ref, useId, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { BookmarkPlus, Check, ChevronDown, Pencil, UsersRound } from '@lucide/vue'
import { request } from './api'
import {
  labels, seasonLabel, selection, strategies,
  type Rules, type SelectionOptions, type Strategy, type Sub, type Work,
} from './following'
import LegacySubscription from './LegacySubscription.vue'
const props = defineProps<{ work: Work; sub?: Sub; busy: boolean; seasons: number[]; adding: boolean }>()
const emit = defineEmits<{ back: []; save: [rules: Rules]; season: [n: number] }>()
// A background refresh must never change the revision associated with this draft.
const original = props.sub
const fields = { source: '片源', rss: '订阅站点', search: '搜索站点' }
type Field = keyof typeof fields
const id = useId()
const open = ref<Field>()
const typing = ref(false)
const rules = ref<Rules>(
  original?.rules
    ? JSON.parse(JSON.stringify(original.rules))
    : { quality: '', source: [], rss: [], search: [], word: '' },
)
type Options = Record<Field | 'quality', string[]> & { selection?: SelectionOptions }
const { data, error, refetch } = useQuery({
  queryKey: ['following-options'],
  queryFn: ({ signal }) => request<Options>('following/options', signal),
  enabled: original?.rules !== null,
  staleTime: 60000,
})
// Preserve inherited ordering when editing a legacy subscription without changing this field.
watch(data, (options) => {
  if (!original && !rules.value.selection && options?.selection)
    rules.value.selection = selection('score', options.selection)
}, { immediate: true })
const modes = Object.keys(strategies) as Strategy[]
const strategy = computed(() => rules.value.selection?.mode ?? data.value?.selection?.order)
function choose(mode: Strategy) {
  if (data.value?.selection) rules.value.selection = selection(mode, data.value.selection)
}
// The API lists resolutions from highest to lowest.
const qualities = computed(() => ['', ...(data.value?.quality || []).slice().reverse()])
const unavailable = computed(
  () =>
    data.value &&
    (Object.keys(fields) as Field[]).some((k) => rules.value[k].some((v) => !data.value![k].includes(v))),
)
const optionLabel = (field: Field, value: string) => (field === 'source' ? labels[value] || value : value)
function summary(field: Field) {
  const values = rules.value[field]
  return values.length > 2
    ? values.length + ' 项'
    : values.map((v) => optionLabel(field, v)).join('、') || '不限'
}
async function expand(field: Field, focus = true) {
  open.value = field
  if (focus) {
    await nextTick()
    document
      .getElementById(id + '-' + field)
      ?.querySelector<HTMLElement>('[aria-pressed="true"], input:checked')
      ?.focus()
  }
}
function toggle(field: Field, keyboard: boolean) {
  if (open.value === field) open.value = undefined
  else expand(field, keyboard)
}
function focusKeyword() {
  typing.value = true
  open.value = undefined
}
function escape(event: KeyboardEvent) {
  if (event.isComposing) return
  if (open.value) {
    event.preventDefault()
    document.getElementById(id + '-' + open.value + '-toggle')?.focus()
    open.value = undefined
  } else if (typing.value && event.target instanceof HTMLInputElement) {
    event.preventDefault()
    event.target.blur()
  }
}
</script>
<template>
  <label v-if="adding && work.type === 'TV'" class="rule-line rule-season">
    <span>订阅季</span><span class="rule-value">{{ seasonLabel(work) }}</span
    ><ChevronDown />
    <select
      aria-label="订阅季"
      :value="work.season"
      :disabled="busy"
      @change="emit('season', Number(($event.target as HTMLSelectElement).value))"
    >
      <option v-for="n in seasons" :key="n" :value="n">第 {{ n }} 季</option>
    </select></label
  >
  <template v-if="original?.rules === null">
    <LegacySubscription :kind="original.type" :rid="original.rid" :revision="original.revision"/>
    <button class="f-soft" :disabled="busy" @click="emit('back')">返回</button>
  </template>
  <template v-else-if="data">
    <div class="rules" @keydown.esc="escape">
      <div class="rule-quality" @focusin="open = undefined">
        <span>分辨率</span>
        <div
          role="radiogroup"
          aria-label="分辨率"
          class="quality-rail"
          :style="{ '--count': qualities.length, '--index': qualities.indexOf(rules.quality) }"
        >
          <label v-for="q in qualities" :key="q" class="rule-option">
            <input type="radio" :name="id + '-quality'" v-model="rules.quality" :value="q" :disabled="busy" />
            {{ labels[q] || q || '不限' }}
          </label>
        </div>
      </div>
      <div v-if="data.selection && strategy" class="rule-quality" @focusin="open = undefined">
        <span>资源选择策略</span>
        <div
          role="radiogroup"
          aria-label="资源选择策略"
          class="quality-rail"
          :style="{ '--count': modes.length, '--index': modes.indexOf(strategy) }"
        >
          <label v-for="mode in modes" :key="mode" class="rule-option">
            <input type="radio" :name="id + '-strategy'" :value="mode" :checked="strategy === mode"
              :disabled="busy" @change="choose(mode)" />
            {{ strategies[mode] }}
          </label>
        </div>
      </div>
      <div v-for="(label, k) of fields" :key="k" class="rule-field">
        <button
          type="button"
          class="rule-line inline-toggle"
          :id="id + '-' + k + '-toggle'"
          :disabled="busy"
          :aria-controls="id + '-' + k"
          :aria-expanded="open === k"
          @click="toggle(k, $event.detail === 0)"
          @keydown.down.prevent="expand(k)"
        >
          <span>{{ label }}</span>
          <span class="rule-value" :class="{ chosen: rules[k].length }">{{ summary(k) }}</span>
          <ChevronDown />
        </button>
        <InlineReveal :open="open === k">
          <div
            :id="id + '-' + k"
            role="group"
            :aria-label="label"
            class="rule-options"
            :class="{ 'source-options': k === 'source' }"
          >
            <button
              type="button"
              class="rule-option"
              :aria-pressed="!rules[k].length"
              :disabled="busy"
              @click="rules[k] = []"
            >
              <Check v-if="!rules[k].length" />不限
            </button>
            <label v-for="v of new Set([...data[k], ...rules[k]])" :key="v" class="rule-option">
              <input type="checkbox" v-model="rules[k]" :value="v" :disabled="busy" />
              <Check v-if="rules[k].includes(v)" />
              <span>{{ optionLabel(k, v) }}{{ !data[k].includes(v) ? '（不可用）' : '' }}</span>
            </label>
            <small v-if="!data[k].length">暂无可选{{ label }}</small>
          </div>
        </InlineReveal>
      </div>
      <label class="rule-line rule-keyword">
        <span>包含关键词</span>
        <input
          v-model.trim="rules.word"
          :placeholder="typing ? '如 Atmos' : '可选'"
          maxlength="40"
          :disabled="busy"
          autocomplete="off"
          @focus="focusKeyword"
          @blur="typing = false"
        />
        <Pencil />
      </label>
    </div>
    <p class="footnote rule-notice">
      <UsersRound />
      <span
        >{{ work.type === 'TV' ? '只对' + seasonLabel(work) + '生效。' : '' }}订阅对所有用户生效，{{
          original ? '已有文件和下载任务不受影响。' : '匹配后按下载规则处理。'
        }}</span
      >
    </p>
    <p v-if="unavailable" class="danger">部分站点已不可用，请重新选择。</p>
    <div class="tail">
      <button class="f-soft" :disabled="busy" @click="emit('back')">返回</button>
      <button
        class="f-primary"
        :disabled="busy || unavailable || (work.type === 'TV' && !work.season)"
        @click="emit('save', rules)"
      >
        <Check v-if="original" /><BookmarkPlus v-else />{{
          busy
            ? '保存中…'
            : original
              ? '保存条件'
              : work.season
                ? '订阅第 ' + work.season + ' 季'
                : '确认订阅'
        }}
      </button>
    </div>
  </template>
  <button class="f-soft" v-else-if="error" @click="refetch()">加载条件失败，重试</button>
  <p class="blank" v-else><LoadingStatus label="正在读取可用条件" /></p>
</template>
