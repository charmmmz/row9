// SPDX-License-Identifier: AGPL-3.0-only
// Mount next to TRAWL 2.0.1's index.ts. Start the stock API and lease one of
// its browsers directly, without entering the scrape or session pipelines.
import { lookup } from "node:dns/promises"
import { isIPv4 } from "node:net"
import { closeTemporaryContext, toPlaywrightProxy } from "@trawl/browser"
import type { BrowserContext, Route, Response as PageResponse } from "playwright-core"
import { ready } from "./index"
import { getDeps } from "./deps"
import { PublicEgressProxy } from "./public-egress"
import { connectTunnel } from "./proxy/upstreamTunnel"
import { DNS_RESOLVER, DNS_SERVERS } from "./config"
import { createInstanceLookup } from "./dns"

const selectors = new Map([
  ["https://1337x.to", 'tr td[class^="coll-1"] a[href^="/torrent/"]'],
  ["https://uindex.org", 'table.sr-table a[href^="/details.php?id="]'],
  ["https://www.torrentdownload.info", 'table.table2 div.tt-name > a[href^="/"]'],
])
const wall =
  /cf-chl-|_cf_chl_opt|\/cdn-cgi\/challenge|cf-turnstile|challenges\.cloudflare\.com|g-recaptcha|h-captcha|<title[^>]*>\s*(just a moment|attention required|verify you are human)/i
const verification = "manual_verification_required"
const dns =
  DNS_RESOLVER === "system"
    ? (name: string) => lookup(name, { all: true })
    : createInstanceLookup(DNS_RESOLVER, undefined, DNS_SERVERS)

async function privateAddress(service: string) {
  if (!isIPv4(service) && !/^[A-Za-z][\w-]*$/.test(service)) throw Error("Invalid Docker service")
  const peers = new Set((await lookup(service, { all: true, family: 4 })).map((item) => item.address))
  const [peer] = peers
  if (peers.size !== 1 || !/^(10\.|172\.(1[6-9]|2\d|3[01])\.|192\.168\.)/.test(peer))
    throw Error("Expected a unique private IPv4 address")
  return peer
}

// Validate destinations at connection time, including redirects. TRAWL's
// public egress guard also rejects private and mixed public/private answers.
function siteEgress(host: string) {
  const ips = new Set<string>()
  return new PublicEgressProxy({
    lookup: async (name) => {
      if (name !== host) throw Error("Other origin")
      const answers = await dns(name)
      for (const answer of answers) ips.add(answer.address)
      return answers
    },
    connect: async (address, port, upstream, signal) => {
      if (port !== 443 || !ips.has(address) || upstream) throw Error("Other destination")
      return connectTunnel(address, port, undefined, signal)
    },
  })
}

function reply(status: number, html = "", reason = "") {
  const headers = new Headers({
    "X-Row9-Renderer": "trawl-passive-v1",
    "Content-Type": "text/html; charset=utf-8",
    "Cache-Control": "no-store",
    "Content-Security-Policy": "sandbox; default-src 'none'",
  })
  if (reason) headers.set("X-Row9-Stop", reason)
  return new Response(html, { status, headers })
}

type Prepare = (context: BrowserContext) => Promise<void>

