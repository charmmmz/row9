<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { ArrowRight, ListVideo, MonitorPlay, Trash2 } from '@lucide/vue'
import { request, session, title, type Film } from './api'
import ResourceModal from './ResourceModal.vue'
import ProviderMark from './ProviderMark.vue'
import { useWatchLater } from './watchLater'
import {
  addRequest,
  episodeCode,
  modes,
  queuedFor,
  removeRequest,
  sortedEpisodes,
  type EpisodeChoice,
  type WatchEntry,
  type WatchMode,
  type WatchPanel,
} from './watchLaterModel'

const props = defineProps<{
  inline?: boolean
  start: WatchPanel
  revision: string
  film?: Film
  entry?: WatchEntry
  season?: number
  number?: number
}>()
const emit = defineEmits<{ close: [] }>()
const { state, busy, error, readError, refresh, submit } = useWatchLater()
const current = computed(() => (state.value?.revision === props.revision ? state.value : undefined))
const view = ref(props.start)
const headings = {
  preference: '待播方式',
  once: '这次加到哪里？',
  manage: '管理待播',
  episode: '选择待播单集',
  move: '转入跨端待播？',
}
const mode = ref<WatchMode>(props.start === 'episode' ? 'plugin' : current.value?.mode || 'local')
const playing = computed(
  () => view.value !== 'preference' && props.film?.type !== 'TV' && !!props.film?.progress_percent,
)
const allowPlugin = computed(() => !!current.value?.available && !playing.value)
const choices = [
  { key: 'plugin', icon: MonitorPlay, note: ['在兼容客户端的', '「继续观看」里查看。'] },
  { key: 'local', icon: ListVideo, note: ['仅自己可见，', '不同步到 Jellyfin。'] },
] as const
const entries = computed(() =>
  current.value && props.film ? queuedFor(current.value.items, props.film) : [],
)
const shown = computed(() =>
  entries.value.filter(
    (e) => !props.entry || (e.entry_id === props.entry.entry_id && e.mode === props.entry.mode),
  ),
)
const move = ref<WatchEntry>()
const series = computed(() => props.film?.type === 'TV')
const episodeMode = computed(
  () =>
    !!(
      current.value?.enabled &&
      allowPlugin.value &&
      series.value &&
      props.film?.item_id &&
      mode.value === 'plugin' &&
      ['once', 'move', 'episode'].includes(view.value)
    ),
)
const episodeList = useQuery({
  queryKey: computed(() => ['watch-episodes', session.scope, props.revision, props.film?.item_id] as const),
  enabled: episodeMode,
  queryFn: ({ signal, queryKey }) =>
    request<{ items: EpisodeChoice[] }>(
      'watch-later/episodes?' +
        new URLSearchParams({
          item_id: queryKey[3]!,
          revision: queryKey[2],
        }),
      signal,
    ),
  retry: false,
  staleTime: 0,
  gcTime: 0,
})
watch(episodeList.error, (e) => {
  if ((e as { status?: number } | null)?.status === 409) void refresh()
})
const episodes = computed(() => sortedEpisodes(episodeList.data.value?.items || []))
const seasons = computed(() => [...new Set(episodes.value.map((e) => e.season))])
const season = ref(props.season)
const selected = ref('')
const seasonItems = computed(() => episodes.value.filter((e) => e.season === season.value))
function blocked(e: EpisodeChoice) {
  if (e.played) return '已看完'
  if (e.in_progress) return '已在续播'
  return entries.value.some((item) => item.mode === 'plugin' && item.item_id === e.item_id) ? '已加入' : ''
}
watch(
  episodes,
  (items) => {
    if (!items.length) return
    if (season.value == null || !seasons.value.includes(season.value)) season.value = seasons.value[0]
    if (selected.value || season.value !== props.season || !props.number) return
    const matches = items.filter((e) => e.season === props.season && e.episode === props.number)
    if (matches.length === 1 && !blocked(matches[0])) selected.value = matches[0].item_id
  },
  { immediate: true },
)
const episode = computed(() => seasonItems.value.find((e) => e.item_id === selected.value && !blocked(e)))
const duplicate = computed(
  () =>
    view.value === 'once' &&
    entries.value.some((e) => e.mode === mode.value && !(series.value && mode.value === 'plugin')),
)
const ready = computed(
  () =>
    !!current.value?.enabled &&
    !busy.value &&
    (mode.value === 'local' || allowPlugin.value) &&
    !duplicate.value &&
    (!episodeMode.value || (!episodeList.isFetching.value && !episodeList.error.value && !!episode.value)),
)
const labels = { once: '仅这一次', preference: '保存偏好', episode: '加入待播', move: '确认转入', manage: '' }
function changeView(next: WatchPanel, transfer?: WatchEntry) {
  if (!current.value || busy.value) return
  view.value = next
  move.value = transfer
  mode.value = ['episode', 'move'].includes(next) ? 'plugin' : current.value.mode
  error.value = ''
}
async function remove(entry: WatchEntry) {
  if (await submit(removeRequest(entry), props.revision)) emit('close')
}
async function apply() {
  if (!ready.value) return
  if (view.value === 'preference') {
    if (await submit({ action: 'preference', mode: mode.value }, props.revision)) emit('close')
    return
  }
  if (!props.film) return
  const body = addRequest(props.film, mode.value, episode.value, move.value)
  if (!body) {
    error.value = '请从片库选择具体版本或单集。'
    return
  }
  if (await submit(body, props.revision)) emit('close')
}
function close() {
  if (!busy.value) emit('close')
}
// On touch the release of a long press may land on a newly opened modal.
let pressed = false
function press() {
  pressed = true
}
function acceptClick(e: MouseEvent) {
  if (e.detail && !pressed) {
    e.preventDefault()
    e.stopImmediatePropagation()
  }
}
</script>

