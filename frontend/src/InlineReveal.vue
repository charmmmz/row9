<script setup lang="ts">
import { ref, watch } from 'vue'
import { useReducedMotion } from './motion'

const props = defineProps<{ open: boolean; inline?: boolean }>()
const reduced = useReducedMotion()
// Keep a closing grid until it reaches zero so a second tap reverses the same grid.
const mounted = ref(props.open)
watch(() => props.open, open => {
  if (open) mounted.value = true
})
</script>

<template>
  <Transition
    name="inline"
    persisted
    :css="!reduced"
    @after-leave="mounted = open"
  >
    <component :is="inline ? 'span' : 'div'" v-if="mounted" v-show="open"
      class="inline-reveal" :inert="!open" :aria-hidden="!open || undefined">
      <component :is="inline ? 'span' : 'div'"><slot /></component>
    </component>
  </Transition>
</template>
