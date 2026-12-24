<script setup lang="ts">
import { List } from '@lucide/vue'

defineProps<{ searchId?: string; busy: boolean; hint?: string; resultLabel?: string }>()
defineEmits<{ find: [] }>()
</script>

<template>
  <RouterLink v-if="searchId" class="film-result" :to="'/resources/' + searchId">
    <List aria-hidden="true" />{{ resultLabel || '查看结果' }}
  </RouterLink>
  <button v-else type="button" :disabled="busy" :title="hint" @click="$emit('find')">
    <slot />
  </button>
</template>

<style scoped>
.film-result {
  color: var(--action-active, var(--signal));
  text-decoration: none;
}
</style>
