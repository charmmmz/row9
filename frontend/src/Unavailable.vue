<script setup lang="ts">
import { computed } from 'vue'
import { useRoute } from 'vue-router'
import { pages, additional, filmSearch, resourceHistory, recentPages } from './pages'
const route = useRoute()
const denied = computed(
  () =>
    [...additional, filmSearch, resourceHistory].some(
      (p) => !p.visible && route.path.split('/')[1] === p.path.slice(1),
    ) || ['/library', '/following', '/activity', '/activity/issues', '/downloads', '/discover'].includes(route.path),
)
</script>
<template>
  <section class="r9-state">
    <em>{{ denied ? 403 : 404 }}</em>
    <h1>{{ denied ? '没有访问权限' : '页面不存在' }}</h1>
    <p>{{ denied ? '当前账号无法访问这个页面。' : '请检查地址，或从最近访问的页面继续。' }}</p>
    <RouterLink class="primary" :to="pages[0].path">返回{{ pages[0].name }}</RouterLink>
    <RouterLink class="link" to="/settings">查看账号</RouterLink>
    <div v-if="!denied && recentPages().length" class="r9-line" aria-label="最近访问">
      <RouterLink v-for="page of recentPages()" :key="page.path" class="link" :to="page.path">{{
        page.name
      }}</RouterLink>
    </div>
  </section>
</template>
