<script setup lang="ts">
import { ref, computed, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { ChevronLeft, ChevronRight, Plus, Rss, Clock3, Pause, Play, Check, Search } from '@lucide/vue'
import { request, allowed, session } from './api'
import {
  selection, strategies, type Selection, type SelectionOptions, type Strategy, type Work,
} from './following'
import Poster from './Poster.vue'
import ResourceModal from './ResourceModal.vue'
import FollowPicker from './FollowPicker.vue'
import Notice from './Notice.vue'
import LegacySubscription from './LegacySubscription.vue'
import './following.css'

type Rule = {
  title: string
  type?: string
  season?: number
  tmdbid?: string
  image?: string
  year?: string | number
  keyword?: string
  include?: string
  exclude?: string
  quality?: string
  selection?: Selection
  upgrade?: boolean
  first?: number
  last?: number
  group?: number
  interval?: number
  url?: string
  parser?: string
  uses?: string
  scheme?: string
  listPath?: string
  titlePath?: string
  filePath?: string
  detailPath?: string
  params?: string
  clearParams?: boolean
  configured?: boolean
  mode?: string
}
type Item = Rule & {
  id: number
  revision: string
  time?: string
  seasonLabel?: string
  enabled?: boolean
  editable?: boolean
  state?: string
  rules?: unknown
  omitted?:string[]
  rss?:string[]
  search?:string[]
  source?:string[]
}
type Page = {
  items: Item[]
  more?: boolean
  qualities?: string[]
  selection?: SelectionOptions
  groups?: Record<string, string>
  parsers?: Record<string, string>
  formats?: Item[]
  schemes?: Record<string, string>
}
const tabs = [['rules', '订阅'], ['drafts','草稿'], ...(session.admin ? [['feeds', '自定义']] : []), ['history', '历史']]
const views = {
  edit: '订阅条件',
  'save-draft':'编辑停用草稿',
  add: '订阅条件',
  feed: '自定义订阅',
  parser: 'RSS 解析器',
  delete: '删除这条订阅记录？',
  toggle: '更改运行状态',
  pick: '新建订阅',
}
const cache = useQueryClient()
const route = useRoute()
const router = useRouter()
const tab = computed(() => tabs.find(([key]) => route.query.tab === key)?.[0] || 'rules')
const page = ref(1),
  q = ref(''),
  keyword = ref(''),
  find = ref('')
const modal = ref<keyof typeof views>(),
  draft = ref<Rule & Partial<Item>>({ title: '' }),
  busy = ref(false)
const note = ref(''),
  errorText = ref(''),
  sample = ref(''),
  result = ref(''),
  xml = ref('')
const parsed = ref<{ title: string; linked: boolean }[]>([])
const { data, error, isFetching, refetch } = useQuery({
  queryKey: computed(() => ['subscriptions', tab.value, page.value, keyword.value] as const),
  queryFn: ({ signal, queryKey: [, type, n, name] }) =>
    request<Page>('subscriptions/' + type + '?page=' + n + '&q=' + encodeURIComponent(name), signal),
  staleTime: 10000,
})
const items = computed(
  () =>
    data.value?.items.filter(
      (i) => tab.value === 'history' || i.title?.toLowerCase().includes(q.value.trim().toLowerCase()),
    ) || [],
)
const custom = computed(() => modal.value === 'feed')
watch([q, tab], ([word, current], _, clean) => {
  if (current !== 'history') return
  const timer = setTimeout(() => {
    page.value = 1
    keyword.value = word.trim()
  }, 250)
  clean(() => clearTimeout(timer))
})
watch(
  [draft, sample, xml],
  () => {
    result.value = ''
    parsed.value = []
    errorText.value = ''
  },
  { deep: true },
)
watch(tab, () => {
  close()
  page.value = 1
  q.value = keyword.value = note.value = ''
})
function change(key: string) {
  if (busy.value || !tabs.some(([id]) => id === key)) return
  void router.replace({ query: { ...route.query, tab: key === 'rules' ? undefined : key } })
}
function show(view: keyof typeof views, item?: Item | Work) {
  if (busy.value) return
  draft.value = {
    title: '',
    interval: 30,
    uses: 'R',
    scheme: '',
    parser: Object.keys(data.value?.parsers || {})[0],
    mode: 'link',
    quality: '',
    group: 0,
    upgrade: false,
    ...item,
  }
  if (item && 'interval' in item) draft.value.interval = Number(item.interval)
  if (view === 'add') {
    draft.value.tmdbid = String(item?.tmdbid || '')
    if (data.value?.selection) draft.value.selection = selection('score', data.value.selection)
  }
  modal.value = view
  note.value = errorText.value = sample.value = result.value = xml.value = find.value = ''
  parsed.value = []
}
const strategy = computed<Strategy>({
  get: () => draft.value.selection?.mode || data.value?.selection?.order || 'site',
  set: (mode) => {
    if (data.value?.selection) draft.value.selection = selection(mode, data.value.selection)
  },
})
function removeParser() {
  if (window.confirm('确认删除解析器「' + draft.value.title + '」？')) void save('remove-parser')
}
function open(r: Item) {
  show(tab.value === 'drafts'?'save-draft':tab.value === 'history' ? 'delete' : tab.value === 'rules' ? 'edit' : 'feed', r)
}
async function save(action = String(modal.value)) {
  if (busy.value) return
  busy.value = true
  errorText.value = ''
  try {
    const d = draft.value
    if (action === 'preview') {
      const res = await request<{ items: typeof parsed.value }>('subscriptions/preview', undefined, {
        mode: d.mode,
        listPath: d.listPath,
        titlePath: d.titlePath,
        detailPath: d.detailPath,
        filePath: d.filePath,
        sample: xml.value,
      })
      parsed.value = res.items
      result.value = res.items.length ? '仅展示前 20 项，链接已隐藏' : '没有找到对应条目'
      return
    }
    if (action === 'test') {
      const res = await request<{ result: string }>('subscriptions/test', undefined, {
        include: d.include,
        exclude: d.exclude,
        quality: d.quality,
        custom: custom.value,
        sample: sample.value,
      })
      result.value = res.result
      return
    }
    await request('subscriptions/' + action, undefined, { ...d })
    modal.value = undefined
    draft.value = { title: '' }
    note.value =
      action==='save-draft'?'已保存停用草稿':action==='drop-draft'?'草稿已删除':action === 'delete'
        ? '记录已删除'
        : action === 'feed' && !d.id
          ? '已保存。新订阅默认暂停，请核对后启用。'
          : action === 'toggle'
            ? d.enabled
              ? '已暂停'
              : '已启用'
            : '已保存'
    if (action === 'delete' && items.value.length === 1 && page.value > 1) page.value--
    for (const key of ['following', 'subscriptions', 'films', 'film-subscriptions'])
      cache.invalidateQueries({ queryKey: [key] })
  } catch (e) {
    errorText.value = (e as Error).message
  } finally {
    busy.value = false
  }
}
function close() {
  if (!busy.value) {
    modal.value = undefined
    draft.value = { title: '' }
  }
}
function dropDraft(){
  if(window.confirm('删除这份停用草稿？原订阅不受影响。'))void save('drop-draft')
}
</script>

<template>
  <section class="r9-main sub-page">
    <RouterLink class="link" to="/following"><ChevronLeft />日历</RouterLink>
    <div class="r9-line sub-heading">
      <h1>高级订阅</h1>
      <button
        v-if="tab !== 'drafts' && (tab === 'feeds' || allowed('资源搜索'))"
        class="primary"
        @click="tab === 'feeds' ? show('feed') : show('pick')"
      >
        <Plus />新建订阅
      </button>
    </div>
    <div class="r9-section-tabs" role="group" aria-label="高级订阅分类">
      <button v-for="[key, label] of tabs" :key="key" :aria-pressed="tab === key" @click="change(key)">
        {{ label }}
      </button>
    </div>
    <div class="r9-line sub-tools">
      <label class="sub-search">
        <Search aria-hidden="true" />
        <input
          v-model="q"
          type="search"
          :placeholder="tab === 'feeds' ? '查找订阅源' : '按片名查找'"
          aria-label="查找订阅"
          maxlength="120"
        />
      </label>
      <button v-if="tab === 'feeds'" class="link" @click="show('parser')">RSS 解析器<ChevronRight /></button>
      <small v-else>{{ tab === 'drafts' ? '仅自己可见 · 不参与自动追更' : tab === 'rules' ? '共享规则' : '共享记录' }}</small>
    </div>
    <p v-if="route.query.tab==='feeds' && !session.admin" role="status">自定义订阅仅向管理员开放。当前显示共享订阅。</p>
    <p v-if="note" role="status"><Check /> {{ note }}</p>
    <div v-for="r in items" :key="(r.type || tab) + r.id" class="r9-entry">
      <button class="summary" @click="open(r)">
        <Rss v-if="tab === 'feeds'" /><Clock3 v-else-if="tab === 'history'" /><Poster
          v-else
          class="thumb"
          :src="r.image"
        />
        <span
          ><strong>{{ r.title }}</strong>
          <small v-if="tab === 'feeds'"
            >{{ r.enabled ? '运行中' : '已暂停' }} · {{ r.interval ? '每 ' + r.interval + ' 分钟' : '间隔待核对' }} ·
            {{ data?.parsers?.[r.parser || ''] || '解析器待核对' }}{{ r.editable ? '' : ' · 条件只读' }}</small
          >
          <small v-else-if="tab === 'history'">{{
            [r.year, r.seasonLabel, r.time].filter(Boolean).join(' · ')
          }}</small>
          <small v-else>{{
            [
              r.type === 'TV' ? '第 ' + r.season + ' 季' : '电影',
              r.last ? (r.first || 1) + '–' + r.last + ' 集' : '',
              r.quality,
              r.selection && strategies[r.selection.mode],
              r.upgrade ? '允许升级' : '',
              tab==='drafts'?'已停用':r.state === 'P' ? '已暂停' : '',
              tab==='rules'&&!r.rules?'条件只读':'',
            ]
              .filter(Boolean)
              .join(' · ')
          }}</small> </span
        ><ChevronRight />
      </button>
      <button
        v-if="tab === 'feeds'"
        class="small"
        :aria-label="r.enabled ? '暂停订阅' : '启用订阅'"
        @click="show('toggle', r)"
      >
        <Pause v-if="r.enabled" /><Play v-else />
      </button>
    </div>
    <Notice
      loading-label="正在加载订阅"
      v-if="!items.length || error" :class="{ compact: items.length }"
      :busy="isFetching && (!data || !!error)"
      :error="error"
      :empty="q ? '没有匹配的订阅' : tab === 'drafts' ? '暂无草稿' : tab === 'history' ? '暂无完成的记录' : '暂无订阅'"
      @retry="refetch()"
    />
    <div class="r9-line" v-if="tab === 'history' && (page > 1 || data?.more)">
      <button :disabled="page <= 1" @click="page--">上一页</button>第 {{ page }} 页<button
        :disabled="!data?.more"
        @click="page++"
      >
        下一页
      </button>
    </div>
    <ResourceModal
      v-if="modal"
      :title="modal === 'delete' && !session.admin ? '订阅记录' : views[modal]"
      @close="close"
    >
      <div class="sub-form">
        <div v-if="modal === 'pick'" class="follow-page">
          <div class="follow-body"><FollowPicker v-model="find" @pick="show('add', $event)" /></div>
        </div>
        <template v-else-if="modal === 'delete' || modal === 'toggle'">
          <strong>{{ draft.title }}</strong>
          <p v-if="modal === 'toggle'">
            {{ draft.enabled ? '暂停后将停止定时检查' : '启用后将按计划检查订阅源' }}，影响所有用户。
          </p>
          <p v-else>{{ draft.time }} · 删除记录会对所有人生效，媒体文件会保留。</p>
          <div class="r9-line">
            <RouterLink
              v-if="modal === 'delete' && allowed('资源搜索')"
              class="link"
              :to="{ path: '/search', query: { q: draft.title } }"
              >重新查找</RouterLink
            >
            <button v-if="session.admin" class="primary" :disabled="busy" @click="save()">
              {{ modal === 'delete' ? '删除记录' : draft.enabled ? '暂停订阅' : '启用订阅' }}
            </button>
          </div>
        </template>
        <template v-else-if="modal === 'parser'">
          <label
            >管理解析器<select
              :value="draft.id || ''"
              @change="
                show(
                  'parser',
                  data?.formats?.find((r) => r.id === Number(($event.target as HTMLSelectElement).value)),
                )
              "
            >
              <option value="">新增解析器</option>
              <option v-for="f in data?.formats" :key="f.id" :value="f.id" :disabled="!f.editable">
                {{ f.title }}{{ f.editable ? '' : ' · 只读' }}
              </option>
            </select></label
          >
          <label>解析器名称<input maxlength="60" v-model="draft.title" /></label>
          <label
            >字段映射<select v-model="draft.mode">
              <option value="json">JSON · 字段路径</option>
              <option value="link">标题与链接</option>
              <option value="enclosure">标题与附件</option>
            </select></label
          >
          <template v-if="draft.mode === 'json'">
            <p>嵌套字段用点分隔，例如 data.items。</p>
            <label>列表路径<input v-model="draft.listPath" placeholder="items" /></label>
            <label>标题<input v-model="draft.titlePath" placeholder="title" /></label>
            <label>详情链接<input v-model="draft.detailPath" placeholder="link" /></label>
            <label>附件链接<input v-model="draft.filePath" placeholder="url" /></label>
          </template>
          <label
            >附加参数<input
              type="password"
              autocomplete="new-password"
              v-model="draft.params"
              :disabled="draft.clearParams"
              :placeholder="draft.configured ? '已配置 · 留空保留' : '如 lang=zh&amp;limit=20'"
          /></label>
          <label v-if="draft.configured"
            ><input
              type="checkbox"
              v-model="draft.clearParams"
              @change="draft.params = ''"
            />清除现有参数</label
          >
          <label
            >RSS 样本<textarea
              rows="5"
              maxlength="64000"
              v-model="xml"
              placeholder="粘贴 XML 或 JSON 样本，测试时不会请求订阅源"
            ></textarea>
          </label>
          <button class="alternate" :disabled="busy || !xml.trim()" @click="save('preview')">测试解析</button>
          <div v-for="(r, i) in parsed" :key="i" class="r9-entry">
            {{ r.title || '缺少标题' }}<small>{{ r.linked ? '已找到链接' : '缺少链接' }}</small>
          </div>
          <div class="r9-line">
            <button class="link" v-if="draft.id" @click="removeParser" :disabled="busy">删除解析器</button
            ><button
              class="primary"
              :disabled="busy || !draft.title.trim() || !parsed.some((r) => r.linked && r.title)"
              @click="save()"
            >
              保存解析器
            </button>
          </div>
        </template>
        <template v-else-if="(modal === 'edit' && !draft.rules) || (custom && draft.id && !draft.editable)">
          <strong>{{ draft.title }}</strong>
          <LegacySubscription v-if="!custom&&draft.type&&draft.id&&draft.revision" :kind="draft.type" :rid="draft.id" :revision="draft.revision"/>
          <template v-else-if="custom && session.admin">
            <p>这条订阅源的解析器或匹配条件无法完整编辑。保留现有设置，仍可在列表中暂停或启用。</p>
            <small>{{draft.enabled?'运行中':'已暂停'}} · {{data?.parsers?.[draft.parser||''] || '解析器待核对'}}</small>
            <p>新建的订阅源默认停用，需要重新填写地址和匹配条件。</p>
            <div class="r9-line">
              <button class="link" @click="show('parser')">管理解析器</button>
              <button class="alternate" @click="show('feed')">新建独立订阅源</button>
            </div>
          </template>
          <p v-else>无法核对这条订阅，请刷新后重试。</p>
        </template>
        <template v-else>
          <template v-if="custom">
            <label
              >用途<select v-model="draft.uses" :disabled="draft.enabled">
                <option value="R">添加订阅</option>
                <option value="D">直接下载</option>
              </select></label
            >
            <label v-if="draft.uses === 'D'"
              >下载方案<select v-model="draft.scheme">
                <option value="">默认方案</option>
                <option v-for="(s, k) in data?.schemes" :key="k" :value="k">{{ s }}</option>
              </select></label
            >
            <p v-if="draft.enabled">更换用途、地址或解析器前，请先暂停订阅源。</p>
            <p v-else-if="draft.uses === 'D'">启用后，符合条件的资源会直接提交给下载器。</p>
            <label>订阅名称<input v-model="draft.title" maxlength="120" /></label>
            <label
              >RSS 地址<input
                type="url"
                v-model="draft.url"
                autocomplete="off"
                :placeholder="draft.id ? '留空保留原地址' : 'https://'"
                maxlength="4096"
            /></label>
            <div class="sub-pair">
              <label
                >解析器<select v-model="draft.parser">
                  <option v-for="(s, k) of data?.parsers" :key="k" :value="k">{{ s }}</option>
                </select></label
              >
              <label
                >间隔（分钟）<input v-model.number="draft.interval" type="number" min="5" max="10080"
              /></label>
            </div>
            <p>匹配后添加到共享订阅。新订阅初始为暂停状态。</p>
          </template>
          <template v-else>
            <strong>{{ draft.title }} {{ draft.year }}</strong>
            <template v-if="modal==='save-draft'">
              <small v-if="draft.source?.length">片源 · {{draft.source.join('、')}}</small>
              <small v-if="draft.rss?.length">订阅站点 · {{draft.rss.join('、')}}</small>
              <small v-if="draft.search?.length">搜索站点 · {{draft.search.join('、')}}</small>
              <small v-if="draft.omitted?.length">未复制 · {{draft.omitted.join('、')}}</small>
            </template>
            <label
              >自定义搜索词<input v-model="draft.keyword" maxlength="120" placeholder="默认使用片名"
            /></label>
            <div v-if="draft.type === 'TV'" class="sub-pair">
              <label
                >季<input
                  v-model.number="draft.season"
                  type="number"
                  :disabled="modal === 'edit'||modal==='save-draft'"
                  min="1"
                  max="999"
              /></label>
              <label
                >起始集<input v-model.number="draft.first" type="number" min="1" max="9999" placeholder="1"
              /></label>
              <label
                >截止集<input v-model.number="draft.last" type="number" min="1" max="9999" placeholder="自动"
              /></label>
            </div>
            <div class="sub-pair">
              <label
                >分辨率<select v-model="draft.quality">
                  <option value="">不限</option>
                  <option v-for="v of data?.qualities" :key="v">{{ v }}</option>
                </select></label
              >
              <label
                >规则组<select v-model.number="draft.group">
                  <option :value="0">默认</option>
                  <option :value="-1">不使用</option>
                  <option v-for="(s, k) of data?.groups" :key="k" :value="Number(k)">{{ s }}</option>
                </select></label
              >
            </div>
            <label v-if="data?.selection">资源选择策略
              <select v-model="strategy" :disabled="busy">
                <option v-for="(name, mode) in strategies" :key="mode" :value="mode">{{ name }}</option>
              </select>
            </label>
            <label class="sub-check"
              ><input type="checkbox" v-model="draft.upgrade" />允许版本升级（洗版）</label
            >
          </template>
          <label
            >包含关键词<input
              v-model="draft.include"
              :maxlength="custom ? 120 : 40"
              :placeholder="custom ? '多个关键词用 | 分隔' : '按原文匹配，例如 HEVC'"
          /></label>
          <label
            >排除关键词<input v-model="draft.exclude" maxlength="120" placeholder="多个关键词用 | 分隔"
          /></label>
          <div class="sub-pair">
            <input v-model="sample" aria-label="样本发布名" placeholder="粘贴发布名" maxlength="500" /><button
              class="alternate"
              :disabled="busy || !sample.trim()"
              @click="save('test')"
            >
              试匹配
            </button>
          </div>
          <small>{{modal==='save-draft'?'草稿保持停用，不改变原订阅。':'试匹配仅检查关键词与分辨率。保存后影响所有用户。'}}</small>
          <button v-if="modal==='save-draft'" class="link" :disabled="busy" @click="dropDraft">删除草稿</button>
          <button
            class="primary"
            :disabled="
              busy || !draft.title.trim() || (custom && (!draft.parser || (!draft.id && !draft.url)))
            "
            @click="save()"
          >
            {{modal==='save-draft'?'保存草稿':'保存订阅'}}
          </button>
        </template>
        <p v-if="result" role="status">{{ result }}</p>
        <p role="alert" v-if="errorText">{{ errorText }}</p>
      </div>
    </ResourceModal>
  </section>
</template>
<style scoped>
.sub-page {
  max-width: 940px;
}
.sub-heading {
  margin-bottom: 6px;
}
.sub-tools {
  font-size: 14px;
  color: var(--quiet);
}
.sub-search {
  position: relative;
  display: flex;
  align-items: center;
  flex: 1 1 170px;
  max-width: 356px;
  min-width: 0;
}
.sub-search svg {
  position: absolute;
  left: 12px;
  pointer-events: none;
}
.sub-search input[type='search'] {
  width: 100%;
  min-height: 40px;
  padding-left: 40px;
  border: none;
  background: var(--wash);
}
.sub-search input::placeholder {
  color: var(--quiet);
}
.summary {
  display: flex;
  gap: 18px;
  align-items: center;
  flex: 1;
  text-align: left;
  min-width: 0;
  min-height: 48px;
  justify-content: flex-start;
}
.summary span:not(.thumb) {
  flex: 1;
  min-width: 0;
}
.summary strong {
  font-size: 16px;
}
.summary small {
  margin-top: 6px;
  display: block;
  text-wrap: pretty;
}
.summary .thumb {
  width: 44px;
  height: 62px;
  object-fit: cover;
  border-radius: 5px;
  flex: none;
}
.summary .thumb.placeholder {
  display: grid;
  place-items: center;
  background: var(--wash);
  color: var(--quiet);
}
.sub-form {
  width: min(460px, 100%);
  display: grid;
  gap: 14px;
  min-width: 0;
}
.sub-form > strong {
  font-size: 19px;
}
.sub-form label {
  display: grid;
  gap: 7px;
  color: var(--quiet);
  min-width: 0;
}
.sub-pair,
.sub-form label.sub-check {
  display: flex;
  gap: 10px;
  align-items: center;
}
.sub-pair label,
.sub-pair input {
  flex: 1;
  min-width: 0;
}
.sub-form p {
  margin: 0;
}
.sub-page :deep(dialog) {
  width: min(510px, calc(100vw - 18px));
}
.sub-page :deep(.follow-body) {
  display: block;
  min-height: 0;
}
</style>
