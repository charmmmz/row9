<script setup lang="ts">
import { ref, computed, watch, nextTick, onMounted, onUnmounted, onErrorCaptured } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { Search, RotateCcw, CloudOff, LockKeyhole } from '@lucide/vue'
import { allowed, session, validFilmId, type Film } from './api'
import { pages } from './pages'
import { useActivityCount } from './data'
import { useFeedback } from './feedback'
import FilmDetail from './FilmDetail.vue'
import { provideFilmFeed } from './filmDetail'
import Palette from './Palette.vue'
import { appearance, applyAppearance, setTheme } from './appearance'
import { provideQueue } from './queue'
import DownloadFloat from './DownloadFloat.vue'
import TonightDraw from './TonightDraw.vue'
import DiscoverMenu from './DiscoverMenu.vue'
import Row9Lettering from './Row9Lettering.vue'

import { syncTMDBPreferences } from './tmdbPreferences'

syncTMDBPreferences()
const route = useRoute()
const router = useRouter()
provideFilmFeed()
const { open: queueOpen } = provideQueue()
const filmPanel = ref<InstanceType<typeof FilmDetail>>()
const nav = ref<HTMLElement>()
const dialog = ref<HTMLDialogElement>()
const nested=ref<HTMLDialogElement>()
const nestedOpen=ref(false)
const tonight = ref(false)
const detailContext=ref<Film>()
function closeNested(){
  nested.value?.close()
  nestedOpen.value=false
}
async function manageFilm(item:Film){
  if(!allowed('订阅管理'))return
  if(nestedOpen.value)closeNested()
  else openFilm(item)
  await nextTick()
  filmPanel.value?.manageSubscription()
}
const mode = computed(() => (appearance.dark ? 'dark' : 'light'))
const online = ref(navigator.onLine)
const expired = ref(false)
const unconfirmed = ref(false)
const broken = ref(false)
function warnUnconfirmed() {
  unconfirmed.value = true
}
onErrorCaptured((error) => {
  console.error(error)
  broken.value = true
  return false
})
function reloadPage() {
  window.location.reload()
}
function network() {
  online.value = navigator.onLine
}
function expire() {
  if (expired.value) return
  try {
    const path = route.fullPath
    sessionStorage.setItem('row9:return', JSON.stringify({ scope: session.scope, path }))
  } catch {}
  expired.value = true
  queueOpen.value = false
  close()
}
const system = matchMedia('(prefers-color-scheme:dark)')
applyAppearance()
const { data: activity } = useActivityCount()
const { error: feedbackError, undoToken, pending, hide, undo } = useFeedback()
const panel = ref<'search' | 'detail'>()
const fromSearch = ref(false)
let searchFocus: HTMLElement | undefined
let searchOffset = 0
const selected = ref<Film>()
const startFull = ref(false)
let resourceOrigin: { path: string; position: number; film: Film; full: boolean } | undefined
const origin = ref('')
const context = ref<Film>()
const active = computed(() => route.path === '/library/subtitles' ? '/library' : route.path)
const inActivity = computed(() => ['/activity', '/activity/issues', '/downloads'].includes(active.value))
const observer = new ResizeObserver(positionPill)
function positionPill() {
  const el = nav.value
  const current = el?.querySelector<HTMLElement>('[aria-current="page"]')
  if (!el) return
  if (!current) {
    el.style.setProperty('--pill-width', '0px')
    return
  }
  el.style.setProperty('--pill-x', current.offsetLeft + 'px')
  el.style.setProperty('--pill-width', current.offsetWidth + 'px')
}
watch(
  () => activity.value?.unread,
  () => nextTick(positionPill),
)
watch(active, () => {
  // Only the matching browser-history entry may reopen a film. Keep no hidden
  // detail component, playback requests or film data in browser storage.
  const state = window.history.state
  const results = route.path.startsWith('/resources/')
  const resume = resourceOrigin?.path === route.fullPath && resourceOrigin.position === state?.position
    ? resourceOrigin : undefined
  if (!results) resourceOrigin = undefined
  else if (panel.value === 'detail' && filmPanel.value && state?.returnToWork && state.returnToWork === state.back) {
    const { film, full } = filmPanel.value.entry()
    resourceOrigin = { path: state.back, position: state.position - 1, film, full }
  }
  queueOpen.value = false
  tonight.value = false
  broken.value = false
  unconfirmed.value = false
  context.value = undefined
  close()
  if (resume) openFilm(resume.film, '', resume.full)
  nextTick(positionPill)
})
function show(type: 'search' | 'detail') {
  queueOpen.value = false
  panel.value = type
  nextTick(() => {
    if (panel.value !== type) return
    if (!dialog.value?.open) dialog.value?.showModal()
    dialog.value
      ?.querySelector<HTMLElement>(type === 'search' ? 'input' : '.close')
      ?.focus({ preventScroll: true })
  })
}
function openTonight() {
  queueOpen.value = false
  tonight.value = true
}
function openFilm(film: Film, section = '', full = false) {
  // A ticket stays behind the native detail dialog so closing it returns to the same draw.
  if (panel.value === 'search') {
    fromSearch.value = true
    searchFocus = document.activeElement instanceof HTMLElement ? document.activeElement : undefined
    searchOffset = dialog.value?.querySelector('.matches')?.scrollTop ?? 0
  }
  closeNested()
  detailContext.value=film
  selected.value = film
  startFull.value = full
  origin.value = section
  show('detail')
}
async function returnToSearch() {
  if (!fromSearch.value) return
  panel.value = 'search'
  fromSearch.value = false
  await nextTick()
  if (panel.value !== 'search') return
  const list = dialog.value?.querySelector('.matches')
  if (list) list.scrollTop = searchOffset
  const target = searchFocus?.isConnected ? searchFocus : dialog.value?.querySelector('input')
  target?.focus({ preventScroll: true })
  searchFocus = undefined
}
// Consume a bookmarked film once. The panel uses the same authorized APIs as a search result.
watch(
  () => route.query.film,
  (id) => {
    if (typeof id !== 'string' || !validFilmId(id)) return
    if (!['探索', '我的媒体库', '资源搜索', '订阅管理', '下载管理', '媒体整理'].some(allowed)) return
    const type = route.query.kind === 'TV' ? 'TV' : 'MOV'
    openFilm({ key: type + ':' + id, tmdbid: id, type, title: '' })
    router.replace({ query: { ...route.query, film: undefined, kind: undefined } })
  },
  { immediate: true },
)
function close() {
  closeNested()
  // Release the native focus trap before the next shortcut or navigation.
  dialog.value?.close()
  panel.value = undefined
  fromSearch.value = false
  searchFocus = undefined
}
async function dismissFilm() {
  if (!selected.value) return
  if (await hide(selected.value, origin.value)) close()
}
function toggleTheme() {
  setTheme(mode.value === 'dark' ? 'light' : 'dark')
}
function keys(e: KeyboardEvent) {
  if (
    expired.value ||
    e.isComposing ||
    e.defaultPrevented ||
    document.querySelector('dialog[open]:not(.quick):not(.drawer)')
  )
    return
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
    e.preventDefault()
    if(nestedOpen.value)closeNested()
    else if(panel.value==='detail'){
      nestedOpen.value=true
      nextTick(()=>{
        if(!nestedOpen.value)return
        nested.value?.showModal()
        nested.value?.querySelector('input')?.focus()
      })
    }
    else if (panel.value === 'search') close()
    else if (!panel.value) show('search')
  }
}
onMounted(() => {
  document.addEventListener('keydown', keys)
  window.addEventListener('online', network)
  window.addEventListener('offline', network)
  window.addEventListener('row9:expired', expire)
  window.addEventListener('row9:write-unconfirmed', warnUnconfirmed)
  system.addEventListener('change', applyAppearance)
  observer.observe(nav.value!)
  positionPill()
})
onUnmounted(() => {
  observer.disconnect()
  document.removeEventListener('keydown', keys)
  window.removeEventListener('online', network)
  window.removeEventListener('offline', network)
  window.removeEventListener('row9:expired', expire)
  window.removeEventListener('row9:write-unconfirmed', warnUnconfirmed)
  system.removeEventListener('change', applyAppearance)
})
</script>

