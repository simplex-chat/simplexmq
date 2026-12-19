import {randomBytes} from "node:crypto"
import {BLOCK_REASONS, COMMENT_MAX_LENGTH, LINK_LISTS, LINK_TYPE_LABELS, REPORT_REASONS} from "../static/media/reports.js"
import {linkTypeChar, parseDestination, parseShortLink, shortLink} from "./links.mjs"

const REPORT_REASON_VALUES = new Set(REPORT_REASONS.map((r) => r.value))
const BLOCK_REASON_VALUES = new Set(BLOCK_REASONS.map((r) => r.value))
const LINK_LIST_VALUES = LINK_LISTS.map((l) => l.value)
const REPORTABLE_LINK_TYPES = new Set(Object.keys(LINK_TYPE_LABELS))
const COMMENTS_SHOWN = 50
const LOGIN_FAILURE_LIMIT = 10
const HOUR = 3600 * 1000
const SESSION_TTL = 12 * HOUR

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
  constructor({
    serverHosts,
    users,
    links,
    reports = [],
    decisions = [],
    destinations = [],
    blockQuota = 20,
    reportRateLimit = 10,
    linkCheckRateLimit = 60,
    openLinksLimit = 10000,
    linkReportsLimit = 1000,
    now = () => new Date(),
  }) {
    this.serverHosts = serverHosts
    this.users = new Map(Object.entries(users))
    this.links = new Map(links.map((l) => [l.linkKey, {...l}]))
    this.reports = reports.map((r) => ({...r}))
    this.decisions = new Map(decisions.map(({linkId, ...d}) => [linkId, d]))
    this.destinations = new Map(destinations.map((d) => [d.destination, {...d}]))
    this.blockQuota = blockQuota
    this.blocksToday = 0
    this.reportRateLimit = reportRateLimit
    this.linkCheckRateLimit = linkCheckRateLimit
    this.openLinksLimit = openLinksLimit
    this.linkReportsLimit = linkReportsLimit
    this.sessions = new Map()
    this.reportsByAddress = new Map()
    this.linkChecksByAddress = new Map()
    this.loginFailuresByAddress = new Map()
    this.now = now
  }

  checkLink(link, address) {
    this.rateLimit(this.linkChecksByAddress, address, this.linkCheckRateLimit).push(this.now().getTime())
    const hosted = this.hostedLink(link)
    if (hosted.type !== "hosted") return hosted
    const {linkType, linkData, blockingInfo} = hosted.link
    return {type: "hosted", linkType, linkData, blocked: blockingInfo !== null}
  }

  addReport({link, reason, comment}, address) {
    if (!REPORT_REASON_VALUES.has(reason)) throw new RequestError(400, {type: "badRequest"})
    if (comment !== null && comment !== undefined && (typeof comment !== "string" || comment.length > COMMENT_MAX_LENGTH)) throw new RequestError(400, {type: "badRequest"})
    const hosted = this.hostedLink(link)
    if (hosted.type === "otherServer") throw new RequestError(400, hosted)
    if (hosted.type === "notFound") throw notFound()
    const recent = this.rateLimit(this.reportsByAddress, address, this.reportRateLimit)
    const {linkId} = hosted.link
    if (this.linkList(linkId) !== "open" && this.openLinkCount() >= this.openLinksLimit) throw new RequestError(503, {type: "busy"})
    if (this.linkReports(linkId).length >= this.linkReportsLimit) throw new RequestError(503, {type: "busy"})
    recent.push(this.now().getTime())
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
      decision: decision && decision.decidedAt >= report.createdAt ? {type: "decided", action: decision.action, decidedAt: decision.decidedAt} : {type: "open"},
    }
  }

  login({name, password}, address) {
    const failures = this.rateLimit(this.loginFailuresByAddress, address, LOGIN_FAILURE_LIMIT)
    if (typeof name !== "string" || this.users.get(name) !== password) {
      failures.push(this.now().getTime())
      throw new RequestError(401, {type: "invalidLogin"})
    }
    const token = randomBytes(24).toString("base64url")
    this.sessions.set(token, {name, expiresAt: this.now().getTime() + SESSION_TTL})
    return {token, session: this.sessionInfo(name)}
  }

  logout(token) {
    this.sessions.delete(token)
    return {type: "loggedOut"}
  }

  sessionUser(token) {
    const session = token && this.sessions.get(token)
    if (!session) throw new RequestError(401, {type: "loginRequired"})
    if (session.expiresAt <= this.now().getTime()) {
      this.sessions.delete(token)
      throw new RequestError(401, {type: "loginRequired"})
    }
    return session.name
  }

  sessionInfo(name) {
    return {type: "session", name, blocksToday: this.blocksToday, blockQuota: this.blockQuota}
  }

  listLinks(list) {
    if (!LINK_LIST_VALUES.includes(list)) throw new RequestError(400, {type: "badRequest"})
    const counts = Object.fromEntries(LINK_LIST_VALUES.map((value) => [value, 0]))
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
        if (!BLOCK_REASON_VALUES.has(decision.reason) || !validNotice(decision.notice)) throw new RequestError(400, {type: "badRequest"})
        if (link.blockingInfo === null) {
          if (this.blockQuota !== 0 && this.blocksToday >= this.blockQuota) throw new RequestError(409, {type: "quotaReached", quota: this.blockQuota})
          this.blocksToday++
          link.blockingInfo = {reason: decision.reason, notice: decision.notice}
        }
        break
      case "unblock":
        link.blockingInfo = null
        break
      case "dismiss":
        if (link.blockingInfo !== null) throw new RequestError(400, {type: "badRequest"})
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
    if (!BLOCK_REASON_VALUES.has(reason)) throw new RequestError(400, {type: "badRequest"})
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
    if (!parsed.hosts.some((h) => this.serverHosts.includes(h))) return {type: "otherServer", host: parsed.hosts[0]}
    const stored = this.links.get(parsed.linkKey)
    return stored && stored.linkType === parsed.linkType ? {type: "hosted", link: stored} : {type: "notFound"}
  }

  rateLimit(timesByAddress, address, limit) {
    const now = this.now().getTime()
    const recent = (timesByAddress.get(address) ?? []).filter((t) => t > now - HOUR)
    timesByAddress.set(address, recent)
    if (recent.length >= limit) throw new RequestError(429, {type: "rateLimited", retryAfter: Math.ceil((recent[0] + HOUR - now) / 1000)})
    return recent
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
    const counts = Object.fromEntries([...REPORT_REASON_VALUES].map((value) => [value, 0]))
    for (const r of reports) counts[r.reason]++
    const times = reports.map((r) => r.createdAt).sort()
    return {
      linkId,
      link: shortLink(this.serverHosts[0], linkTypeChar(link.linkType), link.linkKey),
      linkType: link.linkType,
      linkData: link.linkData,
      blockReason: link.blockingInfo?.reason ?? null,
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
