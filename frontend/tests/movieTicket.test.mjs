import test from 'node:test'
import assert from 'node:assert/strict'
import { needsRatingRead, ratingReadRequest, saveTicket } from '../src/movieTicket.ts'

const ticket = { stars: 4, note: '仅自己可见', version: 1, number: 2 }
const draft = { stars: 5, note: '再次观看' }

test('Reading a personal score requires opt-in, honors freshness and sends no score or review', () => {
  const now = 1798804800
  assert.equal(needsRatingRead(ticket, now), false)
  const enabled = { ...ticket, pullEnabled: true }
  assert.equal(needsRatingRead(enabled, now), true)
  assert.equal(needsRatingRead({ ...enabled, checkedAt: now - 21599 }, now), false)
  assert.equal(needsRatingRead({ ...enabled, checkedAt: now - 21600 }, now), true)
  assert.deepEqual(ratingReadRequest(enabled, 'demo'), { connection: 'demo', version: 1 })
})

test('Local changes and clearing a rating never request sync without confirmation', async () => {
  for (const value of [draft, { ...draft, stars: 0 }, { ...draft, stars: 4 }]) {
    const ops = []
    await saveTicket(ticket, value, undefined, async (op, body) => {
      ops.push(op)
      assert.deepEqual(body, { ...value, version: 1 })
      return { ...body, version: 2 }
    }, result => assert.equal(result.number, 2))
    assert.deepEqual(ops, ['ticket'])
  }
})

test('Only a confirmed star value goes to sync, following the successful local save', async () => {
  const ops = []
  const states = []
  await saveTicket(ticket, draft, 'demo', async (op, body) => {
    ops.push([op, body])
    return op === 'ticket' ? { ...draft, version: 2 } : { ...draft, version: 2, sentStars: 5 }
  }, result => states.push(result))
  assert.deepEqual(ops, [
    ['ticket', { ...draft, version: 1 }],
    ['sync', { stars: 5, version: 2, connection: 'demo' }],
  ])
  assert.equal(states[0].sentStars, undefined)
  assert.equal(states[1].sentStars, 5)
})

test('Do not retry a failed sync, lose the note or publish after a conflict', async () => {
  for (const failure of ['ticket', 'sync']) {
    const ops = []
    const saved = []
    await assert.rejects(saveTicket(ticket, draft, 'demo', async op => {
      ops.push(op)
      if (op === failure) throw new Error('failed')
      return { ...draft, version: 2 }
    }, result => saved.push(result)), /failed/)
    assert.deepEqual(ops, failure === 'ticket' ? ['ticket'] : ['ticket', 'sync'])
    assert.equal(saved[0]?.note, failure === 'ticket' ? undefined : draft.note)
  }
})

test('Reconfirming an existing rating omits both the note and the local write', async () => {
  const ops = []
  await saveTicket(ticket, ticket, 'demo', async (op, body) => {
    ops.push([op, body])
    return ticket
  }, () => {})
  assert.deepEqual(ops, [['sync', { stars: 4, version: 1, connection: 'demo' }]])
  await assert.rejects(saveTicket(ticket, draft, 'demo', async op => {
    assert.equal(op, 'ticket')
    return ticket
  }, () => {}), /确认/)
})
