import assert from "node:assert/strict"
import {describe, it} from "node:test"
import {fixtures, shortLink} from "../mock/fixtures.mjs"
import {MockStore} from "../mock/store.mjs"

const SPAM_GROUP = shortLink("g", "Sv2QmRk8BvF4")
const FOLLOWERS_ID = "id-Pd1GhW6uYe8r"
const NEWS_ID = "id-Qe7ZyB3mNc1d"
const HOUR = 3600 * 1000

function testStore(options = {}) {
  let time = Date.parse("2026-12-19T12:00:00Z")
  const clock = {advance: (ms) => (time += ms)}
  const store = new MockStore({...fixtures(new Date(time)), now: () => new Date(time), ...options})
  return {store, clock}
}

function rejects(action, status, type) {
  assert.throws(action, (e) => e.status === status && e.body.type === type, `expected ${status} ${type}`)
}

describe("link check", () => {
  it("returns the type and data of a hosted link", () => {
    const {store} = testStore()
    const result = store.checkLink(SPAM_GROUP)
    assert.equal(result.type, "hosted")
    assert.equal(result.linkType, "group")
    assert.equal(result.blocked, false)
    assert.equal(result.linkData.groupProfile.displayName, "Crypto Signals VIP 🚀")
  })

  it("names the host of a link on another server", () => {
    assert.deepEqual(testStore().store.checkLink("simplex:/g#K?h=smp.example.net,abc.onion"), {type: "otherServer", host: "smp.example.net"})
  })

  it("reports an unknown link and a link of another type as not found", () => {
    const {store} = testStore()
    assert.deepEqual(store.checkLink(shortLink("g", "Unknown")), {type: "notFound"})
    assert.deepEqual(store.checkLink(shortLink("c", "Sv2QmRk8BvF4")), {type: "notFound"})
  })

  it("rejects invalid links and links that cannot be reported", () => {
    const {store} = testStore()
    rejects(() => store.checkLink("not a link"), 400, "invalidLink")
    rejects(() => store.checkLink(42), 400, "invalidLink")
    rejects(() => store.checkLink(shortLink("r", "Relay")), 400, "notReportable")
    rejects(() => store.checkLink("https://smp8.simplex.im/i#Id/Key"), 400, "notReportable")
  })

  it("limits link checks per address per hour", () => {
    const {store, clock} = testStore({linkCheckRateLimit: 2})
    store.checkLink(SPAM_GROUP, "198.51.100.1")
    store.checkLink(SPAM_GROUP, "198.51.100.1")
    rejects(() => store.checkLink(SPAM_GROUP, "198.51.100.1"), 429, "rateLimited")
    store.checkLink(SPAM_GROUP, "198.51.100.2")
    clock.advance(HOUR)
    store.checkLink(SPAM_GROUP, "198.51.100.1")
  })
})

