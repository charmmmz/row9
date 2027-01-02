<script setup lang="ts">
import { reactive } from 'vue'
import { Check, Play, TvMinimal } from '@lucide/vue'
import { capabilities, type Profile } from './resourceScore'
import ResourceModal from './ResourceModal.vue'
const props = defineProps<{ profile: Profile | null; busy: boolean; error: string; inline?: boolean }>()
const emit = defineEmits<{ close: []; save: [value: Profile] }>()
const draft = reactive<Profile>(
  props.profile
    ? { ...props.profile }
    : { device: 'Apple TV', player: 'Infuse', dv: true, truehd: true, dtsx: true },
)
</script>
<template>
  <component
    :is="inline ? 'div' : ResourceModal"
    :title="inline ? undefined : '播放设备'"
    @close="emit('close')"
  >
    <div class="device">
      <TvMinimal /><select aria-label="常用设备" v-model="draft.device">
        <option>Apple TV</option>
        <option>其他设备</option>
      </select>
    </div>
    <p>常用播放器</p>
    <button
      v-for="player in ['Infuse', 'Native Player', '其他播放器']"
      :key="player"
      class="choice"
      :aria-pressed="draft.player === player"
      @click="draft.player = player"
    >
      <Play /><span>{{ player }}</span
      ><Check v-if="draft.player === player" class="accent" />
    </button>
    <p>设备支持的格式</p>
    <button
      v-for="(label, key) in capabilities"
      :key="key"
      class="choice rc-switch"
      role="switch"
      :aria-label="label"
      :aria-checked="draft[key]"
      @click="draft[key] = !draft[key]"
    >
      <span>{{ label }}</span
      ><small>{{ draft[key] ? '可用' : '待确认' }}</small
      ><i />
    </button>
    <p v-if="error" role="alert" class="accent">{{ error }}</p>
    <div :class="{ 'device-actions': inline }">
      <button v-if="inline" class="link" :disabled="busy" @click="emit('close')">取消</button>
      <button class="rc-main" :disabled="busy" @click="emit('save', { ...draft })">
        {{ busy ? '保存中…' : '完成' }}
      </button>
    </div>
  </component>
</template>
<style src="./resourceControls.css"></style>
<style scoped>
.device-actions {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-top: 12px;
}
.device-actions .rc-main {
  width: auto;
  border-radius: 24px;
  margin: 0;
}
.device-actions .link {
  min-height: 44px;
}
.device select:last-child {
  flex: 1;
}
.device,
.choice {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
  min-height: 46px;
}
.device {
  border-radius: 12px;
  padding: 6px 14px;
  background: var(--wash);
}
.device select {
  font: inherit;
  color: inherit;
  border: 0;
  background: var(--wash);
  padding: 6px 4px;
}
.device small {
  margin-left: auto;
}
.choice {
  border-bottom: 1px solid var(--line);
  text-align: left;
}
.choice span {
  flex: 1;
}
p {
  color: var(--quiet);
  margin: 20px 0 6px;
  font-size: 13px;
}
.rc-main {
  width: 100%;
  margin-top: 14px;
}
</style>