async function render(url: URL, listing: boolean, signal: AbortSignal, prepare?: Prepare) {
  const deps = getDeps()
  const egress = siteEgress(url.hostname)
  const handle = await deps.acquireBrowser(url.hostname, 4000, { signal })
  let context: BrowserContext | undefined
  let stop = ""
  const close = () => {
    void context?.close().catch(() => {})
  }
  function pause(reason: string) {
    stop ||= reason
    close()
  }
  const timeout = setTimeout(close, 16000)
  signal.addEventListener("abort", close, { once: true })
  try {
    const fresh: BrowserContext = await handle.browser.newContext({
      acceptDownloads: false,
      serviceWorkers: "block",
      proxy: toPlaywrightProxy(await egress.proxyFor()),
    })
    context = fresh
    handle.noteTemporaryContext?.()
    signal.throwIfAborted()
    if (prepare) await prepare(fresh)
    const page = await fresh.newPage()
    let navigated = false
    await fresh.routeWebSocket("**/*", (socket) => socket.close())
    await fresh.route("**/*", async (route: Route) => {
      const req = route.request()
      const target = new URL(req.url())
      if (wall.test(target.hostname + target.pathname)) {
        pause(verification)
        return
      }
      if (
        stop ||
        target.protocol !== "https:" ||
        target.origin !== url.origin ||
        req.method() !== "GET" ||
        target.username ||
        target.password ||
        req.redirectedFrom()
      )
        return route.abort()
      if (req.isNavigationRequest()) {
        if (navigated || target.href !== url.href || req.frame() !== page.mainFrame())
          return route.abort()
        navigated = true
      } else if (!["script", "xhr", "fetch", "stylesheet"].includes(req.resourceType())) {
        return route.abort()
      }
      return route.fallback()
    })
    fresh.on("response", (res: PageResponse) => {
      const headers = res.headers()
      if (headers["cf-mitigated"] === "challenge" || wall.test(headers.location ?? ""))
        pause(verification)
      else if ([401, 403, 429].includes(res.status()))
        pause(res.status() === 429 ? "rate_limited" : "access_denied")
      else if (res.status() >= 300 && res.status() < 400) close()
    })
    const res = await page.goto(url.href, { waitUntil: "domcontentloaded", timeout: 10000 })
    if (
      !res ||
      !navigated ||
      page.url() !== url.href ||
      !/^text\/html\b/i.test(res.headers()["content-type"] ?? "")
    )
      return reply(502)
    const deadline = Date.now() + 4000
    const selector = listing ? selectors.get(url.origin)! : "body a[href], body p, body h1, body article"
    while (true) {
      // Read readiness before serializing so a DOM update during the check
      // cannot cause us to return the shell from the previous frame.
      const populated = await page.locator(selector).count()
      const html = await page.content()
      if (wall.test(html)) {
        pause(verification)
        break
      }
      if (res.status() !== 200 || page.url() !== url.href || Buffer.byteLength(html) > 4194304)
        return reply(502)
      if (
        populated ||
        (listing &&
          /\bno (?:results|torrents) (?:were )?found\b/i.test(await page.locator("body").innerText()))
      ) {
        if (stop) break
        return reply(200, html)
      }
      if (Date.now() >= deadline) return reply(502)
      await Bun.sleep(150)
    }
  } catch {
    if (!stop) return reply(502)
  } finally {
    clearTimeout(timeout)
    signal.removeEventListener("abort", close)
    try {
      await closeTemporaryContext(context, handle.requestBrowserReplacement)
    } finally {
      deps.releaseBrowser(handle)
      await egress.close()
    }
  }
  return reply(428, "", stop)
}

export async function start(prepare?: Prepare) {
  await ready
  const hostname = await privateAddress(process.env.ROW9_RENDER_BIND ?? "trawl")
  const client = process.env.ROW9_RENDER_CLIENT ?? "row9"
  Bun.serve({
    hostname,
    port: 8193,
    maxRequestBodySize: 8192,
    idleTimeout: 30,
    async fetch(req, server) {
      const peer = server.requestIP(req)?.address
      if (
        !peer ||
        ["forwarded", "x-forwarded-for", "x-real-ip"].some((h) => req.headers.has(h)) ||
        peer !== (await privateAddress(client).catch(() => null))
      )
        return reply(403)
      if (req.method !== "POST" || new URL(req.url).pathname !== "/row9/render") return reply(404)
      const body = await req.json().catch(() => null)
      if (
        typeof body?.url !== "string" ||
        typeof body.listing !== "boolean" ||
        Object.keys(body).length !== 2 ||
        !URL.canParse(body.url)
      )
        return reply(400)
      const target = new URL(body.url)
      if (
        target.protocol !== "https:" ||
        !selectors.has(target.origin) ||
        target.href !== body.url ||
        target.hash ||
        target.username ||
        target.password ||
        wall.test(target.pathname)
      )
        return reply(400)
      const response = await render(target, body.listing, req.signal, prepare).catch(() => reply(502))
      console.info(
        "[row9] browser",
        target.hostname,
        response.status,
        response.headers.get("X-Row9-Stop") ?? "",
      )
      return response
    },
  })
}

if (import.meta.main) await start()
