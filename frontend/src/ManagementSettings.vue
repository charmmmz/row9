<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref, watch } from 'vue'
import { ChevronLeft, ChevronRight, Search, RefreshCw, Hash, ListPlus, ListMinus } from '@lucide/vue'
import { allowed, request, session } from './api'
import { bytes } from './queue'
import { type Entry, type Setting, useManagement } from './management'
import ManagementConfirm from './ManagementConfirm.vue'
import Notice from './Notice.vue'
import ResourceModal from './ResourceModal.vue'
import SiteTraffic from './SiteTraffic.vue'
import SettingRow from './SettingRow.vue'
import { useSettingsRows } from './settingsRows'

const { mobile, expanded } = useSettingsRows()

const props = defineProps<{ setting: Setting }>()
const key = props.setting.id
const cacheEntry = ref<Entry>(),
  newTitle = ref('')
type Candidate = { preview: string; title: string; year: string; tmdb: string; type: string }
const lookupId = ref(''),
  candidate = ref<Candidate>(),
  lookupError = ref(''),
  checking = ref(false),
  renameOnly = ref(false)
watch([lookupId, cacheEntry, renameOnly], () => {
  candidate.value = undefined
  lookupError.value = ''
})
async function match() {
  const row = cacheEntry.value
  if (!row || checking.value) return
  const fields = { id: row.id, q: submitted.value, tmdb: lookupId.value }
  if (candidate.value) {
    const film = candidate.value
    confirm.value = {
      title: '修正匹配',
      description:
        row.name +
        ' · ' +
        row.tmdb +
        ' → ' +
        film.title +
        ' ' +
        film.year +
        ' · ' +
        film.tmdb +
        '。只更新这一条识别缓存，不改动片库文件。',
      action: 'match-apply',
      body: { ...fields, preview: film.preview },
    }
    cacheEntry.value = undefined
    return
  }
  checking.value = true
  lookupError.value = ''
  try {
    candidate.value = await request<Candidate>('manage/tmdbcache', undefined, {
      ...fields,
      action: 'match-preview',
      confirm: true,
    })
  } catch (e) {
    lookupError.value = (e as Error).message
  } finally {
    checking.value = false
  }
}
function changeCache(action: 'modify' | 'forget') {
  const row = cacheEntry.value
  if (!row) return
  confirm.value = {
    action,
    title: action === 'forget' ? '删除此条缓存？' : '修正识别标题？',
    description: row.name + (action === 'modify' ? ' → ' + newTitle.value : ' · 保留媒体文件'),
    body: { id: row.id, q: submitted.value, title: newTitle.value },
  }
  cacheEntry.value = undefined
}
const catalog = ['filterrule', 'site', 'customwords'].includes(key)
const searchable = catalog || key === 'statistics'
const browse = key === 'sitelist'
const remote = browse || key === 'tmdbcache'
const term = ref(''),
  submitted = ref(''),
  site = ref(''),
  page = ref(0),
  order = ref(0)
const query = computed(() =>
  remote ? '?' + new URLSearchParams({ q: submitted.value, site: site.value, page: String(page.value) }) : '',
)
const { data, isPending, error, refetch, isFetching, rows, pending, result, failure, confirm, run } =
  useManagement(key, query)
const choices = computed(() => data.value?.choices || {})
const visible = computed(() => {
  if (!searchable) return rows.value
  const matches = rows.value.filter((r) =>
    [r.name, r.detail, r.include, r.exclude]
      .join(' ')
      .toLowerCase()
      .includes(term.value.trim().toLowerCase()),
  )
  if (order.value === 1) matches.reverse()
  if (order.value === 2)
    matches.sort((a, b) =>
      key === 'filterrule' ? Number(a.priority) - Number(b.priority) : Number(b.enabled) - Number(a.enabled),
    )
  return matches
})
const checked = ref<Entry[]>([]),
  edit = ref<Entry[]>([]),
  priority = ref(0),
  include = ref(''),
  exclude = ref('')
