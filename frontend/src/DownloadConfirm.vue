<script setup lang="ts">
import FramedStill from './FramedStill.vue'
import FilmListFormats from './FilmListFormats.vue'
import { releaseFormats, editionFormats } from './library'
import LoadingStatus from './LoadingStatus.vue'
import DownloadDiskUsage from './DownloadDiskUsage.vue'
import InlineReveal from './InlineReveal.vue'
import { computed, ref, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import {
  ArrowLeft,
  ArrowDownToLine,
  FileText,
  Download,
  HardDrive,
  ChevronDown,
  ChevronRight,
  CircleCheck,
  CirclePlus,
  CircleAlert,
  FolderOpen,
  Pause,
  Play,
  Check,
  Link2,
  FolderDown,
  RefreshCw,
  Server,
} from '@lucide/vue'
import { request } from './api'
import { firstBackdrop } from './artwork'
import type { Catalog } from './filmDetail'
import { activityLabel } from './activity'
import { formatBytes } from './fileSize'
import { diskUsage } from './queueModel'
import type { Candidate } from './resourceScore'
import type { Shelf } from './resourceData'
import { useConfirmation, type Options } from './downloadConfirmation'
import ResourceModal from './ResourceModal.vue'
const props = defineProps<{
  item: Candidate
  search: string
  shelf: Shelf
  backdrop?: string
  title?: string
  year?: string
  fromComparison: boolean
}>()
defineEmits<{ back: [] }>()
const {
  review,
  task,
  busy,
  error,
  uncertain,
  canDownload,
  profile,
  disk,
  remaining,
  preview,
  submit,
  verify,
  control,
} = useConfirmation(props.search, props.item.id)
const dialogs = {
  setting: '下载器',
  disk: '选择下载盘',
  method: '完成后',
  paths: '路径详情',
  release: '完整发布名',
}
const modal = ref<keyof typeof dialogs>()
const failedArt = ref(new Set<string>())
const savedArt = computed<string>((current) => {
  if (current && !failedArt.value.has(current)) return current
  const url = firstBackdrop(failedArt.value, review.value?.tmdbBackdrop, review.value?.backdrop, props.backdrop)
  // Fanart thumbnails often include a title. Wait for the preview's still before showing one.
  return !review.value && !error.value && url.startsWith('/fanart/image?') ? '' : url
})
const kind = props.item.kind
const category = kind === 'MOV' ? '电影' : kind === 'TV' ? '剧集' : ''
const tmdbid = props.item.row.tmdbid
const identified = (kind === 'MOV' || kind === 'TV') && /^[1-9]\d{0,15}$/.test(tmdbid)
// Save-only and existing tasks may have no TMDB metadata in their preview.
const { data: catalog } = useQuery({
  queryKey: ['film-info', kind + ':' + tmdbid],
  enabled: computed(() => identified && !!review.value && !review.value.tmdbBackdrop && !savedArt.value),
  queryFn: ({ signal }) => request<Catalog>('films/' + kind + '/' + tmdbid + '/info', signal),
  staleTime: 600000,
})
const art = computed(() => {
  if (savedArt.value) return savedArt.value
  return identified && review.value ? firstBackdrop(failedArt.value, catalog.value?.backdrop) : ''
})
const heading = computed(() => review.value?.title || props.item.row.media || props.title || '资源下载')
const methods = { link: '硬链接到片库', save: '仅下载' }
const method = computed(() => task.value?.options.method || review.value?.method)
const linksEpisodes = computed(
  () => method.value === 'link' && (task.value?.options ?? review.value)?.episodePack,
)
const libraryPath = computed(() => review.value?.destination || review.value?.libraryRoot)
const details = computed(() => libraryPath.value || review.value?.download)
const filename = (path: string) => path.split('/').pop()
const compactPath = computed(() => {
  const parts = details.value?.split('/') || []
  return parts.length > 5 ? '…/' + parts.slice(-5).join('/') : details.value
})
const short = computed(() => remaining.value != null && remaining.value < 0)
const diskChoices = computed(() => review.value?.disks?.map(d => ({ ...d, usage: diskUsage(d) })))
const canChangeDisk = computed(() => diskChoices.value?.some(d => d.id !== disk.value?.id))
const fixedUsage = computed(() => canChangeDisk.value ? undefined : diskUsage(disk.value))
const showUsage = ref(false)
watch([() => profile.value?.id, () => disk.value?.id, canChangeDisk], () => { showUsage.value = false })
function openDisk() {
  if (canChangeDisk.value) modal.value = 'disk'
  else if (fixedUsage.value) showUsage.value = !showUsage.value
}
const progress = computed(() => Math.max(0, Math.min(100, task.value?.live?.progress ?? 0)))
const checking = computed(() => uncertain.value || task.value?.state === 'manual')
const title = computed(() => {
  if (checking.value) return '可能已提交，请勿重复添加'
  if (!task.value) return '确认下载'
  return review.value?.task ? '已有下载任务' : '下载任务'
})
const space = (value: number) => formatBytes(value, 'space')
function select(changes: Partial<Options>) {
  modal.value = undefined
  preview(changes)
}
const backLabel = computed(() => (props.fromComparison ? '版本比较' : '资源结果'))
</script>
<template>
  <div class="dc-app">
    <div class="dc-header">
      <button class="dc-back" @click="$emit('back')" :disabled="busy === 'submit'">
        <ArrowLeft />{{ backLabel }}
      </button>
      <span class="dc-muted" v-if="item.row.episode">{{ item.row.episode }}</span>
    </div>
    <div class="dc-main">
      <div class="dc-film">
        <FramedStill
          v-if="art"
          :src="art"
          mode="detail"
          priority="high"
          class="dc-scene"
          @error="failedArt.add($event)"
        />
        <div class="dc-title">
          <div v-if="category || review?.year || year" class="dc-facts">
            <strong v-if="category">{{ category }}</strong>
            <span v-if="review?.year || year">{{ review?.year || year }}</span>
          </div>
          <em v-if="review?.original && review.original !== heading" class="dc-original">{{ review.original }}</em>
          <h2>{{ heading }}</h2>
        </div>
        <div class="dc-film-data">
          <div class="dc-film-line">{{ item.sourceLabel }}</div>
          <div class="dc-spec"><FilmListFormats :formats="releaseFormats(item.specs)" detail /></div>
          <div class="dc-meta">
            <span>{{ item.specs.site }}</span>
            <span>{{ item.specs.seeds }} 做种</span>
          </div>
          <button class="dc-release" aria-label="完整发布名" @click="modal = 'release'">
            <FileText /><span class="dc-word">完整发布名</span>
          </button>
        </div>
      </div>
      <div class="dc-block">
        <div class="dc-topline">
          <h1 aria-live="polite">{{ title }}</h1>
          <span class="dc-size">{{ review?.size ? space(review.size) : item.specs.size }}</span>
        </div>
        <div v-if="!canDownload" class="dc-alert" role="alert">
          <CircleAlert />需要资源搜索和下载管理权限才能添加任务。
        </div>
        <template v-else-if="checking">
          <p v-if="error" role="alert" class="dc-error">{{ error }}</p>
          <div class="dc-foot">
            <button class="dc-primary" :disabled="!!busy" @click="verify()">
              <RefreshCw />{{ busy ? '核对中…' : '核对任务' }}
            </button>
          </div>
        </template>
        <template v-else-if="task">
          <div class="dc-ticks">
            <div
              v-if="task.live"
              class="dc-ring"
              :style="{ '--done': progress + '%' }"
              role="progressbar"
              aria-label="下载进度"
              :aria-valuenow="progress"
            >
              <b>{{ Math.round(progress) }}%</b>
            </div>
            <div>
              <strong role="status">{{ !task.live && task.state === 'submitted' ? '等待下载器更新' : activityLabel(task) }}</strong>
              <small v-if="task.live && review?.size"
                >{{ space((review.size * progress) / 100) }} / {{ space(review.size) }}</small
              >
            </div>
          </div>
          <div class="dc-node">
            <Download />
            <div>
              {{ task.client === 'Qbittorrent' ? 'qBittorrent' : task.client
              }}<small v-if="review?.download">{{ review.download }}</small>
            </div>
          </div>
          <div class="dc-node">
            <FolderOpen />
            <div>
              {{ linksEpisodes ? '逐集硬链接到片库' : methods[task.options.method] }}
              <small v-if="libraryPath">{{ libraryPath }}</small>
            </div>
          </div>
          <p v-if="error" role="alert" class="dc-error">{{ error }}</p>
          <div class="dc-foot">
            <RouterLink to="/activity" class="dc-link">查看动态<ChevronRight /></RouterLink>
            <button v-if="error" :disabled="!!busy" class="dc-primary" @click="verify()">
              <RefreshCw />重试
            </button>
            <button
              v-else-if="['running', 'queued'].includes(task.state)"
              :disabled="!!busy"
              class="dc-primary"
              @click="control('pause')"
            >
              <Pause />暂停下载
            </button>
            <button
              v-else-if="task.state === 'paused'"
              class="dc-primary"
              :disabled="!!busy"
              @click="control('resume')"
            >
              <Play />继续下载
            </button>
            <button
              v-else-if="['submitted', 'missing', 'download_error'].includes(task.state)"
              class="dc-primary"
              :disabled="!!busy"
              @click="verify()"
            >
              <RefreshCw />核对任务
            </button>
          </div>
        </template>
        <template v-else-if="review">
          <div class="dc-lineitem">
            <button
              class="dc-row"
              :disabled="!!busy || review.profiles?.length === 1"
              @click="modal = 'setting'"
            >
              <span class="dc-group">下载器</span>
              <span class="dc-value">{{ profile?.label }}</span>
              <ChevronDown v-if="(review.profiles?.length || 0) > 1" aria-hidden="true" />
            </button>
          </div>
          <div class="dc-lineitem">
            <button class="dc-row inline-toggle" :disabled="!!busy || (!canChangeDisk && !fixedUsage)"
              :aria-expanded="fixedUsage ? showUsage : undefined" :aria-haspopup="canChangeDisk ? 'dialog' : undefined"
              @click="openDisk">
              <span class="dc-group">下载盘</span>
              <span class="dc-value">
                <span class="dc-capacity">
                  {{ disk?.label || '未配置' }}
                  <small v-if="disk?.free != null" :class="{ 'dc-error': short }">当前可用 {{ space(disk.free) }}</small>
                </span>
              </span>
              <ChevronDown v-if="fixedUsage || canChangeDisk" aria-hidden="true" />
            </button>
            <InlineReveal :open="!!fixedUsage && showUsage">
              <div v-if="disk && fixedUsage" class="dc-usage">
                <DownloadDiskUsage :name="disk.label" :usage="fixedUsage" />
              </div>
            </InlineReveal>
          </div>
          <div class="dc-lineitem" v-if="method">
            <button class="dc-row" :disabled="!!busy || !review.canOrganize" @click="modal = 'method'">
              <span class="dc-group">完成后</span>
              <span class="dc-value">{{ linksEpisodes ? '逐集硬链接到片库' : methods[method] }}</span>
              <ChevronDown v-if="review.canOrganize" aria-hidden="true" />
            </button>
          </div>
          <div v-if="busy === 'preview'" class="dc-hint">
            <LoadingStatus label="正在核对空间和路径" />
          </div>
          <div v-else-if="error || review.issue" role="alert" class="dc-alert">
            <CircleAlert />
            <div>
              <strong>{{
                error || (short && remaining != null ? '空间不足，还差 ' + space(remaining) : review.issue)
              }}</strong>
              <template v-if="review.conflict"
                ><code>{{ filename(review.conflict) }}</code>
                <div>
                  <button v-if="!review.rename" @click="select({ rename: true })">
                    另存为{{ review.suffix }}版本</button
                  ><button v-else @click="select({ method: 'save' })">改为仅下载</button>
                </div>
              </template>
              <button v-else-if="short && canChangeDisk" @click="modal = 'disk'">换一个下载盘</button>
              <button v-else-if="review.linkUnavailable" @click="select({ method: 'save' })">
                改为仅下载
              </button>
              <button v-else @click="preview()">刷新确认</button>
            </div>
          </div>
          <div v-else class="dc-preview" aria-live="polite">
            <div class="dc-inside">
              <h3>{{ method === 'link' ? '入库预览' : '下载位置' }}</h3>
              <button v-if="details" class="dc-link" @click="modal = 'paths'">
                路径详情<ChevronRight />
              </button>
            </div>
            <div v-if="linksEpisodes" class="dc-hint">
              <CircleCheck />
              <span>按文件名识别单集，保留做种文件，不覆盖已有文件。</span>
            </div>
            <div v-else-if="method === 'link'" class="dc-pair">
              <div class="dc-ver">
                <div class="dc-status"><CircleCheck />保留</div>
                <b>{{ shelf.specs?.source || shelf.status || '已有版本' }}</b>
                <FilmListFormats v-if="shelf.version" :formats="editionFormats(shelf.version)" />
                <small>{{ shelf.specs?.size || '不覆盖已有文件' }}</small>
                <small v-if="shelf.inferred">推断项 · {{ shelf.inferred }}</small>
                <small v-if="shelf.versions.length > 1">共 {{ shelf.versions.length }} 个版本</small>
              </div>
              <div class="dc-ver adding">
                <div class="dc-status"><CirclePlus />新增</div>
                <b>{{ item.specs.source }}</b>
                <FilmListFormats :formats="releaseFormats(item.specs)" />
                <small class="dc-amount">{{ item.specs.size }}</small>
              </div>
            </div>
            <div v-else class="dc-hint"><CircleCheck />仅保留下载文件，不改动片库</div>
            <div class="dc-folder" v-if="details">
              <FolderOpen /><span
                ><span class="dc-wide">{{ compactPath }}</span
                ><span class="dc-narrow">{{ filename(details) }}</span>
                <small v-if="linksEpisodes">片库目录 · 下载后按实际集号命名</small>
                <small v-else-if="review.destination">扩展名沿用实际文件</small></span
              >
            </div>
            <p class="dc-caption" v-if="review.paused">当前设置会暂停添加的任务。</p>
          </div>
          <div class="dc-foot">
            <LoadingStatus
              v-if="busy && busy !== 'preview'"
              :label="busy === 'submit' ? '正在复核并提交' : '正在更新任务'"
            />
            <button v-else-if="!busy && (review.issue || error)" class="dc-link" @click="$emit('back')">
              <ArrowLeft />更换版本
            </button>
            <div v-else-if="!busy && remaining != null">
              <small>下载后预计可用</small><strong>{{ space(remaining) }}</strong>
            </div>
            <button class="dc-primary" :disabled="!!busy || !review.ticket || !!error" @click="submit">
              <ArrowDownToLine />添加下载
            </button>
          </div>
        </template>
        <div v-else-if="error" role="alert" class="dc-alert">
          <CircleAlert />
          <div>
            <strong>{{ error }}</strong><button @click="preview()">重新核对</button>
          </div>
        </div>
        <div v-else class="dc-hint"><LoadingStatus label="正在核对下载设置" /></div>
      </div>
    </div>
    <ResourceModal v-if="modal" :title="dialogs[modal]" @close="modal = undefined">
      <template v-if="modal === 'release'"
        ><div class="dc-textfile">{{ item.row.torrent_name }}</div>
        <p class="dc-caption">
          {{ item.specs.site }} · {{ item.specs.size }} · {{ item.specs.seeds }} 做种 · 推荐分
          {{ item.grade }}
        </p>
      </template>
      <template v-else-if="modal === 'paths'">
        <div class="dc-pathbox">
          <b><FolderDown />下载目录</b><code>{{ review?.download }}</code>
        </div>
        <div class="dc-pathbox" v-for="(v, n) in linksEpisodes ? [] : shelf.versions" :key="n">
          <b><CircleCheck />保留的库内文件</b
          ><code>{{ [v.folder, v.file].filter(Boolean).join('/') || '文件名未知' }}</code>
        </div>
        <div v-if="linksEpisodes" class="dc-pathbox">
          <b><CirclePlus />片库目录</b><code>{{ review?.libraryRoot }}</code>
          <p class="dc-caption">下载完成后按实际集号和片库命名规则生成文件名。</p>
        </div>
        <div v-else-if="review?.destination" class="dc-pathbox">
          <b><CirclePlus />硬链接目标</b><code>{{ review.destination }}</code>
          <p class="dc-caption">沿用正片扩展名。无法确认唯一正片时保留下载文件，转入动态待处理。</p>
        </div>
      </template>
      <template v-else-if="modal === 'setting'">
        <button
          class="dc-choice"
          v-for="v in review?.profiles"
          :key="v.id"
          :aria-pressed="v.id === profile?.id"
          @click="select({ setting: v.id })"
        >
          <Server /><span>{{ v.label }}</span
          ><Check v-if="v.id === profile?.id" />
        </button>
      </template>
      <template v-else-if="modal === 'disk'">
        <button
          class="dc-choice"
          v-for="d in diskChoices"
          :key="d.id"
          :aria-pressed="d.id === disk?.id"
          @click="select({ disk: d.id })"
        >
          <HardDrive /><span
            ><b>{{ d.label }}</b>
            <small v-if="d.free != null && review">
              可用 {{ space(d.free) }} ·
              <span :class="{ 'dc-error': d.free < review.size }">
                {{ d.free >= review.size ? '下载后剩余' : '还差' }} {{ space(d.free - review.size) }}
              </span>
            </small>
            <small v-else>可用空间未知</small>
            <DownloadDiskUsage v-if="d.usage" :name="d.label" :usage="d.usage" />
          </span>
          <Check v-if="d.id === disk?.id" />
        </button>
      </template>
      <template v-else>
        <button
          v-for="(name, key) in methods"
          :key="key"
          class="dc-choice"
          :aria-pressed="key === method"
          @click="select({ method: key })"
        >
          <Link2 v-if="key === 'link'" /><FolderDown v-else /><span
            ><b>{{ name }}</b
            ><small>{{
              key === 'link' ? '保留做种文件，在同一文件系统内入库' : '文件留在下载目录，不写入片库'
            }}</small></span
          ><Check v-if="key === method" />
        </button>
      </template>
    </ResourceModal>
  </div>
</template>
<style scoped src="./downloadConfirm.css"></style>