describe("reports", () => {
  it("reopens a dismissed link when a new report arrives", () => {
    const {store} = testStore()
    assert.equal(store.linkList(NEWS_ID), "dismissed")
    store.addReport({link: shortLink("c", "Qe7ZyB3mNc1d"), reason: "spam", comment: null}, "198.51.100.1")
    assert.equal(store.linkList(NEWS_ID), "open")
  })

  it("returns a status token that shows the decision made after the report", () => {
    const {store, clock} = testStore()
    const {statusToken} = store.addReport({link: SPAM_GROUP, reason: "spam", comment: "scam"}, "198.51.100.1")
    assert.deepEqual(store.reportStatus({statusToken}).decision, {type: "open"})
    clock.advance(60000)
    store.decide("id-Sv2QmRk8BvF4", {type: "block", reason: "spam", notice: null}, "alice")
    assert.deepEqual(store.reportStatus({statusToken}).decision, {type: "decided", action: "block", decidedAt: "2026-12-19T12:01:00.000Z"})
  })

  it("rejects unknown status tokens", () => {
    rejects(() => testStore().store.reportStatus({statusToken: "nope"}), 404, "notFound")
  })

  it("limits reports per address per hour", () => {
    const {store, clock} = testStore({reportRateLimit: 2})
    store.addReport({link: SPAM_GROUP, reason: "spam"}, "198.51.100.1")
    clock.advance(600000)
    store.addReport({link: SPAM_GROUP, reason: "spam"}, "198.51.100.1")
    assert.throws(
      () => store.addReport({link: SPAM_GROUP, reason: "spam"}, "198.51.100.1"),
      (e) => e.status === 429 && e.body.type === "rateLimited" && e.body.retryAfter === 3000,
    )
    store.addReport({link: SPAM_GROUP, reason: "spam"}, "198.51.100.2")
    clock.advance(3000 * 1000)
    store.addReport({link: SPAM_GROUP, reason: "spam"}, "198.51.100.1")
  })

  it("refuses reports about new links when the open links reach the limit", () => {
    const {store} = testStore({openLinksLimit: 4})
    rejects(() => store.addReport({link: shortLink("c", "Qe7ZyB3mNc1d"), reason: "spam"}, "198.51.100.1"), 503, "busy")
    store.addReport({link: SPAM_GROUP, reason: "spam"}, "198.51.100.1")
  })

  it("refuses reports about a link that has the most reports kept", () => {
    const {store} = testStore({linkReportsLimit: 5})
    store.addReport({link: SPAM_GROUP, reason: "spam"}, "198.51.100.1")
    rejects(() => store.addReport({link: SPAM_GROUP, reason: "spam"}, "198.51.100.2"), 503, "busy")
    assert.equal(store.linkReports("id-Sv2QmRk8BvF4").length, 5)
  })

  it("validates the reason and the comment", () => {
    const {store} = testStore()
    rejects(() => store.addReport({link: SPAM_GROUP, reason: "boring"}, "a"), 400, "badRequest")
    rejects(() => store.addReport({link: SPAM_GROUP, reason: "spam", comment: "x".repeat(501)}, "a"), 400, "badRequest")
    rejects(() => store.addReport({link: SPAM_GROUP, reason: "spam", comment: 5}, "a"), 400, "badRequest")
    rejects(() => store.addReport({link: "simplex:/g#K?h=smp.example.net", reason: "spam"}, "a"), 400, "otherServer")
    rejects(() => store.addReport({link: shortLink("g", "Unknown"), reason: "spam"}, "a"), 404, "notFound")
  })
})

