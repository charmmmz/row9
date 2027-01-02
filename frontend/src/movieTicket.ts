import type { Ticket } from './activity'

type Draft = Pick<Ticket, 'stars' | 'note'>

export function needsRatingRead(ticket: Ticket, now: number) {
  return ticket.pullEnabled === true && now - (ticket.checkedAt ?? 0) >= 6 * 3600
}

export function ratingReadRequest(ticket: Ticket, connection: string) {
  return { connection, version: ticket.version }
}
type Save = (op: 'ticket' | 'sync', body: Record<string, unknown>) => Promise<Ticket>

// Take one snapshot of the user's approval. The second request can only
// refer to a persisted rating. A failed first request stops the operation.
export async function saveTicket(
  original: Ticket,
  { stars, note }: Draft,
  approval: string | undefined,
  send: Save,
  store: (value: Ticket) => void,
) {
  let ticket = original
  if (original.stars !== stars || original.note !== note) {
    ticket = { ...ticket, ...await send('ticket', { stars, note, version: original.version }) }
    store(ticket)
  }
  if (!approval) return
  if (!Number.isInteger(stars) || stars < 1 || stars > 5 || ticket.stars !== stars || !ticket.version)
    throw new Error('请先确认票根上的评分')
  const result = await send('sync', { stars, version: ticket.version, connection: approval })
  store({ ...ticket, ...result })
}