<template>
  <Teleport to="body" :disabled="inline">
    <component
      :is="inline ? 'div' : ResourceModal"
      :class="{ 'watch-dialog': !inline }"
      :title="inline ? undefined : headings[view]"
      @close="close"
      @pointerdown.capture="press"
      @click.capture="acceptClick"
    >
      <div class="watch-body">
        <p v-if="readError" role="alert">
          {{ readError.message }} <button class="link" @click="refresh">重试</button>
        </p>
        <p v-else-if="!current" role="alert">观看账号已变更，请关闭后重新打开。</p>
        <p v-else-if="!current.enabled">
          {{ current.reason || '请先在个人中心的「观看与推荐」中启用 Jellyfin 观看账号。' }}
        </p>
        <template v-else>
          <div v-if="!inline" class="account">
            <span class="viewer"><ProviderMark name="jellyfin" />Jellyfin · {{ current.name }}</span>
            <span class="context">{{ film && view !== 'preference' ? title(film) : '仅当前账号生效' }}</span>
          </div>
          <template v-if="view === 'manage'">
            <p class="watch-note">移出待播会保留文件和播放进度。</p>
            <p v-if="!shown.length">这条记录已不在待播中。</p>
            <div v-for="e in shown" :key="e.mode + e.entry_id" class="record">
              <b
                >{{ modes[e.mode] }}
                <span v-if="e.series_id && e.season != null && e.episode != null">{{
                  episodeCode(e.season, e.episode)
                }}</span></b
              >
              <button
                class="link"
                :disabled="busy || (e.mode === 'plugin' && !current.available)"
                @click="remove(e)"
              >
                <Trash2 />移出待播
              </button>
              <button
                v-if="e.mode === 'local' && allowPlugin"
                class="transfer-one"
                :disabled="busy"
                @click="changeView('move', e)"
              >
                转入跨端待播 <ArrowRight />
              </button>
            </div>
            <button
              v-if="series && allowPlugin && !entry"
              class="link"
              :disabled="busy"
              @click="changeView('episode')"
            >
              选择其他单集 <ArrowRight />
            </button>
          </template>
          <template v-else-if="view === 'move'">
            <p>
              在支持的 Jellyfin 客户端中显示。转入成功后，将从「仅在 Row 9」移出{{
                series ? '整部剧集' : '这部电影'
              }}。
            </p>
          </template>
          <fieldset v-else-if="view === 'once' || view === 'preference'" :disabled="busy">
            <legend>
              {{
                view === 'preference' ? '单击「待播」时，直接加入所选位置。' : '本次选择不会更改默认设置。'
              }}
            </legend>
            <label
              v-for="choice in choices"
              :key="choice.key"
              :class="{ chosen: mode === choice.key, unavailable: choice.key === 'plugin' && !allowPlugin }"
            >
              <component :is="choice.icon" />
              <span
                ><b>{{ modes[choice.key] }}</b
                ><small
                  ><span v-for="part in choice.note" :key="part">{{ part }}</span></small
                ></span
              >
              <input
                type="radio"
                name="watch-mode"
                v-model="mode"
                :aria-label="modes[choice.key]"
                :value="choice.key"
                :disabled="choice.key === 'plugin' && !allowPlugin"
              />
            </label>
          </fieldset>
          <p class="watch-note" v-if="playing">已在续播，播放进度会保留。</p>
          <p class="watch-note" v-else-if="!allowPlugin">
            {{ current.reason || '跨端待播暂不可用，请检查 Jellyfin 插件连接。' }}
            <button class="link" :disabled="busy" @click="refresh">重试</button>
          </p>
          <template v-if="episodeMode">
            <p v-if="episodeList.error.value" role="alert">
              {{ episodeList.error.value.message }}
              <button class="link" @click="episodeList.refetch()">重试</button>
            </p>
            <p v-else-if="episodeList.isFetching.value"><LoadingStatus label="正在读取可播放单集" /></p>
            <p v-else-if="!episodes.length" class="watch-note">暂时没有可加入的单集。</p>
            <div v-else class="pick">
              <select v-model="season" aria-label="待播季" @change="selected = ''" :disabled="busy">
                <option v-for="s in seasons" :key="s" :value="s">
                  {{ s ? '第 ' + s + ' 季' : '特别篇' }}
                </option>
              </select>
              <select v-model="selected" aria-label="待播单集" :disabled="busy">
                <option value="">选择单集</option>
                <option v-for="e in seasonItems" :key="e.item_id" :value="e.item_id" :disabled="!!blocked(e)">
                  {{ ['第 ' + e.episode + ' 集', e.title, blocked(e)].filter(Boolean).join(' · ') }}
                </option>
              </select>
            </div>
          </template>
          <p v-if="duplicate" class="watch-note">已加入「{{ modes[mode] }}」。</p>
          <p v-else-if="view !== 'manage' && !playing" class="watch-note">
            {{
              view === 'once' && series && mode === 'local' ? '整部剧集会加入待播。' : ''
            }}加入待播不会改变播放进度。
          </p>
          <div v-if="view === 'once' || view === 'manage'" class="defaults">
            默认 · {{ modes[current.mode] }}
            <button class="link" :disabled="busy" @click="changeView('preference')">
              更改默认 <ArrowRight />
            </button>
          </div>
          <p v-if="error" role="alert">{{ error }}</p>
          <footer v-if="view !== 'manage'">
            <button class="alternate" :disabled="busy" @click="close">取消</button>
            <button class="primary" :disabled="!ready" @click="apply">
              {{ busy ? '提交中…' : labels[view] }}
            </button>
          </footer>
        </template>
      </div>
    </component>
  </Teleport>
