<script setup lang="ts">
import InlineReveal from './InlineReveal.vue'
import { computed } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { AudioLines, Captions, ChevronDown, ChevronRight, Languages, Mic, ScanLine } from '@lucide/vue'
import { request } from './api'
import { streamPreferences, type StreamDetails } from './filmDetail'
import { audioMark, groupAudio, listFormats, videoFields, type Edition } from './library'
import FilmListFormats from './FilmListFormats.vue'
import StreamFields from './StreamFields.vue'
import { groupCaptions } from './subtitles'
import LibraryCaptionRow from './LibraryCaptionRow.vue'
import LibraryAudioRow from './LibraryAudioRow.vue'
import FormatMark from './FormatMark.vue'
import TrackMark from './TrackMark.vue'

const props = defineProps<{
  version: Edition
  canManage: boolean
  inferenceNote?: string
}>()
defineEmits<{ subtitles: [] }>()

const captions = computed(() => groupCaptions(props.version.subtitles))
const otherOpen = streamPreferences.section('otherLanguages', !captions.value.main.length)
const captionCommentsOpen = streamPreferences.section('subtitleComments')
const sections = computed(() => [
  { name: '其他语言', icon: Languages, rows: captions.value.other, open: otherOpen, kind: 'other' },
  { name: '评论字幕', icon: Mic, rows: captions.value.comments, open: captionCommentsOpen, kind: 'commentary' },
])
const probe = computed(() => props.version.stream_probe)
const extra = useQuery({
  queryKey: ['stream-details', probe] as const,
  enabled: computed(() => !!probe.value),
  queryFn: async ({ queryKey, signal }) => {
    const target = queryKey[1]
    if (!target) return null
    const params = new URLSearchParams({ key: target.key, season: String(target.season) })
    const path = 'films/' + target.kind + '/' + encodeURIComponent(target.item) + '/streams?' + params
    const data = await request<{ key: string; details: StreamDetails | null }>(path, signal)
    return data.key === target.key ? data.details : null
  },
  retry: false,
  refetchOnWindowFocus: false,
  staleTime: 30000,
})
const details = computed(() => extra.data.value ?? props.version.stream_details)
const videoOpen = streamPreferences.section('video')
const picture = computed(() => {
  const { resolution, effect, range, enhanced } = props.version
  return listFormats({ resolution, effect: effect || range, enhanced })
})
const video = computed(() => videoFields(props.version, details.value?.video))
const audio = computed(() => groupAudio(props.version))
const groupedLanguage = computed(() => {
  const sections = audio.value.sections
  return sections.length === 1 && audio.value.primary && sections[0].title
})
const primary = computed(() => audio.value.primary)
const summaryMark = computed(() => {
  if (audio.value.sections.length) return primary.value?.mark
  if (!props.version.inferred?.includes('audio')) return audioMark(props.version)
})
const canExpand = computed(() => audio.value.total > 0)
const hasCaptions = computed(
  () => !!(captions.value.main.length || captions.value.other.length || captions.value.comments.length),
)
const audioOpen = streamPreferences.section('audio', true)
const subtitleOpen = streamPreferences.section('subtitles', true)
</script>

