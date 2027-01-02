<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { ArrowUpRight, ChevronDown, LockKeyhole, Mail, MailOpen, PenLine, Star } from '@lucide/vue'
import { request, type Film } from './api'
import type { Activity, Inbox, Ticket } from './activity'
import { activityFilm } from './filmCommands'
import { needsRatingRead, ratingReadRequest, saveTicket } from './movieTicket'
import TicketFace from './TicketFace.vue'
import WatchedRatings from './WatchedRatings.vue'
import InlineReveal from './InlineReveal.vue'
import DoubanConnection from './DoubanConnection.vue'

const props = defineProps<{ item:Activity; card?:boolean; initial?:number; marking?:boolean; opened?:boolean }>()
const emit = defineEmits<{ open:[stars?:number]; details:[film:Film]; saved:[item:Activity,ticket:Ticket]; mark:[] }>()
const base = ref(props.item.ticket!)
const stars = ref(props.initial ?? base.value.stars)
const note = ref(base.value.note)
const scores = ref(!props.card && stars.value > 0)
const connection = ref('')
const sync = ref(false)
const pending = ref('')
const error = ref('')
const saved = ref('')
const conflict = ref(false)
const hovering = ref(0)
const reading = ref(false)
let attempted = false
const film = computed(() => activityFilm(props.item))
const count = computed(() => Array.from(note.value).length)
const dirty = computed(() => stars.value !== base.value.stars || note.value !== base.value.note)
const previous = computed(() => {
  const last = props.item.ticket?.previous
  if (!last) return ''
  const since = Math.max(0,Math.floor((props.item.events[0].time-last)/86400))
  return (since ? '距上次观看 ' + since + ' 天' : '24 小时内重看') +
    (props.item.ticket?.previousStars ? ' · 上次评分 ' + props.item.ticket.previousStars + ' 星' : '')
})
watch(() => props.item.ticket, next => {
  if (!next || pending.value || next.version < base.value.version) return
  if (next.version !== base.value.version) {
    sync.value = false
    saved.value = ''
  }
  if (next.version !== base.value.version && dirty.value) {
    conflict.value = true
    return
  }
  if (!dirty.value) {
    stars.value = next.stars
    note.value = next.note
    base.value = next
  }
})
function choose(n: number) {
  if (props.card) return emit('open',n)
  stars.value = n === stars.value ? 0 : n
  if (stars.value) scores.value = true
  sync.value = false
  error.value = saved.value = ''
}
function changed(id: string) {
  if (connection.value !== id) sync.value = false
  connection.value = id
}
watch([connection, () => props.opened, () => base.value.pullEnabled], () => {
  if (!attempted && connection.value && props.opened && !dirty.value &&
      needsRatingRead(base.value, Date.now()/1000)) void readRating()
})
async function readRating() {
  if (!connection.value || dirty.value || sync.value || pending.value || reading.value || conflict.value) return
  const item = props.item
  const link = connection.value
  const original = base.value
  attempted = reading.value = true
  error.value = saved.value = ''
  try {
    const result = await request<Ticket>('activity/watched/' + item.id + '/pull', undefined,
      ratingReadRequest(original, link))
    if (link !== connection.value || base.value.version > result.version) return
    if (stars.value === original.stars) stars.value = result.stars
    base.value = { ...original, ...result }
    sync.value = false
    emit('saved', item, base.value)
  } catch (e) {
    error.value = (e as Error).message
  } finally { reading.value = false }
}
async function reset() {
  if (pending.value) return
  if (conflict.value) {
    const item = props.item
    pending.value = '载入中…'
    try {
      const data = await request<Inbox>('activity?watched=1&item=' + item.id)
      const next = data.items.find(row => row.id === item.id)
      if (!next?.ticket) throw new Error('没有找到这张观影票根')
      base.value = next.ticket
      emit('saved',next,next.ticket)
    } catch (e) {
      error.value = (e as Error).message
      return
    } finally {
      pending.value = ''
    }
  }
  note.value = base.value.note
  stars.value = base.value.stars
  sync.value = conflict.value = false
  error.value = saved.value = ''
}
async function save() {
  if (pending.value || reading.value || conflict.value || count.value > 140) return
  const item = props.item
  const path = 'activity/watched/' + item.id + '/'
  const link = sync.value && stars.value ? connection.value : undefined
  let stored = false
  error.value = saved.value = ''
  try {
    await saveTicket(base.value, {stars: stars.value, note: note.value}, link, (op, body) => {
      pending.value = op === 'sync' ? '同步中…' : '保存中…'
      return request<Ticket>(path + op, undefined, body)
    }, result => {
      base.value = result
      note.value = result.note
      stars.value = result.stars
      stored = true
      emit('saved',item,result)
    })
    saved.value = link ? '已同步到豆瓣' : '已保存'
  } catch (e) {
    const status = (e as {status?:number}).status
    const uncertain = pending.value === '同步中…' && (!status || status >= 500)
    error.value = (stored ? '票根已保存。' : '') +
      (uncertain ? '未确认同步结果，请先在豆瓣核对评分。' : (e as Error).message)
    if (pending.value === '同步中…') {
      reload.value++
    } else if (status === 409) {
      conflict.value = true
    }
  } finally {
    sync.value = false
    pending.value = ''
  }
}
const reload = ref(0)
</script>
<template>
  <article :class="['journal', {card}]" :aria-label="item.title+'观影票根'">
    <div class="art">
      <button v-if="card" class="opener" :aria-label="'查看票根 · '+item.title" :data-entry="item.id" @click="emit('open')">
        <TicketFace :item="item" />
      </button>
      <template v-else>
        <TicketFace :item="item" large/>
        <div class="sub">
          <button v-if="film" class="film" @click="emit('details',film)">{{ item.original_title || item.title }}<ArrowUpRight /></button>
          <small>{{ item.events[0].detail }}</small>
          <button :disabled="marking" :aria-label="item.unread?'标为已读':'标为未读'" @click="emit('mark')">
            <MailOpen v-if="item.unread"/><Mail v-else/>
          </button>
        </div>
        <p v-if="previous" class="previous">{{ previous }}</p>
      </template>
    </div>
    <div class="review">
      <div class="stars-line">
        <h3 v-if="!card">我的评分</h3>
        <div role="group" class="stars" :aria-label="'给《'+item.title+'》评分'" @pointerleave="hovering=0">
          <button v-for="n in 5" :key="n" :aria-pressed="stars===n" :aria-label="n+' 星'" :disabled="!!pending"
            @pointerenter="$event.pointerType==='mouse' && (hovering=n)" @click="choose(n)">
            <Star :class="{lit:n<=(hovering||stars)}"/>
          </button>
        </div>
      </div>
      <button v-if="card" class="excerpt" @click="emit('open')">
        <PenLine/><span>{{ base.note || '写短评' }}</span>
      </button>
      <template v-else>
        <div v-if="connection && base.pullEnabled" class="personal-score">
          <small v-if="base.checkedAt && !reading">{{ base.personalStars ?
            (base.imported ? '评分来自豆瓣' : '我在豆瓣评了 ' + base.personalStars + ' 星') : '豆瓣暂无个人评分' }}</small>
          <button v-if="base.personalStars && base.personalStars !== stars && !dirty && !reading"
            class="link" :disabled="!!pending" @click="choose(base.personalStars)">采用 {{ base.personalStars }} 星</button>
          <button class="link" :disabled="reading || !!pending || sync || dirty || conflict" @click="readRating">
            {{ reading ? '正在读取豆瓣评分…' : base.checkedAt ? '从豆瓣更新' : '读取豆瓣评分' }}
          </button>
        </div>
        <div class="caption"><h3>我的短评</h3><small><LockKeyhole/>仅自己可见</small></div>
        <textarea v-model="note" aria-label="我的短评" :disabled="!!pending" rows="3"
          @input="saved=''" />
        <small v-if="count>110" :class="{ error:count>140 }">{{ count }} / 140</small>
        <div class="actions">
          <div class="linking">
            <label v-if="connection"><input type="checkbox" v-model="sync" :disabled="!stars||!!pending||reading" />同步到豆瓣</label>
            <DoubanConnection :key="reload" @change="changed" />
          </div>
          <button v-if="dirty||conflict" class="cancel" :disabled="!!pending" @click="reset">{{ conflict?'载入新版本':'取消' }}</button>
          <button class="pill" :disabled="(!dirty&&!sync)||!!pending||reading||conflict||count>140" @click="save">
            {{ pending || (sync ? '保存并同步' : (!dirty && saved || '保存')) }}
          </button>
        </div>
        <p v-if="sync" class="hint">豆瓣标记看过，评分更新为 {{ stars }} 星。短评不上传。</p>
        <p v-else-if="base.sentAt && base.sentStars" class="hint">上次同步到豆瓣 · {{ base.sentStars }} 星</p>
        <p v-if="error" role="alert" class="error">{{ error }}</p>
        <p v-else-if="conflict" role="alert" class="error">票根已有更新，请先复制要保留的短评，再载入新版本。</p>
      </template>
      <button class="scores inline-toggle" :aria-expanded="scores" @click="scores=!scores">平台评分<ChevronDown/></button>
      <div class="extra"><InlineReveal :open="scores"><WatchedRatings :id="item.id"/></InlineReveal></div>
    </div>
  </article>
