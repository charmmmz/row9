<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref, watch, defineAsyncComponent } from 'vue'
import { useRoute } from 'vue-router'
import { useQuery } from '@tanstack/vue-query'
import {
  ChevronRight,
  ArrowUpRight,
  LogOut,
  Settings,
  SlidersHorizontal,
  Activity,
  History,
  Folder,
  Download,
  RotateCcw,
  Compass,
  ChevronLeft,
  Sun,
  Clapperboard,
  Film,
  Bell,
  Radio,
  Captions,
  ArrowDown,
  LayoutGrid,
  Check,
  House,
  Palette,
  TvMinimal,
  Type,
} from '@lucide/vue'
import SettingRow from './SettingRow.vue'
import { useSettingsRows } from './settingsRows'
import { session, allowed, request } from './api'
import { canManage, destinations, homeKey, pages } from './pages'
import { appearance, motion, setTheme, preset, density, families, resetAppearance } from './appearance'
import { usePreferences } from './resourceData'
import { weights, type Profile, type ReleasePreference } from './resourceScore'
import SourcePreferenceEditor from './SourcePreferenceEditor.vue'
import Viewing from './Viewing.vue'
import ResourceProfile from './ResourceProfile.vue'
import ResourceModal from './ResourceModal.vue'
import SubtitlePreferences from './SubtitlePreferences.vue'
import { tmdbSummary } from './tmdbPreferences'
import TMDBSettings from './TMDBSettings.vue'
import ReleasePreferences from './ReleasePreferences.vue'
import WatchedPreferences from './WatchedPreferences.vue'
const AppearancePreview = defineAsyncComponent(() => import('./AppearancePreview.vue'))
const preview = ref(false)
const undoAppearance = ref<() => void>()
function restoreDefaults() {
  undoAppearance.value = resetAppearance()
}
function undoReset() {
  undoAppearance.value?.()
  undoAppearance.value = undefined
}
function previewDone(keep: boolean) {
  preview.value = false
  if (keep) undoAppearance.value = undefined
}
const homePages = destinations.filter((page) =>
  ['/discover', '/following', '/library', '/activity', '/resources', '/manage', '/settings'].includes(
    page.path,
  ),
)
const savedHome = ref(homePages.some(page => homeKey(page.path) === session.home) ? session.home! : 'default')
const home = ref(savedHome.value)
const homePreview = computed(() => homePages.find((page) => homeKey(page.path) === home.value) || pages[0])
const homeStatus = ref('')
async function saveHome() {
  pending.value = true
  homeStatus.value = ''
  try {
    const data = await request<{ home: string }>('home', undefined, { home: home.value })
    session.home = savedHome.value = home.value = data.home
    homeStatus.value = '个人首页已保存。已有书签仍会直达原页面。'
  } catch (e) {
    homeStatus.value = (e as Error).message
  } finally {
    pending.value = false
  }
}
const themes = { auto: '跟随系统', light: '浅色', dark: '深色' } as const
const { preferences, save, saving, message, ready, failed, retry } = usePreferences(allowed('资源搜索'))
const { mobile, expanded } = useSettingsRows()
const editingSources = ref(false)
const sourceSummary = computed(() => {
  const value = preferences.value.release
  return [value?.fourKAtmos && '4K · Atmos 优先', value?.groups.join('、')].filter(Boolean).join(' · ') || '未设置'
})
function closeSources() {
  expanded.value = ''
  editingSources.value = false
}
async function saveSources(release: ReleasePreference) {
  if (await save({ release })) closeSources()
}
const device = computed(() => {
  const p = preferences.value.profile
  return p ? [p.device, p.player].join(' · ') : '尚未设置'
})
const family = computed(
  () => families[Number(appearance.dark)][appearance.dark ? appearance.darkPreset : appearance.lightPreset],
)
const layouts = { desktop: '桌面端', mobile: '手机端' } as const
const {
  data: titles,
  refetch: loadTitles,
  error: titleError,
} = useQuery({
  queryKey: ['title-modes'],
  enabled: allowed('资源搜索'),
  staleTime: 0,
  queryFn: ({ signal }) => request<Record<keyof typeof layouts, string>>('resource-titles', signal),
})
const edit = ref(false),
  logout = ref(false),
  pending = ref(false),
  failure = ref('')
