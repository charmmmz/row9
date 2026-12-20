import test from 'node:test'
import assert from 'node:assert/strict'
import { readRegion, stillLayout } from '../src/framing.ts'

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
