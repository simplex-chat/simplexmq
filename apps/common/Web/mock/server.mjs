import {readFile} from "node:fs/promises"
import {createServer} from "node:http"
import {extname, join} from "node:path"
import {fileURLToPath} from "node:url"
import {fixtures} from "./fixtures.mjs"
import {MockStore, RequestError} from "./store.mjs"

const STATIC_ROOT = fileURLToPath(new URL("../static/", import.meta.url))
const SESSION_COOKIE = "smp_moderation"
const MAX_BODY = 64 * 1024

export const CONTENT_SECURITY_POLICY = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; form-action 'none'; frame-ancestors 'none'; base-uri 'none'"

const SECURITY_HEADERS = {"X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer"}
const POLICY_HEADERS = {...SECURITY_HEADERS, "Content-Security-Policy": CONTENT_SECURITY_POLICY}

const PAGES = {"/report": "report.html", "/moderation": "moderation.html"}

const MIME_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript",
  ".css": "text/css",
  ".png": "image/png",
  ".svg": "image/svg+xml",
  ".ico": "image/x-icon",
  ".woff2": "font/woff2",
}

export function createMockServer(store = new MockStore(fixtures())) {
  return createServer(async (req, res) => {
    try {
      const url = new URL(req.url, "http://localhost")
      const path = url.pathname.replace(/\/$/, "") || "/"
      if (path.startsWith("/report/api/") || path.startsWith("/moderation/api/")) {
        if (req.method === "POST") checkOrigin(req)
        const body = req.method === "POST" ? await readJson(req) : null
        sendJson(res, 200, await handleApi(store, req, res, path, url, body))
      } else if (PAGES[path]) {
        await serveStatic(res, PAGES[path], POLICY_HEADERS)
      } else {
        await serveStatic(res, path, SECURITY_HEADERS)
      }
    } catch (e) {
      if (e instanceof RequestError) sendJson(res, e.status, e.body)
      else {
        console.error(e)
        sendJson(res, 500, {type: "internal"})
      }
    }
  })
}

async function handleApi(store, req, res, path, url, body) {
  const route = `${req.method} ${path}`
  const address = req.socket.remoteAddress
  switch (route) {
    case "POST /report/api/link":
      return store.checkLink(body.link, address)
    case "POST /report/api/reports":
      return store.addReport(body, address)
    case "POST /report/api/status":
      return store.reportStatus(body)
    case "POST /moderation/api/login": {
      const {token, session} = store.login(body, address)
      res.setHeader("Set-Cookie", `${SESSION_COOKIE}=${token}; Path=/moderation; HttpOnly; SameSite=Strict; Secure`)
      return session
    }
    case "POST /moderation/api/logout":
      res.setHeader("Set-Cookie", `${SESSION_COOKIE}=; Path=/moderation; HttpOnly; SameSite=Strict; Secure; Max-Age=0`)
      return store.logout(sessionToken(req))
  }
  if (path.startsWith("/report/api/")) throw new RequestError(404, {type: "notFound"})
  const user = store.sessionUser(sessionToken(req))
  const decisionPath = /^\/moderation\/api\/links\/([^/]+)\/decision$/.exec(path)
  const linkPath = /^\/moderation\/api\/links\/([^/]+)$/.exec(path)
  if (route === "GET /moderation/api/session") return store.sessionInfo(user)
  if (route === "GET /moderation/api/links") return store.listLinks(url.searchParams.get("list"))
  if (req.method === "GET" && linkPath) return store.linkDetail(decodeURIComponent(linkPath[1]))
  if (req.method === "POST" && decisionPath) return store.decide(decodeURIComponent(decisionPath[1]), body, user)
  if (route === "GET /moderation/api/destinations") return store.listDestinations()
  if (route === "POST /moderation/api/destinations") return store.addDestination(body, user)
  if (route === "POST /moderation/api/destinations/delete") return store.deleteDestination(body)
  throw new RequestError(404, {type: "notFound"})
}

function sessionToken(req) {
  const cookie = (req.headers.cookie ?? "").split(";").map((c) => c.trim().split("="))
  return cookie.find(([name]) => name === SESSION_COOKIE)?.[1] ?? null
}

async function readJson(req) {
  if (!(req.headers["content-type"] ?? "").startsWith("application/json")) throw new RequestError(415, {type: "badRequest"})
  let size = 0
  const chunks = []
  for await (const chunk of req) {
    size += chunk.length
    if (size > MAX_BODY) throw new RequestError(413, {type: "badRequest"})
    chunks.push(chunk)
  }
  let body
  try {
    body = JSON.parse(Buffer.concat(chunks).toString("utf8"))
  } catch {
    throw new RequestError(400, {type: "badRequest"})
  }
  if (typeof body !== "object" || body === null || Array.isArray(body)) throw new RequestError(400, {type: "badRequest"})
  return body
}

function checkOrigin(req) {
  const origin = req.headers.origin
  if (origin !== undefined && (!URL.canParse(origin) || new URL(origin).host !== req.headers.host)) throw new RequestError(403, {type: "badRequest"})
}

function sendJson(res, status, body) {
  res.writeHead(status, {"Content-Type": "application/json", "Cache-Control": "no-store", ...POLICY_HEADERS})
  res.end(JSON.stringify(body))
}

async function serveStatic(res, path, headers) {
  const file = join(STATIC_ROOT, path)
  const content = await readFile(file).catch(() => null)
  if (!content) throw new RequestError(404, {type: "notFound"})
  res.writeHead(200, {"Content-Type": MIME_TYPES[extname(file)] ?? "application/octet-stream", ...headers})
  res.end(content)
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const port = Number(process.env.PORT ?? 8080)
  createMockServer().listen(port, () => {
    console.log(`Report page: http://localhost:${port}/report#link=${encodeURIComponent("https://smp8.simplex.im/g#Sv2QmRk8BvF4")}`)
    console.log(`Moderation panel: http://localhost:${port}/moderation (alice / alice-password)`)
  })
}
