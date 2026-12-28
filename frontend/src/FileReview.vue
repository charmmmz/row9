<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import BackdropImage from './BackdropImage.vue'
import { computed, ref, onUnmounted, nextTick, watch } from 'vue'
import {
  ArrowRight,
  Check,
  ChevronLeft,
  ChevronRight,
  ChevronDown,
  Clock3,
  Download,
  Files,
  FileVideo,
  FileQuestion,
  LibraryBig,
  Mail,
  MailOpen,
  Search,
  SlidersHorizontal,
  RefreshCw,
} from '@lucide/vue'
import { session, allowed, imageUrl, request, type Film } from './api'
import { volume, type Activity, type ReviewOutcome } from './activity'
import ActivityTimeline from './ActivityTimeline.vue'
import { listFormats, type Specs } from './library'
import FilmListFormats from './FilmListFormats.vue'
import Poster from './Poster.vue'

type FileInfo = { name: string; folder: string; bytes: number; spec: Specs }
type Inspection = { source: FileInfo; query: string }
type Plan = {
  source: FileInfo
  movie: Film
  target: { name: string; folder: string }
  old: FileInfo | null
  method: 'link' | 'copy'
  subtitles: string[]
  ticket: string
}
type Page = 'pick' | 'compare' | 'plan' | 'skip' | 'history'
const props = defineProps<{ item: Activity; marking: boolean; label: string; autoSearch: boolean;context?:Record<string,string|undefined> }>()
const emit = defineEmits<{
  mark: [operation: string]
  back: []
  later: []
  finished: [result: ReviewOutcome]
  reload: []
}>()
const screen = ref<Page>('pick')
const plan = ref<Plan>()
const file = ref<FileInfo>()
const query = ref('')
const results = ref<Film[]>([])
const error = ref('')
const busy = ref<'inspect' | 'lookup' | 'preview' | 'commit' | ''>('')
const uncertain = ref(false)
const suggested = ref(false)
const method = ref<Plan['method']>('link')
const subtitles = ref(true)
const heading = ref<HTMLElement>()
const failed = ref(false)
const background = computed(() => imageUrl(plan.value?.movie.backdrop))
const conflict = computed(() => props.item.review === 'conflict')
const showArt = computed(() => !!plan.value && !['history', 'pick'].includes(screen.value))
const searchAllowed = allowed('资源搜索')
const canOpenFiles = session.admin && allowed('媒体整理')
const numeric = computed(() => /^[1-9]\d{0,9}$/.test(query.value.trim()))
const markLabel = computed(() => (props.item.unread ? '标为已读' : '标为未读'))
const instruction = computed(() => {
  if (!plan.value) return ''
  const text = method.value === plan.value.method ? '沿用目录规则 · ' : '仅本次 · '
  return (
    text +
    (method.value === 'copy' ? '复制' : '硬链接') +
    (plan.value.subtitles.length ? (subtitles.value ? ' · 含字幕' : ' · 仅视频') : '')
  )
})
let timer: number
let controller: AbortController | undefined
function stop() {
  clearTimeout(timer)
  controller?.abort()
}
onUnmounted(stop)
watch(screen, () => nextTick(() => heading.value?.focus({ preventScroll: true })))
watch(
  () => props.autoSearch,
  (active) => {
    if (active && !suggested.value && file.value && screen.value === 'pick' && !conflict.value) schedule()
  },
)
function call<T>(action: string, data: Record<string, unknown> = {}, signal?: AbortSignal) {
  return request<T>('activity/review/' + action, signal, {
    id: props.item.id,
    revision: props.item.revision,
    ...data,
  })
}
function present(value: Plan) {
  plan.value = value
  file.value = value.source
  method.value = value.method
  subtitles.value = !!value.subtitles.length
  failed.value = false
  screen.value = value.old ? 'compare' : 'plan'
}
async function inspect() {
  stop()
  uncertain.value = false
  error.value = ''
  if (!conflict.value && !searchAllowed) {
    error.value = '确认片名需要资源搜索权限'
    return
  }
  controller = new AbortController()
  const { signal } = controller
  busy.value = 'inspect'
  try {
    const value = await call<Inspection | Plan>('inspect', {}, signal)
    if (signal.aborted) return
    busy.value = ''
    if ('movie' in value) present(value)
    else {
      file.value = value.source
      query.value = value.query
      if (numeric.value && value.query === props.item.tmdbid) {
        suggested.value = true
        results.value = [{ ...props.item, key: 'MOV:' + value.query }]
      } else if (props.autoSearch) schedule()
    }
  } catch (e) {
    if (!signal.aborted) {
      error.value = (e as Error).message
      busy.value = ''
    }
  }
}
function schedule() {
  stop()
  suggested.value = true
  error.value = ''
  results.value = []
  busy.value = ''
  const term = query.value.trim()
  if (term.length < 2 || numeric.value) return
  busy.value = 'lookup'
  timer = window.setTimeout(lookup, 240)
}
async function lookup() {
  stop()
  suggested.value = true
  if (numeric.value) return preview(query.value.trim())
  if (query.value.trim().length < 2) return
  error.value = ''
  busy.value = 'lookup'
  controller = new AbortController()
  const { signal } = controller
  try {
    const params = new URLSearchParams({ source: 'tmdb', q: query.value.trim() })
    const data = await request<{ result: (Film & { in_library?: boolean })[] }>(
      'suggestions?' + params,
      signal,
    )
    if (!signal.aborted)
      results.value = data.result
        .filter((r) => r.type === 'MOV' && /^[1-9]\d{0,9}$/.test(String(r.tmdbid)))
        .map((r) => ({ ...r, local: r.in_library }))
  } catch (e) {
    if (!signal.aborted) error.value = (e as Error).message
  } finally {
    if (!signal.aborted) busy.value = ''
  }
}
async function preview(id: string) {
  stop()
  error.value = ''
  busy.value = 'preview'
  controller = new AbortController()
  const { signal } = controller
  try {
    const result = await call<Plan>('preview', { tmdbid: id }, signal)
    if (!signal.aborted) present(result)
  } catch (e) {
    if (!signal.aborted) error.value = (e as Error).message
  } finally {
    if (!signal.aborted) busy.value = ''
  }
}
function back() {
  if (busy.value === 'commit') return
  error.value = ''
  if (screen.value === 'history') {
    screen.value = conflict.value ? 'compare' : 'pick'
    if (!conflict.value && !results.value.length) schedule()
  } else if ((screen.value === 'plan' || screen.value === 'skip') && plan.value?.old) screen.value = 'compare'
  else if (screen.value === 'pick' || conflict.value) emit('back')
  else screen.value = 'pick'
}
function history() {
  stop()
  busy.value = ''
  error.value = ''
  screen.value = 'history'
}
async function commit() {
  const p = plan.value
  if (!p || busy.value || uncertain.value) return
  const decision = screen.value === 'skip' ? 'skip' : p.old ? 'both' : 'import'
  busy.value = 'commit'
  error.value = ''
  try {
    const outcome = await call<{ state: ReviewOutcome['state'] }>('commit', {
      ticket: p.ticket,
      decision,
      method: method.value,
      subtitles: subtitles.value,
    })
    emit('finished', {
      id: props.item.id,
      title: p.movie.title,
      image: p.movie.image,
      state: outcome.state,
      both: decision === 'both',
    })
  } catch (e) {
    error.value = (e as Error).message
    uncertain.value = true
    busy.value = ''
  }
}
inspect()
</script>

