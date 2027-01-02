<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import ProviderMark from './ProviderMark.vue'
import { computed, onMounted, ref } from 'vue'
import { ChevronRight } from '@lucide/vue'
import { request, session } from './api'
import { canUseWatchLater, useWatchLater } from './watchLater'
import { modes, type WatchMode } from './watchLaterModel'
import { reloadViewing, takeViewingWarning } from './viewingNotices'

type Profile = { name: string; server: string; bound: boolean; enabled: boolean; warning?: string }
const profile = ref<Profile>()
const error = ref('')
const pending = ref(false)
const warning = takeViewingWarning()
const jellyfin = computed(
  () =>
    canUseWatchLater && profile.value?.server === 'jellyfin' && profile.value.bound && profile.value.enabled,
)
const { state, readError, refresh, loading, busy, submit, error: saveError } = useWatchLater(jellyfin)
const saving = ref(false)
const issue = computed(() => readError.value?.message || saveError.value ||
  (state.value && (!state.value.enabled || !state.value.available)
    ? state.value.reason || '跨端待播暂不可用。' : ''))
async function chooseMode(mode: WatchMode) {
  const current = state.value
  if (pending.value || busy.value || !current?.enabled || mode === current.mode ||
    (mode === 'plugin' && !current.available)) return
  saving.value = true
  try {
    await submit({ action: 'preference', mode }, current.revision)
  } finally {
    saving.value = false
  }
}
async function update(enabled?: boolean) {
  if (pending.value) return
  pending.value = true
  error.value = ''
  try {
    profile.value = await request<Profile>(
      'viewing',
      undefined,
      enabled === undefined ? undefined : { enabled },
    )
    // Drop all cached film details, previous feedback tokens and user-specific queries.
    if (enabled !== undefined) reloadViewing(profile.value.warning)
  } catch (e) {
    error.value = e instanceof Error ? e.message : '暂时无法读取观看设置'
  } finally {
    pending.value = false
  }
}
onMounted(() => update())
</script>

<template>
  <section class="viewing" aria-label="观看与推荐">
    <RouterLink v-if="profile && session.accountLinks" class="r9-entry" to="/settings?section=connections">
      观看账号<small>{{ profile.name || (profile.bound ? '账号不可用' : '未绑定') }}</small><ChevronRight />
    </RouterLink>
    <div v-else-if="profile" class="r9-entry">
      <ProviderMark :name="profile.server" />
      {{ profile.server === 'jellyfin' ? 'Jellyfin' : profile.server === 'emby' ? 'Emby' : profile.server }}
      <small>{{ state?.name || profile.name || (profile.bound ? '绑定暂不可用' : '未绑定') }}</small>
    </div>
    <button
      v-if="profile?.bound && !session.accountLinks"
      class="r9-entry"
      type="button"
      role="switch"
      :aria-checked="profile.enabled"
      :disabled="pending || saving || (!profile.name && !profile.enabled)"
      @click="update(!profile.enabled)"
    >
      使用我的观看历史<span class="switch"></span>
    </button>
    <template v-if="jellyfin">
      <div class="r9-entry watch-mode">
        <span>默认待播方式</span>
        <small v-if="saving" role="status">保存中…</small>
        <div v-if="state" :key="state.revision" class="segments" role="group" aria-label="默认待播方式">
          <button v-for="(label, mode) in modes" :key="mode" type="button"
            :aria-pressed="state.mode === mode"
            :disabled="!state.enabled || (mode === 'plugin' && !state.available)"
            :aria-disabled="pending || busy || undefined" @click="chooseMode(mode)">
            {{ label }}
          </button>
        </div>
        <LoadingStatus v-else-if="loading" label="正在读取待播方式" />
      </div>
      <p v-if="issue && !saving && !loading" role="alert">
        {{ issue }}
        <button v-if="readError || !state?.enabled || !state.available" type="button" @click="refresh">重试</button>
      </p>
    </template>
    <p v-if="warning" role="alert">{{ warning }}</p>
    <RouterLink v-if="profile && session.admin && !session.accountLinks" to="/manage?item=users" class="r9-entry"
      >分配账号 <ChevronRight
    /></RouterLink>
    <p v-if="error" role="alert">{{ error }} <button @click="update()">重试</button></p>
    <p v-else-if="!profile"><LoadingStatus label="正在读取个人设置" /></p>
    <p v-else-if="!profile.name && !session.accountLinks">
      {{ profile.bound ? '请检查媒体账号是否仍然可用。' : '由管理员在用户管理中分配观看账号。' }}
    </p>
  </section>
</template>

<style scoped>
.watch-mode { flex-wrap: wrap; }
.watch-mode .segments button { min-height: 40px; padding-inline: 12px; }
@media (max-width: 480px) {
  .watch-mode .segments { width: 100%; }
  .watch-mode .segments button { flex: auto; min-height: 44px; padding-inline: 6px; }
}
</style>
