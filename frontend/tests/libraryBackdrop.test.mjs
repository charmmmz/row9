import assert from 'node:assert/strict'
import test from 'node:test'
import { ref } from 'vue'
import { backdrop, cachedLibraryBackdrop, firstBackdrop, imageUrl, previewBackdrop, sizedBackdrop, titleLogo, useLibraryBackdrop } from '../src/artwork.ts'

const item = { key: 'MOV:10', local: true, media_server: 'jellyfin', item_id: 'movie-1' }
const server = '/mediaserver/image?item_id=movie-1&image_type=Backdrop'
const tmdb = 'https://image.tmdb.org/t/p/w1280/scene.jpg'

test('existing tasks request the same TMDB still at the display resolution', () => {
  const source = (size) => imageUrl('https://image.tmdb.org/t/p/' + size + '/sXfN4ir91SfTeoWidIukQWane43.jpg')
  const old = source('w500')
  for (const [pixels, expected] of [[0, 'w500'], [500, 'w500'], [501, 'w780'], [780, 'w780'],
    [781, 'w1280'], [1280, 'w1280'], [791 * 2, 'original']]) {
    assert.equal(sizedBackdrop(old, pixels), source(expected))
  }
  assert.equal(sizedBackdrop(source('original'), 2000), source('original'))
  assert.equal(sizedBackdrop(source('w1280'), 790), source('w1280'))
  assert.equal(sizedBackdrop(old + '&size=w780', 720), source('w780'))
  const preview = source('original') + '&size=w780'
  assert.equal(sizedBackdrop(preview, 720), preview)
  assert.equal(sizedBackdrop(preview, 800), source('w1280'))
  assert.equal(sizedBackdrop(preview, 1920), source('original'))
})

test('large library backdrops retain file identity and version without changing other images', () => {
  const art = server + '&tag=abc-123'
  assert.equal(sizedBackdrop(art, 1600), art)
  for (const [pixels, width] of [[1601, 1920], [2100, 2560], [4096, 3840]]) {
    assert.equal(sizedBackdrop(art, pixels), art + '&size=w' + width)
  }
  for (const url of [art.replace('Backdrop', 'Primary'), art.replace('Backdrop', 'Logo'), art + '&extra=1',
    '/tmdb/logo?kind=MOV&id=10', '/fanart/image?file=still.jpg', imageUrl(tmdb + '?signed=true'),
    '/tmdb/image?url=https://example.org/t/p/w500/scene.jpg', imageUrl(tmdb) + '&size=w500',
    imageUrl(tmdb.replace('w1280', 'w500_and_h282_face')), '/tmdb/image?url=%xy']) {
    assert.equal(sizedBackdrop(url, 3840), url)
  }
})
const proxy = '/tmdb/image?url=' + encodeURIComponent(tmdb)

test('saved Fanart search images use a same-origin filename, never an arbitrary URL', () => {
  const origin = 'https://assets.fanart.tv/fanart/'
  const file = 'some-movie_6afe250c45b14.jpg'
  assert.equal(imageUrl(origin + file), '/fanart/image?file=' + file)
  assert.equal(imageUrl(imageUrl(origin + file)), imageUrl(origin + file))
  for (const url of [origin + '../' + file, origin + 'dir%2F' + file, origin + file + '?key=1',
    origin + 'file.svg', origin.replace('.tv/', '.tv.example/') + file, origin.replace('https:', 'http:') + file]) {
    assert.equal(imageUrl(url), '')
  }
})

test('confirmation skips unsupported and failed stills across review, search and catalog', () => {
  const fanart = 'https://assets.fanart.tv/fanart/movie.jpg'
  const failed = new Set()
  assert.equal(firstBackdrop(failed, 'https://example.org/art.jpg', tmdb), proxy)
  assert.equal(firstBackdrop(failed, fanart, tmdb), imageUrl(fanart))
  failed.add(imageUrl(fanart))
  assert.equal(firstBackdrop(failed, fanart, fanart), '')
  assert.equal(firstBackdrop(failed, fanart, undefined, tmdb), proxy)
  failed.add(proxy)
  assert.equal(firstBackdrop(failed, fanart, proxy, tmdb), '')
})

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

test('a refresh can start with the verified backdrop but never a different copy or list preview', () => {
  const tagged = server + '&tag=one'
  assert.equal(cachedLibraryBackdrop(item, tagged), tagged)
  assert.equal(cachedLibraryBackdrop({ ...item, backdrop: tagged }), tagged)
  assert.equal(cachedLibraryBackdrop({ ...item, backdrop: tmdb }), '')
  assert.equal(cachedLibraryBackdrop({ ...item, item_id: 'movie-2' }, tagged), '')
  for (const other of [server, tagged.replace('Backdrop', 'Logo'), tagged.replace('Backdrop', 'Primary'),
    tagged.replace('movie-1', ''), proxy, 'https://example.org' + tagged]) {
    assert.equal(cachedLibraryBackdrop(item, other), '')
  }
})

test('a cold visit waits for the library, a revisit keeps the visible revision and the next uses its replacement', () => {
  const checking = ref(true)
  const version = ref()
  const visit = () => useLibraryBackdrop({ ...item, backdrop: tmdb }, ref(), version, checking)
  const cold = visit()
  assert.equal(cold.art.value, '')
  version.value = server + '&tag=one'
  checking.value = false
  assert.equal(cold.art.value, version.value)
  checking.value = true
  const warm = visit()
  assert.equal(warm.art.value, version.value)
  version.value = server + '&tag=two'
  checking.value = false
  assert.equal(warm.art.value, server + '&tag=one')
  assert.equal(visit().art.value, version.value)
})

test('a failed cached backdrop can recover from a new revision or fall back to the catalog', () => {
  const checking = ref(true)
  const version = ref(server + '&tag=old')
  const { art, reject } = useLibraryBackdrop(item, ref({ backdrop: tmdb }), version, checking)
  reject(art.value)
  assert.equal(art.value, '')
  version.value = server + '&tag=new'
  checking.value = false
  assert.equal(art.value, version.value)
  reject(art.value)
  assert.equal(art.value, proxy)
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
