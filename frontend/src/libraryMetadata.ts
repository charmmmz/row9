import type { Catalog } from './filmDetail'
import type { Credit } from './discoverModel'
import type { Film } from './api'

export type LibraryMetadata = Partial<Catalog> & { etag?: string; library_rating?: number }

// Jellyfin controls the cast and its ordering. Only connect a credit to a
// confirmed TMDB identity, never to a lookalike by position or a Jellyfin ID.
function person(local: Credit, online: Credit[]) {
  const matches = online.filter(c => c.role === local.role && (
    local.id.startsWith('name:') ? c.name.trim().toLowerCase() === local.name.toLowerCase() : c.id === local.id
  ))
  if (matches.length !== 1) return local
  const match = matches[0]!
  return { ...local, id: match.id, image: match.image, character: local.character || match.character }
}

export function libraryCatalog(seed: Film, online?: Catalog, local?: LibraryMetadata): Catalog | undefined {
  if (!local) return online
  const people: Credit[] = []
  for (const role of ['creator', 'actor'] as const) {
    const entries = local.people?.filter(p => p.role === role)
    const remote = online?.people ?? []
    people.push(...(entries?.length ? entries.map(p => person(p, remote)) : remote.filter(p => p.role === role)))
  }
  // The server omits blank fields. Retain online-only seasons, recommendations and ratings.
  const catalog = { ...seed, ...online, ...local, people }
  // The library shelf stores counts by season, not the detail page's list of seasons.
  if (!Array.isArray(catalog.seasons)) delete catalog.seasons
  return catalog
}

export function filmPresentation(seed: Film, online?: Catalog, local?: LibraryMetadata, preferCatalog = false): Film {
  const douban = String(seed.tmdbid).startsWith('DB:')
  const first = local || preferCatalog ? online : seed
  const next = local || preferCatalog ? seed : online
  const title = local?.title || first?.title || next?.title || '未命名'
  return {
    ...seed, title, display_title: local || (preferCatalog && online?.title) ? title : seed.display_title,
    original_title: local?.original_title || online?.original_title || seed.original_title,
    image: local?.image || (douban && online?.image) || seed.image || online?.image,
    backdrop: local?.backdrop || seed.backdrop || online?.backdrop,
    year: local?.year || first?.year || next?.year,
    overview: local?.overview || (douban && online?.overview) || first?.overview || next?.overview,
    runtime_minutes: local?.runtime_minutes || first?.runtime_minutes || next?.runtime_minutes,
    genres: local?.genres || (first?.genres?.length ? first.genres : next?.genres),
  }
}
