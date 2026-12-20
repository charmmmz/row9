import assert from 'node:assert/strict'
import test from 'node:test'
import { ref } from 'vue'
import { backdrop, imageUrl, previewBackdrop, titleLogo, useLibraryBackdrop } from '../src/artwork.ts'

const item = { key: 'MOV:10', local: true, media_server: 'jellyfin', item_id: 'movie-1' }
const server = '/mediaserver/image?item_id=movie-1&image_type=Backdrop'
const tmdb = 'https://image.tmdb.org/t/p/w1280/scene.jpg'
const proxy = '/tmdb/image?url=' + encodeURIComponent(tmdb)

test('only use title artwork from the selected library copy or the authenticated catalog', () => {
  const local = server.replace('Backdrop', 'Logo') + '&tag=one'
  const online = '/tmdb/logo?kind=MOV&id=10&original=en&lang=zh'
  assert.equal(titleLogo(local, online, new Set()), local)
  assert.equal(titleLogo(undefined, online, new Set()), online)
  const failed = new Set([local])
  assert.equal(titleLogo(local, online, failed), online)
  failed.add(online)
  assert.equal(titleLogo(local, online, failed), '')
  assert.equal(titleLogo(local + '2', online, failed), local + '2')
  assert.equal(titleLogo(server, 'https://untrusted.example/logo.png', failed), '')
  assert.equal(titleLogo(undefined, undefined, failed), '')
})

test('library keeps the media server backdrop when metadata arrives or is already cached', () => {
  const catalog = ref()
  const { art } = useLibraryBackdrop(item, catalog)
  assert.equal(art.value, server)
  catalog.value = { backdrop: tmdb, runtime_minutes: 175 }
  assert.equal(art.value, server)
  assert.equal(useLibraryBackdrop({ ...item, media_server: 'emby', backdrop: tmdb }, catalog).art.value, server)
  assert.equal(backdrop({ ...item, backdrop: tmdb }), proxy, 'other views keep their explicit artwork')
})

test('missing server art can fall back before or after the catalog response', () => {
  for (const cached of [true, false]) {
    const catalog = ref(cached ? { backdrop: tmdb } : undefined)
    const { art, reject } = useLibraryBackdrop(item, catalog)
    assert.equal(art.value, server)
    reject(server)
    if (!cached) {
      assert.equal(art.value, '')
      catalog.value = { backdrop: tmdb }
    }
    assert.equal(art.value, proxy)
    reject(server)
    catalog.value = { backdrop: tmdb.replace('scene', 'new') }
    assert.equal(art.value, proxy)
  }
})

test('failed URLs are skipped once and switching the selected film resets failures', () => {
  const catalog = ref({ backdrop: tmdb })
  const { art, reject } = useLibraryBackdrop({ ...item, backdrop: server }, catalog)
  reject(art.value)
  assert.equal(art.value, proxy)
  reject(art.value)
  assert.equal(art.value, '')
  catalog.value = { backdrop: tmdb }
  assert.equal(art.value, '')
  const next = useLibraryBackdrop({ ...item, key: 'MOV:11', item_id: 'movie-2' }, catalog)
  assert.equal(next.art.value, server.replace('movie-1', 'movie-2'))
  assert.equal(useLibraryBackdrop(item, catalog).art.value, server)
})

test('without a supported local image endpoint only permitted catalog URLs are used', () => {
  const catalog = ref({ backdrop: tmdb })
  for (const change of [{ item_id: '' }, { media_server: 'plex' }, { local: false }]) {
    assert.equal(useLibraryBackdrop({ ...item, ...change }, catalog).art.value, proxy)
  }
  assert.equal(imageUrl('https://example.org/untrusted.jpg'), '')
  assert.equal(useLibraryBackdrop({}, ref({ backdrop: 'https://example.org/untrusted.jpg' })).art.value, '')
})

test('list previews use the shared TMDB rendition without changing media server or detail URLs', () => {
  assert.equal(previewBackdrop({ backdrop: tmdb }), proxy + '&size=w780')
  assert.equal(previewBackdrop({ backdrop: proxy }), proxy + '&size=w780')
  assert.equal(previewBackdrop(item), server)
  assert.equal(previewBackdrop({ image: tmdb, backdrop: tmdb }), '')
  assert.equal(previewBackdrop({ backdrop: 'https://other.org/t/p/original/x.jpg' }), '')
  assert.equal(backdrop({ backdrop: tmdb }), proxy)
})
