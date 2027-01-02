export type SettingValue = string | boolean | string[]
export type SettingField = {
  key: string
  label: string
  kind: string
  options?: Record<string, string>
  configured?: boolean
  required?: boolean
}

export function secret(field: SettingField) {
  return field.kind === 'secret' || field.kind === 'proxy'
}

// Match the affected credentials in studio.config_changes and studio_records.edit.
export function needsCredential(section: string, field: SettingField, changes: Record<string, unknown>) {
  if (field.kind !== 'secret' || !field.configured || changes[field.key]) return false
  if (section === 'site') return field.key === 'COOKIE' && Object.hasOwn(changes, 'SIGNURL')
  if (section === 'userdownloader') return field.key === 'PASSWORD' && ('HOST' in changes || 'PORT' in changes)
  if (section === 'notification') return Object.keys(changes).some(key => /server|url|host|proxy/i.test(key))
  if (section === 'tmdbcache') return 'app.tmdb_domain' in changes
  return ['mediaserver', 'indexer', 'downloader', 'subtitle'].includes(section) &&
    Object.keys(changes).some(key => /(?:host|port|base_url)$/.test(key) && !key.endsWith('web_host'))
}

export function addressSummary(value: string) {
  if (!value.trim()) return '未填写'
  // Never echo pasted credentials or signed parameters in a collapsed row.
  if (/[@?#]/.test(value)) return '请检查地址'
  return (
    value
      .trim()
      .replace(/^https?:\/\//i, '')
      .replace(/\/+$/, '') || '请检查地址'
  )
}

export function fieldSummary(field: SettingField, value: SettingValue) {
  if (secret(field)) {
    if (value === false) return '待停用'
    return value ? '待保存' : field.configured ? '已配置' : field.required ? '必填' : '未配置'
  }
  if (Array.isArray(value)) {
    if (!value.length) return '未选择'
    if (value.length > 2) return '已选 ' + value.length + ' 项'
    return value.map((key) => field.options?.[key] || key).join('、')
  }
  const text = String(value ?? '').trim()
  if (field.kind === 'select' && field.options && Object.hasOwn(field.options, text))
    return field.options[text]
  if (!text) return field.required ? '必填' : '未填写'
  if (['host', 'url'].includes(field.kind) || /^https?:\/\//i.test(text)) return addressSummary(text)
  if (field.kind === 'paths') return text.split(/\r?\n/).filter(Boolean).length + ' 个目录'
  if (field.kind === 'area' || text.length > 60) return '已填写'
  return text
}
