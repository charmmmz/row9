<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import FollowConditions from './FollowConditions.vue'
import type { SubscriptionConditions } from './subscriptionDraft'
import { computed, ref, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { BookmarkPlus, Check, ChevronDown, UsersRound } from '@lucide/vue'
import { request } from './api'
import {
  seasonLabel, selection,
  type Rules, type SelectionOptions, type Sub, type Work,
} from './following'
import LegacySubscription from './LegacySubscription.vue'
const props = defineProps<{ work: Work; sub?: Sub; busy: boolean; seasons: number[]; adding: boolean }>()
const emit = defineEmits<{ back: []; save: [rules: Rules]; season: [n: number] }>()
// A background refresh must never change the revision associated with this draft.
const original = props.sub
const fields = { source: '片源', rss: '订阅站点', search: '搜索站点' }
type Field = keyof typeof fields
const rules = ref<SubscriptionConditions>({
  quality: '', source: [], rss: [], search: [], word: '', team: '', audio: [],
  ...(original?.rules ? JSON.parse(JSON.stringify(original.rules)) : {}),
})
function save() {
  const { team, audio, ...legacy } = rules.value
  emit('save', legacy)
}
type Options = Record<Field | 'quality', string[]> & { selection?: SelectionOptions }
const { data, error, refetch } = useQuery({
  queryKey: ['following-options'],
  queryFn: ({ signal }) => request<Options>('following/options', signal),
  enabled: original?.rules !== null,
  staleTime: 60000,
})
// Preserve inherited ordering when editing a legacy subscription without changing this field.
watch(data, (options) => {
  if (!original && !rules.value.selection && options?.selection)
    rules.value.selection = selection('score', options.selection)
}, { immediate: true })
const unavailable = computed(
  () =>
    data.value &&
    (Object.keys(fields) as Field[]).some((k) => rules.value[k].some((v) => !data.value![k].includes(v))),
)
</script>
<template>
  <label v-if="adding && work.type === 'TV'" class="rule-line rule-season">
    <span>订阅季</span><span class="rule-value">{{ seasonLabel(work) }}</span
    ><ChevronDown />
    <select
      aria-label="订阅季"
      :value="work.season"
      :disabled="busy"
      @change="emit('season', Number(($event.target as HTMLSelectElement).value))"
    >
      <option v-for="n in seasons" :key="n" :value="n">第 {{ n }} 季</option>
    </select></label
  >
  <template v-if="original?.rules === null">
    <LegacySubscription :kind="original.type" :rid="original.rid" :revision="original.revision"/>
    <button class="f-soft" :disabled="busy" @click="emit('back')">返回</button>
  </template>
  <template v-else-if="data">
    <FollowConditions v-model="rules" :data="data" :busy="busy" />
    <p class="footnote rule-notice">
      <UsersRound />
      <span
        >{{ work.type === 'TV' ? '只对' + seasonLabel(work) + '生效。' : '' }}订阅对所有用户生效，{{
          original ? '已有文件和下载任务不受影响。' : '匹配后按下载规则处理。'
        }}</span
      >
    </p>
    <p v-if="unavailable" class="danger">部分站点已不可用，请重新选择。</p>
    <div class="tail">
      <button class="f-soft" :disabled="busy" @click="emit('back')">返回</button>
      <button
        class="f-primary"
        :disabled="busy || unavailable || (work.type === 'TV' && !work.season)"
        @click="save"
      >
        <Check v-if="original" /><BookmarkPlus v-else />{{
          busy
            ? '保存中…'
            : original
              ? '保存条件'
              : work.season
                ? '订阅第 ' + work.season + ' 季'
                : '确认订阅'
        }}
      </button>
    </div>
  </template>
  <button class="f-soft" v-else-if="error" @click="refetch()">加载条件失败，重试</button>
  <p class="blank" v-else><LoadingStatus label="正在读取可用条件" /></p>
</template>