<template>
  <div class="lib-info">
    <button
      type="button" class="lib-row lib-video inline-toggle"
      :aria-expanded="video.length ? videoOpen : undefined"
      :disabled="!video.length"
      @click="videoOpen = !videoOpen"
    >
      <ScanLine />视频
      <span class="lib-track video-summary">
        <FilmListFormats :formats="picture" detail />
        <span v-if="version.codec">{{ version.codec }}</span>
        <span v-else-if="!picture && !video.length">暂无信息</span>
      </span>
      <ChevronDown v-if="video.length" />
    </button>
    <InlineReveal :open="videoOpen && !!video.length">
      <div class="lib-track-list video-fields">
        <StreamFields :fields="video" />
      </div>
    </InlineReveal>
    <small class="lib-detail-note" v-if="inferenceNote">推断项 · {{ inferenceNote }}</small>

    <button
      class="lib-row inline-toggle audio-header"
      :disabled="!canExpand"
      :aria-expanded="canExpand && audioOpen"
      @click="audioOpen = !audioOpen"
    >
      <AudioLines />音轨
      <span v-if="canExpand && (audioOpen || !primary)" class="audio-count">
        {{ groupedLanguage || '' }} {{ audio.summary }}
      </span>
      <span v-else class="lib-track audio-summary">
        <FormatMark v-if="summaryMark" :name="summaryMark" />
        <TrackMark v-else-if="primary?.codec" :codec="primary.codec" />
        <template v-else>{{ primary?.name || '暂无信息' }}</template>
        <span v-if="primary?.channels">{{ primary.channels }}</span>
      </span>
      <ChevronDown v-if="canExpand" />
    </button>
    <InlineReveal :open="audioOpen && canExpand">
      <div class="audio-sections">
        <section
          v-for="section in audio.sections"
          :key="section.rows[0].id"
          class="lib-track-list audio-section"
          :aria-label="section.title || '单条音轨'"
        >
          <div v-if="section.title && !groupedLanguage" class="audio-heading">
            <strong>{{ section.title }}</strong><small>{{ section.rows.length }} 条</small>
          </div>
          <LibraryAudioRow
            v-for="track in section.rows"
            :key="track.id"
            :track="track"
            :fields="details?.audio[track.id]"
            :initially-open="audio.primary?.id === track.id || (audio.total <= 2 && !track.commentary && !track.score)"
            :single="!section.title"
          />
        </section>
        <div v-if="!audio.sections.length" class="lib-track-list audio-section">
          <div v-for="(title, i) in version.audio" :key="i" class="audio-legacy">{{ title }}</div>
        </div>
      </div>
    </InlineReveal>

    <button
      v-if="hasCaptions || !canManage"
      class="lib-row inline-toggle"
      :disabled="!hasCaptions"
      :aria-expanded="hasCaptions ? subtitleOpen : undefined"
      @click="subtitleOpen = !subtitleOpen"
    >
      <Captions />字幕
      <span v-if="!hasCaptions || !subtitleOpen">{{ captions.summary }}</span>
      <ChevronDown v-if="hasCaptions" />
    </button>
    <InlineReveal :open="subtitleOpen && hasCaptions">
      <div class="lib-track-list">
        <LibraryCaptionRow v-for="(row, index) in captions.main" :key="row.name" :row="row"
          :preference-key="'subtitle.main.' + index" />
        <template v-for="group in sections" :key="group.name">
          <div v-if="group.rows.length" class="lib-track-section">
            <button class="inline-toggle" :aria-expanded="group.open.value" @click="group.open.value = !group.open.value">
              <component :is="group.icon" />{{ group.name }}<ChevronDown />
            </button>
            <InlineReveal :open="group.open.value">
              <LibraryCaptionRow v-for="(row, index) in group.rows" :key="row.name" :row="row"
                :preference-key="'subtitle.' + group.kind + '.' + index" />
            </InlineReveal>
          </div>
        </template>
      </div>
    </InlineReveal>
    <button
      v-if="canManage"
      class="lib-row lib-manage-tracks"
      data-subtitles
      aria-label="字幕管理"
      :aria-description="!hasCaptions ? captions.summary : undefined"
      @click="$emit('subtitles')"
    >
      <Captions />字幕管理
      <span v-if="!hasCaptions">{{ captions.summary }}</span>
      <ChevronRight />
    </button>
  </div>
</template>

<style scoped>
.lib :is(.lib-video,.audio-header)[aria-expanded] > svg:last-child { margin-left: 0; }
.lib :is(.lib-video,.audio-header)[aria-expanded=true] > svg:last-child { color: var(--signal); }
.lib .lib-row.lib-video[aria-expanded] { padding-right: 0; }
.video-summary { min-width: 0; flex-wrap: wrap; justify-content: flex-end; row-gap: 4px; }
.video-summary :deep(.list-formats.detail) { justify-content: flex-end; font-size: clamp(10px, 3.3cqw, 14px); }
.video-summary :deep(.format-mark) { font-size: inherit; }
.lib .audio-header > .audio-count {
  color: var(--quiet);
  font-weight: 400;
}
.audio-summary { justify-content: flex-end; flex-wrap: wrap; gap: 5px 8px; }
.audio-summary :deep(.format-mark) { font-size: clamp(11px, 3.5cqw, 14px); }
.audio-sections { display: grid; gap: 9px; padding-bottom: 8px; }
.lib-track-list.audio-section, .lib-track-list.video-fields {
  min-width: 0;
  margin: 0;
  padding-inline: clamp(10px, 3.8cqw, 14px);
  border-radius: 14px;
}
.audio-heading {
  display: flex;
  gap: 8px;
  align-items: baseline;
  font-size: 14px;
  padding: 12px 0 3px;
}
.audio-section .audio-heading + .lib-audio-row { border: 0; }
.audio-legacy { padding-block: 12px; user-select: text; }
</style>
