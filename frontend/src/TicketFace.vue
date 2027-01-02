<script setup lang="ts">
import { computed, ref } from 'vue'
import { Check, RotateCcw } from '@lucide/vue'
import type { Activity } from './activity'
import { imageUrl } from './api'
import Row9Lettering from './Row9Lettering.vue'

const props = defineProps<{item: Activity; large?: boolean}>()
const date = computed(() => new Date(props.item.events[0].time * 1000))
const two = (n: number) => String(n).padStart(2,'0')
const clock = computed(() => two(date.value.getHours()) + ':' + two(date.value.getMinutes()))
const month = computed(() => two(date.value.getMonth()+1))
const day = computed(() => two(date.value.getDate()))
const failed = ref(false)
const poster = ref(false)
const art = computed(() => imageUrl(!failed.value && props.item.backdrop ? props.item.backdrop : props.item.image))
const logo = computed(() => imageUrl(props.item.ticket?.logo))
</script>
<template>
  <span class="wrap" :class="{ large }">
    <span class="ticket">
      <span class="face">
        <img v-if="art && !poster" class="scene" :src="art" :loading="large?'eager':'lazy'" alt=""
          @error="failed || !item.backdrop || item.backdrop===item.image ? poster = true : failed = true" />
        <Row9Lettering class="brand-mark" theme="dark" />
        <span v-if="item.unread" class="unread" aria-label="未读"></span>
        <span v-if="(item.ticket?.number || 0)>1" class="repeat"><RotateCcw/>第 {{ item.ticket?.number }} 次</span>
        <img v-if="logo" class="lettering-art" :src="logo" :loading="large?'eager':'lazy'" alt=""
          @error="($event.target as HTMLImageElement).hidden=true" />
        <span class="meta"><strong>{{ item.title }}</strong><span>{{ [item.year,item.runtime_minutes && item.runtime_minutes + ' 分钟'].filter(Boolean).join(' · ') }}</span></span>
      </span>
      <span class="paper">
        <span class="stamp"><Check/>已看完</span>
        <span class="dates">
          <span class="year">{{ date.getFullYear() }}</span>
          <span class="day">{{ month }}<i>.</i>{{ day }}</span>
          <span class="time">周{{ '日一二三四五六'[date.getDay()] }} · {{ clock }}</span>
        </span>
        <span class="serial" aria-hidden="true"><span/>R9 {{ month }}{{ day }} {{ clock.replace(':','') }}</span>
      </span>
    </span>
  </span>
