<script setup lang="ts">
import { watch } from 'vue'
import { logoScope } from './tmdbPreferences'
import { allowed, request, type Film } from './api'
import FilmHeading from './FilmHeading.vue'
import { useTaskLogo } from './titleLogo'

const props = defineProps<{ film: Film; switching?: boolean }>()
const emit = defineEmits<{ ready: [] }>()
const logo = useTaskLogo(props.film, logoScope.value, allowed('我的媒体库'), request,
  undefined, props.switching ? 220 : undefined)
watch(logo, value => { if (value !== undefined) emit('ready') }, { immediate: true })
</script>

<template>
  <FilmHeading class="task-heading" compact :film="film" :logo="logo" />
</template>

<style scoped>
.task-heading {
  --art-height: clamp(54px, 14cqw, 88px);
  display: grid;
  grid-template-columns: minmax(0, 1fr);
  align-content: end;
  min-width: 0;
  min-height: var(--art-height);
  text-align: left;
}
.task-heading :deep(strong) {
  font: inherit;
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
}
.task-heading :deep(em) {
  font: italic 400 clamp(16px, 3.9cqw, 26px) / 1.25 Georgia, 'Iowan Old Style', serif;
  margin-bottom: 5px;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
/* A long invisible fallback must not stretch the picture behind the logo. */
.task-heading.has-logo {
  width: clamp(160px, 48cqw, 330px);
  max-width: 100%;
  height: var(--art-height);
  overflow: hidden;
}
.task-heading :deep(.fd-logo) {
  object-position: left bottom;
}
</style>