</template>
<style scoped>
.journal{display:grid;grid-template-columns:minmax(0,1.92fr) minmax(302px,1fr);gap:clamp(25px,4vw,60px);align-items:start;min-width:0;container:journal/inline-size}
.card{display:block}
.opener{display:block;width:100%}
.art,.review{min-width:0}
.sub,.actions,.stars-line,.stars,.caption,.review small,.review label,.scores,.excerpt{display:flex;align-items:center}
.sub{min-height:54px;gap:12px;color:var(--quiet)}
.sub .film{font:700 20px/1.2 var(--latin),var(--serif);color:var(--ink);gap:5px;min-width:0;text-align:left}
.sub button:last-child{margin-left:auto;min-width:40px;min-height:40px}
.sub svg,.scores svg,.excerpt svg{height:16px;width:16px;flex:none}
.previous,.hint,.review small{font-size:13px;color:var(--quiet);line-height:1.5}
.personal-score{display:flex;align-items:center;gap:4px 12px;flex-wrap:wrap;font-size:13px}
.review .personal-score small{margin:0 auto 0 0}
.personal-score button{min-height:38px}
h3,.scores{line-height:1.4;font-family:inherit;font-size:16px;font-weight:620}
.stars-line,.caption,.scores{justify-content:space-between}
.stars button{height:44px;width:clamp(31px,3vw,44px)}
.stars svg{height:69%;width:69%;color:var(--soft);stroke-width:1.6}
.stars .lit{color:var(--red);fill:var(--red)}
.review .caption,.review .scores{border-top:1px solid var(--line);padding-top:18px;margin-top:18px;width:100%}
.review small{gap:5px;margin-left:auto}
.review small svg{width:13px;height:13px}
textarea{display:block;font:inherit;font-size:16px;line-height:1.6;width:100%;background:var(--wash);padding:12px 14px;border:1px solid var(--line);border-radius:12px;margin:12px 0 8px;resize:vertical;color:var(--ink)}
.actions{gap:10px;flex-wrap:wrap;font-size:14px;margin-top:12px}
.actions button{min-height:40px}
.actions .pill{background:var(--ink);color:var(--paper);padding:0 18px;border-radius:99px;font-weight:600}
.actions .pill:disabled{opacity:.55}
.linking{margin-right:auto}
.review label{gap:6px;cursor:pointer;min-height:40px}
.review input{accent-color:var(--red);width:16px;height:16px;appearance:auto}
.hint,.error{margin-top:10px}
.card .review{display:grid;align-items:center;grid-template-columns:auto minmax(0,1fr) auto;gap:0 clamp(8px,2cqw,18px);padding:6px 0 0}
.card .stars button{width:clamp(20px,4.35cqw,28px);height:40px}
.card .stars svg{width:77%;height:auto}
.excerpt,.card .scores{height:40px;min-width:0;gap:5px;color:var(--quiet);font-size:clamp(12px,2.5cqw,14px);font-weight:500;white-space:nowrap}
.excerpt{justify-content:start;position:relative;padding-left:2.5cqw}
.excerpt:before{content:'';width:1px;position:absolute;left:0;height:16px;background:var(--line)}
.excerpt span{overflow:hidden;text-overflow:ellipsis}
.excerpt:hover,.scores:hover{color:var(--signal)}
.card .scores{border:0;padding:0;margin:0}
.extra{grid-column:1/-1}
@container journal (width<780px){
 .journal:not(.card) .art,.journal:not(.card) .review{grid-column:1/-1}
 .journal:not(.card) .stars button{width:clamp(32px,10cqw,44px)}
}
@media(max-width:1000px){
 .journal{grid-template-columns:minmax(0,1fr);gap:7px}
 .card .stars button{width:24px}
}
@container journal (width<355px){.excerpt svg{display:none}.card .stars button{width:20px}}
@media(pointer:coarse){.card .stars button{width:clamp(27px,8.4cqw,42px);height:44px}.card .stars svg{width:68%}}
</style>