</template>
<style scoped>
.wrap{display:block;container:face / inline-size;width:100%;min-width:0}
.ticket{
 --stub:24%;--bite:clamp(6px,1.6cqw,13px);
 display:grid;grid-template-columns:minmax(0,1fr) var(--stub);grid-template-rows:clamp(166px,44cqw,370px);
 border-radius:clamp(13px,3cqw,20px);overflow:hidden;width:100%;line-height:1.2;
 mask:radial-gradient(circle at calc(100% - var(--stub)) 0,transparent calc(var(--bite) - .6px),black var(--bite)) top/100% 52% no-repeat,radial-gradient(circle at calc(100% - var(--stub)) 100%,transparent calc(var(--bite) - .6px),black var(--bite)) bottom/100% 52% no-repeat
}
.face{color:#fffaf4;background:#382e2a;position:relative;isolation:isolate;overflow:hidden;display:flex;flex-direction:column;align-items:start;justify-content:end;gap:clamp(10px,2.5cqw,24px);padding:clamp(14px,4cqw,36px)}
.scene,.face:after{position:absolute;inset:0;z-index:-2;width:100%;height:100%;object-fit:cover;object-position:50% 17%}
.face:after{content:'';z-index:-1;background:linear-gradient(90deg,#100f1155,transparent 65%),linear-gradient(0deg,#060608dd,rgba(5,4,9,.43) 32%,transparent 68%),radial-gradient(ellipse at top left,#0006,transparent 58%)}
.brand-mark{position:absolute;top:3cqw;left:4cqw;--lettering-height:clamp(18px,4.4cqw,36px)}
.unread{position:absolute;top:4cqw;left:max(18cqw,60px);background:#ff8055;border:1px solid #fff9;width:8px;height:8px;border-radius:50%}
.lettering-art{width:auto;max-width:78%;max-height:clamp(44px,15cqw,130px);object-fit:contain;object-position:left bottom;filter:drop-shadow(0 2px 3px #0006)}
.meta{display:flex;gap:8px 11px;align-items:baseline;flex-wrap:wrap;font-size:clamp(11px,2.35cqw,16px);font-weight:500;text-align:left;text-shadow:0 1px 4px #0007}
.meta strong{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden;font:700 clamp(17px,3.7cqw,30px)/1.25 var(--serif);overflow-wrap:anywhere}
.meta span{white-space:nowrap}
.repeat{position:absolute;right:3cqw;top:3cqw;color:white;display:flex;align-items:center;gap:4px;background:#12121299;backdrop-filter:blur(12px);padding:5px 8px;border-radius:99px;font-size:clamp(11px,2.1cqw,14px)}
.repeat svg,.stamp svg{width:1em;height:1em;stroke-width:2.4}
.paper{background:linear-gradient(108deg,#ede2d2 0,#f4ebde 20%,#f8f2e8);display:flex;position:relative;flex-direction:column;align-items:center;justify-content:space-between;padding:4.45cqw 0 3.7cqw;white-space:nowrap;color:#332f29}
.paper:before{content:'';position:absolute;top:0;left:1px;height:100%;width:1.5px;background:repeating-linear-gradient(to bottom,#85715595 0 5px,transparent 5px 10px)}
.stamp{display:inline-flex;align-items:center;gap:3px;border:1.5px solid;border-radius:4px;font-size:clamp(10px,2.28cqw,18px);font-weight:720;letter-spacing:.07em;color:#bd4b27;transform:rotate(-7deg);padding:.7cqw 1.2cqw}
.dates{display:flex;flex-direction:column;align-items:center;gap:.95cqw}
.year{font:500 clamp(11px,2.3cqw,18px)/1.25 var(--mono);letter-spacing:.23em;margin-right:-.23em;color:#746858}
.day{font:700 clamp(23px,7.2cqw,55px)/1 'Times New Roman',serif;letter-spacing:-.045em}
.day i{font-style:normal;color:#bd4b27}
.time{font-size:clamp(10px,2.18cqw,16px);font-weight:560;color:#655b4f}
.serial{display:grid;gap:1cqw;width:72%;text-align:center;color:#625647;font:500 clamp(8px,1.86cqw,13px)/1.1 var(--mono);letter-spacing:.03em}
.serial span{height:clamp(14px,3.85cqw,33px);background:repeating-linear-gradient(90deg,#443c30 0 1px,transparent 1px 3px,#443c30 3px 5px,transparent 5px 6px,#443c30 6px 7px,transparent 7px 9px,#443c30 9px 13px,transparent 13px 15px,#443c30 15px 16px,transparent 16px 17px,#443c30 17px 19px,transparent 19px 22px,#443c30 22px 23px,transparent 23px 25px)}
.large .ticket{grid-template-rows:clamp(270px,48cqw,455px)}
@container face (max-width:410px){
 .ticket{--stub:25%;grid-template-rows:clamp(165px,50cqw,200px)}
 .serial{width:79%;letter-spacing:0}
 .paper{padding:5.5cqw 0}
}
@container face (max-width:550px){
 .large .ticket{--height:clamp(79px,23cqw,100px);grid-template-columns:1fr;grid-template-rows:clamp(196px,65cqw,340px) var(--height);
 mask:radial-gradient(circle at 0 calc(100% - var(--height)),transparent 8px,black 9px) left/51% 100% no-repeat,radial-gradient(circle at 100% calc(100% - var(--height)),transparent 8px,black 9px) right/51% 100% no-repeat}
 .large .paper{flex-direction:row;padding:0 5cqw}
 .large .paper:before{left:0;width:100%;height:1.5px;background:repeating-linear-gradient(90deg,#85715595 0 5px,transparent 5px 10px)}
 .large .dates{display:grid;grid-template-columns:auto 1fr;order:-1;gap:5px 0}
 .large .year,.large .day{font:700 clamp(16px,5.5cqw,25px)/1.1 var(--latin);color:#332f29;margin:0;letter-spacing:0}
 .large .year:after{content:'.';color:#bd4b27}
 .large .time{grid-column:1/-1;font-size:13px}
 .large .stamp{font-size:3.5cqw;padding:1.36cqw 2cqw}
 .large .serial{width:26%;font-size:2.6cqw}
 .large .serial span{height:6cqw}
 .large .lettering-art{max-height:22cqw}
 .large .meta{font-size:14px}
 .large .meta strong{font-size:24px}
 .large .face{padding:5cqw}
}
</style>
