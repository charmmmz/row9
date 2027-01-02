<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref, watch } from 'vue'
import { ArrowRight, Check, ChevronDown, FileUp, HardDrive, Magnet } from '@lucide/vue'
import { act, payload, bytes, digits, useQueue, type Choice, type DownloadDisk, type Job, type JobFile } from './queue'
import ResourceModal from './ResourceModal.vue'
import StorageBar from './StorageBar.vue'

const props = defineProps<{ remove?: Job }>()
const emit = defineEmits<{ close: []; added: [id: string, client: string]; removed: [] }>()
const {
  query: { error: offline },
} = useQueue()
const step = ref<'add' | 'check' | 'remove' | 'confirm'>(props.remove ? 'remove' : 'add')
const title = computed(
  () =>
    ({
      add: '添加任务',
      check: '确认添加',
      remove: '移除下载任务？',
      confirm: erase.value ? '删除下载文件？' : '仅移除任务？',
    })[step.value],
)
const sending = ref(false),
  message = ref(''),
  erase = ref(false),
  paused = ref(false),
  mode = ref(0)
const magnet = ref(''),
  file = ref<File>(),
  category = ref('MOV'),
  setting = ref(''),
  disk = ref('')
const choices = ref<{ profiles: Choice[]; disks: DownloadDisk[]; setting: string }>()
const fixedProfile = computed(() => {
  const data = choices.value
  if (data?.profiles.length === 1 && data.profiles[0].id === (setting.value || data.setting))
    return data.profiles[0]
})
const multipleDisks = computed(() => (choices.value?.disks.length ?? 0) > 1)
const spaceLabel = (d: DownloadDisk) => d.free == null ? '不可用' : '可用 ' + bytes(d.free)
const review = ref<{
  ticket: string
  title?: string
  size?: number
  client?: string
  disk?: string
  items?: JobFile[]
}>()
const checking = ref(false)
const source = ref<Record<string, unknown>>({})
watch(
  [category, setting],
  async ([category, setting], _, cleanup) => {
    if (props.remove) return
    const controller = new AbortController()
    cleanup(() => controller.abort())
    checking.value = true
    disk.value = ''
    message.value = ''
    try {
      const data = await act<NonNullable<typeof choices.value>>(
        'choices',
        { category, setting: setting || undefined },
        controller.signal,
      )
      if (controller.signal.aborted) return
      choices.value = data
      disk.value = data.disks.find((d) => d.free != null)?.id || ''
      if (!disk.value) message.value = '没有可用的下载盘，请检查下载器配置和目录映射'
    } catch (e) {
      if (!controller.signal.aborted) {
        message.value = (e as Error).message
        if (choices.value) choices.value.disks = []
      }
    } finally {
      if (!controller.signal.aborted) checking.value = false
    }
  },
  { immediate: true },
)
function encoded(f: File) {
  return new Promise<string>((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(String(reader.result).split(',')[1])
    reader.onerror = () => reject(new Error('文件读取失败'))
    reader.readAsDataURL(f)
  })
}
async function next() {
  if (sending.value || offline.value) return
  sending.value = true
  message.value = ''
  try {
    if (step.value === 'remove') {
      source.value = { ...payload(props.remove!), erase: erase.value }
      review.value = await act('review-remove', source.value)
      step.value = 'confirm'
    } else if (step.value === 'add') {
      if (
        mode.value &&
        (!file.value || !file.value.name.toLowerCase().endsWith('.torrent') || file.value.size > 3145728)
      )
        throw new Error('请选择不超过 3 MB 的 .torrent 文件')
      if (!mode.value && !magnet.value.trim()) throw new Error('请输入磁力链接')
      source.value = {
        setting: setting.value || choices.value?.setting,
        disk: disk.value,
        category: category.value,
        paused: paused.value,
        ...(mode.value ? { torrent: await encoded(file.value!) } : { magnet: magnet.value.trim() }),
      }
      review.value = await act('review-add', source.value)
      step.value = 'check'
    } else {
      const added = await act<{ id: string; client: string }>(props.remove ? 'remove' : 'add', {
        ...source.value,
        ticket: review.value!.ticket,
      })
      if (props.remove) emit('removed')
      else emit('added', added.id, added.client)
    }
  } catch (e) {
    message.value = (e as Error).message
  } finally {
    sending.value = false
  }
}
function back() {
  if (sending.value) return
  message.value = ''
  if (step.value === 'check') step.value = 'add'
  else if (step.value === 'confirm') step.value = 'remove'
  else emit('close')
}
</script>
<template>
  <ResourceModal :title="title" @close="!sending && emit('close')">
    <form class="dq-form" @submit.prevent="next">
      <fieldset :disabled="sending">
        <template v-if="step === 'add'">
          <div class="tabs">
            <button type="button" :aria-pressed="!mode" @click="mode = 0"><Magnet />磁力链接</button
            ><button type="button" :aria-pressed="!!mode" @click="mode = 1"><FileUp />种子文件</button>
          </div>
          <label v-if="mode"
            >{{ file?.name || '选择 v1 种子文件（最大 3 MB）'
            }}<input
              type="file"
              accept=".torrent"
              @change="file = ($event.target as HTMLInputElement).files?.[0]"
          /></label>
          <textarea
            v-else
            aria-label="磁力链接"
            v-model="magnet"
            spellcheck="false"
            maxlength="8192"
            rows="3"
            placeholder="magnet:?xt=urn:btih:…"
          />
          <div class="dq-options">
            <div v-if="fixedProfile" class="dq-profile">
              下载器
              <span>{{ fixedProfile.label }}</span>
            </div>
            <label v-else>
              下载器
              <span class="dq-select">
                <select
                  :value="setting || choices?.setting"
                  @change="setting = ($event.target as HTMLSelectElement).value"
                >
                  <option v-for="c of choices?.profiles" :key="c.id" :value="c.id">{{ c.label }}</option>
                </select>
                <ChevronDown aria-hidden="true" />
              </span>
            </label>
            <label>
              分类
              <span class="dq-select">
                <select v-model="category">
                  <option value="MOV">电影</option>
                  <option value="TV">剧集</option>
                </select>
                <ChevronDown aria-hidden="true" />
              </span>
            </label>
          </div>
          <div class="dq-storage" :role="multipleDisks ? 'radiogroup' : 'group'" aria-label="保存位置" :aria-busy="checking">
            保存位置
            <LoadingStatus v-if="checking" label="正在读取保存位置" />
            <div v-else-if="choices?.disks.length" :class="{ 'dq-disks': multipleDisks }">
              <div v-for="d in choices.disks" :key="d.id" class="dq-disk"
                :title="d.total && d.used != null ? '已用 ' + bytes(d.used) + ' / 共 ' + bytes(d.total) : undefined">
                <input
                  v-if="multipleDisks"
                  type="radio"
                  name="disk"
                  v-model="disk"
                  :value="d.id"
                  :disabled="d.free == null"
                  :aria-label="d.label + '，' + spaceLabel(d)"
                />
                <HardDrive aria-hidden="true" />
                <span class="dq-disk-name">{{ d.label }}</span>
                <span class="dq-free">{{ spaceLabel(d) }}</span>
                <Check v-if="multipleDisks && disk === d.id" aria-hidden="true" />
                <span v-if="d.free != null && d.total && d.total > 0 && d.used != null" class="dq-usage">
                  <StorageBar :used="d.used" :total="d.total" :aria-label="d.label + ' 已用空间'" />
                  <span>已用 {{ digits((100 * d.used) / d.total) }}%</span>
                </span>
              </div>
            </div>
          </div>
          <label class="dq-line">添加后暂停<input type="checkbox" v-model="paused" /></label>
        </template>
        <template v-else-if="step === 'check'">
          <strong>{{ review?.title }}</strong>
          <p>
            {{ review?.client }} · {{ review?.disk }} ·
            {{ review?.size ? bytes(review.size) : '获取元数据后才能确认大小' }}
          </p>
          <p>{{ paused ? '添加后暂停' : '按队列下载' }} · 不自动入库</p>
        </template>
        <template v-else>
          <strong>{{ remove?.name }}</strong>
          <p>此操作会停止{{ remove?.complete ? '做种' : '下载' }}，并从共享下载器移除任务。</p>
          <label
            v-if="
              step === 'remove' &&
              remove?.activity &&
              !remove.issue &&
              remove.delivery === 'save' &&
              remove.stage &&
              ['submitted', 'running', 'queued', 'paused', 'complete'].includes(remove.stage)
            "
            class="dq-line"
            >同时删除下载文件<input type="checkbox" v-model="erase"
          /></label>
          <p v-if="!erase">下载文件和片库版本均保留。</p>
          <template v-else-if="step === 'confirm'">
            <p>
              将永久删除独立下载目录中的以下文件。已建立的片库硬链接仍可使用，释放的空间可能小于任务大小。
            </p>
            <div v-for="r in review?.items" :key="r.name">{{ r.name }} · {{ bytes(r.size) }}</div>
          </template>
        </template>
        <p v-if="offline || message" class="error" role="alert">
          {{ offline ? '下载器已断线，请重新连接' : message }}
        </p>
        <div class="dq-line">
          <button type="button" class="link" @click="back">
            {{ review && ['confirm', 'check'].includes(step) ? '返回修改' : '取消' }}
          </button>
          <button
            class="primary"
            :class="{ danger: step === 'confirm' }"
            :disabled="!!offline || checking || (step === 'add' && !disk)"
          >
            {{
              sending
                ? '提交中…'
                : step === 'confirm'
                  ? erase
                    ? '移除并删除文件'
                    : '仅移除任务'
                  : step === 'check'
                    ? '加入队列'
                    : step === 'remove'
                      ? '核对范围'
                      : '核对任务'
            }}<ArrowRight />
          </button>
        </div>
      </fieldset>
    </form>
  </ResourceModal>
</template>
