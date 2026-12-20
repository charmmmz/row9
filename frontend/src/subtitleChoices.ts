import type { Candidate, Output } from './subtitles'

export const languages = { all: '全部语言', 'zh-CN': '简体中文', 'zh-TW': '繁体中文', en: '英语' }
export const duplicates = { copy: '另存一份', skip: '跳过', ask: '每次询问' }
export type SubtitleDefaults = { language: keyof typeof languages; duplicate: keyof typeof duplicates }
export const defaults: SubtitleDefaults = { language: 'all', duplicate: 'copy' }
export type SaveChoice = 'skip' | 'copy' | 'replace' | ''

export function languageMatches(name: string, value: string) {
  if (value === 'all') return true
  // Provider labels may combine multiple languages. '中文' alone does not specify a script.
  if (value === 'zh-CN') return /简|簡|zh[-_](cn|hans)|\b(chs|hans|simplified)\b|langchs/i.test(name)
  if (value === 'zh-TW') return /繁|zh[-_](tw|hk|hant)|\b(cht|hant|traditional)\b|langcht/i.test(name)
  if (value === 'en') return /英|\b(eng|en|english)\b|langeng/i.test(name)
  return value === name
}

export function filterCandidates(rows: Candidate[], source: string, language: string, format: string) {
  return rows.filter((row) =>
    (!source || (row.source || 'assrt') === source) &&
    (!format || row.format === format) &&
    (language.startsWith('exact:')
      ? row.language === language.slice(6)
      : languageMatches(row.language, language)),
  )
}

export function initialChoice(
  plan: Output | undefined,
  preference: SubtitleDefaults['duplicate'],
): SaveChoice {
  if (!plan?.replace) return 'copy'
  if (preference === 'ask') return ''
  return preference === 'skip' ? 'skip' : 'copy'
}

export function mayWrite(plan: Output | undefined, choice: SaveChoice, confirmed: boolean) {
  return (
    !!plan && (choice === 'copy' || (choice === 'replace' && !!plan.replace && plan.can_replace && confirmed))
  )
}
