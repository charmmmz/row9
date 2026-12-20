const units = ['B', 'KB', 'MB', 'GB', 'TB']
const MB = 1024 ** 2
const GB = 1024 ** 3
const TB = 1024 ** 4

const compactNumber = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 1 })
export const digits = (n: number) => compactNumber.format(n)
const gigabytes = (value: number) => (value / GB).toFixed(1) + ' GB'

// Keep the precision of each view. In particular, a shortage must never round down to zero.
export function formatBytes(value?: number, style: 'queue' | 'activity' | 'space' | 'release' | 'difference' = 'queue') {
  if (value == null || !Number.isFinite(value)) return '—'
  const amount = Math.abs(value)
  switch (style) {
    case 'space':
      if (amount >= TB) return (amount / TB).toFixed(2) + ' TB'
      return amount >= GB ? gigabytes(amount) : Math.ceil(amount / MB) + ' MB'
    case 'difference':
      return amount < GB / 10 ? '不到 0.1 GB' : gigabytes(amount)
    case 'release':
      return gigabytes(value)
    case 'activity':
      if (value >= GB) return gigabytes(value)
      return value >= MB ? (value / MB).toFixed(1) + ' MB' : Math.round(value / 1024) + ' KB'
    case 'queue': {
      if (value < 0) return '—'
      const power = Math.min(units.length - 1, Math.floor(Math.log2(Math.max(1, value)) / 10))
      return digits(value / 1024 ** power) + ' ' + units[power]
    }
  }
}
