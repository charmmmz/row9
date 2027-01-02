<script setup lang="ts">
import { computed } from 'vue'
import { ChevronDown } from '@lucide/vue'
import { losslessAspect } from './formatMetrics'
import { audioFields, markName, type AudioRow } from './library'
import { streamPreferences, type StreamField } from './filmDetail'
import StreamFields from './StreamFields.vue'
import FormatMark from './FormatMark.vue'
import InlineReveal from './InlineReveal.vue'
import TrackMark from './TrackMark.vue'

const props = defineProps<{ track: AudioRow; single: boolean; fields?: StreamField[]; initiallyOpen: boolean }>()
const expanded = streamPreferences.section(() => props.track.disclosureKey, props.initiallyOpen)
const fields = computed(() => audioFields(props.track, props.fields))
const canExpand = computed(() => !!(fields.value.length || props.track.original))
function close(event: KeyboardEvent) {
  if (!expanded.value) return
  event.stopPropagation()
  expanded.value = false
}
const note = computed(() => {
  const t = props.track
  const rate = fields.value.find(f => f.label === '平均码率' || f.label === '码率')
  const format = [t.codec, t.spatial && t.spatial !== t.codec && t.spatial].filter(Boolean).join(' · ')
  return [
    !t.commentary && t.name, t.mix, t.original, format || markName(t.mark), t.channels, t.lossless && '无损',
    rate && [rate.value, rate.unit].join(' '),
  ].filter(Boolean).join('，')
})
</script>

<template>
  <div class="lib-audio-row">
    <button
      type="button"
      class="inline-toggle audio-mix"
      :class="{ single }"
      :aria-label="note"
      :aria-expanded="canExpand ? expanded : undefined"
      :disabled="!canExpand"
      :title="expanded ? undefined : note"
      @click="expanded = !expanded"
      @keydown.esc="close"
    >
      <span class="audio-leading">
        <span v-if="single" class="audio-language">{{ track.name }}</span>
        <span v-if="track.mark || track.codec" class="lib-audio-format">
          <FormatMark v-if="track.mark" :name="track.mark" />
          <TrackMark v-else :codec="track.codec" />
        </span>
        <small v-if="!single && track.mix">{{ track.mix }}</small>
        <small v-else-if="!single && !track.codec">{{ track.title || track.detail || track.name }}</small>
      </span>
      <span v-if="track.lossless" class="lib-lossless" role="img" aria-label="无损音频" title="无损音频" />
      <span class="lib-channels" :class="{ wide: track.channels.length > 3 }">{{ track.channels }}</span>
      <ChevronDown v-if="canExpand" aria-hidden="true" />
    </button>
    <InlineReveal :open="expanded && canExpand">
      <StreamFields class="audio-fields" :fields="fields" :original="track.original" />
    </InlineReveal>
  </div>
</template>

<style scoped>
.lib-audio-row + .lib-audio-row {
  border-top: 1px solid var(--line);
}
.lib-audio-row button.audio-mix {
  --wave-height: 12px;
  display: grid;
  grid-template-columns: minmax(0, 1fr) calc(var(--wave-height) * v-bind(losslessAspect)) var(--channel-width, 26px) 14px;
  align-items: center;
  column-gap: 9px;
  width: 100%;
  min-height: 46px;
  padding: 6px 0;
  border-radius: 0;
  color: var(--ink);
  font-size: 14px;
  font-weight: 500;
  font-variant-numeric: tabular-nums;
}
.audio-leading {
  display: flex;
  align-items: center;
  gap: 5px 10px;
  flex-wrap: wrap;
  min-width: 0;
  overflow-wrap: anywhere;
}
.single .audio-leading {
  justify-content: space-between;
}
.lib-audio-format {
  display: flex;
  align-items: center;
  font-size: clamp(11px, 3.6cqw, 15px);
  max-width: 100%;
}
.lib-audio-format :deep(.fmt-flac) {
  margin-left: -.32em;
}
.audio-leading small {
  color: var(--quiet);
  font-size: 13px;
}
.lib-lossless {
  grid-column: 2;
  height: var(--wave-height);
  background-color: var(--mark-ink);
  -webkit-mask: url('./assets/formats/indicators/lossless.svg') center / contain no-repeat;
  mask: url('./assets/formats/indicators/lossless.svg') center / contain no-repeat;
}
.lib-channels {
  grid-column: 3;
  text-align: right;
  font-weight: 400;
  white-space: nowrap;
}
.lib-audio-row .audio-mix > svg {
  grid-column: 4;
  width: 14px;
  height: 14px;
  color: var(--quiet);
}
.audio-mix:is(:hover, :focus-visible) > svg { color: var(--signal); }
.audio-fields { border-top: 1px solid var(--line); }
.lib-audio-row button.audio-mix:disabled { opacity: 1; cursor: default; }
@container edition (max-width: 350px) {
  .lib-audio-row button.audio-mix {
    column-gap: 5px;
    font-size: 13px;
  }
  .audio-leading { column-gap: 6px; }
  .audio-leading small { font-size: 12px; }
}
@container edition (max-width: 254px) {
  .lib-audio-row button.audio-mix .audio-leading { grid-column: 1 / -1; }
  .lib-audio-row button.audio-mix { row-gap: 4px; }
  .lib-audio-format { font-size: min(11px, 6cqw); }
}
</style>
