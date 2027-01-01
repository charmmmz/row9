<script setup lang="ts">
import { computed, nextTick, ref, useId } from 'vue'
import { Check, ChevronDown, Pencil } from '@lucide/vue'
import { labels, selection, strategies, type Strategy } from './following'
import type { ConditionOptions, SubscriptionConditions } from './subscriptionDraft'
import InlineReveal from './InlineReveal.vue'

const { data, detailed, fourKAtmos } = defineProps<{
  data: ConditionOptions; busy: boolean; detailed?: boolean; fourKAtmos?: boolean
}>()
const rules = defineModel<SubscriptionConditions>({ required: true })
const more = ref(false)
const fields = {
  source: '片源', ...(detailed ? { audio: '音轨' } : {}), rss: '订阅站点', search: '搜索站点',
}
type Field = keyof typeof fields
const id = useId()
const open = ref<Field>()
const typing = ref(false)
const modes = Object.keys(strategies) as Strategy[]
const strategy = computed(() => rules.value.selection?.mode ?? data.selection?.order)
function choose(mode: Strategy) {
  if (data.selection) rules.value.selection = selection(mode, data.selection)
}
const qualities = computed(() => {
  if (!detailed) return ['', ...data.quality.slice().reverse()]
  const standard = ['4k', '1080p', '720p'].filter(q => data.quality.includes(q))
  return [...new Set(['', ...standard, rules.value.quality])]
})
const optionLabel = (field: Field, value: string) => (field === 'source' ? labels[value] || value : field === 'audio' && value === 'Atmos' ? 'Dolby Atmos' : value)
function summary(field: Field) {
  const values = rules.value[field]
  if (field === 'audio' && fourKAtmos && ['', '4k'].includes(rules.value.quality)
    && (!values.length || (values.length === 1 && values[0] === 'Atmos'))) return 'Atmos 优先，备选 DD+ 5.1'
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
    <slot />
    <button v-if="detailed" type="button" class="rule-line inline-toggle" :aria-expanded="more"
      :disabled="busy" @click="more = !more">
      <span>更多条件</span><span class="rule-value">{{ more ? '收起' : '' }}</span><ChevronDown />
    </button>
    <InlineReveal :open="!detailed || more">
      <slot name="advanced" />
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
            <label v-for="v of new Set([...(data[k] || []), ...rules[k]])" :key="v" class="rule-option">
              <input type="checkbox" v-model="rules[k]" :value="v" :disabled="busy" />
              <Check v-if="rules[k].includes(v)" />
              <span>{{ optionLabel(k, v) }}{{ !(data[k] || []).includes(v) ? '（不可用）' : '' }}</span>
            </label>
            <small v-if="!(data[k] || []).length">暂无可选{{ label }}</small>
          </div>
        </InlineReveal>
      </div>
      <label v-if="detailed" class="rule-line rule-keyword">
        <span>限定发布组</span>
        <input v-model="rules.team" placeholder="可选" maxlength="40" :disabled="busy"
          autocomplete="off" @focus="focusKeyword" @blur="typing = false" />
        <Pencil />
      </label>
      <label class="rule-line rule-keyword">
        <span>{{ detailed ? '关键词' : '包含关键词' }}</span>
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
    </InlineReveal>
  </div>
</template>
