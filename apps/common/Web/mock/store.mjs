import {randomBytes} from "node:crypto"
import {parseDestination, parseShortLink} from "./links.mjs"

const REPORT_REASONS = new Set(["spam", "content", "other"])
const BLOCK_REASONS = new Set(["spam", "content"])
const REPORTABLE_LINK_TYPES = new Set(["contact", "channel", "group"])
const COMMENT_MAX_LENGTH = 500
const COMMENTS_SHOWN = 50
const HOUR = 3600 * 1000

export class RequestError extends Error {
  constructor(status, body) {
    super(body.type)
    this.status = status
    this.body = body
  }
}

const invalidLink = () => new RequestError(400, {type: "invalidLink"})
const notFound = () => new RequestError(404, {type: "notFound"})

export class MockStore {
  constructor({serverHosts, users, links, reports = [], decisions = [], destinations = [], blockQuota = 20, reportRateLimit = 10, openLinksLimit = 10000, now = () => new Date()}) {
    this.serverHosts = new Set(serverHosts)
    this.users = new Map(Object.entries(users))
    this.links = new Map(links.map((l) => [l.linkKey, {...l}]))
    this.reports = reports.map((r) => ({...r}))
    this.decisions = new Map(decisions.map(({linkId, ...d}) => [linkId, d]))
    this.destinations = new Map(destinations.map((d) => [d.destination, {...d}]))
    this.blockQuota = blockQuota
    this.blocksToday = 0
    this.reportRateLimit = reportRateLimit
    this.openLinksLimit = openLinksLimit
    this.sessions = new Map()
    this.reportsByAddress = new Map()
    this.now = now
  }

  checkLink(link) {
    const hosted = this.hostedLink(link)
    if (hosted.type !== "hosted") return hosted
    const {linkType, linkData, blocked} = hosted.link
    return {type: "hosted", linkType, linkData, blocked}
  }

  addReport({link, reason, comment}, address) {
    if (!REPORT_REASONS.has(reason)) throw new RequestError(400, {type: "badRequest"})
    if (comment !== null && comment !== undefined && (typeof comment !== "string" || comment.length > COMMENT_MAX_LENGTH)) throw new RequestError(400, {type: "badRequest"})
    const hosted = this.hostedLink(link)
    if (hosted.type === "otherServer") throw new RequestError(400, hosted)
    if (hosted.type === "notFound") throw notFound()
    this.checkReportRate(address)
    const {linkId} = hosted.link
    if (this.linkList(linkId) !== "open" && this.openLinkCount() >= this.openLinksLimit) throw new RequestError(503, {type: "busy"})
    const statusToken = randomBytes(16).toString("base64url")
    this.reports.push({linkId, reason, comment: comment || null, createdAt: this.now().toISOString(), statusToken})
    return {type: "accepted", statusToken}
  }

  reportStatus({statusToken}) {
    const report = this.reports.find((r) => r.statusToken === statusToken)
    if (!report) throw notFound()
    const decision = this.decisions.get(report.linkId)
    return {
      type: "status",
      reportedAt: report.createdAt,
      decision: decision && decision.decidedAt >= report.createdAt ? {type: decision.action, decidedAt: decision.decidedAt} : {type: "open"},
    }
  }

  login({name, password}) {
    if (typeof name !== "string" || this.users.get(name) !== password) throw new RequestError(401, {type: "invalidLogin"})
    const token = randomBytes(24).toString("base64url")
    this.sessions.set(token, name)
    return {token, session: this.sessionInfo(name)}
  }

  logout(token) {
    this.sessions.delete(token)
    return {type: "loggedOut"}
  }

  sessionUser(token) {
    const name = token && this.sessions.get(token)
    if (!name) throw new RequestError(401, {type: "loginRequired"})
    return name
  }

  sessionInfo(name) {
    return {type: "session", name, blocksToday: this.blocksToday, blockQuota: this.blockQuota}
  }

  listLinks(list) {
    if (!["open", "blocked", "dismissed"].includes(list)) throw new RequestError(400, {type: "badRequest"})
    const counts = {open: 0, blocked: 0, dismissed: 0}
    const links = []
    for (const linkId of this.reportedLinkIds()) {
      const linkList = this.linkList(linkId)
      counts[linkList]++
      if (linkList === list) links.push(this.linkSummary(linkId))
    }
    links.sort((a, b) => b.lastReportAt.localeCompare(a.lastReportAt))
    return {type: "links", counts, links}
  }

  linkDetail(linkId) {
    if (!this.reportedLinkIds().has(linkId)) throw notFound()
    const comments = this.linkReports(linkId)
      .filter((r) => r.comment)
      .sort((a, b) => b.createdAt.localeCompare(a.createdAt))
      .slice(0, COMMENTS_SHOWN)
      .map(({reason, comment, createdAt}) => ({reason, comment, createdAt}))
    return {...this.linkSummary(linkId), type: "link", comments}
  }

