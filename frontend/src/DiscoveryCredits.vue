<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { ArrowUpRight, ChevronDown, ChevronLeft, ChevronRight } from '@lucide/vue'
import { allowed, imageUrl, request, type Film } from './api'
import type { Catalog, FilmographyPosition } from './filmDetail'
import { personInitials, personLink, type Credit, type BrowseResult } from './discoverModel'
import FilmCollection from './FilmCollection.vue'
import FilmLayout from './FilmLayout.vue'
import FramedStill from './FramedStill.vue'
import { useFilmLayout } from './filmLayout'
import Notice from './Notice.vue'
import ResourceModal from './ResourceModal.vue'
import InlineReveal from './InlineReveal.vue'
import PersonBiography from './PersonBiography.vue'
const props = defineProps<{ catalog: Catalog; tv: boolean; restore?: FilmographyPosition }>()
const emit = defineEmits<{ related: [film: Film, works: FilmographyPosition] }>()
const groups = computed(() => {
  const sources = [
    { title: props.tv ? '主创' : '导演', names: props.catalog.directors, role: 'creator' },
    { title: '主演', names: props.catalog.cast, role: 'actor' },
  ] as const
  return sources.map(group => ({
    title: group.title,
    members: [...new Set([
      ...(group.names ?? []),
      ...(props.catalog.people ?? []).filter(c => c.role === group.role).map(c => c.name),
    ])].filter(Boolean).map(name => {
      const entry = props.catalog.people?.find(c => c.role === group.role && c.name === name)
      return {
        name, key: group.role + ':' + name,
        credit: allowed('探索') && entry && personLink(entry.id) ? entry : undefined,
        image: imageUrl(entry?.image),
        caption: entry?.character || group.title,
        initials: personInitials(name),
      }
    }),
  })).filter(group => group.members.length)
})
const expanded = defineModel<boolean>('expanded', { default: false })
const failed = ref(new Set<string>())
const previewCount = 4
const people = computed(() => groups.value.flatMap(group => group.members))
const rows = computed(() => {
  const entries = people.value
  return entries.length > previewCount ? [entries.slice(0, previewCount), entries.slice(previewCount)] : [entries]
})
const restored = props.restore
const person = ref<Credit | undefined>(restored
  ? people.value.find(entry => entry.credit?.id === restored.id)?.credit : undefined)
const canBrowse = computed(() => !!person.value && allowed('探索'))
const { data: profile } = useQuery({
  enabled: canBrowse,
  queryKey: computed(() => ['person-profile', person.value?.id] as const),
  queryFn: ({ queryKey, signal }) =>
    request<{ id: string; biography: string; image: string }>('discover/people/' + queryKey[1] + '/profile', signal),
  staleTime: 30 * 60 * 1000,
  retry: false,
})
const details = computed(() => profile.value?.id === person.value?.id ? profile.value : undefined)
const portrait = computed(() => [person.value?.image, details.value?.image]
  .map(imageUrl).find(src => src && !failed.value.has(src)))
