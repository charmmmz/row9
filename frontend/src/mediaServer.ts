function addressUrl(value: string): URL | undefined {
  const address = value.trim()
  if (!address || /[\s\\@?#\u0000-\u001f\u007f]/.test(address)) return
  if (/^https?:/i.test(address) && !/^https?:\/\//i.test(address)) return
  const url = address.includes('://') ? address : 'http://' + address
  if (!/^https?:\/\/[^/]+/i.test(url) || /\/(?:\.|%2e){1,2}(?:\/|$)/i.test(url)) return
  try {
    const parsed = new URL(url)
    if (!parsed.username && !parsed.password && parsed.port !== '0') return parsed
  } catch {
    return
  }
}

// Match the Jellyfin and Emby Web base paths. Do not append credentials.
export function mediaWebUrl(value: string): string {
  const parsed = addressUrl(value)
  if (!parsed) return ''
  const path = parsed.pathname.replace(/\/+$/, '').replace(/\/web(?:\/index\.html)?$/, '')
  return parsed.origin + path.replace(/\/+$/, '') + '/web/index.html'
}

export function trawlDashboardUrl(value: string): string {
  const parsed = addressUrl(value)
  if (!parsed) return ''
  const path = parsed.pathname.replace(/\/+$/, '').replace(/\/dashboard$/, '')
  return parsed.origin + path + '/dashboard'
}

export function sameServerAddress(a: string, b: string) {
  return a.trim().replace(/\/+$/, '') === b.trim().replace(/\/+$/, '')
}

// Give immediate feedback for common mistakes. The server still validates
// the full endpoint, allowed ports and credentials before making any request.
export function mediaTestBlocker(saved: string, server: string): string {
  if (!saved) return '首次配置请先保存服务器地址和凭据，再测试后台连接。'
  const base = addressUrl(saved)
  const next = addressUrl(server)
  if (!next) return '请填写有效的服务器地址。'
  if (!base || base.hostname !== next.hostname || !sameServerAddress(base.pathname, next.pathname))
    return '新主机或路径需先保存才能测试。'
  if (base.protocol === 'https:' && next.protocol === 'http:') return '后台测试不允许从 HTTPS 降级到 HTTP。'
  return ''
}