const selected = computed(() => visible.value.filter((item) => checked.value.includes(item)))
const ruleTitle = ref('Interstellar.2014.2160p.UHD.REMUX')
const ruleSize = ref(67.8)
const ruleMessage = ref('')
watch([edit, ruleTitle, ruleSize, include, exclude, priority], () => {
  ruleMessage.value = ''
})
async function quickTest() {
  if (checking.value || edit.value.length !== 1) return
  const row = edit.value[0]
  const body = {
    id: row.id,
    version: row.version,
    title: ruleTitle.value,
    size: ruleSize.value,
    changes: { INCLUDE: include.value, EXCLUDE: exclude.value, PRIORITY: String(priority.value) },
  }
  checking.value = true
  ruleMessage.value = ''
  try {
    ruleMessage.value = (
      await request<{ message: string }>('manage/filterrule', undefined, {
        action: 'test-draft',
        confirm: true,
        ...body,
      })
    ).message
  } catch (e) {
    ruleMessage.value = (e as Error).message
  } finally {
    checking.value = false
  }
}
const chart = ref<Entry>()
function siteDownload(items: Entry[]) {
  confirm.value = {
    title: '下载 ' + items.length + ' 项资源？',
    description: items.map((x) => x.name).join('、') + ' · 采用默认下载方案和目录',
    action: 'site-download',
    body: { site: site.value, page: page.value, q: submitted.value, ids: items.map((r) => r.id) },
  }
}
const assign = ref<Entry>(),
  media = ref(''),
  sample = ref(''),
  group = ref(''),
  size = ref(0),
  activation = ref('')
