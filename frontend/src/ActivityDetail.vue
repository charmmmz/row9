<script setup lang="ts">
import ActivityFormats from './ActivityFormats.vue'
import BackdropImage from './BackdropImage.vue'
import CoverSwap from './CoverSwap.vue'
import { coverIdentity } from './coverImages'
import { computed, ref, watch } from 'vue'
import {
  ArrowLeft,
  ArrowUpRight,
  ChevronLeft,
  CircleCheck,
  Copy,
  Files,
  FolderInput,
  FolderOpen,
  Mail,
  MailOpen,
  Pause,
  Play,
  RefreshCw,
} from '@lucide/vue'
import { allowed, imageUrl, request, progress, type Film } from './api'
import { activityFilm } from './filmCommands'
import { activityLabel, status, task, day, time, labels, volume, toolsLink, type Activity } from './activity'
import WatchedRatings from './WatchedRatings.vue'
import ActivityTimeline from './ActivityTimeline.vue'
import ActivityQueueLink from './ActivityQueueLink.vue'
import TaskHeading from './TaskHeading.vue'
import Poster from './Poster.vue'
import DownloadRing from './DownloadRing.vue'
import LoadingStatus from './LoadingStatus.vue'

const props = defineProps<{ item: Activity; marking: boolean; refresh: (item: Activity) => Promise<void> }>()
defineEmits<{ mark: [operation: string]; back: []; details: [film: Film] }>()
const film = computed(() => activityFilm(props.item))
const pane = ref<'log' | 'files' | 'review'>('log')
const failed = ref('')
const pending = ref(false)
const message = ref('')
const error = ref('')
const kind = ref(props.item.type)
const tmdbid = ref('')
const validID = computed(() => /^[1-9][0-9]{0,15}$/.test(tmdbid.value))
const stage = computed(() => props.item.state)
const canHandleMissing = computed(() =>
  stage.value === 'missing' && props.item.canHandleMissing && allowed('下载管理'),
)
const indexedAt = computed(() => props.item.events.find((event) => event.kind === 'indexed')?.time ?? props.item.events[0].time)
const picture = computed(() => imageUrl(props.item.backdrop))
const action = computed(() => {
  if (allowed('下载管理')) {
    if (stage.value === 'running' || stage.value === 'queued') return 'pause'
    if (stage.value === 'paused' || stage.value === 'awaiting') return 'resume'
  }
  if (allowed('媒体整理') && stage.value === 'complete' && !props.item.delivery) return 'organize'
  if (allowed('我的媒体库') && stage.value === 'sorted') return 'sync'
  return ''
})
const icons = { pause: Pause, resume: Play, organize: FolderInput, sync: RefreshCw }
const markLabel = computed(() => (props.item.unread ? '标为已读' : '标为未读'))
const origin = computed(() =>
  props.item.origin === '下载识别' ? '下载识别' :
    props.item.directory ? '目录整理' : props.item.shared ? '共享订阅' : props.item.subscription ? '订阅' : '手动添加',
)
const info = computed(() => {
  const f = props.item
  const live = f.live
  if (f.torrentChoices) return '选择对应作品或填写 TMDB 编号。确认后仅关联影片资料。'
  if (stage.value === 'ready') return [f.events[0].detail, f.type === 'MOV' ? '电影' : '剧集'].join(' · ')
  if (stage.value === 'complete') return f.delivery === 'save' ? '仅下载，文件保留在下载目录' : f.delivery === 'link' ? '等待自动硬链接到片库' : '等待整理'
  if (stage.value === 'awaiting') return '已添加到下载器，等待开始'
  if (stage.value === 'sorted') return '等待媒体库同步'
  if (canHandleMissing.value) return '标记后移出「待处理」，保留记录和文件'
  if (stage.value === 'missing') return '任务已离开队列，完成状态待核对'
  if (stage.value === 'unlinked') return '下载器未返回可核对的任务编号'
  if (stage.value === 'download_error') return '请在下载管理核对任务'
  if (stage.value === 'running' && live)
    return Date.now() / 1000 - live.at > 60 ? '等待下载器更新' : volume(live.speed) + '/s'
  return f.events[0].detail || origin.value
})
const cover = computed(() => ({
  film: film.value, title: props.item.title, original: props.item.original_title, image: props.item.image,
  unread: props.item.unread, markLabel: markLabel.value,
  picture: failed.value === picture.value ? '' : picture.value,
  spec: [props.item.episode || props.item.year, props.item.size,
    props.item.runtime_minutes ? props.item.runtime_minutes + ' 分钟' : ''].filter(Boolean).join(' · '),
}))
let selection = 0
watch(() => props.item.id, () => {
  selection++
  pending.value = false
  failed.value = ''
})
watch(
  [() => props.item.id, () => props.item.revision],
  () => {
    pane.value = 'log'
    kind.value = props.item.type
    tmdbid.value = ''
    message.value = ''
    error.value = ''
  },
)
async function send(operation: string) {
  if (pending.value) return
  pending.value = true
  error.value = message.value = ''
  const item = props.item
  const token = selection
  try {
    let result = ''
    if (operation === 'identify') {
      await request('activity/identify', undefined, {
        id: item.id, revision: item.revision, type: kind.value, tmdbid: tmdbid.value,
      })
      result = '已关联影片资料'
    } else {
      await request('activity/action', undefined, { operation, id: item.id, revision: item.revision })
      if (operation === 'sync') result = '已请求同步，等待媒体服务器确认'
      else if (operation === 'keep') result = '已保留两个版本'
      else if (operation !== 'handle-missing') result = '已提交，等待状态更新'
    }
    if (token === selection) {
      message.value = result
      pane.value = 'log'
    }
  } catch (e) {
    if (token === selection) error.value = (e as Error).message
  }
  try {
    await props.refresh(item)
  } catch {
    if (token === selection) error.value = '状态刷新失败，请稍后核对'
  } finally {
    if (token === selection) pending.value = false
  }
}
</script>
<template>
  <aside class="detail" :aria-label="stage === 'watched' ? '观影详情' : '任务详情'">
    <div class="phone">
      <button @click="$emit('back')"><ChevronLeft />动态</button>
      <button
        :aria-label="markLabel"
        :disabled="marking"
        @click="$emit('mark', item.unread ? 'read' : 'unread')"
      >
        <MailOpen v-if="item.unread" /><Mail v-else />
      </button>
    </div>
    <CoverSwap :identity="coverIdentity(item)" :card="cover" :wait-image="!!cover.picture" :wait-title="!!film"
      v-slot="{ card, switching, stalled, imageReady, titleReady }">
      <div class="picture" :class="{ soft: !card.picture }">
        <BackdropImage v-if="card.picture" :src="card.picture" priority class="backdrop" @load="imageReady"
          @error="if (picture === card.picture) failed = card.picture; imageReady()" />
        <template v-if="!card.picture || stalled">
          <Poster class="blur" :src="card.image" />
          <Poster v-if="!card.picture" class="art-print" :src="card.image" />
        </template>
        <div class="caption">
          <em v-if="!card.film && card.original && card.original !== card.title">{{ card.original }}</em>
          <h2>
            <button
              v-if="card.film"
              type="button"
              class="film-link"
              aria-haspopup="dialog"
              :aria-label="card.title + ' 影片详情'"
              @click="$emit('details', card.film)"
            >
              <TaskHeading :film="card.film" :switching="switching" @ready="titleReady" />
              <ArrowUpRight aria-hidden="true" />
            </button>
            <template v-else>{{ card.title }}</template>
          </h2>
          <div class="film-spec">
            <span>{{ card.spec }}</span>
          </div>
        </div>
        <button
          class="mail"
          :aria-label="card.markLabel"
          :title="card.markLabel"
          :disabled="marking"
          @click="$emit('mark', card.unread ? 'read' : 'unread')"
        >
          <MailOpen v-if="card.unread" /><Mail v-else />
        </button>
      </div>
    </CoverSwap>
    <div class="headline">
      <div>
        <div class="now" :class="status[stage][2]">
          <DownloadRing v-if="stage === 'running' && item.live" :task="task(item)" />
          <component v-else :is="status[stage][1]" />
          {{ activityLabel(item)
          }}<span v-if="stage === 'running' && item.live">{{ progress(item.live.progress) }}%</span>
        </div>
        <ActivityFormats :item="item" />
        <small v-if="stage !== 'watched'">{{ info }}</small>
      </div>
      <small v-if="stage === 'watched'">
        {{ day(item.events[0].time) }} {{ time(item.events[0].time) }} · {{ item.events[0].detail }}
      </small>
      <button class="pill secondary" v-else-if="pane !== 'log'" @click="pane = 'log'">
        <ArrowLeft />任务记录
      </button>
      <button class="pill" v-else-if="action" :disabled="pending" @click="send(action)">
        <component :is="icons[action]" />{{ stage === 'awaiting' ? '开始下载' : labels[action] }}
      </button>
      <div v-else-if="canHandleMissing" class="result-actions">
        <RouterLink class="pill secondary" :to="toolsLink">任务与文件</RouterLink>
        <button type="button" class="pill" :disabled="pending" @click="send('handle-missing')">
          <LoadingStatus v-if="pending" label="正在核对" />
          <template v-else><CircleCheck />标记为已处理</template>
        </button>
      </div>
      <button v-else-if="item.conflict && stage === 'conflict'" class="pill" @click="pane = 'review'">
        <Files />核对文件
      </button>
      <div v-else-if="item.files?.length || item.watchUrl" class="result-actions">
        <a v-if="item.watchable && item.watchUrl && allowed('我的媒体库')" class="pill"
           :href="item.watchUrl" target="_blank" rel="noopener noreferrer">
          <ArrowUpRight />打开 Jellyfin
        </a>
        <button v-if="item.files?.length" class="pill" :class="{ secondary: item.watchUrl }" @click="pane = 'files'">
          <FolderOpen />查看文件
        </button>
      </div>
      <RouterLink
        v-else-if="status[stage][2] === 'issue' && (allowed('媒体整理') || allowed('下载管理'))"
        class="pill"
        :to="toolsLink"
        >任务与文件</RouterLink
      >
    </div>
    <form v-if="item.torrentChoices && allowed('下载管理')" class="identify" @submit.prevent="validID && send('identify')">
      <button
        v-for="choice in item.torrentChoices" :key="choice.type + choice.tmdbid"
        class="candidate" type="button" :disabled="pending"
        :aria-pressed="kind === choice.type && tmdbid === choice.tmdbid"
        @click="kind = choice.type; tmdbid = choice.tmdbid"
      >
        <span>{{ choice.title }} {{ choice.year }}</span>
        <small>TMDB {{ choice.tmdbid }}</small>
      </button>
      <div class="association">
        <select v-model="kind" aria-label="影片类型" :disabled="pending">
          <option value="MOV">电影</option><option value="TV">剧集</option>
        </select>
        <input v-model.trim="tmdbid" inputmode="numeric" maxlength="16" placeholder="TMDB 编号" aria-label="TMDB 编号" :disabled="pending" />
        <button class="pill" type="submit" :disabled="pending || !validID">{{ pending ? '正在关联…' : '确认关联' }}</button>
      </div>
    </form>
    <p class="error" role="alert" v-if="error">{{ error }}</p>
    <p role="status" v-else-if="message">{{ message }}</p>
    <section v-if="stage === 'watched'">
      <div class="subhead"><h3>去评分</h3></div>
      <WatchedRatings :key="item.id" :id="item.id" />
    </section>
    <section v-else-if="pane === 'log'" :key="item.id">
      <div class="subhead">
        <h3>任务记录</h3>
        <small>{{ origin }} · {{ day(item.events[0].time) }}</small>
      </div>
      <ActivityTimeline :events="item.events" :live="item.live ? task(item) : undefined" />
      <ActivityQueueLink v-if="item.client && !item.directory && allowed('下载管理')" :item="item" />
    </section>
    <section v-else-if="pane === 'files'">
      <div class="subhead"><h3>文件信息</h3></div>
      <dl>
        <div v-for="file in item.files" :key="file">
          <dt>文件名</dt>
          <dd>{{ file }}</dd>
        </div>
        <div>
          <dt>来源</dt>
          <dd>{{ origin }}</dd>
        </div>
        <div>
          <dt>下载器</dt>
          <dd>{{ item.client || '未知' }}</dd>
        </div>
        <div v-if="stage === 'ready'">
          <dt>入库时间</dt>
          <dd>{{ new Date(indexedAt * 1000).toLocaleString() }}</dd>
        </div>
      </dl>
    </section>
    <section v-else-if="item.conflict">
      <div class="subhead"><h3>文件重名</h3></div>
      <dl>
        <div>
          <dt>原文件</dt>
          <dd>{{ item.conflict.old }} · {{ volume(item.conflict.oldSize) }}</dd>
        </div>
        <div>
          <dt>新版本</dt>
          <dd>{{ item.conflict.new }} · {{ volume(item.conflict.newSize) }}</dd>
        </div>
      </dl>
      <p>保留原文件，用硬链接另存新版本。</p>
      <div class="choice">
        <button class="pill secondary" :disabled="pending" @click="pane = 'log'">取消</button>
        <button class="pill" :disabled="pending" @click="send('keep')"><Copy />保留两个版本</button>
      </div>
    </section>
  </aside>
