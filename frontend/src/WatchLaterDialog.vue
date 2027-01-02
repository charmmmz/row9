<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { ArrowRight, CircleMinus, ListVideo, MonitorPlay, Plus, RefreshCw } from '@lucide/vue'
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
  start: WatchPanel
  revision: string
  film?: Film
  entry?: WatchEntry
  season?: number
  number?: number
}>()
const emit = defineEmits<{ close: [] }>()
const { state, busy, error, readError, refresh, submit, loading } = useWatchLater()
const current = computed(() => (state.value?.revision === props.revision ? state.value : undefined))
const view = ref(props.start)
const headings = {
  once: '本次待播方式',
  manage: '管理待播',
  episode: '选择单集',
  move: '转入跨端待播？',
}
const playing = computed(() => props.film?.type !== 'TV' && !!props.film?.progress_percent)
const allowPlugin = computed(() => !!current.value?.available && !playing.value)
const choices = [
  { key: 'plugin', icon: MonitorPlay, scope: '单集' },
  { key: 'local', icon: ListVideo, scope: '整剧' },
] as const
const entries = computed(() =>
  current.value && props.film ? queuedFor(current.value.items, props.film) : [],
)
const move = ref<WatchEntry | undefined>(props.start === 'move' ? props.entry : undefined)
const moveAvailable = computed(() => {
  const source = move.value
  return source?.mode === 'local' && entries.value.some(e =>
    e.mode === source.mode && e.entry_id === source.entry_id && e.item_id === source.item_id,
  )
})
const series = computed(() => props.film?.type === 'TV')
const episodeMode = computed(
  () =>
    !!(
      current.value?.enabled &&
      allowPlugin.value &&
      series.value &&
      props.film?.item_id &&
      ((view.value === 'move' && moveAvailable.value) || view.value === 'episode')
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
const episodeRows = ref<HTMLElement>()
watch(episodeRows, rows => {
  const active = rows?.querySelector<HTMLElement>('[aria-current="true"]')
  if (rows && active) rows.scrollTop = active.offsetTop - (rows.clientHeight - active.offsetHeight) / 2
}, { flush: 'post' })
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
function queued(mode: WatchMode) {
  return !(series.value && mode === 'plugin') && entries.value.some(e => e.mode === mode)
}
function canChoose(mode: WatchMode) {
  return !!current.value?.enabled && !busy.value && (view.value !== 'once' || !queued(mode)) &&
    (mode === 'local' || allowPlugin.value)
}
const canPick = computed(() => episodeMode.value && !episodeList.isFetching.value && !episodeList.error.value)
const readyToMove = computed(() => moveAvailable.value && canChoose('plugin') &&
  (!series.value || (canPick.value && !!episode.value)))
function changeView(next: WatchPanel, transfer?: WatchEntry) {
  if (!current.value || busy.value) return
  view.value = next
  move.value = transfer
  error.value = ''
}
async function remove(entry: WatchEntry) {
  if (await submit(removeRequest(entry), props.revision)) emit('close')
}
async function apply(mode: WatchMode, picked?: EpisodeChoice) {
  if (!props.film || !canChoose(mode)) return
  if (view.value === 'once' && mode === 'plugin' && series.value) {
    changeView('episode')
    return
  }
  if (view.value === 'move' && !readyToMove.value) return
  if (view.value === 'episode' &&
    (!canPick.value || !picked || !seasonItems.value.includes(picked) || blocked(picked))) return
  const body = addRequest(props.film, mode, picked ?? episode.value, move.value)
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
  <Teleport to="body">
    <ResourceModal
      class="watch-dialog"
      :title="headings[view]"
      @close="close"
      @pointerdown.capture="press"
      @click.capture="acceptClick"
    >
      <div class="watch-body">
        <p v-if="readError" role="alert">
          {{ readError.message }} <button class="link" :disabled="loading" @click="refresh"><RefreshCw />刷新待播</button>
        </p>
        <p v-else-if="!current" role="alert">观看账号已变更，请关闭后重新打开。</p>
        <p v-else-if="!current.enabled">
          {{ current.reason || '请先启用 Jellyfin 观看账号。' }}
          <RouterLink class="link" :to="session.accountLinks ? '/settings?section=connections' : '/settings?section=viewing'"
            @click="close">观看账号 <ArrowRight /></RouterLink>
        </p>
        <template v-else>
          <div class="account">
            <span class="viewer"><ProviderMark name="jellyfin" />Jellyfin · {{ current.name }}</span>
            <span v-if="film" class="context">{{ title(film) }}</span>
          </div>
          <template v-if="view === 'manage'">
            <p class="watch-note">移出待播会保留文件和播放进度。</p>
            <p v-if="!entries.length">这条记录已不在待播中。</p>
            <div v-for="e in entries" :key="e.mode + e.entry_id" class="record">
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
                <CircleMinus />移出待播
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
              v-if="series && allowPlugin"
              class="link"
              :disabled="busy"
              @click="changeView('episode')"
            >
              选择其他单集 <ArrowRight />
            </button>
          </template>
          <template v-else-if="view === 'move'">
            <p v-if="!moveAvailable" role="alert">这条记录已不在待播中。</p>
            <p v-else>
              在支持的 Jellyfin 客户端中显示。转入成功后，将从「仅在 Row 9」移出{{
                series ? '整部剧集' : '这部电影'
              }}。
            </p>
          </template>
          <div v-else-if="view === 'once'" class="destinations">
            <button
              v-for="choice in choices"
              :key="choice.key"
              type="button"
              :disabled="!canChoose(choice.key)"
              @click="apply(choice.key)"
            >
              <component :is="choice.icon" />
              {{ modes[choice.key] }}{{ series ? ' · ' + choice.scope : '' }}
              <small v-if="queued(choice.key)">已加入</small>
              <ArrowRight v-else-if="series && choice.key === 'plugin'" />
            </button>
          </div>
          <p class="watch-note" v-if="playing">已在续播，播放进度会保留。</p>
          <p class="watch-note" v-else-if="!allowPlugin">
            {{ current.reason || '跨端待播暂不可用，请检查 Jellyfin 插件连接。' }}
            <button class="link" :disabled="busy || loading" @click="refresh"><RefreshCw />刷新待播</button>
          </p>
          <template v-if="episodeMode">
            <p v-if="episodeList.error.value" role="alert">
              {{ episodeList.error.value.message }}
              <button class="link" @click="episodeList.refetch()">重试</button>
            </p>
            <p v-else-if="episodeList.isFetching.value"><LoadingStatus label="正在读取可播放单集" /></p>
            <p v-else-if="!episodes.length" class="watch-note">暂时没有可加入的单集。</p>
            <div v-else class="pick" :class="{ moving: view === 'move' }">
              <span v-if="seasons.length === 1">{{ seasons[0] ? '第 ' + seasons[0] + ' 季' : '特别篇' }}</span>
              <select v-else v-model="season" aria-label="待播季" @change="selected = ''" :disabled="busy">
                <option v-for="s in seasons" :key="s" :value="s">
                  {{ s ? '第 ' + s + ' 季' : '特别篇' }}
                </option>
              </select>
              <select v-if="view === 'move'" v-model="selected" aria-label="待播单集" :disabled="busy">
                <option value="">选择单集</option>
                <option v-for="e in seasonItems" :key="e.item_id" :value="e.item_id" :disabled="!!blocked(e)">
                  {{ ['第 ' + e.episode + ' 集', e.title, blocked(e)].filter(Boolean).join(' · ') }}
                </option>
              </select>
              <div v-else ref="episodeRows" :key="season" class="episodes" role="group" aria-label="待播单集">
                <button v-for="e in seasonItems" :key="e.item_id" type="button"
                  :disabled="busy || !!blocked(e)" :aria-current="e.item_id === selected || undefined"
                  @click="apply('plugin', e)">
                  <span>第 {{ e.episode }} 集</span>
                  <span>{{ e.title }}</span>
                  <small v-if="blocked(e)">{{ blocked(e) }}</small>
                  <Plus v-else aria-hidden="true" />
                </button>
              </div>
            </div>
          </template>
          <p v-if="error" role="alert">{{ error }}</p>
          <footer v-if="view === 'move' && moveAvailable">
            <button class="alternate" :disabled="busy" @click="close">取消</button>
            <button class="primary" :disabled="!readyToMove" @click="apply('plugin')">
              {{ busy ? '提交中…' : '确认转入' }}
            </button>
          </footer>
        </template>
      </div>
    </ResourceModal>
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
.record,
footer {
  display: flex;
  gap: 8px;
  align-items: center;
  flex-wrap: wrap;
}
.account,
.watch-note {
  color: var(--quiet);
  font-size: 13px;
}
.viewer {
  display: inline-flex;
  min-width: 0;
  align-items: center;
  gap: 7px;
}
.context {
  margin-left: auto;
  max-width: 60%;
  text-align: right;
}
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
  min-height: 44px;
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
.destinations {
  display: grid;
}
.destinations button {
  justify-content: flex-start;
  gap: 12px;
  min-height: 48px;
  padding: 8px 10px;
  overflow-wrap: anywhere;
  border-radius: 10px;
  font-size: 15px;
}
.destinations button:enabled:hover {
  background: var(--wash);
}
.destinations button:disabled {
  color: var(--quiet);
}
.destinations button > :last-child:not(:first-child) {
  margin-left: auto;
}
.pick {
  display: grid;
  grid-template-columns: minmax(0, 1fr);
  align-items: center;
  gap: 10px;
}
.pick.moving {
  grid-template-columns: auto minmax(0, 1fr);
}
.episodes {
  position: relative;
  max-height: 48dvh;
  overflow-y: auto;
  overscroll-behavior: contain;
}
.episodes button {
  display: grid;
  width: 100%;
  grid-template-columns: auto minmax(0, 1fr) auto;
  text-align: left;
  gap: 12px;
  min-height: 44px;
  border-top: 1px solid var(--line);
  outline-offset: -3px;
}
.episodes button:enabled:is(:hover, [aria-current]) { color: var(--signal) }
.episodes button:disabled, .episodes svg { color: var(--quiet) }
.episodes svg { width: 17px; height: 17px }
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
  .pick.moving { grid-template-columns: minmax(0, 1fr) }
  .context {
    max-width: 100%;
    text-align: left;
  }
  .account {
    gap: 6px 10px;
  }
}
</style>