<template>
  <aside class="detail review-pane" aria-label="整理入库" :aria-busy="!!busy" @keydown.esc.stop="back">
    <div class="review-top">
      <button class="mobile-back" :disabled="busy === 'commit'" @click="back">
        <ChevronLeft />{{ screen === 'pick' || (conflict && screen === 'compare') ? label : '返回' }}
      </button>
      <span class="reason"
        ><component :is="conflict ? Files : FileQuestion" />{{ conflict ? '入库重名' : '待确认片名' }}</span
      >
      <button
        class="mail"
        :aria-label="markLabel"
        :title="markLabel"
        :disabled="marking || busy === 'commit'"
        @click="emit('mark', item.unread ? 'read' : 'unread')"
      >
        <MailOpen v-if="item.unread" /><Mail v-else />
      </button>
    </div>
    <div v-if="showArt && plan" class="review-art" :class="{ soft: !background || failed }">
      <BackdropImage v-if="background && !failed" :key="background" :src="background" class="wall" @error="failed = true" />
      <template v-else
        ><Poster :src="plan.movie.image" class="wall" /><Poster :src="plan.movie.image" class="print"
      /></template>
      <div>
        <em v-if="plan.movie.original_title !== plan.movie.title">{{ plan.movie.original_title }}</em>
        <h2>{{ plan.movie.title }}</h2>
        <span>{{ [plan.movie.year, '电影'].filter(Boolean).join(' · ') }}</span>
      </div>
    </div>
    <div ref="heading" class="review-heading" tabindex="-1">
      <h2 v-if="screen === 'history'">任务记录</h2>
      <h2 v-else-if="screen === 'compare'">片库已有同名文件</h2>
      <h2 v-else-if="screen === 'skip'">跳过这次入库？</h2>
      <h2 v-else-if="screen === 'plan'">{{ plan?.old ? '保留两个版本' : '确认入库' }}</h2>
      <h2 v-else-if="!conflict">这是哪部电影？</h2>
      <button v-if="screen === 'plan'" class="subtle" :disabled="!!busy" @click="back">
        {{ plan?.old ? '返回对比' : '重新选片' }}
      </button>
      <button v-else-if="screen === 'compare' && !conflict" class="subtle" @click="back">重新选片</button>
    </div>
    <p
      v-if="item.events[1]?.kind === 'copying' && ['pick', 'compare'].includes(screen)"
      class="problem"
      role="alert"
    >
      {{ item.events[0].detail }}
    </p>
    <p v-else-if="screen === 'pick' && !conflict && file" class="note">
      {{ numeric && query === item.tmdbid ? '请核对下载时关联的电影，也可以重新搜索。' : '请选择文件对应的电影。' }}
    </p>
    <p v-if="screen === 'skip'" class="note">保留库内文件，新文件留在下载目录。这条任务将移出待处理。</p>
    <div v-if="file && ['pick', 'skip', 'history'].includes(screen)" class="source">
      <FileVideo />
      <div>
        <strong>{{ file.name }}</strong
        ><small>{{ file.folder }}</small>
        <div class="marks">
          <span>{{ volume(file.bytes) }}</span>
          <FilmListFormats :formats="listFormats(file.spec)" />
        </div>
      </div>
    </div>
    <template v-if="screen === 'pick' && file && !conflict">
      <form class="lookup" role="search" @submit.prevent="lookup">
        <Search /><input
          type="search"
          aria-label="查找电影"
          v-model="query"
          maxlength="100"
          placeholder="片名、年份或 TMDB 编号"
          @input="schedule"
        />
        <button :disabled="(query.trim().length < 2 && !numeric) || busy === 'preview'" aria-label="搜索电影">
          {{ numeric ? '按编号查找' : 'TMDB' }}<ArrowRight />
        </button>
      </form>
      <button
        v-for="f in results"
        :key="String(f.tmdbid)"
        class="candidate"
        :disabled="!!busy"
        @click="preview(String(f.tmdbid))"
      >
        <Poster :src="f.image" />
        <span
          ><strong>{{ f.title }}</strong> <small>{{ f.year }}</small
          ><small v-if="f.original_title !== f.title">{{ f.original_title }}</small>
          <small>TMDB {{ f.tmdbid }}{{ f.local ? '　·　已入库' : '' }}</small></span
        ><ChevronRight />
      </button>
      <p v-if="!busy && !results.length && !error" class="note">
        {{
          numeric
            ? '按回车核对 TMDB 编号'
            : query.trim().length < 2
              ? '输入片名或 TMDB 编号'
              : suggested
                ? '没有匹配的电影，试试原片名或 TMDB 编号。'
                : '按回车查找电影'
        }}
      </p>
    </template>
    <template v-if="screen === 'compare' && plan?.old">
      <small>{{ plan.old.name }}</small>
      <div class="versions">
        <div v-for="(v, i) in [plan.old, plan.source]" :key="i" class="edition">
          <strong><component :is="i ? Download : LibraryBig" />{{ i ? '新下载' : '库内版本' }}</strong>
          <div class="marks">
            <span v-if="!v.spec.resolution">分辨率未知</span>
            <FilmListFormats :formats="listFormats(v.spec)" />
          </div>
          <small>{{ volume(v.bytes) }}</small>
        </div>
      </div>
      <dl>
        <div>
          <dt>新文件名</dt>
          <dd>{{ plan.target.name }}<small>原有影片和字幕均保留</small></dd>
        </div>
      </dl>
    </template>
    <template v-if="screen === 'plan' && plan">
      <dl>
        <div>
          <dt>来源</dt>
          <dd>
            {{ plan.source.name }}<small>{{ plan.source.folder }}/</small>
          </dd>
        </div>
        <div>
          <dt>目标</dt>
          <dd>
            <strong>{{ plan.target.name }}</strong
            ><small>{{ plan.target.folder }}/</small>
          </dd>
        </div>
        <div v-if="plan.subtitles.length && subtitles">
          <dt>字幕</dt>
          <dd>
            <div v-for="name in plan.subtitles" :key="name">{{ name }}</div>
          </dd>
        </div>
      </dl>
      <details>
        <summary><SlidersHorizontal />{{ instruction }}<ChevronDown /></summary>
        <fieldset :disabled="!!busy">
          <label><input type="radio" v-model="method" value="link" name="review-mode" />硬链接</label>
          <label><input type="radio" v-model="method" value="copy" name="review-mode" />复制</label>
          <label v-if="plan.subtitles.length" class="include"
            ><input type="checkbox" v-model="subtitles" />一并整理
            {{ plan.subtitles.length }} 个外挂字幕</label
          >
          <small>仅对本次生效，不修改目录规则。</small>
        </fieldset>
      </details>
      <p class="note">
        {{ method === 'copy' ? '将额外占用约 ' + volume(plan.source.bytes) + '。' : '' }}保留下载文件{{
          plan.old ? '，库内文件不变' : ''
        }}。
      </p>
    </template>
    <ActivityTimeline v-if="screen==='history'" :events="item.events"/>
    <p v-if="busy" class="note">
      <LoadingStatus :label="{
        inspect: '正在核对文件',
        lookup: '正在查找电影',
        preview: '正在核对入库路径',
        commit: '正在提交整理任务',
      }[busy]" />
    </p>
    <RouterLink
      v-if="canOpenFiles && !conflict && !busy && !uncertain && screen !== 'history'"
      class="subtle"
      :to="{ path: '/files', query: { ...context, from: 'task', ids: item.id, revision: item.revision } }"
      >在文件与整理中打开<ArrowRight />
    </RouterLink>
    <div v-if="error" class="problem" role="alert">
      {{ error }}
      <button v-if="uncertain" class="subtle" @click="emit('reload')"><RefreshCw />重新核对任务</button>
      <button v-else-if="conflict || searchAllowed" class="subtle" @click="inspect">重新核对</button>
      <RouterLink
        v-if="conflict && !uncertain && allowed('我的媒体库') && item.tmdbid && /^[1-9]\d{0,15}$/.test(item.tmdbid)"
        class="subtle"
        :to="{ path: '/library', query: { item: 'MOV:' + item.tmdbid } }"
        >核对库内版本<ArrowRight />
      </RouterLink>
      <small v-if="!canOpenFiles && !uncertain">如需检查目录或跨盘复制，请联系管理员。</small>
    </div>
    <footer v-if="!uncertain">
      <template v-if="screen === 'skip'">
        <button :disabled="!!busy" class="soft-btn" @click="back">取消</button>
        <button :disabled="!!busy" class="go" @click="commit">确认跳过<Check /></button>
      </template>
      <template v-else>
        <button :disabled="busy === 'commit'" class="subtle later" @click="emit('later')">
          <Clock3 />稍后处理
        </button>
        <button v-if="screen === 'history'" class="go" @click="back">返回处理<ArrowRight /></button>
        <button v-if="screen === 'pick'" class="subtle" :disabled="busy === 'inspect'" @click="history">
          任务记录<ChevronRight />
        </button>
        <template v-if="screen === 'compare'">
          <button class="soft-btn" @click="screen = 'skip'">跳过入库</button>
          <button class="go" @click="screen = 'plan'">保留两版<ArrowRight /></button>
        </template>
        <button v-if="screen === 'plan'" class="go" :disabled="!!busy" @click="commit">
          确认入库<Check />
        </button>
      </template>
    </footer>
    <button v-if="screen === 'compare' && conflict" class="subtle" @click="history">
      任务记录<ChevronRight />
    </button>
  </aside>
</template>
<style scoped src="./fileReview.css"></style>