</template>
<style scoped>
.identify {
  padding-block: 8px 18px;
  border-bottom: 1px solid var(--line);
}
.candidate, .association {
  display: flex;
  gap: 10px;
  align-items: center;
  justify-content: space-between;
  min-height: 44px;
  width: 100%;
  text-align: start;
}
.candidate span { overflow-wrap: anywhere }
.candidate small { flex-shrink: 0 }
.candidate[aria-pressed=true] { color: var(--signal) }
.association { flex-wrap: wrap; margin-top: 10px }
.association input, .association select {
  border: 1px solid var(--line);
  background: var(--paper);
  color: inherit;
  padding: 10px;
  border-radius: 10px;
  min-height: 44px;
}
.association input { flex: 1 1 115px; min-width: 0 }
.detail {
  min-width: 0;
  container: detail/inline-size;
  position: sticky;
  top: 116px;
}
.phone {
  display: none;
}
.picture {
  position: relative;
  isolation: isolate;
  display: flex;
  align-items: end;
  min-height: clamp(204px, 48cqw, 352px);
  background: #202322;
  color: #fffdf6;
  border-radius: 13px;
  overflow: hidden;
}
.picture:after {
  content: '';
  position: absolute;
  inset: 0;
  z-index: -2;
  background:
    linear-gradient(16deg, #101110ee 0%, #11120f99 36%, transparent 73%),
    linear-gradient(0deg, #14151488, transparent 55%);
}
.backdrop,
.blur {
  width: 100%;
  height: 100%;
  position: absolute;
  inset: 0;
  z-index: -3;
  object-position: 50% 25%;
}
.blur {
  filter: blur(26px) brightness(0.74);
  transform: scale(1.35);
}
.art-print {
  position: absolute;
  right: 6%;
  top: 11%;
  height: 78%;
  width: auto;
  max-width: 33%;
  aspect-ratio: 2/3;
  box-shadow: 0 7px 26px #0004;
  border-radius: 7px;
  z-index: -1;
}
.caption {
  padding: clamp(18px, 5cqw, 32px);
  text-shadow: 0 1px 9px #0003;
  max-width: 100%;
  padding-top: 60px;
}
.soft .caption {
  max-width: 62%;
}
.caption h2 {
  font-size: clamp(30px, 8cqw, 54px);
  line-height: 1.18;
}
.caption .film-link {
  color: inherit;
  font: inherit;
  text-align: left;
  display: flex;
  align-items: flex-end;
  justify-content: flex-start;
  gap: 6px;
  max-width: 100%;
  overflow-wrap: anywhere;
  text-shadow: inherit;
  transform: none;
}
/* Stretch the title's native button to the cover, leaving the mail control above it. */
.film-link::after {
  content: '';
  position: absolute;
  inset: 0;
  z-index: 1;
  border-radius: 13px;
}
.film-link:focus-visible {
  outline: none;
}
.film-link:focus-visible::after {
  outline: 3px solid var(--signal);
  outline-offset: -4px;
}
.film-link svg {
  flex: none;
  margin-bottom: .2em;
  width: 0.55em;
  height: 0.55em;
}
@media (hover: hover) and (pointer: fine) and (prefers-reduced-motion: no-preference) {
  .picture :is(.backdrop, .art-print, .blur) {
    transition: scale 220ms ease-in-out;
  }
  .film-link svg {
    transition: transform 220ms ease-in-out;
  }
  .picture:has(.film-link:hover) :is(.backdrop, .art-print, .blur) {
    scale: 1.025;
  }
  .film-link:hover svg {
    transform: translate(2px, -2px);
  }
}
.caption em {
  display: block;
  font:
    italic 400 clamp(16px, 3.9cqw, 26px) / 1.25 Georgia,
    'Iowan Old Style',
    serif;
  margin-bottom: 5px;
}
.film-spec {
  display: flex;
  gap: 2px 7px;
  flex-wrap: wrap;
  font-size: 13px;
  margin-top: 10px;
}
.mail {
  position: absolute;
  z-index: 2;
  top: 13px;
  right: 13px;
  background: #131514ad;
  color: #fffdf8;
  backdrop-filter: blur(12px);
  width: 36px;
  height: 36px;
  border-radius: 50%;
}
.soft .mail {
  left: 14px;
  right: auto;
}
.mail:hover {
  background: #171716de;
}
.mail svg {
  width: 16px;
}
.headline,
.subhead,
.choice {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
}
.headline {
  padding: 19px 0;
  flex-wrap: wrap;
  border-bottom: 1px solid var(--line);
}
.result-actions {
  display: flex;
  gap: 8px;
  flex-wrap: wrap;
}
.result-actions a {
  display: inline-flex;
  align-items: center;
  gap: 5px;
}
.now {
  display: flex;
  align-items: center;
  gap: 7px;
  font-size: 16px;
  font-weight: 560;
  --ring-size: 18px;
}
.headline small {
  display: block;
  margin-top: 4px;
}
.pill {
  min-height: 37px;
  padding: 0 15px;
  flex: none;
  border-radius: 24px;
  background: var(--ink);
  color: var(--paper);
  font-size: 13px;
  font-weight: 550;
}
.pill.secondary {
  background: var(--wash);
  color: var(--ink);
}
.pill .loading-status {
  color: inherit;
  font: inherit;
}
.pill:hover {
  opacity: 0.86;
}
.pill svg {
  width: 16px;
}
.subhead {
  margin: 16px 0 10px;
  min-height: 37px;
}
.subhead h3 {
  font:
    600 15px/1.4 'Helvetica Neue',
    Arial,
    sans-serif;
  letter-spacing: 0;
}
.subhead small {
  font-size: 12px;
  color: var(--quiet);
}
.green svg {
  color: var(--green);
}
.blue svg {
  color: var(--blue);
}
.saved svg {
  color: var(--signal);
}
.issue {
  color: var(--issue);
}
dl {
  margin: 0;
}
dl div {
  display: grid;
  grid-template-columns: 70px 1fr;
  gap: 12px;
  font-size: 13px;
  padding: 11px 0;
  border-bottom: 1px solid var(--line);
}
dt {
  color: var(--quiet);
}
dd {
  margin: 0;
}
.choice {
  justify-content: end;
  margin-top: 18px;
  flex-wrap: wrap;
}
p {
  font-size: 13px;
  color: var(--quiet);
  margin-top: 12px;
}
p.error {
  color: var(--issue);
}
@container detail (max-width:430px) {
  .headline {
    gap: 8px;
    padding-block: 15px;
  }
  .headline small,
  .film-spec {
    font-size: 12px;
  }
  .soft .film-spec {
    display: grid;
  }
  .picture {
    min-height: 191px;
  }
  .pill {
    padding: 0 12px;
  }
}
@media (max-width: 800px) {
  .detail {
    position: static;
    max-width: 540px;
    margin: auto;
  }
  .phone {
    display: flex;
    justify-content: space-between;
    align-items: center;
    margin: -10px 0 7px;
  }
  .phone button {
    min-height: 44px;
    min-width: 44px;
    color: var(--quiet);
  }
  .mail {
    display: none;
  }
  .subhead {
    margin: 11px 0 5px;
  }
}
@media (max-height: 820px) {
  .detail {
    position: static;
  }
}
@media (pointer: coarse) {
  .pill,
  .mail {
    min-height: 44px;
    min-width: 44px;
  }
}
</style>
