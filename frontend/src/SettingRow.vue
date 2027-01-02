<script setup lang="ts" generic="T">
import { inject, onBeforeUnmount, ref, useId, watch, computed, type Component } from 'vue'
import { ChevronDown } from '@lucide/vue'
import InlineReveal from './InlineReveal.vue'
import { settingsGroup } from './settingsRows'

const props = defineProps<{
  name?: string
  label: string
  summary?: string
  icon?: Component
  value?: T
  changed?: boolean
  disabled?: boolean
  plain?: boolean
}>()
const emit = defineEmits<{ restore: [value: T]; toggle: [open: boolean] }>()
const group = inject(settingsGroup)!
const { mobile, expanded } = group
const id = useId()
const key = computed(() => props.name ?? id)
const open = computed(() => mobile.value && !props.plain && expanded.value === key.value)
const trigger = ref<HTMLButtonElement>()
const editor = ref<HTMLElement>()
const initialSummary = ref('')
const displaySummary = computed(() => (open.value ? initialSummary.value : props.summary))
let original: T | undefined
function validate() {
  if (props.disabled) return false
  const invalid = editor.value?.querySelector<HTMLInputElement>(
    'input:invalid, select:invalid, textarea:invalid, [aria-invalid=true]',
  )
  if (invalid) {
    invalid.focus()
    invalid.reportValidity()
    return false
  }
  return true
}
watch(
  open,
  (show) => {
    if (show) {
      // Inputs replace arrays rather than mutating them in place.
      original = props.value
      initialSummary.value = props.summary || ''
      group.validate = validate
    } else {
      original = undefined
      if (group.validate === validate) group.validate = undefined
    }
    emit('toggle', show)
  },
  { flush: 'sync', immediate: true },
)
onBeforeUnmount(() => {
  if (open.value && group.validate === validate) {
    group.validate = undefined
    expanded.value = ''
  }
})
function toggle() {
  if (group.validate && !group.validate()) return
  expanded.value = open.value ? '' : key.value
}
function finish(cancel: boolean) {
  if (props.disabled) return
  if (cancel && original !== undefined) emit('restore', original)
  if (!cancel && !validate()) return
  expanded.value = ''
  trigger.value?.focus({ preventScroll: true })
}
function onKey(event: KeyboardEvent) {
  if (event.isComposing || props.value === undefined) return
  if (event.key === 'Escape' || (event.key === 'Enter' && event.target instanceof HTMLInputElement)) {
    event.preventDefault()
    event.stopPropagation()
    finish(event.key === 'Escape')
  }
}
</script>

<template>
  <slot v-if="!mobile || plain" />
  <div v-else class="setting-row" :class="{ modified: changed }">
    <div class="setting-head">
      <button
        ref="trigger"
        type="button"
        class="setting-trigger inline-toggle"
        :aria-expanded="open"
        :aria-controls="open ? id : undefined"
        :disabled="disabled"
        @click="toggle"
      >
        <slot name="icon"><component :is="icon" v-if="icon" aria-hidden="true" /></slot>
        <span class="setting-label">{{ label }}</span>
        <span
          v-if="displaySummary"
          class="setting-summary"
          :class="{ stacked: displaySummary.length > 18 }"
          >{{ displaySummary }}</span
        >
        <ChevronDown aria-hidden="true" />
      </button>
      <slot name="trailing" />
    </div>
    <InlineReveal :open="open">
      <div ref="editor" :id="id" class="setting-editor" @keydown="onKey">
        <slot />
        <div v-if="value !== undefined" class="setting-actions">
          <button type="button" :disabled="disabled" @click="finish(true)">取消</button>
          <button type="button" :disabled="disabled" @click="finish(false)">完成</button>
        </div>
      </div>
    </InlineReveal>
  </div>
</template>

<style scoped>
.setting-row {
  min-width: 0;
  border-bottom: 1px solid var(--line);
  overflow-wrap: anywhere;
}
.setting-trigger,
.setting-editor {
  scroll-margin-block: 80px 112px;
}
.setting-head,
.setting-trigger,
.setting-actions {
  display: flex;
  align-items: center;
  gap: 12px;
}
.setting-trigger {
  flex: 1;
  min-width: 0;
  min-height: 62px;
  padding: 12px 0;
  justify-content: flex-start;
  flex-wrap: wrap;
  text-align: left;
  font-size: 16px;
  line-height: 1.45;
  row-gap: 5px;
  color: var(--quiet);
}
.row9-compact .setting-trigger {
  min-height: 48px;
  padding-block: 8px;
}
.setting-label {
  color: var(--ink);
  font-weight: 500;
  margin-right: auto;
  max-width: calc(100% - 58px);
}
.setting-trigger:has(.setting-summary) {
  display: grid;
  grid-template-columns: 18px minmax(0, 1fr) fit-content(51%) 15px;
}
.setting-trigger:has(> .setting-label:first-child + .setting-summary) {
  grid-template-columns: minmax(0, 1fr) fit-content(51%) 15px;
}
.setting-trigger:has(.setting-summary) .setting-label {
  max-width: 100%;
}
.setting-trigger:has(.setting-summary) > .lucide-chevron-down {
  grid-area: 1 / -2;
  margin: 0;
}
.setting-summary {
  font-size: 14px;
  margin-left: auto;
  text-align: right;
  max-width: 100%;
}
.setting-summary.stacked {
  grid-area: 2 / 2 / 3 / -1;
  margin-left: 0;
  text-align: left;
}
.setting-label:first-child + .setting-summary.stacked {
  grid-column-start: 1;
}
.setting-trigger > .lucide-chevron-down {
  width: 15px;
  height: 15px;
  margin-left: -5px;
}
.setting-trigger[aria-expanded='true'] .setting-summary {
  visibility: hidden;
}
.setting-trigger[aria-expanded='true'],
.modified .setting-summary {
  color: var(--signal);
}
.setting-editor {
  padding: 0 2px 10px;
}
.setting-editor :deep(:is(input:not([type='checkbox'], [type='radio']), select, textarea)) {
  font-size: 16px;
  min-height: 44px;
  min-width: 0;
}
.setting-editor :deep(label > :is(input:not([type='checkbox'], [type='radio']), select, textarea)) {
  width: 100%;
}
.setting-actions {
  margin-top: 4px;
  justify-content: space-between;
}
.setting-actions button {
  min-height: 44px;
  min-width: 44px;
  color: var(--quiet);
  font-size: 14px;
}
.setting-actions button:last-child {
  color: var(--signal);
  font-weight: 600;
}
@media (max-width: 360px) {
  .setting-trigger {
    font-size: 15px;
    column-gap: 9px;
  }
  .setting-summary {
    font-size: 13px;
  }
}
</style>