async function profile(value: Profile) {
  if (await save({ profile: value })) {
    edit.value = false
    expanded.value = ''
  }
}
async function selectMode(layout: keyof typeof layouts, event: Event) {
  const el = event.target as HTMLSelectElement
  pending.value = true
  failure.value = ''
  try {
    await request('resource-titles', undefined, { layout, mode: el.value })
    await loadTitles()
    expanded.value = ''
  } catch (e) {
    failure.value = (e as Error).message
    el.value = titles.value?.[layout] || ''
  } finally {
    pending.value = false
  }
}
async function signOut() {
  if (pending.value) return
  pending.value = true
  failure.value = ''
  try {
    await request('logout', undefined, {})
    document.documentElement.style.visibility = 'hidden'
    window.location.replace('/login')
  } catch (e) {
    failure.value = (e as Error).message
    pending.value = false
  }
}
const route = useRoute()
const origin = window.location.origin
const canCheck = session.admin || allowed('服务')
const sections = [
  { id: 'appearance', label: '外观与交互', icon: Sun },
  { id: 'viewing', label: '观看与推荐', icon: Clapperboard },
  { id: 'tmdb', label: 'TMDB', icon: Film, hidden: !session.tmdbPreferences },
  { id: 'notifications', label: '通知', icon: Bell, hidden: !session.releaseAlerts && !session.watchedActivity },
  { id: 'subtitles', label: '字幕偏好', icon: Captions, hidden: !allowed('我的媒体库') },
  {
    id: 'downloads',
    label: '下载偏好',
    icon: ArrowDown,
    hidden:
      !allowed('资源搜索') &&
      !allowed('下载管理') &&
      !allowed('媒体整理') &&
      !allowed('系统设置') &&
      !session.admin,
  },
  { id: 'status', label: '连接状态', icon: Radio },
].filter((page) => !page.hidden)
const account = { id: 'account', label: '账号与服务器' }
const current = computed(
  () => [...sections, account].find((page) => page.id === route.query.section) ?? sections[0],
)
watch(current, () => {
  expanded.value = ''
})
const link = (id: string) => ({ path: '/settings', query: id === 'appearance' ? {} : { section: id } })
const checks = { mediaserver: '媒体服务器', downloader: '下载器', indexer: '索引器' }
const results = ref<Record<string, string>>({})
const checking = ref('')
async function check(key: keyof typeof checks) {
  if (!canCheck || checking.value) return
  checking.value = key
  try {
    results.value[key] = (
      await request<{ message: string }>('service-tools', undefined, { section: key })
    ).message
  } catch (error) {
    results.value[key] = (error as Error).message
  } finally {
    checking.value = ''
  }
}
const {
  data: connection,
  error: connectionError,
  refetch: reconnect,
} = useQuery({
  queryKey: ['settings-connection', session.scope],
  enabled: computed(() => current.value.id === 'status'),
  retry: false,
  queryFn: ({ signal }) => request<{ server: string; bound: boolean; name: string }>('viewing', signal),
})
</script>
<template>
  <section class="r9-main settings" :class="{ nested: current.id !== 'appearance' }">
    <aside>
      <h1>设置</h1>
      <RouterLink
        :to="link('account')"
        class="ticket"
        :aria-current="current.id === 'account' ? 'page' : undefined"
        title="账号与服务器"
      >
        <img :src="'/static/img/row9/99.webp'" alt="" />
        <span class="owner"
          ><strong>{{ session.username }}</strong
          ><small>{{ session.admin ? '管理员' : '个人账号' }}</small></span
        >
        <span class="stub" aria-hidden="true">ROW<i>9</i></span>
        <span class="sr-only">账号与服务器</span>
      </RouterLink>
      <div role="navigation" class="settings-links" aria-label="个人设置">
        <RouterLink
          v-for="page in sections"
          :key="page.id"
          :to="link(page.id)"
          :aria-current="current.id === page.id ? 'page' : 'false'"
          :class="{ chosen: current.id === page.id }"
        >
          <component :is="page.icon" />{{ page.label }}
          <span v-if="page.id === 'tmdb'" class="tmdb-summary">{{ tmdbSummary }}</span>
          <ChevronRight class="forward" />
        </RouterLink>
        <template v-if="canManage">
          <small>{{ session.admin ? '管理员' : '管理工具' }}</small>
          <RouterLink to="/manage"
            ><SlidersHorizontal />管理与设置<ChevronRight class="forward"
          /></RouterLink>
          <RouterLink v-if="canCheck" to="/operations"
            ><Activity />{{ session.admin ? '运行与维护' : '服务检查' }}<ChevronRight class="forward"
          /></RouterLink>
        </template>
      </div>
    </aside>
    <div class="detail">
      <div class="heading">
        <RouterLink v-if="current.id !== 'appearance'" to="/settings" class="back" aria-label="返回设置"
          ><ChevronLeft
        /></RouterLink>
        <h2>{{ current.label }}</h2>
        <button v-if="current.id === 'appearance'" class="reset" @click="restoreDefaults">
          <RotateCcw />恢复默认
        </button>
      </div>
      <template v-if="current.id === 'appearance'">
        <p role="status" v-if="undoAppearance">
          已恢复默认外观。<button class="accent" @click="undoReset">撤销恢复</button>
        </p>
        <h3>外观</h3>
        <div class="scenes" role="group" aria-label="主题">
          <button
            v-for="(title, key) of themes"
            :key="key"
            :aria-pressed="appearance.theme === key"
            @click="setTheme(key)"
          >
            <span>
              <img
                :src="
                  key === 'light'
                    ? '/static/img/row9/horizon-light.webp'
                    : '/static/img/row9/horizon-dark.webp'
                "
                alt=""
              />
              <img v-if="key === 'auto'" :src="'/static/img/row9/horizon-light.webp'" class="half" alt="" />
              <Check v-if="appearance.theme === key" aria-hidden="true" />
            </span>
            {{ title }}
          </button>
        </div>
        <h3>首页与浏览</h3>
        <SettingRow
          label="登录后打开"
          :icon="House"
          :summary="home === 'default' ? '默认 · ' + pages[0].name : homePreview.name"
          :changed="home !== savedHome"
          :value="home"
          @restore="home = $event"
          :disabled="pending"
        >
          <label :class="{ 'r9-entry': !mobile }"
            ><span v-if="!mobile">登录后打开</span>
            <select aria-label="登录后打开" v-model="home" :disabled="pending" @change="homeStatus = ''">
              <option value="default">默认 · {{ pages[0].name }}</option>
              <option v-for="page in homePages" :key="page.path" :value="homeKey(page.path)">
                {{ page.name }}
              </option>
            </select>
          </label>
        </SettingRow>
        <div v-if="home !== savedHome && !expanded" class="r9-line">
          <RouterLink :to="homePreview.path" target="_blank" rel="noopener" class="link"
            >预览首页 <ArrowUpRight
          /></RouterLink>
          <button class="primary" :disabled="pending" @click="saveHome">保存个人首页</button>
        </div>
        <p v-if="homeStatus" role="status">{{ homeStatus }}</p>
        <div class="r9-entry">
          列表密度
          <div class="segments" role="group" aria-label="列表密度">
            <button :aria-pressed="!appearance.compact" @click="appearance.compact && density()">标准</button>
            <button :aria-pressed="appearance.compact" @click="!appearance.compact && density()">紧凑</button>
          </div>
        </div>
        <button class="r9-entry" role="switch" :aria-checked="appearance.reduce" @click="motion">
          减少动态效果<span class="switch" />
        </button>
        <RouterLink class="r9-entry" to="/discover?customize=1" v-if="allowed('探索')"
          ><LayoutGrid />定制首页<ChevronRight
        /></RouterLink>
        <SettingRow label="主题配色" :icon="Palette" :summary="family">
          <component :is="mobile ? 'div' : 'details'">
            <summary v-if="!mobile">
              主题配色<span>{{ family }}</span
              ><ChevronRight />
            </summary>
            <div class="skin-list" aria-label="主题配色">
              <button
                v-for="(label, i) in families[Number(appearance.dark)]"
                :key="label"
                :aria-pressed="(appearance.dark ? appearance.darkPreset : appearance.lightPreset) === i"
                @click="preset(i)"
              >
                <span :data-swatch="i" aria-hidden="true"><b>Row 9</b><i></i><i></i><i></i></span>{{ label }}
              </button>
            </div>
            <p>外观在此设备按账号保存。</p>
          </component>
        </SettingRow>
        <button v-if="allowed('探索')" class="r9-entry" @click="preview = true">
          <Compass />在发现页预览<ChevronRight />
        </button>
      </template>
      <template v-else-if="current.id === 'account'">
        <h3>当前账号</h3>
        <div class="r9-entry">
          用户名<small>{{ session.username }}</small>
        </div>
        <div class="r9-entry">
          权限<small>{{ session.admin ? '管理员' : '个人账号' }}</small>
        </div>
        <div class="r9-entry">
          服务器<small>{{ origin }}</small>
        </div>
        <h3>会话</h3>
        <button class="r9-entry accent" @click="logout = true"><LogOut />退出登录</button>
      </template>
      <TMDBSettings v-else-if="current.id === 'tmdb'" />
      <template v-else-if="current.id === 'notifications'">
        <template v-if="session.watchedActivity">
          <h3>观影动态</h3>
          <WatchedPreferences />
        </template>
        <template v-if="session.releaseAlerts">
          <h3>热门上线提醒</h3>
          <ReleasePreferences />
        </template>
      </template>
      <template v-else-if="current.id === 'subtitles'">
        <h3>手动字幕搜索</h3>
        <SubtitlePreferences profile />
      </template>
      <template v-else-if="current.id === 'viewing' || current.id === 'downloads'" :key="current.id">
        <template v-if="current.id === 'viewing'">
          <h3>观看历史</h3>
          <Viewing />
        </template>
        <template v-if="allowed('资源搜索')">
          <h3>{{ current.id === 'viewing' ? '播放' : '资源选择' }}</h3>
          <SettingRow
            v-if="mobile && ready"
            label="播放设备"
            :icon="TvMinimal"
            :summary="device"
            :disabled="saving"
            name="player"
          >
            <ResourceProfile
              inline
              :profile="preferences.profile"
              :busy="saving"
              :error="message"
              @close="expanded = ''"
              @save="profile"
            />
          </SettingRow>
          <button v-else-if="ready" class="r9-entry" @click="edit = true">
            播放设备<small>{{ device }}</small
            ><ChevronRight />
          </button>
          <button class="link" v-if="failed" @click="retry()">重新读取设备设置</button>
          <template v-if="current.id === 'downloads'">
            <SettingRow v-if="ready && session.releasePreferences" label="选源偏好" name="sources"
              :summary="sourceSummary" :icon="SlidersHorizontal" :disabled="saving">
              <SourcePreferenceEditor v-if="mobile && expanded === 'sources'" :value="preferences.release"
                :busy="saving" :error="message" @close="closeSources" @save="saveSources" />
              <button v-else-if="!mobile" class="r9-entry" :disabled="saving" @click="editingSources = true">
                选源偏好<small>{{ sourceSummary }}</small><ChevronRight />
              </button>
            </SettingRow>
            <SettingRow
              v-if="ready"
              label="做种权重"
              :summary="preferences.weight + ' 分'"
              :icon="ArrowDown"
              :disabled="saving"
            >
              <label :class="{ 'r9-entry': !mobile }"
                ><span v-if="!mobile">做种权重</span>
                <select
                  aria-label="做种权重"
                  :value="preferences.weight"
                  :disabled="saving"
                  @change="
                    save({
                      weight: Number(($event.target as HTMLSelectElement).value) as (typeof weights)[number],
                    }).then((ok) => {
                      if (ok) expanded = ''
                    })
                  "
                >
                  <option v-for="v in weights" :value="v" :key="v">{{ v }} 分</option>
                </select>
              </label>
            </SettingRow>
            <template v-if="titles">
              <h3>资源标题</h3>
              <SettingRow
                v-for="(label, key) of layouts"
                :key="key"
                :label="label"
                :icon="Type"
                :disabled="pending"
                :summary="titles[key] === 'release' ? '完整发布名' : '解析规格'"
              >
                <label :class="{ 'r9-entry': !mobile }"
                  ><span v-if="!mobile">{{ label }}</span>
                  <select
                    :aria-label="label"
                    :value="titles[key]"
                    :disabled="pending"
                    @change="selectMode(key, $event)"
                  >
                    <option value="release">完整发布名</option>
                    <option value="specs">解析规格</option>
                  </select>
                </label>
              </SettingRow>
            </template>
            <button v-if="titleError" @click="loadTitles()">重试读取标题偏好</button>
            <p role="alert" v-if="message && !edit && expanded !== 'player'">{{ message }}</p>
          </template>
        </template>
        <template v-if="current.id === 'downloads'">
          <h3>任务与管理</h3>
          <RouterLink class="r9-entry" to="/resources" v-if="allowed('资源搜索')"
            ><History />资源搜索与历史<ChevronRight
          /></RouterLink>
          <RouterLink class="r9-entry" to="/downloads" v-if="allowed('下载管理')"
            ><Download />下载管理<ChevronRight
          /></RouterLink>
          <RouterLink class="r9-entry" to="/files" v-if="allowed('媒体整理')"
            ><Folder />文件与整理<ChevronRight
          /></RouterLink>
          <RouterLink
            class="r9-entry"
            to="/manage?item=download_setting"
            v-if="session.admin || allowed('系统设置')"
            ><Settings />下载设置<ChevronRight
          /></RouterLink>
        </template>
      </template>
      <template v-else-if="current.id === 'status'">
        <h3>当前连接</h3>
        <div class="r9-entry">
          Row 9<small>{{ origin }}</small>
        </div>
        <p v-if="connectionError" role="alert">连接失败 <button @click="reconnect()">重试</button></p>
        <div class="r9-entry" v-else-if="connection">
          {{ connection.server || '媒体服务器' }}
          <small>{{ connection.bound ? connection.name || '账号不可用' : '未绑定' }}</small>
        </div>
        <p v-else><LoadingStatus label="正在读取连接信息" /></p>
        <template v-if="canCheck">
          <h3>服务检查</h3>
          <div v-for="(name, key) of checks" :key="key">
            <button class="r9-entry" :disabled="!!checking" @click="check(key)">
              {{ name }}<small>{{ checking === key ? '测试中…' : '测试连接' }}</small
              ><ChevronRight />
            </button>
            <p v-if="results[key] && checking !== key" role="status">{{ results[key] }}</p>
          </div>
        </template>
      </template>
      <p v-if="failure && !logout" role="alert">{{ failure }}</p>
    </div>
    <AppearancePreview v-if="preview && allowed('探索')" @done="previewDone" />
    <ResourceProfile
      v-if="edit"
      :profile="preferences.profile"
      :busy="saving"
      :error="message"
      @close="edit = false"
      @save="profile"
    />
    <ResourceModal v-if="editingSources" title="选源偏好" :busy="saving" @close="closeSources">
      <SourcePreferenceEditor :value="preferences.release" :busy="saving" :error="message"
        @close="closeSources" @save="saveSources" />
    </ResourceModal>
    <ResourceModal v-if="logout" title="退出登录？" @close="logout = false">
      <p>结束当前账号的浏览器会话，保留个人设置和下载任务。</p>
      <p v-if="failure" role="alert">{{ failure }}</p>
      <div class="r9-line">
        <button class="link" @click="logout = false">取消</button
        ><button class="primary" :disabled="pending" @click="signOut">退出登录</button>
      </div>
    </ResourceModal>
  </section>