const kind = ref(restored?.kind || (props.tv ? 'TV' : 'MOV'))
const list = useFilmLayout('filmography')
const page = ref(restored?.page || 1)
const selected = ref(restored?.selected || '')
const works = ref<HTMLElement>()
watch([kind, page, person], () => { selected.value = '' })
const { data, error, isFetching, refetch } = useQuery({
  enabled: canBrowse,
  queryKey: computed(() => ['discover-person', person.value?.id, kind.value, page.value] as const),
  queryFn: ({ queryKey, signal }) =>
    request<Pick<BrowseResult, 'items' | 'more'>>(
      'discover/people/' + queryKey[1] + '?kind=' + queryKey[2] + '&page=' + queryKey[3],
      signal,
    ),
  staleTime: 300000,
})
function lookup(credit: Credit) {
  page.value = 1
  kind.value = props.tv ? 'TV' : 'MOV'
  person.value = credit
}
function open(f: Film) {
  if (!person.value) return
  emit('related', f, {
    id: person.value.id, kind: kind.value, page: page.value, selected: f.key,
    top: works.value?.closest('dialog')?.scrollTop ?? 0,
  })
  person.value = undefined
}
if (restored && person.value) {
  const stop = watch([works, data], async ([el, items]) => {
    if (!el || !items) return
    stop()
    // The native modal sets its own focus when mounted.
    await nextTick()
    if (!el.isConnected || person.value?.id !== restored.id || selected.value !== restored.selected) return
    const dialog = el.closest('dialog')
    if (dialog) dialog.scrollTop = restored.top
    el.querySelector<HTMLElement>('[data-collection-key="' + CSS.escape(restored.selected) + '"]')?.focus({ preventScroll: true })
  }, { flush: 'post' })
}
</script>
<template>
  <div class="fd-section-head">
    <h3 class="fd-heading">主创与演员</h3>
    <button v-if="rows.length > 1" class="inline-toggle" :aria-expanded="expanded"
      @click="expanded = !expanded">
      {{ expanded ? '收起' : '全部 ' + people.length + ' 人' }}<ChevronDown />
    </button>
  </div>
  <InlineReveal v-for="(row, index) in rows" :key="index" :open="index === 0 || expanded">
    <div class="faces">
      <component v-for="entry in row" :key="entry.key" :is="entry.credit ? 'button' : 'div'"
        :data-credit-id="entry.credit?.id"
        :aria-label="entry.credit ? '查看' + entry.name + '的作品' : undefined"
        @click="entry.credit && lookup(entry.credit)">
        <span aria-hidden="true" class="avatar">
          <FramedStill v-if="entry.image && !failed.has(entry.image)" :src="entry.image"
            mode="portrait" @error="failed.add($event)" />
          <template v-else>{{ entry.initials }}</template>
        </span>
        <strong>{{ entry.name }}</strong>
        <small>{{ entry.caption }}</small>
      </component>
    </div>
  </InlineReveal>
  <ResourceModal v-if="person" :title="person.name" @close="person = undefined">
    <template #title>
      <a class="person-link" :href="personLink(person.id)" target="_blank" rel="noopener noreferrer"
         :aria-label="'在 TMDB 查看' + person.name + '（新标签页）'">
        <span aria-hidden="true" class="avatar">
          <FramedStill v-if="portrait" :src="portrait" mode="portrait" @error="failed.add($event)" />
          <template v-else>{{ personInitials(person.name) }}</template>
        </span>
        <span class="person-name">{{ person.name }}<small>TMDB <ArrowUpRight /></small></span>
      </a>
    </template>
    <div class="works" ref="works">
      <PersonBiography v-if="details?.biography" :key="person.id" :text="details.biography" />
      <div class="work-tools">
        <div role="group" aria-label="作品类型">
          <button
            v-for="(label, k) in { MOV: '电影', TV: '剧集' }"
            :key="k"
            :aria-pressed="kind === k"
            @click="() => { kind = k; page = 1 }"
          >
            {{ label }}
          </button>
        </div>
        <FilmLayout v-model="list" />
      </div>
      <Notice
        loading-label="正在加载作品"
        v-if="!data?.items.length"
        :busy="isFetching"
        :error="error"
        empty="暂无相关作品"
        @retry="refetch()"
      />
      <FilmCollection v-else v-model:selected="selected" :items="data.items" :list="list"
        :summary="f => [f.year, f.role].filter(Boolean).join(' · ')" @details="open" />
      <div v-if="page > 1 || data?.more" class="pager">
        <button class="small" :disabled="page === 1" aria-label="上一页" @click="page--">
          <ChevronLeft />
        </button>
        第 {{ page }} 页
        <button class="small" :disabled="!data?.more" aria-label="下一页" @click="page++">
          <ChevronRight />
        </button>
      </div>
    </div>
  </ResourceModal>
</template>
<style scoped>
.faces {
  display: grid;
  grid-template-columns: repeat(4, minmax(0, 1fr));
  gap: 10px;
  padding: 8px 0;
}
.faces > * {
  display: flex;
  align-items: center;
  justify-content: start;
  flex-direction: column;
  text-align: center;
  line-height: 1.35;
  gap: 3px;
  font-size: 13px;
  color: var(--ink);
}
.avatar {
  position: relative;
  display: grid;
  place-items: center;
  width: clamp(52px, 10cqw, min(8dvh, 64px));
  aspect-ratio: 1;
  margin-bottom: 6px;
  border-radius: 50%;
  overflow: hidden;
  background: var(--wash);
  color: var(--quiet);
  font: 600 20px var(--latin), var(--serif);
}
.person-link {
  display: inline-flex;
  flex-direction: column;
  max-width: 100%;
  align-items: center;
  gap: 12px;
  text-align: center;
  border-radius: 10px;
  color: var(--ink);
  text-decoration: none;
}
.person-link .avatar {
  width: clamp(76px, 20vw, 86px);
  height: clamp(76px, 20vw, 86px);
  font-size: 28px;
  flex: none;
  margin: 0;
}
.person-name {
  max-width: 100%;
  overflow-wrap: anywhere;
  text-wrap: balance;
  font-size: clamp(22px, 6vw, 24px);
  letter-spacing: -.025em;
  line-height: 1.2;
}
.person-name small {
  display: flex;
  gap: 3px;
  align-items: center;
  justify-content: center;
  margin-top: 5px;
  color: var(--signal);
  font-size: 12px;
  font-weight: 600;
  letter-spacing: .04em;
}
.person-name svg { width: 14px; height: 14px; }
.person-link:hover small { text-decoration: underline; text-underline-offset: 3px; }
.faces strong, .faces small { text-wrap: balance; overflow-wrap: anywhere; max-width: 100% }
.faces button:hover strong { color: var(--signal) }
.faces small { font-size: 12px }
@container (max-width: 355px) {
  .faces { grid-template-columns: repeat(2, minmax(0, 1fr)); }
}
.works { width: min(450px, 100%) }
.work-tools {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  justify-content: space-between;
  gap: 8px;
  margin: 14px 0;
}
.work-tools > div button {
  min-height: 40px;
  border-radius: 24px;
  padding: 0 18px;
}
.work-tools > div [aria-pressed='true'] {
  color: var(--paper);
  background: var(--ink);
}
</style>
