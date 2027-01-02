<script setup lang="ts">
// One status per pending operation. Pass a verb and object, without punctuation.
defineProps<{ label: string; iconOnly?: boolean; inButton?: boolean }>()
</script>

<template>
  <!-- A nested status role would remove the text from the button's accessible name. -->
  <span class="loading-status" :role="inButton || iconOnly ? undefined : 'status'"
    :aria-live="inButton || iconOnly ? 'polite' : undefined" aria-atomic="true">
    <span class="loading-ring" aria-hidden="true"></span>
    <span :class="{ 'sr-only': iconOnly }">{{ label }}…</span>
  </span>
</template>

<style scoped>
.loading-status {
  display: inline-flex;
  align-items: center;
  gap: 10px;
  color: var(--quiet);
  font-size: 14px;
  font-weight: 400;
  line-height: 1.5;
  vertical-align: middle;
}
.loading-ring {
  flex: none;
  box-sizing: border-box;
  width: 16px;
  height: 16px;
  border-radius: 50%;
  border: 2px solid var(--line);
  border-top-color: var(--signal);
}
@media (prefers-reduced-motion: no-preference) {
  .loading-ring {
    animation: loading-turn 0.8s linear infinite;
  }
}
:global(.row9-reduce .loading-ring) {
  animation: none;
}
@keyframes loading-turn {
  to { transform: rotate(360deg); }
}
</style>
