<script setup lang="ts">
import { ref, onMounted, onBeforeUnmount } from 'vue'
import { X } from '@lucide/vue'
defineProps<{ title: string; busy?: boolean }>()
const emit = defineEmits<{ close: [] }>()
const panel = ref<HTMLDialogElement>()
onMounted(() => panel.value?.showModal())
onBeforeUnmount(() => panel.value?.close())
</script>
<template>
  <dialog
    ref="panel"
    :aria-label="title"
    @cancel.prevent="!busy && emit('close')"
    @keydown.stop
    @click.self="!busy && emit('close')"
  >
    <div class="content">
      <header :class="{ centered: $slots.title }">
        <h2 tabindex="-1" autofocus><slot name="title">{{ title }}</slot></h2>
        <slot name="action" /><button aria-label="关闭" :disabled="busy" @click="emit('close')"><X /></button>
      </header>
      <slot />
    </div>
  </dialog>
</template>
<style scoped>
dialog {
  max-height: 94dvh;
  max-width: calc(100% - 16px);
  overscroll-behavior: contain;
  font-size: 14px;
}
.content {
  padding: 18px 24px 22px;
}
header {
  display: flex;
  gap: 12px;
  align-items: center;
  margin-bottom: 16px;
}
h2 {
  outline: 0;
  flex: 1;
  min-width: 0;
  font-weight: 650;
  line-height: 1.4;
  font-family: inherit;
  font-size: 20px;
  letter-spacing: 0;
  overflow-wrap: anywhere;
}
header button {
  min-height: 40px;
  width: 38px;
  color: var(--quiet);
  margin-right: -6px;
}
header.centered {
  position: relative;
  margin-block: 6px 16px;
  text-align: center;
}
.centered h2 { line-height: 1; }
.centered > button {
  position: absolute;
  top: -10px;
  right: -10px;
  margin: 0;
  width: 44px;
  height: 44px;
}
@media (max-width: 550px) {
  dialog {
    width: calc(100% - 16px);
  }
  .content {
    padding: 12px 15px 17px;
  }
  header {
    margin-bottom: 10px;
    gap: 6px;
  }
  h2 {
    font-size: 18px;
  }
}
@media (max-width: 365px) {
  .content {
    padding-inline: 10px;
  }
}
</style>
