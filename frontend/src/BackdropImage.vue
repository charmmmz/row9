<script setup lang="ts">
import { onMounted, ref, watch } from 'vue'
import { prepareCover, savingData } from './coverImages'
import { useBackdropSize } from './useBackdropSize'

const props = defineProps<{ src: string; priority?: boolean }>()
const emit = defineEmits<{ error: [event: Event] }>()
const { host, request, measure } = useBackdropSize(() => props.src)
const displayed = ref<string>()
let loaded = ''
onMounted(() => { if (props.priority) measure() })
watch(request, (next, previous, cleanup) => {
  if (previous?.src !== next?.src) loaded = ''
  if (props.priority && next && !loaded && next.url !== next.src && next.src.startsWith('/tmdb/image?')) {
    displayed.value = undefined
    cleanup(prepareCover(next.url, next.src, url => { displayed.value = url },
      () => emit('error', new Event('error')), savingData()))
  } else displayed.value = next?.url
})
function failed(event: Event) {
  if (displayed.value === request.value?.url && displayed.value !== props.src) displayed.value = loaded || props.src
  else emit('error', event)
}
</script>

<template>
  <img ref="host" :src="displayed" :fetchpriority="priority ? 'high' : undefined" alt=""
    @load="loaded = displayed || ''" @error="failed" />
</template>
