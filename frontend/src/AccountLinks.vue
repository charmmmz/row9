<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { ArrowUpRight, ChevronRight } from '@lucide/vue'
import { request, session, type Film } from './api'
import { reloadViewing, takeViewingWarning } from './viewingNotices'
import LoadingStatus from './LoadingStatus.vue'
import ConnectionRow from './ConnectionRow.vue'
import ResourceModal from './ResourceModal.vue'
import PersonalDouban from './PersonalDouban.vue'

type MediaLink = {
  server: string; bound: boolean; enabled: boolean; name: string; revision: string
  current?: string; choices?: { id: string; name: string }[]
}
type Trakt = { configured: boolean; connected: boolean; partial: boolean }
type Service = { configured: boolean; version: string; active?: boolean }
const providers = [
  { id: 'mdblist', title: 'MDBList', detail: '多平台评分', field: 'API Key',
    url: 'https://mdblist.com/preferences/#api', help: '在影片详情中显示 IMDb、烂番茄等平台的评分。' },
  { id: 'tmdb', title: 'TMDB', detail: '影视资料与海报', field: 'API Key',
    url: 'https://www.themoviedb.org/settings/api', help: '用于搜索影片、匹配片库和获取海报。更换后部分服务需重启才能生效。' },
  { id: 'assrt', title: 'Assrt', detail: '中文字幕搜索', field: 'API Token',
    url: 'https://assrt.net/usercp.php', help: '用于搜索和下载中文字幕。' },
] as const
type Provider = typeof providers[number]
type Services = Partial<Record<Provider['id'], Service>>
type Links = { media?: MediaLink; trakt?: Trakt; services?: Services; wish?: { configured: boolean; enabled: boolean } }
type Change = 'assign' | 'history' | 'authorize' | 'verify' | 'disconnect' | 'credential'
type Dialog = Change | 'douban' | 'setup'
type Reply = { userCode?: string; trakt?: Trakt; services?: Services; saved?: boolean; warning?: string }
const emit = defineEmits<{ details: [film: Film] }>()
const links = ref<Links>()
const media = computed(() => links.value?.media)
const trakt = computed(() => links.value?.trakt)
const wish = computed(() => links.value?.wish)
const busy = ref(false)
const error = ref('')
const warning = ref(takeViewingWarning())
const dialog = ref<Dialog>()
const choice = ref('')
const userCode = ref('')
const provider = ref<Provider>()
const service = computed(() => provider.value && links.value?.services?.[provider.value.id])
const key = ref('')
const douban = ref('')
const mediaName = computed(() => media.value?.server === 'jellyfin' ? 'Jellyfin' : 'Emby')
const mediaStatus = computed(() => !media.value?.bound ? '未绑定' : media.value.name || '账号不可用')
const canUseDouban = computed(() => !session.accountLinks || (media.value?.bound && media.value.enabled))
const changeNotice = '原来的票根不会转移，个人豆瓣将断开。媒体服务器上的观看记录会保留。'
const titles = computed<Record<Dialog, string>>(() => ({
  assign: mediaName.value, history: '关闭观看历史？', authorize: '连接 Trakt', setup: 'Trakt',
  verify: '完成 Trakt 授权', disconnect: '解除 Trakt 授权？', douban: '豆瓣',
  credential: provider.value?.title || '',
}))

async function checkDouban() {
  if (!session.personalDouban || !canUseDouban.value) return
  try {
    const { state } = await request<{ state: string }>('activity/watched/douban')
    douban.value = state === 'connected' ? '已连接' : state === 'disabled' ? '未启用' : '未连接'
  } catch { douban.value = '暂不可用' }
}

async function load() {
  if (busy.value) return
  busy.value = true
  error.value = ''
  try {
    links.value = session.accountLinks ? await request<Links>('account-links') : {}
    void checkDouban()
  } catch (e) { error.value = (e as Error).message }
  finally { busy.value = false }
}
onMounted(load)

function show(action?: Dialog, item?: Provider) {
  if (busy.value) return
  if (dialog.value === 'douban' && canUseDouban.value) void checkDouban()
  const refresh = Boolean(error.value && !action)
  error.value = ''
  dialog.value = action
  choice.value = media.value?.current ?? ''
  userCode.value = ''
  provider.value = item
  key.value = ''
  if (refresh) void load()
}

