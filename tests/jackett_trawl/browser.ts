// Test-only origin responses, fulfilled inside the browser on an internal Docker network.
// No route may reach an external network, even when an assertion fails.
import { start } from "./row9"

if (
  (await Bun.file("/proc/net/route").text())
    .split("\n")
    .some((row) => row.split(/\s+/)[1] === "00000000")
)
  throw Error("Isolated Docker network required")
const rows = await Bun.file("/lab/rows.json").json()
const searches = new Map([
  ["https://1337x.to/sort-search/row9 demo/time/desc/1/", "1337x"],
  ["https://uindex.org/search.php?search=row9 demo&c=0", "uindex"],
  ["https://www.torrentdownload.info/searchd?q=row9 demo", "torrentdownload"],
])
const details = new Set([
  "https://1337x.to/torrent/123/demo/",
  "https://uindex.org/details.php?id=123",
  "https://www.torrentdownload.info/sample/demo-123",
])
await start(async (context) => {
  await context.route("**/*", async (route) => {
    const raw = route.request().url()
    const url = decodeURIComponent(raw.replaceAll("+", " "))
    const target = new URL(raw)
    const site = searches.get(url)
    if (url === "https://uindex.org/search.php?search=hold&c=0") {
      console.info("row9-fixture hold", url)
      return route.fulfill({
        contentType: "text/html",
        body: "<body><script>setTimeout(() => document.title = 'Verify you are human', 200)</script></body>",
      })
    }
    if (url.includes("/row9 hold/")) {
      console.info("row9-fixture hold", url)
      return route.fulfill({
        status: 403,
        headers: { "cf-mitigated": "challenge" },
        contentType: "text/html",
        body: "<title>Just a moment...</title>",
      })
    }
    if (site || /^https:\/\/1337x\.to\/sort-search\/row9 demo\/time\/desc\/[2-4]\/$/.test(url)) {
      console.info("row9-fixture document", url)
      const path = "/fixture-data/" + (site ?? "empty")
      return route.fulfill({
        contentType: "text/html",
        body: `<body><main></main><script>
        setTimeout(async () => {
          const row = await (await fetch('${path}')).text()
          document.querySelector('main').innerHTML = row
        }, 200)
      </script></body>`,
      })
    }
    if (target.pathname.startsWith("/fixture-data/")) {
      console.info("row9-fixture data", url)
      return route.fulfill({
        contentType: "text/html",
        body: rows[target.pathname.split("/").pop()!] ?? "<p>No results found</p>",
      })
    }
    if (details.has(url)) {
      console.info("row9-fixture document", url)
      return route.fulfill({
        contentType: "text/html",
        body: "<body><script>document.body.innerHTML='<p>fixture detail</p>'</script></body>",
      })
    }
    console.error("row9-fixture unexpected", url)
    return route.abort()
  })
})