watch(rows, () => {
  checked.value = []
})
watch(
  () => data.value?.groups,
  (groups) => {
    if (groups && !groups.some((g) => g.id === group.value))
      group.value = (groups.find((g) => g.default) || groups[0])?.id || ''
  },
)
function search() {
  const oldQuery = query.value
  page.value = 0
  submitted.value = term.value.trim()
  if (remote && query.value === oldQuery) refetch()
}
function editSelection(items: Entry[]) {
  expanded.value = ''
  edit.value = items
  priority.value = Number(items[0].priority)
  include.value = items[0].include || ''
  exclude.value = items[0].exclude || ''
}
function change(items: Entry[], enabled?: boolean) {
  const terms =
    key === 'filterrule' && items.length === 1 ? { include: include.value, exclude: exclude.value } : {}
  const body = {
    rows: items.map(({ id, version }) => ({ id, version })),
    ...(enabled === undefined ? { priority: priority.value, ...terms } : { enabled }),
  }
  const title =
    enabled === undefined
      ? '保存修改'
      : (enabled ? '启用' : '停用') +
        ({ site: '订阅', customwords: '识别词', directorysync: '目录监控' }[key] || '')
  const detail =
    enabled === undefined
      ? '优先级设为 ' +
        priority.value +
        (key === 'filterrule' && items.length === 1 ? '，同时保存包含和排除规则。' : '。')
      : key === 'site'
        ? '只更改 RSS 订阅状态，签到和刷流设置不变。'
        : key === 'directorysync'
          ? '修改后将重载目录监控，可能触发自动整理。'
          : '修改后将重新加载识别词。'
  confirm.value = {
    title,
    description:
      '共 ' +
      items.length +
      ' 项，影响所有账号。' +
      detail +
      ' ' +
      items
        .slice(0, 3)
        .map((r) => r.name)
        .join('、') +
      (items.length > 3 ? '…' : ''),
    action: 'edit',
    body,
  }
}
function bind() {
  if (!assign.value) return
  const user = assign.value
  confirm.value = {
    title: media.value ? '分配观看账号' : '解除绑定',
    description: media.value
      ? user.name + ' 将能看到 ' + choices.value[media.value] + ' 的续播进度、观看记录与推荐。'
      : user.name + ' 将恢复片库精选，媒体服务器上的观看记录不受影响。',
    action: 'assign',
    body: { account: user.id, server: data.value?.server, media_user: media.value },
  }
}
async function apply() {
  const action = confirm.value?.action
  const reply = await run()
  if (!reply) return
  edit.value = []
  assign.value = undefined
  if (key === 'trakt') activation.value = action === 'authorize' ? reply.code || '' : ''
}
function test(row?: Entry) {
  const body = row ? { id: row.id } : { title: sample.value, group: group.value, size: size.value }
  return run({ title: '', description: '', action: 'test', body })
}
const notes: Record<string, string> = {
  site: '订阅仅控制 RSS。',
  users: '每个媒体账号只能分配一次。未绑定的账号使用片库精选。',
  tmdbcache: '只清理识别缓存，不删除媒体文件。最多显示 100 条搜索结果。',
  directorysync: '可单独开关目录监控。',
  torrent_remove: '自动删种仅移除任务，保留文件。',
  brushtask: '启用前请核对筛选条件和运行时段。',
  library: '按服务器当前权限检查目录。',
  filterrule: '下方测试已保存的规则组。点编辑可试算尚未保存的修改。',
  download_setting: '默认设置用于未指定下载方案的新任务。',
  subtitle: '已保存的服务凭据不会显示。',
  notification: '测试可能向已配置的渠道发送通知。',
}
</script>
<template>
  <div class="mg-body">
    <p v-if="!session.admin && !browse && key !== 'statistics'" class="mg-note">
      {{ setting.description }}。修改共享配置需管理员权限。
    </p>
    <p v-else class="mg-note">{{ notes[key] || setting.description }}</p>
    <div v-if="searchable" class="mg-tools">
      <label class="r9-search mg-grow"
        ><Search /><input
          v-model="term"
          type="search"
          :placeholder="'搜索' + setting.title"
          :aria-label="'搜索' + setting.title"
      /></label>
      <div class="tabs">
        <button
          v-for="(name, i) in catalog
            ? ['默认', '倒序', key === 'filterrule' ? '优先级' : '状态']
            : ['默认', '倒序']"
          :key="name"
          :aria-pressed="order === i"
          @click="order = i"
        >
          {{ name }}
        </button>
      </div>
    </div>
    <form v-if="remote" class="mg-tools" @submit.prevent="search">
      <select v-if="browse" v-model="site" aria-label="浏览站点" @change="page = 0">
        <option value="">选择站点</option>
        <option v-for="s in data?.sites" :key="s.id" :value="s.id">{{ s.name }}</option>
      </select>
      <label class="r9-search mg-grow"
        ><Search /><input
          v-model="term"
          maxlength="100"
          type="search"
          :placeholder="browse ? '输入片名' : '文件名、标题或 TMDB 编号'"
          :aria-label="browse ? '输入片名' : '文件名、标题或 TMDB 编号'"
      /></label>
      <button class="alternate" :disabled="isFetching || (browse && !site)">搜索</button>
    </form>
    <div v-if="pending" class="mg-alert"><LoadingStatus label="正在更新设置" /></div>
    <div v-else-if="failure || result" :class="['mg-alert', { warn: failure }]" role="status">
      {{ failure || result?.message }}
    </div>
    <Notice
      loading-label="正在读取设置"
      v-if="error || isPending"
      :busy="isPending"
      :error="error"
      @retry="refetch()"
    />
    <template v-else-if="data">
      <div v-if="session.admin && catalog && visible.length" class="mg-tools">
        <button class="link" @click="checked = selected.length === visible.length ? [] : visible.slice()">
          {{ selected.length === visible.length ? '取消全选' : '全选' }}
        </button>
        <template v-if="selected.length">
          <small>已选 {{ selected.length }}</small>
          <button v-if="key !== 'customwords'" class="alternate" @click="editSelection(selected)">
            {{ key === 'filterrule' && selected.length === 1 ? '编辑规则' : '设置优先级' }}
          </button>
          <template v-if="key !== 'filterrule'">
            <button
              v-for="on in [true, false]"
              :key="String(on)"
              class="alternate"
              :disabled="pending"
              @click="change(selected, on)"
            >
              {{ on ? '启用' : '停用' }}{{ key === 'site' ? '订阅' : '' }}
            </button>
          </template>
        </template>
      </div>
      <div v-if="key === 'tmdbcache'" class="mg-tools">
        <small class="mg-grow">共 {{ data.count }} 条</small
        ><button
          v-if="session.admin"
          class="alternate"
          :disabled="pending"
          @click="
            confirm = {
              title: '清理缓存',
              description: '将清理所有 TMDB 识别缓存，包括当前搜索之外的记录。后续识别需要重新查询。',
              action: 'clear',
            }
          "
        >
          清理全部缓存
        </button>
      </div>
      <SettingRow
        v-if="session.admin && ['customwords', 'filterrule'].includes(key)"
        :label="key === 'filterrule' ? '测试规则' : '测试识别'"
        :icon="Search"
        :disabled="pending"
      >
        <form class="mg-tools" @submit.prevent="test()">
          <template v-if="key === 'filterrule'">
            <select v-model="group" aria-label="规则组" required>
              <option v-for="g in data.groups" :key="g.id" :value="g.id">
                {{ g.name }}{{ g.default ? ' · 默认' : '' }}
              </option>
            </select>
            <label class="mg-unit"
              ><input
                v-model.number="size"
                type="number"
                min="0"
                max="100000"
                step="any"
                required
                aria-label="大小（GB）"
              />GB</label
            >
          </template>
          <input
            v-model="sample"
            class="mg-grow"
            required
            maxlength="240"
            :placeholder="key === 'filterrule' ? '种子发布名' : '测试文件名'"
            aria-label="测试名称"
          />
          <button class="alternate" :disabled="pending">
            {{ key === 'filterrule' ? '测试规则' : '测试识别' }}
          </button>
        </form>
      </SettingRow>
      <ResourceModal v-if="cacheEntry" title="修正缓存" @close="!checking && (cacheEntry = undefined)">
        <form class="mg-dialog" @submit.prevent="renameOnly ? changeCache('modify') : match()">
          <div class="tabs">
            <button
              type="button"
              :disabled="checking"
              :aria-pressed="!renameOnly"
              @click="renameOnly = false"
            >
              修正匹配
            </button>
            <button type="button" :disabled="checking" :aria-pressed="renameOnly" @click="renameOnly = true">
              只改标题
            </button>
          </div>
          <p class="mg-note">{{ cacheEntry.original }}</p>
          <p>当前 · {{ cacheEntry.name }} {{ cacheEntry.value }} · TMDB {{ cacheEntry.tmdb }}</p>
          <label v-if="renameOnly">标题<input v-model.trim="newTitle" required maxlength="200" /></label>
          <label v-else
            >TMDB {{ cacheEntry.detail }}编号<input
              v-model.trim="lookupId"
              :disabled="checking"
              inputmode="numeric"
              pattern="[1-9][0-9]{0,9}"
              required
              maxlength="10"
          /></label>
          <p v-if="candidate" role="status">
            新匹配 · {{ candidate.title }} {{ candidate.year }} · TMDB {{ candidate.tmdb }}
          </p>
          <p class="mg-note">仅影响后续识别，不会重命名已入库文件。</p>
          <p v-if="lookupError" role="alert" class="warn">{{ lookupError }}</p>
          <div class="mg-tools">
            <button type="button" class="link" :disabled="checking" @click="changeCache('forget')">
              删除此条
            </button>
            <button class="primary" :disabled="checking">
              {{ renameOnly ? '保存标题' : checking ? '核对中…' : candidate ? '确认修正' : '查询匹配' }}
            </button>
          </div>
        </form>
      </ResourceModal>
      <div v-if="browse && selected.length" class="mg-tools">
        <button class="alternate" @click="checked = []">取消选择</button>
        <button class="primary" @click="siteDownload(selected)" :disabled="pending || selected.length > 20">
          下载 {{ selected.length }} 项 · 最多 20 项
        </button>
      </div>
      <ResourceModal v-if="chart" :title="chart.name + ' · 流量趋势'" @close="chart = undefined">
        <SiteTraffic :row="chart" />
      </ResourceModal>
      <div v-for="(row, i) in visible" :key="row.id ?? i" class="mg-line">
        <input
          v-if="(session.admin && catalog) || (browse && row.downloadable && allowed('下载管理'))"
          v-model="checked"
          type="checkbox"
          :value="row"
          :aria-label="'选择' + row.name"
        />
        <div class="mg-grow">
          <strong>{{ row.name }}</strong
          ><small v-if="row.detail">{{ row.detail }}</small>
          <small v-if="row.tmdb">TMDB {{ row.tmdb }}{{ row.original ? ' · ' + row.original : '' }}</small>
          <small v-if="key === 'directorysync'"
            >{{ row.enabled ? '监控中' : '已停用' }} · {{ row.rename ? '重命名' : '保留原名' }}</small
          >
          <small v-if="key === 'filterrule'"
            >{{ row.include ? '包含 ' + row.include : '' }}
            {{ row.exclude ? '排除 ' + row.exclude : '' }}</small
          >
          <small v-if="key === 'site'">优先级 {{ row.priority }}</small>
          <small v-if="key === 'statistics'"
            >上传 {{ bytes(row.up) }} · 下载 {{ bytes(row.down) }} · 做种 {{ row.seeds ?? '—' }}</small
          >
          <small v-if="row.today"
            >今日 ↑ {{ bytes(row.today.up ?? undefined) }}　↓ {{ bytes(row.today.down ?? undefined) }}</small
          >
          <small v-if="browse">{{ bytes(row.size) }} · {{ row.seeds ?? '—' }} 人做种</small>
        </div>
        <button
          v-if="key === 'users'"
          class="link"
          :disabled="pending"
          @click="
            () => {
              assign = row
              media = row.value
            }
          "
        >
          {{ row.value ? choices[row.value] || '绑定已失效' : '未绑定' }}<ChevronRight />
        </button>
        <span v-else-if="row.value" class="mg-value"
          >{{ key === 'statistics' ? '分享率 ' : '' }}{{ row.value }}</span
        >
        <button v-if="key === 'statistics'" class="link" @click="chart = row">趋势</button>
        <button
          v-if="key === 'statistics' && session.admin"
          :disabled="pending"
          class="link"
          @click="run({ title: '', description: '', action: 'refresh', body: { name: row.name } })"
        >
          刷新
        </button>
        <a
          v-if="browse && row.pageUrl"
          :href="row.pageUrl"
          target="_blank"
          rel="noopener noreferrer"
          class="link"
          >详情</a
        >
        <button
          v-if="browse && row.downloadable && allowed('下载管理')"
          class="link"
          :disabled="pending"
          @click="siteDownload([row])"
        >
          下载
        </button>
        <RouterLink
          v-if="browse && allowed('资源搜索')"
          class="link"
          :to="{ path: '/resources', query: { q: row.name } }"
          >搜索资源</RouterLink
        >
        <template v-if="session.admin">
          <button
            v-if="key === 'tmdbcache'"
            class="link"
            :disabled="pending"
            @click="
              () => {
                cacheEntry = row
                newTitle = row.name
                lookupId = String(row.tmdb || '')
                renameOnly = false
              }
            "
          >
            修正
          </button>
          <button v-if="key === 'site'" class="link" :disabled="pending" @click="test(row)">测试连接</button>
          <button v-if="['site', 'filterrule'].includes(key)" class="link" @click="editSelection([row])">
            编辑
          </button>
          <button
            v-if="['customwords', 'directorysync'].includes(key)"
            class="link"
            :disabled="pending"
            @click="change([row], !row.enabled)"
          >
            {{ row.enabled ? '停用' : '启用' }}
          </button>
          <button
            v-if="key === 'download_setting' && !row.enabled"
            class="link"
            :disabled="pending"
            @click="
              confirm = {
                title: '设为默认',
                description: '所有账号的新任务将默认使用「' + row.name + '」。',
                action: 'default',
                body: { id: row.id },
              }
            "
          >
            设为默认
          </button>
          <button
            v-if="key === 'notification'"
            class="link"
            :disabled="pending"
            @click="
              confirm = {
                title: '测试通知',
                description: '将测试「' + row.name + '」，接收人可能收到测试消息。',
                action: 'test',
                body: { id: row.id },
              }
            "
          >
            测试通知
          </button>
        </template>
      </div>
      <p v-if="!visible.length" class="mg-note">
        {{
          browse && !site
            ? data.sites?.length
              ? '选择站点以浏览最新资源。'
              : '暂无可浏览的站点。'
            : (searchable && term) || remote
              ? '没有匹配的记录。'
              : '暂无配置。'
        }}
      </p>
      <div v-if="browse && site" class="mg-tools">
        <button aria-label="上一页" :disabled="!page" @click="page--"><ChevronLeft /></button
        ><small>第 {{ page + 1 }} 页</small
        ><button aria-label="下一页" :disabled="!visible.length || page >= 500" @click="page++">
          <ChevronRight />
        </button>
      </div>
      <template v-if="key === 'downloader' && session.admin && data.storage">
        <h2>默认下载盘</h2>
        <p v-if="data.storage.unavailable" class="mg-note warn">无法读取下载盘，请检查 qBittorrent 连接。</p>
        <p v-else-if="!data.storage.active" class="mg-note">请先配置当前下载盘。</p>
        <div v-for="disk in data.storage.disks" :key="disk.name" class="mg-line">
          <strong class="mg-grow">{{ disk.name }}</strong>
          <small>{{ disk.free == null ? '容量未知' : '可用 ' + bytes(disk.free) }}</small>
          <span v-if="data.storage.active === disk.name" class="mg-value">当前下载盘</span>
          <button
            v-else
            class="alternate"
            :disabled="pending || !data.storage.active || disk.free == null"
            @click="
              confirm = {
                title: '切换下载盘',
                description:
                  '将从「' +
                  data.storage.active +
                  '」切换到「' +
                  disk.name +
                  '」，同步修改 qBittorrent 默认目录、相关分类和下载规则。已有任务不搬迁。',
                action: 'disk',
                body: { disk: disk.name, version: data.storage.version },
              }
            "
          >
            设为默认
          </button>
        </div>
      </template>
      <div v-if="key === 'trakt'" class="mg-tools">
        <button
          v-if="data.connected"
          class="alternate"
          :disabled="pending"
          @click="
            confirm = {
              title: '解除授权',
              description: '全站将停止使用当前 Trakt 账号的推荐。',
              action: 'disconnect',
            }
          "
        >
          解除授权
        </button>
        <template v-else-if="activation">
          <a class="link" href="https://trakt.tv/activate" target="_blank" rel="noopener noreferrer"
            >打开 Trakt ↗</a
          ><strong>{{ activation }}</strong>
          <button
            class="primary"
            :disabled="pending"
            @click="
              confirm = {
                title: '完成授权',
                description: '连接的 Trakt 账号将供全站使用。',
                action: 'verify',
              }
            "
          >
            已输入设备码
          </button>
          <button class="link" @click="activation = ''">重新获取</button>
        </template>
        <button
          v-else-if="data.configured"
          class="primary"
          :disabled="pending"
          @click="
            confirm = {
              title: '获取设备码',
              description: '将向 Trakt 申请设备码。返回这里确认后才会完成连接。',
              action: 'authorize',
            }
          "
        >
          连接 Trakt
        </button>
        <small v-else>请先配置 Trakt 客户端。</small>
      </div>
      <div class="mg-tools">
        <RouterLink
          v-if="session.admin && key === 'indexer'"
          class="alternate"
          to="/manage?item=indexer&edit=1&editor=trawl"
          >TRAWL 服务<ChevronRight
        /></RouterLink>
        <button
          v-if="session.admin && ['downloader', 'mediaserver', 'indexer'].includes(key)"
          class="primary"
          :disabled="pending"
          @click="test()"
        >
          测试已保存的当前服务
        </button>
        <button class="link" :disabled="isFetching || pending" @click="refetch()"><RefreshCw />刷新</button>
      </div>
    </template>
    <ResourceModal
      v-if="edit.length"
      :title="edit.length > 1 ? '设置优先级' : edit[0].name"
      @close="!checking && (edit = [])"
    >
      <form class="mg-dialog" @submit.prevent="change(edit)">
        <SettingRow
          label="优先级"
          :icon="Hash"
          :summary="String(priority)"
          :value="priority"
          :disabled="checking"
          @restore="priority = $event"
        >
          <label
            ><span v-if="!mobile">优先级</span
            ><input
              aria-label="优先级"
              v-model.number="priority"
              :disabled="checking"
              required
              type="number"
              min="0"
              max="99"
              step="1"
          /></label>
        </SettingRow>
        <template v-if="key === 'filterrule' && edit.length === 1">
          <SettingRow
            label="包含"
            :icon="ListPlus"
            :summary="include ? '已填写' : '未填写'"
            :value="include"
            :disabled="checking"
            @restore="include = $event"
          >
            <label
              ><span v-if="!mobile">包含</span
              ><textarea aria-label="包含" v-model="include" :disabled="checking" maxlength="4096" rows="3" />
            </label>
          </SettingRow>
          <SettingRow
            label="排除"
            :icon="ListMinus"
            :summary="exclude ? '已填写' : '未填写'"
            :value="exclude"
            :disabled="checking"
            @restore="exclude = $event"
          >
            <label
              ><span v-if="!mobile">排除</span
              ><textarea aria-label="排除" v-model="exclude" :disabled="checking" maxlength="4096" rows="3" />
            </label>
          </SettingRow>
          <SettingRow label="试匹配" :icon="Search" :disabled="checking">
            <label
              >试匹配 · 电影发布名<input v-model.trim="ruleTitle" :disabled="checking" maxlength="240"
            /></label>
            <label
              >大小 · GB<input
                type="number"
                min="0"
                max="100000"
                step="any"
                v-model.number="ruleSize"
                :disabled="checking"
            /></label>
            <button
              class="alternate"
              type="button"
              :disabled="checking || !ruleTitle || pending"
              @click="quickTest()"
            >
              测试草稿规则
            </button>
            <p v-if="ruleMessage" role="status">{{ ruleMessage }}</p>
          </SettingRow>
        </template>
        <p v-if="failure" class="mg-note warn">{{ failure }}</p>
        <div v-if="!mobile || !expanded" class="mg-tools">
          <button type="button" class="alternate" :disabled="checking" @click="edit = []">取消</button
          ><button class="primary" :disabled="pending || checking">保存修改</button>
        </div>
      </form>
    </ResourceModal>
    <ResourceModal v-if="assign" title="分配观看账号" @close="assign = undefined">
      <form class="mg-dialog" @submit.prevent="bind">
        <label
          >{{ assign.name }} · {{ data?.kind
          }}<select v-model="media">
            <option value="">不绑定</option>
            <option v-if="assign.value && !choices[assign.value]" :value="assign.value" disabled>
              原绑定不可用
            </option>
            <option
              v-for="(name, id) in choices"
              :key="id"
              :value="id"
              :disabled="rows.some((r) => r !== assign && r.value === id)"
            >
              {{ name }}
            </option>
          </select></label
        >
        <p v-if="!Object.keys(choices).length" class="mg-note">未读取到可用媒体账号，请检查媒体服务器。</p>
        <p v-if="failure" class="mg-note warn">{{ failure }}</p>
        <div class="mg-tools">
          <button type="button" class="alternate" @click="assign = undefined">取消</button
          ><button class="primary" :disabled="pending || media === assign.value">保存修改</button>
        </div>
      </form>
    </ResourceModal>
    <ManagementConfirm v-if="confirm" :task="confirm" @cancel="confirm = undefined" @accept="apply()" />
  </div>
</template>