<template>
  <section class="r9-state r9-expired" v-if="expired">
    <LockKeyhole aria-hidden="true"/>
    <h1>登录已过期</h1>
    <p>用同一账号重新登录，可返回刚才的页面。</p>
    <a class="primary" href="/login">重新登录</a>
  </section>
  <template v-else>
    <header class="mast">
      <div class="frame mast-inner">
        <RouterLink class="brand" :to="pages[0].path" aria-label="Row 9 首页">
          <Row9Lettering :theme="mode" />
        </RouterLink>
        <nav ref="nav" aria-label="主导航">
          <template v-for="(page, n) in pages" :key="page.path">
            <button
              v-if="n === Math.floor(pages.length / 2)"
              class="phone-search"
              aria-label="搜索与命令"
              @click="show('search')"
            >
              <Search />
            </button>
            <RouterLink
              :to="page.path"
              :aria-current="page.path === active || (page.path === '/activity' && inActivity) ? 'page' : undefined"
            >
              <component :is="page.icon" />{{ page.name }}
              <sup
                v-if="page.path === '/activity' && activity?.unread"
                :aria-label="activity.unread + ' 条未读'"
                >{{ activity.unread > 99 ? '99+' : activity.unread }}</sup
              >
            </RouterLink>
          </template>
        </nav>
        <div class="tools" :class="{ 'lib-tools': active === '/library' }">
          <button class="find" aria-keyshortcuts="Control+k Meta+k" @click="show('search')"><Search />搜索</button>
          <span id="library-tools"></span>
          <DownloadFloat v-if="allowed('下载管理') && active !== '/downloads'" />
          <DiscoverMenu @draw="openTonight" @details="openFilm" @open="queueOpen = false" />
        </div>
      </div>
    </header>
    <TonightDraw v-if="tonight" @close="tonight = false" @details="openFilm" />
    <main class="frame">
      <div class="r9-offline" role="status" v-if="!online">
        <CloudOff />网络已断开，修改暂时无法提交。
        <button class="link" @click="network">重新检查</button>
      </div>
      <div class="r9-offline" role="alert" v-else-if="unconfirmed">
        操作结果未确认，请先核对任务状态。
        <button class="link" @click="reloadPage">重新载入</button>
        <button class="link" @click="unconfirmed = false">关闭</button>
      </div>
      <section class="r9-state" v-if="broken">
        <h1>页面暂时无法显示</h1>
        <button class="primary" @click="reloadPage">重新载入</button>
        <a href="/" class="link">返回首页</a>
      </section>
      <RouterView v-else v-slot="{ Component }">
        <component :is="Component" @manage="manageFilm" @details="openFilm" @select="context = $event" />
      </RouterView>
    </main>
    <Transition name="toast">
      <div v-if="(undoToken || feedbackError) && panel !== 'detail'" class="toast">
        <span v-if="feedbackError" role="alert">{{ feedbackError }}</span>
        <button v-if="undoToken" :disabled="pending" @click="undo"><RotateCcw />撤销隐藏</button>
      </div>
    </Transition>
    <dialog
      ref="dialog"
      :class="{ drawer: panel === 'detail', quick: panel === 'search' }"
      @cancel.prevent="panel === 'detail' ? filmPanel?.back() : close()"
      @click.self="close"
      :aria-label="panel === 'detail' ? '影片详情' : panel === 'search' ? '搜索与命令' : ''"
    >
      <Palette
        v-if="panel === 'search' || fromSearch"
        v-show="panel === 'search'"
        :context="context"
        @manage="manageFilm"
        @close="close"
        @details="openFilm"
        @theme="toggleTheme"
      />
      <FilmDetail
        v-if="panel === 'detail' && selected"
        :return-to-search="fromSearch"
        @back-to-search="returnToSearch"
        ref="filmPanel"
        :key="selected.key"
        :film="selected"
        :full="startFull"
        @target="detailContext=$event"
        :dismissible="!!origin && allowed('探索')"
        :message="feedbackError"
        :pending="pending"
        :start="
          selected.initialTab ?? (route.path === '/following' && selected.type === 'TV'
            ? '季集'
            : route.path === '/library'
              ? '版本与文件'
              : inActivity && !selected.originTaskId
                ? '任务记录'
                : '概览')
        "
        @close="close"
        @dismiss="dismissFilm"
      />
    </dialog>
    <dialog ref="nested" v-if="nestedOpen" class="quick" aria-label="作品命令" @cancel.prevent="closeNested" @click.self="closeNested">
      <Palette :context="detailContext" @manage="manageFilm" @close="closeNested" @details="openFilm" @theme="toggleTheme"/>
    </dialog>
  </template>
</template>