</template>
<style scoped>
.skin-list {
  display: grid;
  grid-template-columns: repeat(3, 1fr);
  gap: 12px;
  margin: 18px 0 8px;
}
.skin-list button {
  display: grid;
  gap: 6px;
  justify-content: stretch;
  font-size: 13px;
}
.skin-list span {
  display: grid;
  grid-template-columns: repeat(3, 1fr);
  gap: 5px;
  padding: 12px;
  text-align: left;
  border-radius: 12px;
  border: 1px solid var(--line);
  background: light-dark(#f7f6f1, #181917);
  color: light-dark(#22221f, #eeeae2);
}
.skin-list [data-swatch='1'] {
  background: light-dark(#eaeff1, #162029);
  color: light-dark(#223e4b, #daeaf9);
}
.skin-list [data-swatch='2'] {
  background: light-dark(#eee9e0, #232320);
  color: light-dark(#563d2b, #e6c893);
}
.skin-list b {
  grid-column: 1/-1;
  font: 600 17px Georgia;
}
.skin-list i {
  height: 26px;
  background: currentColor;
  opacity: 0.25;
  border-radius: 3px;
}
.skin-list i:nth-child(3) {
  opacity: 0.42;
}
.skin-list button[aria-pressed='true'] span {
  outline: 2px solid var(--signal);
}
.skin-list button[aria-pressed='true'] {
  color: var(--signal);
}
.settings {
  display: grid;
  grid-template-columns: clamp(230px, 25%, 310px) minmax(0, 1fr);
  gap: clamp(38px, 5vw, 68px);
  padding-block: 8px 68px;
}
.settings aside,
.settings .detail {
  min-width: 0;
}
.settings h1 {
  font-size: clamp(32px, 3.4vw, 42px);
  margin-bottom: 22px;
}
.heading {
  display: flex;
  align-items: center;
  gap: 12px;
  min-height: 44px;
}
.heading h2 {
  font-size: clamp(26px, 2.6vw, 32px);
  margin: 0;
}
.settings h3 {
  display: flex;
  align-items: center;
  gap: 16px;
  margin: 30px 0 10px;
  font-size: 22px;
}
.settings h3:after {
  content: '';
  flex: 1;
  border-top: 1px dashed var(--line);
}
.settings svg {
  width: 18px;
  height: 18px;
  flex: none;
  stroke-width: 1.8;
}
.reset {
  margin-left: auto;
  color: var(--quiet);
  min-height: 44px;
  font-size: 14px;
}
.reset:hover,
.settings summary:hover {
  color: var(--signal);
}
.ticket {
  width: 100%;
  display: flex;
  align-items: center;
  justify-content: flex-start;
  gap: 10px;
  min-height: 96px;
  border-radius: 14px;
  overflow: hidden;
  background: color-mix(in srgb, var(--wash) 82%, var(--paper));
  padding-left: 12px;
  text-align: left;
}
.ticket img {
  width: 23%;
  align-self: flex-end;
  flex: none;
}
.owner {
  display: grid;
  gap: 5px;
  padding: 14px 0;
  min-width: 0;
}
.owner strong {
  font:
    bold 24px/1.15 var(--latin),
    var(--serif);
  text-overflow: ellipsis;
  overflow: hidden;
  white-space: nowrap;
}
.owner small,
.settings :deep(.r9-entry small) {
  font-size: 14px;
  color: var(--quiet);
}
.stub {
  display: grid;
  align-content: center;
  text-align: center;
  align-self: stretch;
  margin-left: auto;
  position: relative;
  width: 54px;
  flex: none;
  color: var(--signal);
  font: 700 10px var(--mono);
  letter-spacing: 1.5px;
}
.stub:before {
  content: '';
  position: absolute;
  inset: 15px auto 15px 0;
  border-left: 1px dashed var(--soft);
}
.ticket {
  position: relative;
}
.ticket:after {
  content: '';
  position: absolute;
  top: 0;
  bottom: 0;
  right: 45px;
  width: 18px;
  background:
    radial-gradient(circle at 50% 0, var(--paper) 9px, transparent 9.5px),
    radial-gradient(circle at 50% 100%, var(--paper) 9px, transparent 9.5px);
}
.stub i {
  font: italic bold 34px/1.15 var(--latin);
}
.stub:after {
  content: '';
  margin: 4px auto 0;
  width: 30px;
  height: 9px;
  background: repeating-linear-gradient(
    90deg,
    currentColor 0 1px,
    transparent 1px 3px,
    currentColor 3px 5px,
    transparent 5px 7px,
    currentColor 7px 8px,
    transparent 8px 12px
  );
}
.settings-links {
  display: grid;
  margin-top: 14px;
}
.settings-links a {
  padding: 12px 16px;
  min-height: 52px;
  gap: 14px;
  justify-content: flex-start;
  font-size: 16px;
  color: var(--quiet);
  font-weight: 500;
  border-radius: 12px;
}
.settings-links a:hover {
  color: var(--ink);
}
.settings-links .chosen {
  background: color-mix(in srgb, var(--wash) 80%, var(--paper));
  color: var(--ink);
  font-weight: 600;
}
.chosen svg,
.ticket:hover .owner strong,
.ticket[aria-current='page'] .owner strong {
  color: var(--signal);
}
.chosen:after {
  content: '';
  width: 7px;
  height: 7px;
  background: var(--signal);
  border-radius: 50%;
  margin-left: auto;
}
.settings-links small {
  border-top: 1px dashed var(--line);
  margin: 22px 0 6px;
  padding: 20px 16px 0;
  letter-spacing: 0.06em;
  color: var(--quiet);
}
.tmdb-summary,
.forward,
.back {
  display: none;
}
.scenes {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: clamp(14px, 1.5vw, 22px);
  margin: 18px 0 38px;
}
.scenes button {
  display: grid;
  grid-template-columns: 1fr;
  gap: 12px;
  font-size: 15px;
  font-weight: 500;
}
.scenes button[aria-pressed='true'] {
  color: var(--signal);
  font-weight: 600;
}
.scenes span {
  position: relative;
  display: block;
  aspect-ratio: 1.64;
  background: var(--wash);
  border-radius: 11px;
  overflow: hidden;
}
.scenes img {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  object-fit: cover;
}
.scenes .half {
  clip-path: polygon(0 0, 57% 0, 43% 100%, 0 100%);
}
.scenes button[aria-pressed='true'] span {
  outline: 2px solid var(--signal);
  outline-offset: 4px;
}
.scenes svg {
  position: absolute;
  bottom: 7px;
  right: 7px;
  width: 23px;
  height: 23px;
  padding: 2px;
  color: white;
  background: #bc401d;
  border-radius: 50%;
  border: 1px solid #fff9;
  stroke-width: 3;
}
.settings :deep(.r9-entry),
.settings summary {
  font-size: 16px;
  min-height: 62px;
  padding: 10px 0;
  font-weight: 500;
}
.settings :deep(.r9-entry small) {
  margin-left: auto;
  text-align: right;
  max-width: 65%;
  font-weight: 400;
}
.settings :deep(.r9-entry svg),
.settings summary svg {
  color: var(--quiet);
}
.settings :deep(.r9-entry small + svg) {
  margin-left: 0;
}
.settings :deep(.r9-entry select) {
  background: transparent;
  color: var(--quiet);
  border: 0;
  padding-inline: 2px;
  max-width: 58%;
  text-align-last: right;
}
.segments {
  display: flex;
  padding: 4px;
  background: var(--wash);
  border-radius: 12px;
}
.segments button {
  padding: 5px 16px;
  border-radius: 9px;
  color: var(--quiet);
  font-size: 14px;
}
.segments [aria-pressed='true'] {
  background: var(--panel);
  box-shadow: 0 2px 5px #0001;
  color: var(--ink);
  font-weight: 600;
}
:deep(.switch) {
  display: flex;
  padding: 3px;
  width: 48px;
  border-radius: 16px;
  background: color-mix(in srgb, var(--ink) 22%, var(--paper));
}
:deep(.switch)::after {
  content: '';
  background: white;
  width: 22px;
  height: 22px;
  box-shadow: 0 1px 5px #0002;
  border-radius: 50%;
}
:deep([aria-checked='true'] .switch) {
  background: var(--signal);
  justify-content: flex-end;
}
.settings summary {
  display: flex;
  gap: 4px;
  cursor: pointer;
  align-items: center;
}
.settings summary::-webkit-details-marker {
  display: none;
}
.settings summary span {
  margin-left: auto;
  font-size: 14px;
  color: var(--quiet);
  font-weight: 400;
}
.settings details {
  border-bottom: 1px solid var(--line);
}
.settings details[open] summary svg {
  transform: rotate(90deg);
}
.sr-only {
  position: absolute;
  width: 1px;
  height: 1px;
  overflow: hidden;
  clip-path: inset(50%);
}
@media (max-width: 760px) {
  .settings {
    display: block;
    position: relative;
  }
  .settings h1 {
    margin-bottom: 16px;
    font-size: 31px;
  }
  .settings h3 {
    font-size: 20px;
    margin-block: 24px 8px;
  }
  .settings:not(.nested) h2,
  .settings.nested aside,
  .settings-links .chosen {
    display: none;
  }
  .settings:not(.nested) .heading {
    position: absolute;
    top: 5px;
    right: 0;
  }
  .settings-links {
    margin: 0;
  }
  .settings:not(.nested) aside {
    display: contents;
  }
  .settings:not(.nested) {
    display: flex;
    flex-direction: column;
    gap: 0;
  }
  .settings-links {
    order: 2;
  }
  .settings-links a {
    font-size: 16px;
    padding-inline: 0;
    min-height: 54px;
    border-radius: 0;
    border-bottom: 1px solid var(--line);
    color: var(--ink);
  }
  .settings-links small {
    padding-left: 0;
    border: none;
  }
  .settings :deep(.r9-entry),
  .settings summary {
    min-height: 54px;
  }
  .settings :deep(.r9-entry select) {
    font-size: 15px;
  }
  .back,
  .forward {
    display: inline-flex;
  }
  .back {
    border-radius: 50%;
    width: 40px;
    height: 40px;
    background: var(--wash);
  }
  .forward {
    margin-left: auto;
  }
  .tmdb-summary { display: inline; margin-left: auto; color: var(--quiet); font-size: 14px; }
  .tmdb-summary + .forward { margin-left: 0; }
  .scenes {
    margin: 16px 0 25px;
    gap: 14px;
  }
  .scenes button {
    font-size: 13px;
    gap: 9px;
  }
  .scenes svg {
    width: 19px;
    height: 19px;
    bottom: 4px;
    right: 4px;
  }
  .ticket img {
    max-width: 78px;
  }
  .skin-list span {
    padding: 8px;
  }
}
</style>
