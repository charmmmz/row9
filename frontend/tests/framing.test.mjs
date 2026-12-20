import test from 'node:test'
import assert from 'node:assert/strict'
import { detailFocus, lineupLayout, readRegion, stillLayout } from '../src/framing.ts'

test('invalid optional crop metadata does not displace the original image', () => {
  for (const raw of ['', null, '{}', 'null', '[0,0,1]', '[0,1,0,0]', '[1,-1,2,0]', '["0",0,1,1]']) {
    assert.equal(readRegion(raw), undefined)
  }
  assert.deepEqual(readRegion('[0.2,0,0.9,0.8]'), [.2,0,.9,.8])
})

test('credits and profile frame the same square of the portrait, even for low faces', () => {
  for (const size of [52, 60, 80, 86]) {
    const box = stillLayout(size, size, .5, 'portrait', [.125, .5, .875, .875])
    assert.equal(box.width / box.height, .5)
    assert.equal(box.x + box.width * .125, 0)
    assert.equal(box.y + box.height * .5, 0)
    assert.ok(Math.abs(box.y + box.height * .875 - size) < .001)
    assert.equal(box.left + box.right + box.top + box.bottom, 0)
  }
})

test('missing or unsuitable portrait coordinates use a modest upper-center crop', () => {
  for (const region of [undefined, [0,0,1,1], [.3,.2,.4,.25]]) {
    const { width, height, x, y } = stillLayout(60, 60, .5, 'portrait', region)
    assert.deepEqual([width, height, x, y], [60, 120, 0, -24])
  }
  assert.equal(stillLayout(60, 60, 2, 'portrait').x, -30)
})

test('group regions remain visible without distortion in wide, narrow and ticket layouts', () => {
  const ratio = 780 / 439
  for (const [l,t,r,b] of [[.12,.05,.73,.83],[.22,0,.77,.994],[.8,.15,.94,.62],[.08,.06,.9,.9],[0,0,1,1]]) {
    for (const [w,h,mode] of [[1045,228,'lineup'],[682,194,'lineup'],[698,112,'lineup'],
      [164,94,'lineup'],[260,100,'ticket'],[400,225,'cover'],[315,345,'cover']]) {
      const s = stillLayout(w,h,ratio,mode,[l,t,r,b])
      assert.ok(Math.abs(s.width / s.height - ratio) < .0001)
      assert.ok(s.x + l*s.width >= -.001 && s.x + r*s.width <= w+.001)
      assert.ok(s.y + t*s.height >= -.001 && s.y + b*s.height <= h+.001)
    }
  }
})

test('a single face can fill the ticket and a vertically separated group gets side extensions', () => {
  const crop = box => stillLayout(260,100,16/9,'ticket',box)
  const single = crop([.5,.1,.7,.45])
  const group = crop([.2,.01,.65,.95])
  assert.equal(single.width,260)
  assert.ok(group.width < single.width)
  assert.ok(group.x > 0)
  assert.ok(single.y > crop([.5,.5,.7,.9]).y)
  const narrow = x => stillLayout(140,110,16/9,'cover',[x,.2,x+.2,.6])
  assert.ok(narrow(.05).x > narrow(.72).x)
})

test('the lineup gradient follows the actual photo edge and keeps groups inside the row', () => {
  const scenes = [
    [[.32692,.14517,.64692,.67956], false, false],
    [[.02319,.05839,.97244,.95409], true, false],
    [[0,0,1,.7292], true, true],
    [undefined, false, false],
  ]
  for (const [bounds, tight, full] of scenes) {
    const [l,t,r,b] = bounds ?? [.15,.06,.85,.92]
    for (const [w,h] of [[320,94],[402,94],[402,186],[834,94],[960,194],[1472,228]]) {
      const shot = lineupLayout(w, h, 16/9, bounds)
      assert.deepEqual([shot.tight, shot.full], [tight, full])
      assert.ok(Math.abs(shot.width / shot.height - 16/9) < .001)
      assert.ok(shot.x + shot.width >= w - .001)
      assert.ok(shot.x + l * shot.width >= w * .47 - .001 && shot.x + r * shot.width <= w + .001)
      assert.ok(shot.y + t * shot.height >= -.001 && shot.y + b * shot.height <= h + .001)
      if (shot.height < h - .5) assert.ok(shot.top || shot.bottom)
    }
  }
})

test('detail frames the full group between the title, corner controls and action bar', () => {
  for (const region of [[.02,.17,.22,.6], [.77,.03,.99,.48], [.31,.1,.72,.94], [.04,.05,.95,.76], [0,0,1,1]]) {
    const [l,t,r,b] = region
    for (const [w,h] of [[320,310], [393,310], [440,390], [660,327], [940,390]]) {
      for (const ratio of [1.35, 16/9, 2.4]) {
        const crop = stillLayout(w, h, ratio, 'detail', region)
        assert.ok(Math.abs(crop.width / crop.height - ratio) < .0001)
        assert.ok(crop.x + l * crop.width >= Math.min(w * .55, 328) + 7.99)
        assert.ok(crop.x + r * crop.width <= w * .97 + .001)
        assert.ok(crop.y + t * crop.height >= 51.99)
        assert.ok(crop.y + b * crop.height <= h - 96 + .001)
      }
    }
  }
})

test('detail protects the center on a cold cache and leaves other covers unchanged', () => {
  const cold = stillLayout(660, 327, 16/9, 'detail')
  assert.ok(cold.x + cold.width * .37 > 328)
  assert.ok(cold.y + cold.height * .63 <= 231.001)
  const face = [.02,.15,.25,.7]
  const left = stillLayout(660,327,16/9,'detail',face)
  assert.ok(left.x > 0 && left.left > 0)
  assert.equal(stillLayout(660,327,16/9,'cover',face).x, 0)
})

test('a panoramic subject guides the crop while an explicit group always takes priority', () => {
  const scene = [.12239,.19503,.78275,.94156]
  const group = [.11,.12,.89,.75]
  assert.deepEqual(detailFocus(scene,group),group)
  assert.deepEqual(detailFocus([.1,.05,.28,.35]),[.1,.05,.28,.35])
  const focus = detailFocus(scene, readRegion('invalid'))
  for (const [w,h] of [[660,327], [393,310], [320,310]]) {
    const s = stillLayout(w,h,16/9,'detail',focus)
    assert.ok(s.height > h * .8)
    assert.ok(s.x + s.width * .395 > Math.min(.55 * w,328))
    assert.ok(s.x + s.width * .61 < w)
  }
})