  decide(linkId, decision, decidedBy) {
    const link = this.linkById(linkId)
    if (!link || !this.reportedLinkIds().has(linkId)) throw notFound()
    switch (decision?.type) {
      case "block":
        if (!BLOCK_REASONS.has(decision.reason) || !validNotice(decision.notice)) throw new RequestError(400, {type: "badRequest"})
        if (!link.blocked) {
          if (this.blockQuota !== 0 && this.blocksToday >= this.blockQuota) throw new RequestError(409, {type: "quotaReached", quota: this.blockQuota})
          this.blocksToday++
          link.blocked = true
          link.blockingInfo = {reason: decision.reason, notice: decision.notice}
        }
        break
      case "unblock":
        link.blocked = false
        link.blockingInfo = null
        break
      case "dismiss":
        break
      default:
        throw new RequestError(400, {type: "badRequest"})
    }
    this.decisions.set(linkId, {action: decision.type, decidedBy, decidedAt: this.now().toISOString()})
    return this.linkDetail(linkId)
  }

  listDestinations() {
    return {type: "destinations", destinations: [...this.destinations.values()].sort((a, b) => a.destination.localeCompare(b.destination))}
  }

  addDestination({destination, reason}, createdBy) {
    const parsed = typeof destination === "string" ? parseDestination(destination) : null
    if (!parsed) throw new RequestError(400, {type: "invalidDestination"})
    if (!BLOCK_REASONS.has(reason)) throw new RequestError(400, {type: "badRequest"})
    if (this.destinations.has(parsed)) throw new RequestError(409, {type: "duplicate"})
    const entry = {destination: parsed, reason, createdBy, createdAt: this.now().toISOString(), refused: 0}
    this.destinations.set(parsed, entry)
    return {...entry, type: "destination"}
  }

  deleteDestination({destination}) {
    if (!this.destinations.delete(destination)) throw notFound()
    return {type: "deleted"}
  }

  hostedLink(link) {
    const parsed = typeof link === "string" ? parseShortLink(link) : null
    if (!parsed) throw invalidLink()
    if (!REPORTABLE_LINK_TYPES.has(parsed.linkType)) throw new RequestError(400, {type: "notReportable"})
    if (!parsed.hosts.some((h) => this.serverHosts.has(h))) return {type: "otherServer", host: parsed.hosts[0]}
    const stored = this.links.get(parsed.linkKey)
    return stored && stored.linkType === parsed.linkType ? {type: "hosted", link: stored} : {type: "notFound"}
  }

  checkReportRate(address) {
    const since = this.now().getTime() - HOUR
    const recent = (this.reportsByAddress.get(address) ?? []).filter((t) => t > since)
    if (recent.length >= this.reportRateLimit) throw new RequestError(429, {type: "rateLimited", retryAfter: Math.ceil((recent[0] + HOUR - this.now().getTime()) / 1000)})
    recent.push(this.now().getTime())
    this.reportsByAddress.set(address, recent)
  }

  linkById(linkId) {
    return [...this.links.values()].find((l) => l.linkId === linkId)
  }

  linkReports(linkId) {
    return this.reports.filter((r) => r.linkId === linkId)
  }

  reportedLinkIds() {
    return new Set(this.reports.map((r) => r.linkId))
  }

  openLinkCount() {
    return [...this.reportedLinkIds()].filter((id) => this.linkList(id) === "open").length
  }

  linkList(linkId) {
    const decision = this.decisions.get(linkId)
    const lastReportAt = this.linkReports(linkId).reduce((t, r) => (r.createdAt > t ? r.createdAt : t), "")
    if (!decision || lastReportAt > decision.decidedAt) return "open"
    return decision.action === "block" ? "blocked" : "dismissed"
  }

  linkSummary(linkId) {
    const link = this.linkById(linkId)
    const reports = this.linkReports(linkId)
    const counts = {spam: 0, content: 0, other: 0}
    for (const r of reports) counts[r.reason]++
    const times = reports.map((r) => r.createdAt).sort()
    return {
      linkId,
      linkType: link.linkType,
      linkData: link.linkData,
      blocked: link.blocked,
      list: this.linkList(linkId),
      reports: counts,
      firstReportAt: times[0],
      lastReportAt: times[times.length - 1],
      decision: this.decisions.get(linkId) ?? null,
    }
  }
}

function validNotice(notice) {
  return notice === null || (typeof notice === "object" && (notice.ttl === null || (Number.isInteger(notice.ttl) && notice.ttl > 0)))
}