async function submit(action: Change) {
  if (busy.value) return
  busy.value = true
  error.value = ''
  try {
    const fields = action === 'assign' ? { mediaUser: choice.value, revision: media.value?.revision } :
      action === 'history' ? { enabled: !media.value?.enabled, revision: media.value?.revision } :
      action === 'credential' ? { service: provider.value?.id, version: service.value?.version, value: key.value.trim() } : {}
    const reply = await request<Reply>('account-links', undefined, { action, confirm: true, ...fields })
    if (reply.saved) {
      reloadViewing(reply.warning)
      return
    }
    if (links.value && reply.trakt) links.value.trakt = reply.trakt
    if (links.value && reply.services) {
      links.value.services = reply.services
      warning.value = reply.warning || ''
    }
    userCode.value = reply.userCode || ''
    dialog.value = userCode.value ? 'verify' : undefined
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    key.value = ''
    busy.value = false
  }
}
</script>

<template>
  <div class="account-links">
    <LoadingStatus v-if="busy && !links" label="正在读取关联账号" />
    <p v-else-if="error && !dialog" role="alert">{{ error }} <button class="link" @click="load">刷新</button></p>
    <template v-if="links">
      <section v-if="media || session.personalDouban">
        <h3>个人账号</h3>
        <ConnectionRow v-if="media" :icon="media.server" :title="mediaName"
          :detail="media.bound && !media.enabled ? '观看历史已关闭' : '观看记录与续播'"
          :status="mediaStatus" @click="show('assign')" />
        <ConnectionRow v-if="session.personalDouban" icon="douban" title="豆瓣" detail="我的想看与评分"
          :status="canUseDouban ? douban : '未连接'" @click="show('douban')" />
      </section>
      <section v-if="session.admin && trakt">
        <h3>共享服务</h3>
        <ConnectionRow icon="trakt" title="Trakt" detail="个性化推荐"
          :status="trakt.connected ? '已授权' : trakt.partial ? '需重新授权' : trakt.configured ? '未授权' : '未配置'"
          @click="show(trakt.connected || trakt.partial ? 'disconnect' : trakt.configured ? 'authorize' : 'setup')" />
        <ConnectionRow icon="douban" title="豆瓣追更" detail="按想看片单自动订阅"
          :status="!wish ? '' : !wish.configured ? '未配置' : wish.enabled ? '已开启' : '已关闭'"
          :to="wish && !wish.configured ? '/manage?item=douban' : '/manage?item=douban&wish=1'" />
        <template v-for="item in providers" :key="item.id">
          <ConnectionRow v-if="links.services?.[item.id]" :icon="item.id" :title="item.title" :detail="item.detail"
            :status="links.services[item.id]?.configured ? '已配置' : '未配置'" @click="show('credential', item)" />
        </template>
      </section>
      <p v-if="warning" role="alert">{{ warning }}</p>
    </template>

    <ResourceModal v-if="dialog" :title="titles[dialog]" :busy="busy" @close="show()">
      <div class="link-dialog">
        <template v-if="dialog === 'douban'">
          <PersonalDouban v-if="canUseDouban" @details="show(); emit('details', $event)" />
          <template v-else>
            <p>{{ media?.bound ? '开启观看历史后，就能连接豆瓣。' : '先绑定观看账号，再连接豆瓣。' }}</p>
            <button v-if="media" class="link" @click="show('assign')">查看 {{ mediaName }} 账号<ChevronRight /></button>
          </template>
        </template>
        <template v-else-if="dialog === 'assign' && media">
          <label v-if="media.choices">观看账号
            <select v-model="choice" :disabled="busy" aria-label="选择观看账号">
              <option value="">不绑定</option>
              <option v-if="media.current && !media.choices.some(user => user.id === media?.current)"
                :value="media.current" disabled>原账号不可用</option>
              <option v-for="user in media.choices" :key="user.id" :value="user.id">{{ user.name }}</option>
            </select>
          </label>
          <div v-else class="r9-entry">观看账号<small>{{ mediaStatus }}</small></div>
          <template v-if="media.choices && choice !== media.current">
            <p>{{ media.bound ? changeNotice : '使用这个账号的观看记录、收藏和推荐。' }}</p>
            <div class="actions">
              <button :disabled="busy" @click="show()">取消</button>
              <button class="submit" :disabled="busy" @click="submit('assign')">
                {{ busy ? '保存中…' : !choice ? '解除绑定' : media.bound ? '确认更换' : '确认绑定' }}
              </button>
            </div>
          </template>
          <template v-else>
            <button v-if="media.bound" class="r9-entry" role="switch" :aria-checked="media.enabled"
              :disabled="busy || (!media.enabled && !media.name)" @click="media.enabled ? show('history') : submit('history')">
              使用观看历史<span class="switch"></span>
            </button>
            <p v-if="media.bound && !media.name">暂时无法读取当前账号，请检查媒体服务器。</p>
            <p v-else-if="!media.bound && !media.choices">请联系管理员分配观看账号。</p>
            <p v-else-if="media.choices && !media.choices.length">没有可分配的账号，请检查服务器或用户分配。</p>
            <RouterLink v-if="media.choices" to="/manage?item=users" class="link">管理所有用户<ChevronRight /></RouterLink>
          </template>
        </template>
        <template v-else-if="dialog === 'credential' && provider && service">
          <p>{{ provider.help }}</p>
          <p v-if="service.active === false">当前使用其他字幕源。保存令牌不会切换字幕源。</p>
          <form @submit.prevent="submit('credential')">
            <label class="field">
              {{ service.configured ? '新的 ' : '' }}{{ provider.field }}
              <input v-model="key" type="password" autocomplete="new-password" :spellcheck="false" autocapitalize="none"
                :placeholder="'输入 ' + provider.field" maxlength="4096" :disabled="busy" required />
            </label>
            <div class="actions">
              <a :href="provider.url" target="_blank" rel="noopener noreferrer" class="link">获取{{ provider.id === 'assrt' ? '令牌' : '密钥' }}<ArrowUpRight /></a>
              <button class="submit" :disabled="busy || !key.trim()">{{ busy ? '保存中…' : service.configured ? '替换并保存' : '保存' }}</button>
            </div>
          </form>
        </template>
        <template v-else-if="dialog === 'setup'">
          <p>先填写 Trakt 的 Client ID，再用设备码授权。</p>
          <RouterLink class="link" to="/manage?item=trakt&edit=1">配置 Trakt<ChevronRight /></RouterLink>
        </template>
        <template v-else>
          <p v-if="dialog === 'history'">关闭后将无法查看原来的票根，个人豆瓣也会断开。{{ mediaName }} 中的观看记录会保留。</p>
          <p v-if="dialog === 'disconnect'">这台服务器将停止获取 Trakt 推荐，客户端配置会保留。</p>
          <p v-if="dialog === 'authorize'">获取设备码后，在 Trakt 上授权这台服务器读取推荐。</p>
          <template v-if="dialog === 'verify'">
            <p>在 Trakt 输入设备码并授权，再回到这里确认。</p>
            <strong class="code">{{ userCode }}</strong>
            <a href="https://auth.trakt.tv/activate" target="_blank" rel="noopener noreferrer" class="link">打开 Trakt<ArrowUpRight /></a>
          </template>
          <div class="actions">
            <button v-if="dialog === 'verify'" :disabled="busy" @click="submit('authorize')">重新获取</button>
            <button :disabled="busy" @click="show()">取消</button>
            <button class="submit" :disabled="busy" @click="submit(dialog)">
              {{ busy ? '处理中…' : dialog === 'history' ? '确认关闭' : dialog === 'authorize' ? '获取设备码' :
                dialog === 'verify' ? '已完成授权' : '确认解除' }}
            </button>
          </div>
        </template>
        <p v-if="error" role="alert">{{ error }}</p>
      </div>
    </ResourceModal>
  </div>
