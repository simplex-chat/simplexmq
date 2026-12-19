import assert from "node:assert/strict"
import {get} from "node:http"
import {after, before, describe, it} from "node:test"
import {fixtures, shortLink} from "../mock/fixtures.mjs"
import {CONTENT_SECURITY_POLICY, createMockServer} from "../mock/server.mjs"
import {MockStore} from "../mock/store.mjs"

let server
let base

before(async () => {
  server = createMockServer(new MockStore(fixtures()))
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve))
  base = `http://127.0.0.1:${server.address().port}`
})

after(() => server.close())

function rawStatus(path) {
  const {port} = server.address()
  return new Promise((resolve, reject) => get({host: "127.0.0.1", port, path}, (response) => (response.resume(), resolve(response.statusCode))).on("error", reject))
}

function post(path, body, headers = {}) {
  return fetch(base + path, {method: "POST", headers: {"Content-Type": "application/json", ...headers}, body: JSON.stringify(body)})
}

async function login() {
  const response = await post("/moderation/api/login", {name: "alice", password: "alice-password"})
  assert.equal(response.status, 200)
  return response.headers.get("set-cookie").split(";")[0]
}

describe("pages", () => {
  it("serves the report page and the panel with the content security policy", async () => {
    for (const path of ["/report", "/report/", "/moderation"]) {
      const response = await fetch(base + path)
      assert.equal(response.status, 200, path)
      assert.equal(response.headers.get("content-security-policy"), CONTENT_SECURITY_POLICY)
      assert.match(await response.text(), /<script type="module" src="\/media\/(report|moderation)\.js"><\/script>/)
    }
  })

  it("serves no inline scripts or styles, as the policy refuses them", async () => {
    for (const path of ["/report", "/moderation"]) {
      const html = await (await fetch(base + path)).text()
      assert.doesNotMatch(html, /<script(?![^>]*\bsrc=)[^>]*>/, path)
      assert.doesNotMatch(html, /<style|style=/, path)
    }
  })

  it("serves no files outside the static folder", async () => {
    for (const path of ["/../package.json", "/media/../../mock/store.mjs", "/%2e%2e/package.json"]) {
      assert.equal(await rawStatus(path), 404, path)
    }
  })

  it("sends the content security policy with API responses, and not with other pages of the site", async () => {
    const api = await post("/report/api/link", {link: shortLink("g", "Hn4LpX0aT9wq")})
    assert.equal(api.headers.get("content-security-policy"), CONTENT_SECURITY_POLICY)
    assert.equal(api.headers.get("referrer-policy"), "no-referrer")
    const info = await fetch(`${base}/index.html`)
    assert.equal(info.status, 200)
    assert.equal(info.headers.get("content-security-policy"), null)
  })
})

describe("report API", () => {
  it("checks a link and accepts a report", async () => {
    const link = shortLink("g", "Hn4LpX0aT9wq")
    const checked = await (await post("/report/api/link", {link})).json()
    assert.equal(checked.type, "hosted")
    const response = await post("/report/api/reports", {link, reason: "content", comment: "Films"})
    assert.equal(response.status, 200)
    const {type, statusToken} = await response.json()
    assert.equal(type, "accepted")
    const status = await (await post("/report/api/status", {statusToken})).json()
    assert.deepEqual(status.decision, {type: "open"})
  })

  it("rejects requests that are not JSON objects", async () => {
    assert.equal((await fetch(`${base}/report/api/link`, {method: "POST", body: "link=x"})).status, 415)
    assert.equal((await fetch(`${base}/report/api/link`, {method: "POST", headers: {"Content-Type": "application/json"}, body: "null"})).status, 400)
    assert.equal((await fetch(`${base}/report/api/link`, {method: "POST", headers: {"Content-Type": "application/json"}, body: "{"})).status, 400)
  })

  it("rejects requests from other origins and from opaque origins", async () => {
    for (const origin of ["https://attacker.example", "null"]) {
      const response = await post("/report/api/link", {link: shortLink("g", "Hn4LpX0aT9wq")}, {Origin: origin})
      assert.equal(response.status, 403, origin)
    }
  })

  it("answers unknown report paths with notFound, without asking for a login", async () => {
    const response = await fetch(`${base}/report/api/unknown`)
    assert.equal(response.status, 404)
    assert.deepEqual(await response.json(), {type: "notFound"})
  })
})

describe("panel API", () => {
  it("requires a session", async () => {
    for (const path of ["/moderation/api/session", "/moderation/api/links?list=open", "/moderation/api/destinations"]) {
      const response = await fetch(base + path)
      assert.equal(response.status, 401, path)
      assert.deepEqual(await response.json(), {type: "loginRequired"})
    }
    assert.equal((await post("/moderation/api/links/id-Sv2QmRk8BvF4/decision", {type: "dismiss"})).status, 401)
  })

  it("sets a session cookie for the panel path only", async () => {
    const response = await post("/moderation/api/login", {name: "alice", password: "alice-password"})
    const cookie = response.headers.get("set-cookie")
    for (const attribute of ["Path=/moderation", "HttpOnly", "SameSite=Strict", "Secure"]) assert.ok(cookie.includes(attribute), attribute)
  })

  it("lists links, shows a link and saves a decision in a session", async () => {
    const cookie = await login()
    const headers = {Cookie: cookie}
    const list = await (await fetch(`${base}/moderation/api/links?list=open`, {headers})).json()
    assert.equal(list.type, "links")
    const {linkId} = list.links[0]
    const detail = await (await fetch(`${base}/moderation/api/links/${linkId}`, {headers})).json()
    assert.equal(detail.type, "link")
    const decided = await (await post(`/moderation/api/links/${linkId}/decision`, {type: "block", reason: "spam", notice: {ttl: null}}, headers)).json()
    assert.equal(decided.blockReason, "spam")
    assert.equal(decided.decision.decidedBy, "alice")
    const session = await (await fetch(`${base}/moderation/api/session`, {headers})).json()
    assert.equal(session.blocksToday, 1)
  })

  it("ends the session on logout", async () => {
    const cookie = await login()
    await post("/moderation/api/logout", {}, {Cookie: cookie})
    assert.equal((await fetch(`${base}/moderation/api/session`, {headers: {Cookie: cookie}})).status, 401)
  })
})
