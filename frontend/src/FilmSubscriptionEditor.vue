<script setup lang="ts">
import { computed, ref, useId, watch } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { Check, ChevronDown } from '@lucide/vue'
import { request } from './api'
import MovieReleaseHint from './MovieReleaseHint.vue'
import { movieReleaseQuery } from './filmDetail'
import FollowConditions from './FollowConditions.vue'
import InlineReveal from './InlineReveal.vue'
import LegacySubscription from './LegacySubscription.vue'
import LoadingStatus from './LoadingStatus.vue'
import {
  hasFiles, seasonStatus, selectMissing, subscriptionDraft, subscriptionPayload, upgrading,
  type SubscriptionDraft, type SubscriptionSettings,
} from './subscriptionDraft'
import './following.css'

const props = defineProps<{ kind: string; mid: string; season: number }>()
const emit = defineEmits<{ saved: [operation: string]; busy: [value: boolean] }>()
const endpoint = 'films/' + props.kind + '/' + props.mid + '/subscription-settings'
const cache = useQueryClient()
const saving = ref(false)
const cancelling = ref(false)
const failure = ref('')
const conflict = ref(false)
const draft = ref<SubscriptionDraft>()
// Each editor keeps the settings and revision it opened with, including across focus changes.
const { data, error, refetch, isFetching } = useQuery({
  queryKey: ['subscription-settings', endpoint, useId()],
  queryFn: ({ signal }) => request<SubscriptionSettings>(endpoint, signal),
  gcTime: 0,
  staleTime: Infinity,
  retry: false,
})
function reset(adding = false) {
  if (!data.value) return
  draft.value = subscriptionDraft(data.value, props.kind === 'TV' ? props.season || 1 : 0, adding)
  failure.value = ''
  conflict.value = false
  cancelling.value = false
}
watch(data, () => { if (!draft.value) reset() }, { immediate: true })
async function reload() {
  const result = await refetch()
  if (result.isSuccess) reset()
  else failure.value = result.error?.message || '无法读取订阅设置'
}
const entry = computed(() => draft.value?.entry)
const release = useQuery(() => movieReleaseQuery(
  draft.value && !draft.value.tv && !entry.value && !cancelling.value ? props.mid : '',
))
const readOnly = computed(() => entry.value?.busy || entry.value?.rules === null)
const rows = computed(() => draft.value?.rows.filter(row => !entry.value || row.number === entry.value.number) || [])
const payload = computed(() => draft.value && subscriptionPayload(draft.value, cancelling.value))
async function submit() {
  const body = payload.value
  if (!body || saving.value || conflict.value) return
  saving.value = true
  emit('busy', true)
  failure.value = ''
  try {
    await request(endpoint, undefined, body)
    await Promise.all(['following', 'film-subscriptions', 'films', 'subscriptions', 'film-rule', 'activity'].map(
      name => cache.invalidateQueries({ queryKey: [name] }),
    ))
  } catch (e) {
    failure.value = (e as Error).message
    conflict.value = (e as { status?: number }).status === 409
    return
  } finally {
    saving.value = false
    emit('busy', false)
  }
  emit('saved', body.operation)
}
</script>
<template>
  <section class="follow-page" aria-label="订阅设置">
    <div class="follow-body subscription-editor">
      <p v-if="!data && error && !isFetching" role="alert">{{ error.message }} <button class="f-soft" @click="refetch()">重试</button></p>
      <template v-else-if="data && draft">
        <p v-if="cancelling" class="question">{{ draft.tv ? '取消第 ' + season + ' 季的订阅？' : '取消这部电影的订阅？' }}</p>
        <template v-else>
          <template v-if="!draft.tv && !entry">
            <MovieReleaseHint v-if="release.data.value" :data="release.data.value" />
            <LoadingStatus v-else-if="release.isLoading.value" label="正在查询发行日" />
            <button v-else-if="release.error.value" class="f-soft" @click="release.refetch()">发行日查询失败，重试</button>
          </template>
          <button v-if="draft.tv && draft.rows.length > 1 && data.entries.some(e => e.number === season)"
            class="hot" :disabled="saving" @click="reset(!!entry)">
            {{ entry ? '订阅其他季' : '返回第 ' + season + ' 季订阅' }}
          </button>
          <p v-if="entry?.busy" class="muted">订阅正在执行，请稍后再试。</p>
          <LegacySubscription v-else-if="entry?.rules === null" :kind="kind" :rid="entry.id" :revision="entry.revision" />
          <template v-else>
            <template v-if="draft.tv">
              <div v-if="!entry && rows.length > 1" class="f-spread season-head">
                <strong>订阅季</strong>
                <button v-if="rows.some(r => !r.subscribed && r.owned && r.owned.length < r.total)"
                  class="hot" :disabled="saving" @click="selectMissing(rows)">只选未收齐</button>
              </div>
              <div class="season-list">
                <div v-for="row in rows" :key="row.number" class="rule-field">
                  <button v-if="!entry" class="rule-line" :disabled="saving || row.subscribed || !row.total"
                    :aria-pressed="row.selected" @click="row.selected = !row.selected">
                    <span>第 {{ row.number }} 季</span><span class="rule-value">{{ seasonStatus(row) }}</span>
                    <Check v-if="row.selected" />
                  </button>
                  <strong v-else>第 {{ row.number }} 季</strong>
                  <InlineReveal :open="row.selected">
                    <div class="choices">
                      <label class="start">起始集
                        <select v-model="row.start" :aria-label="'第 ' + row.number + ' 季起始集'" :disabled="saving">
                          <option v-for="n in row.total" :key="n" :value="n">第 {{ n }} 集</option>
                        </select><ChevronDown />
                      </label>
                      <label v-if="hasFiles(row)" class="switch">洗版
                        <input type="checkbox" role="switch" :aria-label="'第 ' + row.number + ' 季洗版'"
                          :checked="upgrading(row)" :disabled="saving"
                          @change="row.manualUpgrade = ($event.target as HTMLInputElement).checked" />
                      </label>
                    </div>
                  </InlineReveal>
                </div>
              </div>
              <p v-if="!rows.length" class="muted">暂无可选季，可在更多条件中自动订阅新季。</p>
            </template>
            <FollowConditions :key="entry?.id || 'add'" v-model="draft.rules" :data="data.options" detailed
              :four-k-atmos="entry?.fourKAtmos ?? data.options.fourKAtmos" :busy="saving">
              <label v-if="!draft.tv && (data.movieOwned || entry?.upgrade)" class="switch rule-field">
                <span>寻找更高画质版本</span>
                <input type="checkbox" role="switch" v-model="draft.movieUpgrade" :disabled="saving" />
              </label>
              <template #advanced>
                <label v-if="draft.tv" class="switch rule-field">自动订阅新季
                  <input type="checkbox" role="switch" v-model="draft.future" :disabled="saving" />
                </label>
              </template>
            </FollowConditions>
          </template>
        </template>
        <LoadingStatus v-if="isFetching" label="正在核对订阅设置" />
        <p v-else-if="failure" role="alert" class="danger">{{ failure }}</p>
        <button v-if="conflict && !isFetching" class="f-soft" @click="reload">重新读取订阅设置</button>
        <template v-if="!entry?.busy">
          <p class="footnote rule-notice">对所有账号生效，{{ cancelling ? '保留已有文件和下载任务。' : '匹配后按规则自动下载。' }}</p>
          <div class="tail">
            <button v-if="entry" class="f-soft" :disabled="saving || conflict" @click="cancelling = !cancelling; failure = ''">
              {{ cancelling ? '保留订阅' : '取消订阅' }}
            </button>
            <button v-if="!readOnly || cancelling" class="f-primary" :class="{ critical: cancelling }"
              :disabled="saving || conflict || !payload" @click="submit">
              {{ saving ? '提交中…' : cancelling ? '确认取消订阅' :
                entry || (draft.tv && !rows.some(row => row.selected)) ? '保存修改' : '确认订阅' }}
            </button>
          </div>
        </template>
      </template>
      <LoadingStatus v-else label="正在读取订阅设置" />
    </div>
  </section>
</template>
<style scoped>
.follow-page .subscription-editor { min-height: 0 }
.subscription-editor .question, .subscription-editor p.muted { padding-block: 18px }
.season-list { max-height: 35vh; overflow-y: auto }
.season-head, .switch, .choices, .start {
  display: flex;
  gap: 8px;
  align-items: center;
  justify-content: space-between;
  min-height: 48px;
}
.choices { flex-wrap: wrap; padding-inline: 8px }
.start { position: relative }
.subscription-editor .start select { padding: 10px 19px 10px 5px; cursor: pointer }
.start svg { position: absolute; right: 0; pointer-events: none }
.subscription-editor .rule-line[aria-pressed="true"] :is(span:first-child, svg) { color: var(--amber) }
.switch { cursor: pointer }
.subscription-editor .switch input {
  width: 36px;
  height: 22px;
  padding: 3px;
  background: var(--dim);
  border-radius: 20px;
  cursor: pointer;
}
.subscription-editor .switch input:checked { background: var(--amber) }
.switch input::before { content: ''; display: block; width: 16px; height: 16px; border-radius: 50%; background: white }
.switch input:checked::before { transform: translateX(14px) }
.subscription-editor .tail { justify-content: flex-end; flex-wrap: wrap }
</style>
