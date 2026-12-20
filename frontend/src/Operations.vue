<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref, watch } from 'vue'
import {
  ChevronDown,
  ChevronRight,
  Clock3,
  Download,
  FileArchive,
  Pause,
  Play,
  Plus,
  RefreshCw,
  Search,
} from '@lucide/vue'
import { allowed, session } from './api'
import { bytes } from './queue'
import { tabs, type Entry, type Tab, useManagement } from './management'
import ManagementConfirm from './ManagementConfirm.vue'
import ResourceModal from './ResourceModal.vue'
import StorageBar from './StorageBar.vue'
import Notice from './Notice.vue'
import SettingRow from './SettingRow.vue'
import { useSettingsRows } from './settingsRows'

const { mobile, expanded } = useSettingsRows()

const { tab } = defineProps<{ tab: Tab }>()
const pause = ref(false),
  term = ref(''),
  level = ref(''),
  system = ref(false),
  hours = ref(0)
const { data, isPending, error, refetch, isFetching, rows, pending, result, failure, confirm, run } =
  useManagement(tab, ref(''), pause)
const archive = ref<Entry>()
const sys = useManagement('system', ref(''), ref(false), system)
const service = sys.data
async function uploadBackup(e: Event) {
  const input = e.target as HTMLInputElement
  const file = input.files?.[0]
  if (!file || pending.value) return
  input.value = ''
  pending.value = true
  failure.value = ''
  result.value = undefined
  try {
    if (file.size > 128 * 1024 ** 2) throw new Error('请选择不超过 128 MB 的 ZIP 备份')
    const res = await fetch('/api/web/backup-upload', {
      method: 'POST',
      credentials: 'same-origin',
      headers: { 'Content-Type': 'application/zip', 'X-UI-CSRF': session.csrf },
      body: file,
    })
    const body = await res.json()
    if (!res.ok) throw new Error(body.msg || '上传失败')
    result.value = body
    archive.value = { name: body.id, id: body.id, detail: '上传备份', value: '', size: file.size }
    await refetch()
  } catch (e) {
    failure.value = (e as Error).message
  } finally {
    pending.value = false
  }
}
function prepare() {
  confirm.value = {
    action: 'prepare',
    title: '创建回退备份',
    description: '再次校验所选备份，并为当前配置和用户数据库创建一份回退备份。此步骤不会覆盖文件或重启服务。',
    body: { id: archive.value?.id, checksum: result.value?.checksum },
  }
  archive.value = undefined
}
const metrics = { Movie: '电影', Series: '剧集', User: '用户' }
const levels = { '': '全部', WARN: '警告', ERROR: '错误' }
const disks = computed(() => data.value?.disks || [])
const usage = computed(() =>
  disks.value.reduce((m, d) => ({ total: m.total + d.total, used: m.used + d.used, free: m.free + d.free }), {
    total: 0,
    used: 0,
    free: 0,
  }),
)
const visible = computed(() =>
  rows.value.filter(
    (r) =>
      (!level.value || r.level === level.value) &&
      [r.name, r.detail, r.value].join(' ').toLowerCase().includes(term.value.trim().toLowerCase()),
  ),
)
const readKey = 'row9:messages:' + session.scope
const read = ref('')
try {
  read.value = localStorage.getItem(readKey) || ''
} catch {}
function markAll() {
  read.value = rows.value[0]?.value || ''
  try {
    localStorage.setItem(readKey, read.value)
  } catch {
    failure.value = '无法保存此浏览器的阅读状态。'
  }
}
watch(
  () => data.value?.interval,
  (value) => {
    hours.value = Number(value || 0)
  },
  { immediate: true },
)
async function preview(row: Entry) {
  const response = await run({ title: '', description: '', action: 'verify', body: { id: row.id } })
  if (response?.files) archive.value = row
}
function download() {
  confirm.value = {
    title: '下载备份',
    description: '压缩包含账号、密钥和个人数据。请保存在受保护的位置。',
    action: 'download',
    body: { id: archive.value?.id },
  }
  archive.value = undefined
}
</script>
<template>
  <div class="mg-top">
    <h1>运行与维护</h1>
    <button class="alternate" @click="system = true">系统操作<ChevronDown /></button>
  </div>
  <div class="r9-section-tabs ops-tabs" role="group" aria-label="维护分组">
    <button
      v-for="(label, id) in tabs"
      :key="id"
      :aria-pressed="tab === id"
      @click="$router.push({ path: '/operations', query: { tab: id } })"
    >
      {{ label }}
    </button>
    <div class="r9-tab-tools">
      <button aria-label="刷新" :disabled="isFetching || pending" @click="refetch()">
        <RefreshCw />
      </button>
    </div>
  </div>
  <div v-if="pending" class="mg-alert"><LoadingStatus label="正在执行操作" /></div>
  <div v-else-if="failure || result" :class="['mg-alert', { warn: failure }]" role="status">
    {{ failure || result?.message }}
  </div>
  <Notice
    loading-label="正在读取服务状态"
    v-if="isPending || (error && !data)"
    :busy="isPending"
    :error="error"
    @retry="refetch()"
  />
  <div v-else-if="data" class="mg-body">
    <p v-if="error" class="mg-note warn">刷新失败，当前显示上次读取的数据。</p>
    <template v-if="tab === 'overview'">
      <div class="mg-metrics">
        <div v-for="(label, id) in metrics" :key="id">
          <small>{{ label }}</small
          ><strong>{{ data.counts?.[id] ?? '—' }}</strong>
        </div>
      </div>
      <h2>存储空间</h2>
      <template v-if="usage.total">
        <StorageBar class="mg-total" :used="usage.used" :total="usage.total" aria-label="总用量" />
        <div class="mg-tools">
          <small>已用 {{ bytes(usage.used) }}</small
          ><small class="mg-grow">总容量 {{ bytes(usage.total) }}</small
          ><strong>可用 {{ bytes(usage.free) }}</strong>
        </div>
        <div v-for="disk in disks" :key="disk.path" class="mg-line">
          <span class="mg-grow"
            ><strong>{{ disk.path }}</strong
            ><small>{{ disk.kinds.join(' · ') }}</small></span
          >
          <small>{{ bytes(disk.used) }} / {{ bytes(disk.total) }}</small>
          <StorageBar :used="disk.used" :total="disk.total" :aria-label="disk.path + ' 使用量'" />
        </div>
      </template>
      <p v-else class="mg-note">暂未读取到可用的媒体盘。</p>
      <p v-for="path in data.unavailable" :key="path" class="mg-note warn">目录不可用 · {{ path }}</p>
      <h2>服务连接</h2>
      <RouterLink
        v-for="s in data.services"
        :key="s.target"
        class="mg-line"
        :to="
          s.target === 'queue' && allowed('下载管理')
            ? '/downloads'
            : { path: '/manage', query: { item: s.target === 'queue' ? 'downloader' : s.target } }
        "
      >
        <span class="mg-grow"
          ><strong>{{ s.name }}</strong
          ><small>{{ s.detail }}</small></span
        >{{ s.value }}<ChevronRight />
      </RouterLink>
    </template>
    <template v-if="tab === 'logs'">
      <div class="mg-tools ops-log-tools">
        <label class="r9-search">
          <Search /><input v-model="term" type="search" placeholder="检索日志" aria-label="检索日志" />
        </label>
        <div class="ops-levels" role="group" aria-label="日志级别">
          <button v-for="(name, id) in levels" :key="id" :aria-pressed="level === id" @click="level = id">
            {{ name }}
          </button>
        </div>
        <button class="link" :aria-pressed="pause" @click="pause = !pause">
          <Play v-if="pause" /><Pause v-else />{{ pause ? '继续更新' : '暂停更新' }}
        </button>
      </div>
      <div v-for="(row, i) in visible" :key="i" class="mg-line mg-log">
        <small>{{ row.value }}</small
        ><strong :class="{ warn: row.level !== 'INFO' }"
          >{{ row.name }}<small v-if="row.level !== 'INFO'">{{ row.level }}</small></strong
        ><span>{{ row.detail }}</span>
      </div>
      <p v-if="!visible.length" class="mg-note">没有匹配的日志。</p>
    </template>
    <template v-if="tab === 'messages' || tab === 'activity'">
      <div v-if="tab === 'messages'" class="mg-tools">
        <h2 class="mg-grow">消息中心</h2>
        <button class="link" :disabled="!rows.some((r) => r.value > read)" @click="markAll">全部已读</button>
      </div>
      <div v-else class="mg-tools">
        <h2 class="mg-grow">播放与登录</h2>
        <small>仅管理员可见</small>
      </div>
      <p v-if="tab === 'messages'" class="mg-note">阅读状态仅保存在当前浏览器，不会处理动态中的待办。</p>
      <div v-for="(row, i) in rows" :key="i" class="mg-line">
        <span class="mg-grow"
          ><strong>{{ row.name }}</strong
          ><small>{{ row.detail }}</small></span
        >
        <small>{{ row.value }}</small
        ><span v-if="tab === 'messages' && row.value > read" class="mg-value warn">未读</span>
      </div>
      <p v-if="!rows.length" class="mg-note">暂无记录。</p>
    </template>
    <template v-if="tab === 'schedule'">
      <div class="mg-tools">
        <h2 class="mg-grow">服务调度</h2>
        <RouterLink class="link" to="/manage?item=basic&edit=1&editor=schedule"
          >编辑调度周期<ChevronRight
        /></RouterLink>
      </div>
      <div v-for="row in rows" :key="row.id" class="mg-line">
        <span class="mg-grow"
          ><strong>{{ row.name }}</strong
          ><small>{{ row.detail }}</small></span
        >
        <button
          class="alternate"
          :disabled="pending"
          @click="
            confirm = {
              title: '立即运行',
              description: '将执行「' + row.name + '」。根据现有配置，可能触发下载、文件整理或对外通知。',
              action: 'run',
              body: { id: row.id },
            }
          "
        >
          立即运行
        </button>
      </div>
      <h2>运行策略</h2>
      <form
        :class="{ 'mg-tools': !mobile }"
        @submit.prevent="
          confirm = {
            title: '保存周期',
            description: hours ? '片库将每 ' + hours + ' 小时自动同步。' : '将关闭片库定时同步。',
            action: 'interval',
            body: { hours, previous: data.interval },
          }
        "
      >
        <SettingRow
          label="片库同步周期"
          :icon="Clock3"
          :summary="hours ? hours + ' 小时' : '已关闭'"
          :changed="hours !== Number(data.interval)"
          :disabled="pending"
          :value="hours"
          @restore="hours = $event"
        >
          <label class="mg-unit"
            ><span v-if="!mobile">片库同步周期</span
            ><input
              aria-label="片库同步周期"
              v-model.number="hours"
              type="number"
              required
              min="0"
              max="168"
              step="1"
            />小时</label
          ><small class="mg-grow">0 表示关闭</small>
        </SettingRow>
        <button
          v-if="!mobile || (!expanded && Number(data.interval) !== hours)"
          class="primary"
          :disabled="pending || Number(data.interval) === hours"
        >
          保存周期
        </button>
      </form>
    </template>
    <template v-if="tab === 'backups'">
      <div class="mg-tools">
        <h2 class="mg-grow">配置备份</h2>
        <button
          class="primary"
          :disabled="pending"
          @click="
            confirm = {
              title: '创建备份',
              description: '将在服务器本地创建包含配置、凭据和用户数据库的压缩包，不含影片文件。',
              action: 'create',
            }
          "
        >
          <Plus />创建备份
        </button>
      </div>
      <div v-if="data?.scheduled" class="mg-line">
        <strong class="mg-grow">下次重启时将恢复备份</strong
        ><button
          class="alternate"
          @click="
            confirm = {
              title: '撤销恢复？',
              description: '保留当前配置和回退备份。',
              action: 'cancel-restore',
            }
          "
        >
          撤销恢复
        </button>
      </div>
      <div v-else-if="result?.ticket" class="mg-line">
        <span class="mg-grow"
          ><strong>{{ result.target }}</strong
          ><small>重启后所有账号将回到备份时的状态，此后的变更会丢失。</small></span
        >
        <button
          class="alternate"
          @click="
            confirm = {
              title: '安排下次启动时恢复？',
              description:
                result.target + ' · 覆盖当前配置和用户数据库，所有账号可能需要重新登录。不会立即重启。',
              action: 'restore',
              body: { ticket: result.ticket },
            }
          "
        >
          确认恢复范围
        </button>
      </div>
      <label v-else class="mg-line"
        ><span class="mg-grow">上传备份<small>仅接收本站保留校验值的 ZIP，最大 128 MB。</small></span
        ><input type="file" accept=".zip" :disabled="pending" @change="uploadBackup"
      /></label>
      <button v-for="row in rows" :key="row.id" class="mg-line" :disabled="pending" @click="preview(row)">
        <FileArchive /><span class="mg-grow"
          ><strong>{{ row.name }}</strong
          ><small>{{ row.detail }} · {{ bytes(row.size) }}</small></span
        >查看与校验<ChevronRight />
      </button>
      <p v-if="!rows.length" class="mg-note">没有本地备份。</p>
    </template>
  </div>
  <ResourceModal v-if="archive" title="恢复预览" @close="archive = undefined">
    <div class="mg-dialog">
      <strong>{{ archive.name }} · {{ bytes(archive.size) }}</strong>
      <p>{{ result?.message }}</p>
      <p class="mg-note">{{ result?.files?.join(' · ') }}</p>
      <small>SHA-256 · {{ result?.checksum }}</small>
      <p v-if="data?.scheduled">已有待恢复任务。请先撤销当前任务，再选择其他备份。</p>
      <p v-else>恢复会覆盖所有账号的配置和数据库。请先创建回退备份，再确认恢复。</p>
      <div class="mg-tools">
        <button v-if="!data?.scheduled" class="alternate" @click="prepare">创建回退备份</button>
        <button class="primary" @click="download"><Download />下载备份</button>
      </div>
    </div>
  </ResourceModal>
  <ResourceModal v-if="system" title="系统操作" @close="system = false">
    <div class="mg-dialog">
      <p class="mg-note" v-if="service">{{ service.platform }} · {{ service.version }}</p>
      <button
        class="mg-line"
        :disabled="sys.pending.value"
        @click="sys.run({ title: '检查更新', description: '', action: 'version' })"
      >
        检查更新<RefreshCw />
      </button>
      <button
        v-if="service?.restart"
        class="mg-line"
        :disabled="sys.pending.value"
        @click="
          sys.confirm.value = {
            title: '重启服务',
            description: 'Row 9 将断开连接，正在执行的整理和同步可能中断。共享下载器会继续运行。',
            action: 'restart',
          }
        "
      >
        重启服务<ChevronRight />
      </button>
      <p v-if="sys.pending.value"><LoadingStatus label="正在提交请求" /></p>
      <p v-else-if="sys.failure.value || sys.result.value" role="status">
        {{ sys.failure.value || sys.result.value?.message }}
      </p>
      <RouterLink class="mg-line" to="/manage?item=basic">基础设置<ChevronRight /></RouterLink>
      <RouterLink class="mg-line" to="/manage?item=tmdbcache">TMDB 缓存<ChevronRight /></RouterLink>
      <RouterLink class="mg-line" to="/operations?tab=schedule" @click="system = false"
        >服务调度<ChevronRight
      /></RouterLink>
      <RouterLink class="mg-line" to="/operations?tab=backups" @click="system = false"
        >备份与恢复<ChevronRight
      /></RouterLink>
      <p class="mg-note">更新或重启可能中断正在执行的任务。容器部署请从原编排工具操作。</p>
    </div>
  </ResourceModal>
  <ManagementConfirm
    v-if="sys.confirm.value"
    :task="sys.confirm.value"
    @cancel="sys.confirm.value = undefined"
    @accept="sys.run()"
  />
  <ManagementConfirm v-if="confirm" :task="confirm" @cancel="confirm = undefined" @accept="run()" />
</template>