</template>

<style scoped>
.watch-dialog {
  width: min(464px, calc(100% - 16px));
}
.watch-body {
  display: grid;
  grid-template-columns: minmax(0, 1fr);
  gap: 14px;
  line-height: 1.65;
  overflow-wrap: anywhere;
}
.watch-body .account,
.defaults,
.record,
footer {
  display: flex;
  gap: 8px;
  align-items: center;
  flex-wrap: wrap;
}
.account,
.defaults,
.watch-note,
.watch-body small {
  color: var(--quiet);
  font-size: 13px;
}
.viewer {
  display: inline-flex;
  align-items: center;
  gap: 7px;
}
.context {
  margin-left: auto;
  max-width: 60%;
  text-align: right;
}
.defaults,
.record {
  border-top: 1px solid var(--line);
  padding-top: 10px;
  justify-content: space-between;
}
.record b span {
  font: 13px var(--mono);
}
.watch-body .link,
.transfer-one {
  font-size: 13px;
  min-height: 36px;
  color: var(--signal);
}
.watch-body .link svg,
.transfer-one svg {
  width: 15px;
  height: 15px;
}
.transfer-one {
  flex-basis: 100%;
  justify-content: space-between;
  background: var(--wash);
  padding: 5px 12px;
  color: var(--ink);
  border-radius: 9px;
}
fieldset {
  display: grid;
  gap: 10px;
  min-width: 0;
  border: 0;
  padding: 0;
  margin: 0;
}
legend {
  padding: 0;
  margin-bottom: 12px;
}
label {
  display: flex;
  gap: 13px;
  align-items: center;
  border: 1px solid var(--line);
  border-radius: 14px;
  padding: 14px;
  cursor: pointer;
}
label > span {
  flex: 1;
}
label svg {
  width: 23px;
  height: 23px;
}
label b {
  font-size: 15px;
}
label small span {
  display: inline-block;
}
label small {
  display: block;
  margin-top: 3px;
}
label.chosen:not(.unavailable) {
  border-color: var(--signal);
  background: color-mix(in srgb, var(--signal) 6%, var(--panel));
}
label.chosen:not(.unavailable) svg {
  color: var(--signal);
}
label.unavailable {
  color: var(--quiet);
  cursor: not-allowed;
}
input {
  accent-color: var(--signal);
  width: 18px;
  height: 18px;
}
.pick {
  display: grid;
  grid-template-columns: auto minmax(0, 1fr);
  gap: 10px;
}
select {
  color: var(--ink);
  background: var(--wash);
  border: 1px solid var(--line);
  font: inherit;
  border-radius: 10px;
  min-width: 0;
  text-overflow: ellipsis;
  padding: 10px 8px;
}
[role='alert'] {
  color: var(--signal);
}
footer {
  justify-content: flex-end;
}
@media (max-width: 420px) {
  .context {
    max-width: 100%;
    text-align: left;
  }
  .account {
    gap: 6px 10px;
  }
  label {
    padding: 11px;
    gap: 10px;
  }
}
@media (max-width: 365px) {
  label small span {
    display: block;
  }
}
</style>
