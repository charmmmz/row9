import test from 'node:test'
import assert from 'node:assert/strict'
import { detailLogoOffset, detailShade, lineupLayout, readRegion, stillLayout } from '../src/framing.ts'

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

test('detail fits the original still at the top without following face or scene coordinates', () => {
  const regions = [[.54103,0,.90769,.79233], [.15383,.27506,.90494,.79794], [.61538,.26902,.75,.53558], [0,0,1,1]]
  for (const [w,h] of [[320,310],[402,310],[440,390],[660,327],[940,390]]) {
    for (const ratio of [1.35, 16/9, 1600/899, 2.4]) {
      const shot = stillLayout(w,h,ratio,'detail')
      assert.equal(shot.y, 0)
      assert.equal(shot.top, 0)
      assert.equal(shot.right, 0)
      assert.equal(shot.bottom, .21)
      assert.ok(shot.x >= 0 && shot.height <= h + .001)
      assert.ok(Math.abs(shot.x + shot.width - w) < .001)
      assert.ok(shot.width === w || Math.abs(shot.height - h) < .001)
      assert.ok(Math.abs(shot.width / shot.height - ratio) < .0001)
      for (const region of regions) assert.deepEqual(stillLayout(w,h,ratio,'detail',region), shot)
    }
  }
})

test('a phone keeps both edges of Forrest Gump and the full top of A Beautiful Mind', () => {
  const shot = stillLayout(402,310,16/9,'detail',[.15383,.27506,.90494,.79794])
  assert.deepEqual(shot, { width:402, height:226.125, x:0, y:0, left:0, top:0, right:0, bottom:.21 })
  assert.equal(stillLayout(402,310,1600/899,'detail',[.54103,0,.90769,.79233]).y, 0)
})

// Padded face group for the two people in Wild Horse Nine (780 x 439 preview).
const distant = [.26154, .53326, .52821, .79526]

test('detail shading projects the faces into the photo and only breaks a nearby divider', () => {
  const drawer = detailShade(660, 327, 16 / 9, distant)
  const { left, top, right, bottom } = drawer.box
  assert.ok(Math.abs(left - 259.74) < .05 && Math.abs(right - 356.64) < .05)
  assert.ok(Math.abs(top - 207.1) < .05 && Math.abs(bottom - 233.91) < .05)
  assert.match(drawer.style['--fd-shade'], /linear-gradient\(180deg/)
  assert.match(drawer.style['--fd-divider'], /var\(--gutter\)/)
  const phone = detailShade(402, 310, 16 / 9, distant)
  assert.ok(Math.abs(phone.box.left - 402 * 243 / 780) < .01)
  assert.ok(phone.style['--fd-shade'])
  assert.equal(phone.style['--fd-divider'], undefined)
})

test('only a wide overlapping title mark with spare room moves inside its existing slot', () => {
  const { box } = detailShade(334, 314, 16 / 9, distant)
  const slot = { x: 18, y: 75, width: 166, height: 78 }
  const offset = detailLogoOffset(box, slot, 7.5)
  assert.ok(offset < 0 && offset >= -(slot.height - slot.width / 7.5) / 2)
  assert.equal(detailLogoOffset(box, slot, 1.5), 0)
  assert.equal(detailLogoOffset(box, { ...slot, width: 70 }, 7.5), 0)
  assert.equal(detailLogoOffset(box, { ...slot, y: 150 }, 7.5), 0)
  assert.equal(detailLogoOffset(detailShade(660, 327, 16 / 9, distant).box,
    { x: 30, y: 77, width: 298, height: 86 }, 7.5), 0)
})

test('no mask without usable faces, with the whole group below the controls, or before layout', () => {
  for (const raw of [null, '[]', 'bogus', '[0.4,0.5,0.45,0.58]', '[0.4,0.76,0.64,1]']) {
    assert.equal(detailShade(660, 327, 16 / 9, readRegion(raw)), undefined)
  }
  assert.equal(detailShade(0, 0, 16 / 9, distant), undefined)
  const full = detailShade(402,310,16 / 9,[0,0,1,1])
  assert.deepEqual(full.box, { left: 0, top: 0, right: 402, bottom: 226.125 })
})
