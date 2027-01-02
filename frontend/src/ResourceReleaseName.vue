<script setup lang="ts">
import { computed } from 'vue'

const props = defineProps<{ name: string }>()
// Let long names wrap between tags without changing the text or splitting H.265 and 5.1.
const parts = computed(() => props.name.split(/(?<=\.)(?!\d(?:\.|-|$)|26[45](?:\.|-|$))/))
</script>

<template>
  <template v-for="(part, i) in parts" :key="i"><wbr v-if="i" />{{ part }}</template>
</template>