describe("panel", () => {
  it("counts links per list and sorts them by the last report", () => {
    const {store} = testStore()
    const {counts, links} = store.listLinks("open")
    assert.deepEqual(counts, {open: 4, blocked: 1, dismissed: 1})
    assert.deepEqual(
      links.map((l) => l.linkId),
      ["id-Sv2QmRk8BvF4", "id-Zr5NcM2kLq7t", "id-Hn4LpX0aT9wq", "id-Kj8VtR5sWp2x"],
    )
    assert.deepEqual(links[0].reports, {spam: 3, content: 0, other: 1})
  })

  it("shows the newest comments first", () => {
    const comments = testStore().store.linkDetail("id-Sv2QmRk8BvF4").comments
    assert.deepEqual(
      comments.map((c) => c.comment),
      ["They took my money and blocked me.", "Scam, the same as the group they had last week."],
    )
  })

  it("blocks with the daily quota, and counts only links that were not blocked", () => {
    const {store} = testStore({blockQuota: 1})
    store.decide("id-Sv2QmRk8BvF4", {type: "block", reason: "spam", notice: {ttl: 604800}}, "alice")
    store.decide("id-Sv2QmRk8BvF4", {type: "block", reason: "content", notice: null}, "alice")
    assert.equal(store.blocksToday, 1)
    assert.deepEqual(store.linkById("id-Sv2QmRk8BvF4").blockingInfo, {reason: "spam", notice: {ttl: 604800}})
    assert.throws(
      () => store.decide("id-Hn4LpX0aT9wq", {type: "block", reason: "content", notice: null}, "alice"),
      (e) => e.status === 409 && e.body.type === "quotaReached" && e.body.quota === 1,
    )
    assert.equal(store.linkById("id-Hn4LpX0aT9wq").blockingInfo, null)
  })

  it("moves links between lists by decisions", () => {
    const {store} = testStore()
    const blocked = store.decide("id-Hn4LpX0aT9wq", {type: "block", reason: "content", notice: null}, "bob")
    assert.equal(blocked.list, "blocked")
    assert.equal(blocked.blockReason, "content")
    assert.equal(blocked.decision.decidedBy, "bob")
    const unblocked = store.decide(FOLLOWERS_ID, {type: "unblock"}, "alice")
    assert.equal(unblocked.list, "dismissed")
    assert.equal(unblocked.blockReason, null)
    assert.equal(store.decide("id-Kj8VtR5sWp2x", {type: "dismiss"}, "alice").list, "dismissed")
  })

  it("keeps a reported blocked link blocked, and tells its reporters it is blocked", () => {
    const {store, clock} = testStore()
    const {statusToken} = store.addReport({link: shortLink("g", "Pd1GhW6uYe8r"), reason: "spam"}, "198.51.100.1")
    assert.equal(store.linkList(FOLLOWERS_ID), "open")
    rejects(() => store.decide(FOLLOWERS_ID, {type: "dismiss"}, "alice"), 400, "badRequest")
    clock.advance(60000)
    const kept = store.decide(FOLLOWERS_ID, {type: "block", reason: "content", notice: null}, "alice")
    assert.equal(kept.list, "blocked")
    assert.equal(kept.blockReason, "spam")
    assert.equal(store.blocksToday, 0)
    assert.equal(store.reportStatus({statusToken}).decision.action, "block")
  })

  it("shows the link of a reported link with this server's host", () => {
    assert.equal(testStore().store.linkDetail("id-Qe7ZyB3mNc1d").link, "https://smp8.simplex.im/c#Qe7ZyB3mNc1d")
  })

  it("rejects invalid decisions", () => {
    const {store} = testStore()
    rejects(() => store.decide("id-Sv2QmRk8BvF4", {type: "block", reason: "other", notice: null}, "a"), 400, "badRequest")
    rejects(() => store.decide("id-Sv2QmRk8BvF4", {type: "block", reason: "spam", notice: {ttl: -1}}, "a"), 400, "badRequest")
    rejects(() => store.decide("id-Sv2QmRk8BvF4", {type: "delete"}, "a"), 400, "badRequest")
    rejects(() => store.decide("id-unknown", {type: "dismiss"}, "a"), 404, "notFound")
  })

  it("logs in with a name and password and ends the session on logout", () => {
    const {store} = testStore()
    rejects(() => store.login({name: "alice", password: "wrong"}, "198.51.100.1"), 401, "invalidLogin")
    rejects(() => store.login({name: "mallory", password: "alice-password"}, "198.51.100.1"), 401, "invalidLogin")
    const {token, session} = store.login({name: "alice", password: "alice-password"}, "198.51.100.1")
    assert.deepEqual(session, {type: "session", name: "alice", blocksToday: 0, blockQuota: 20})
    assert.equal(store.sessionUser(token), "alice")
    store.logout(token)
    rejects(() => store.sessionUser(token), 401, "loginRequired")
    rejects(() => store.sessionUser(null), 401, "loginRequired")
  })

  it("ends a session after 12 hours", () => {
    const {store, clock} = testStore()
    const {token} = store.login({name: "bob", password: "bob-password"}, "198.51.100.1")
    clock.advance(12 * HOUR - 1)
    assert.equal(store.sessionUser(token), "bob")
    clock.advance(1)
    rejects(() => store.sessionUser(token), 401, "loginRequired")
  })

  it("refuses logins from an address after 10 failures in an hour", () => {
    const {store, clock} = testStore()
    for (let i = 0; i < 10; i++) rejects(() => store.login({name: "alice", password: "wrong"}, "198.51.100.1"), 401, "invalidLogin")
    rejects(() => store.login({name: "alice", password: "alice-password"}, "198.51.100.1"), 429, "rateLimited")
    store.login({name: "alice", password: "alice-password"}, "198.51.100.2")
    clock.advance(HOUR)
    store.login({name: "alice", password: "alice-password"}, "198.51.100.1")
  })

  it("adds and removes servers that are not forwarded to", () => {
    const {store} = testStore()
    const added = store.addDestination({destination: " SMP.Bad.Example ", reason: "spam"}, "alice")
    assert.equal(added.destination, "smp.bad.example")
    rejects(() => store.addDestination({destination: "smp.bad.example", reason: "spam"}, "bob"), 409, "duplicate")
    store.addDestination({destination: "203.0.113.7", reason: "spam"}, "alice")
    rejects(() => store.addDestination({destination: "203.0.113.7/32", reason: "spam"}, "bob"), 409, "duplicate")
    rejects(() => store.addDestination({destination: "bad", reason: "spam"}, "bob"), 400, "invalidDestination")
    rejects(() => store.addDestination({destination: "ok.example", reason: "other"}, "bob"), 400, "badRequest")
    assert.deepEqual(
      store.listDestinations().destinations.map((d) => d.destination),
      ["*.abuse-host.example", "203.0.113.7", "smp.bad.example"],
    )
    store.deleteDestination({destination: "smp.bad.example"})
    rejects(() => store.deleteDestination({destination: "smp.bad.example"}), 404, "notFound")
  })
})
