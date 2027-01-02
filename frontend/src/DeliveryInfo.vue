<script setup lang="ts">
import { computed, ref } from 'vue'
import { ChevronDown } from '@lucide/vue'
import type { DeliveryPlan } from './activity'
import InlineReveal from './InlineReveal.vue'

const props = defineProps<{ plan: DeliveryPlan; compact?: boolean }>()
const foldPaths = computed(() => props.compact && props.plan.directory && props.plan.destination)
const expanded = ref(false)
</script>

<template>
  <dl class="delivery">
    <dt>来源</dt>
    <dd>{{ plan.origin }}</dd>
    <template v-if="!foldPaths && plan.directory">
      <dt>保存位置</dt>
      <dd>{{ plan.directory }}</dd>
    </template>
    <dt>入库方式</dt>
    <dd>
      {{
        plan.method === 'link'
          ? '自动硬链接 · 保留下载源和已有版本'
          : plan.method === 'save'
            ? '仅下载 · 不自动入库'
            : '待核对'
      }}
    </dd>
    <template v-if="!foldPaths && plan.destination">
      <dt>预计位置</dt>
      <dd>{{ plan.destination }}</dd>
    </template>
  </dl>
  <template v-if="foldPaths">
    <button class="inline-toggle paths" type="button" :aria-expanded="expanded" @click="expanded = !expanded">
      文件位置<ChevronDown aria-hidden="true" />
    </button>
    <InlineReveal :open="expanded">
      <dl class="delivery locations">
        <dt>保存位置</dt><dd>{{ plan.directory }}</dd>
        <dt>预计位置</dt><dd>{{ plan.destination }}</dd>
      </dl>
    </InlineReveal>
  </template>
</template>

<style scoped>
.delivery {
  display: grid;
  grid-template-columns: max-content minmax(0, 1fr);
  gap: 10px 18px;
  font-size: 13px;
  line-height: 1.6;
  border-block-start: 1px solid var(--line);
  margin: 12px 0;
  padding: 14px 0 2px;
}
.delivery dt {
  color: var(--quiet);
}
.delivery dd {
  margin: 0;
  overflow-wrap: anywhere;
  text-align: end;
}
.paths {
  justify-content: space-between;
  width: 100%;
  min-height: 44px;
  font-size: 13px;
  color: var(--quiet);
  border-block: 1px solid var(--line);
}
.paths:hover { color: var(--signal) }
.paths svg { width: 15px; height: 15px }
.locations { padding-top: 0; border: 0 }
</style>
