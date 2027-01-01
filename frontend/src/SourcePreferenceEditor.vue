<script setup lang="ts">
import { ref } from 'vue'
import type { ReleasePreference } from './resourceScore'

const props = defineProps<{ value?: ReleasePreference; busy: boolean; error: string }>()
const emit = defineEmits<{ save: [value: ReleasePreference]; close: [] }>()
const fourKAtmos = ref(props.value?.fourKAtmos ?? false)
const names = ref(props.value?.groups.join('，') ?? '')
function submit() {
  const groups = names.value.split(/[,，、]/).map(v => v.trim()).filter(Boolean)
  emit('save', { fourKAtmos: fourKAtmos.value, groups })
}
</script>

<template>
  <form class="source-options" @submit.prevent="submit">
    <button type="button" class="preference" role="switch" :aria-checked="fourKAtmos"
      :disabled="busy" @click="fourKAtmos = !fourKAtmos">
      <span>只选 4K，Atmos 优先</span>
      <span class="switch" />
    </button>
    <p>没有合适的 Atmos 时，接受 DD+ 5.1。手动搜索仍显示全部版本。</p>
    <label class="groups">
      优先发布组
      <input type="text" v-model="names" placeholder="如 BTM，多个用逗号分隔" :disabled="busy"
        autocomplete="off" autocapitalize="off" :spellcheck="false" />
    </label>
    <p>同等条件下按填写顺序优先，留空则不限发布组。</p>
    <p v-if="error" role="alert" class="accent">{{ error }}</p>
    <div class="actions">
      <button type="button" class="link" :disabled="busy" @click="emit('close')">取消</button>
      <button class="primary" :disabled="busy">{{ busy ? '保存中…' : '保存' }}</button>
    </div>
  </form>
</template>

<style scoped>
.source-options { width: min(100%, 420px); padding-block: 8px 2px }
.preference, .actions { display: flex; align-items: center; justify-content: space-between; gap: 16px }
.preference, .groups { font-weight: 600; font-size: 15px }
.preference { width: 100%; min-height: 44px; cursor: pointer; text-align: left }
.groups { display: grid; gap: 10px; margin-top: 20px }
.groups input {
  font: inherit; font-weight: 400; color: inherit; padding: 11px 12px;
  width: 100%; min-width: 0; border: 1px solid var(--line); border-radius: 10px; background: var(--wash);
}
.source-options p { font-size: 13px; line-height: 1.6; margin: 6px 0 }
.source-options p:not(.accent) { color: var(--quiet) }
.actions { margin-top: 22px }
.actions button { min-height: 42px; padding-inline: 18px }
</style>