</template>

<style scoped>
.account-links {min-width:0}
.account-links section {margin-top:26px}
.account-links h3 {display:flex;align-items:center;gap:14px;font-size:17px;margin:0 0 8px}
.account-links h3:after {content:'';flex:1;border-bottom:1px dashed var(--line)}
.account-links p {font-size:14px;line-height:1.65;color:var(--quiet)}
.account-links > p {margin:10px 0}
.link-dialog,.link-dialog form {display:grid;gap:16px;min-width:0}
.link-dialog {width:min(430px,calc(100vw - 76px));max-width:100%}
.link-dialog label,.actions,.link {display:flex;align-items:center;gap:10px}
.link-dialog select {margin-left:auto;max-width:70%;font-size:16px;background:var(--wash);padding:10px 12px;border-radius:10px}
.link-dialog label.field {align-items:stretch;flex-direction:column}
.field input {border-radius:10px;background:var(--wash);font-size:16px;padding:12px;min-width:0}
.link-dialog svg {width:16px;height:16px}
.link {font-size:14px;min-height:40px;gap:6px}
.actions {justify-content:flex-end;flex-wrap:wrap;gap:18px;font-size:15px}
.actions .link {margin-right:auto}
.actions button {min-height:42px}
.submit {background:var(--ink);color:var(--paper);padding:0 18px;border-radius:99px}
.code {font-size:27px;letter-spacing:4px;user-select:all}
@media(max-width:550px){.link-dialog {width:auto}}
</style>
