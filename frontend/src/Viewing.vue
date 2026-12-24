<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import ProviderMark from './ProviderMark.vue'
import { computed, inject, onMounted, ref } from 'vue'
import { ChevronRight, ListVideo } from '@lucide/vue'
import SettingRow from './SettingRow.vue'
import { settingsGroup } from './settingsRows'
import { request, session } from './api'
import { canUseWatchLater, useWatchLater } from './watchLater'
import { modes } from './watchLaterModel'
import WatchLaterDialog from './WatchLaterDialog.vue'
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
const { state, readError, refresh, loading, busy } = useWatchLater(jellyfin)
const editing = ref('')
const { mobile, expanded } = inject(settingsGroup)!
function edit() {
  if (state.value?.enabled) editing.value = state.value.revision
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
    <div v-if="profile" class="r9-entry">
      <ProviderMark :name="profile.server" />
      {{ profile.server === 'jellyfin' ? 'Jellyfin' : profile.server === 'emby' ? 'Emby' : profile.server }}
      <small>{{ profile.name || (profile.bound ? '绑定暂不可用' : '未绑定') }}</small>
    </div>
    <button
      v-if="profile?.bound"
      class="r9-entry"
      type="button"
      role="switch"
      :aria-checked="profile.enabled"
      :disabled="pending || (!profile.name && !profile.enabled)"
      @click="update(!profile.enabled)"
    >
      使用我的观看历史<span class="switch"></span>
    </button>
    <template v-if="jellyfin">
      <SettingRow
        v-if="mobile"
        name="later"
        label="待播方式"
        :icon="ListVideo"
        :summary="state?.enabled ? modes[state.mode] : loading ? '读取中…' : '暂不可用'"
        :disabled="!state?.enabled || pending || busy"
        @toggle="(show) => (show ? edit() : (editing = ''))"
      >
        <WatchLaterDialog
          v-if="editing"
          inline
          start="preference"
          :revision="editing"
          @close="expanded = ''"
        />
      </SettingRow>
      <button
        v-else
        class="r9-entry"
        type="button"
        aria-haspopup="dialog"
        :disabled="!state?.enabled || pending"
        @click="edit"
      >
        待播方式
        <small>{{ state?.enabled ? modes[state.mode] : loading ? '读取中…' : '暂不可用' }}</small>
        <ChevronRight />
      </button>
      <p v-if="readError" role="alert">{{ readError.message }} <button @click="refresh">重试</button></p>
      <p v-else-if="state && (!state.enabled || (state.mode === 'plugin' && !state.available))">
        {{ state.reason || '跨端待播暂不可用。' }} <button @click="refresh">重试</button>
      </p>
      <WatchLaterDialog
        v-if="editing && !mobile"
        start="preference"
        :revision="editing"
        @close="editing = ''"
      />
    </template>
    <p v-if="warning" role="alert">{{ warning }}</p>
    <RouterLink v-if="profile && session.admin" to="/manage?item=users" class="r9-entry"
      >分配账号 <ChevronRight
    /></RouterLink>
    <p v-if="error" role="alert">{{ error }} <button @click="update()">重试</button></p>
    <p v-else-if="profile?.name">
      {{
        profile.enabled
          ? '已开启续播和个性化推荐，已看电影会从热门榜中排除。'
          : '未使用观看历史。开启后可继续观看并过滤已看影片。'
      }}
    </p>
    <p v-else-if="profile">
      当前不使用观看历史。{{
        profile.bound ? '请检查媒体账号是否仍然可用。' : '由管理员在用户管理中分配观看账号。'
      }}
    </p>
    <p v-else><LoadingStatus label="正在读取个人设置" /></p>
  </section>
</template>
