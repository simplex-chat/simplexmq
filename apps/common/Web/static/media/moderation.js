import {ApiError, BLOCK_REASONS, LINK_LISTS, LINK_TYPE_LABELS, REPORT_REASONS, avatar, el, formatAge, formatDate, formatRetry, getJson, linkMeta, linkProfile, postJson, themeSwitch} from "./reports.js"

const SESSION_ENDED = "Your session ended. Log in again."

const NOTICE_TTLS = [
  {value: "none", label: "No", ttl: undefined},
  {value: "7d", label: "For 7 days", ttl: 7 * 86400},
  {value: "30d", label: "For 30 days", ttl: 30 * 86400},
  {value: "always", label: "Always", ttl: null},
]

const REASON_LABELS = {spam: "Spam", content: "Illegal content", other: "Other"}

const root = document.getElementById("moderation")
const state = {session: null, view: "links", list: "open", links: [], counts: {}, selected: null, detail: null, destinations: []}

start()

async function start() {
  if (await load(refreshSession, null)) await showLinks()
}

async function load(action, sessionEndedText = SESSION_ENDED) {
  try {
    await action()
    return true
  } catch (e) {
    if (e instanceof ApiError && e.body.type === "loginRequired") showLogin(sessionEndedText)
    else root.replaceChildren(el("p", {class: "error", role: "alert"}, e instanceof ApiError ? "The server refused the request. Reload the page to try again." : "The server cannot be reached. Reload the page to try again."))
    return false
  }
}

function showLogin(error) {
  const name = el("input", {id: "login-name", class: "field", autocomplete: "username", required: true})
  const password = el("input", {id: "login-password", class: "field", type: "password", autocomplete: "current-password", required: true})
  const errorLine = el("p", {class: "error", role: "alert", hidden: !error}, error)
  const form = el(
    "form",
    {class: "stack login", onsubmit: (e) => (e.preventDefault(), login())},
    el("div", {class: "login-head"}, el("span", {class: "brand", role: "img", "aria-label": "SimpleX"}), themeSwitch()),
    el("h1", {}, "Moderation"),
    el("p", {class: "muted"}, location.host),
    el("label", {class: "label", for: "login-name"}, "Name"),
    name,
    el("label", {class: "label", for: "login-password"}, "Password"),
    password,
    errorLine,
    el("button", {class: "button", type: "submit"}, "Log in"),
  )
  root.replaceChildren(form)
  name.focus()

  async function login() {
    try {
      state.session = await postJson("/moderation/api/login", {name: name.value, password: password.value})
      await showLinks()
    } catch (e) {
      errorLine.textContent = e instanceof ApiError && e.body.type === "invalidLogin" ? "Wrong name or password." : e instanceof ApiError && e.body.type === "rateLimited" ? `Too many attempts. Try again in ${formatRetry(e.body.retryAfter)}.` : "The server cannot be reached."
      errorLine.hidden = false
      password.value = ""
    }
  }
}

async function logout() {
  await postJson("/moderation/api/logout", {}).catch(() => {})
  state.session = null
  showLogin()
}

function topBar() {
  const {name, blocksToday, blockQuota} = state.session
  const quota = blockQuota === 0 ? `${blocksToday} blocks today` : `Blocks today: ${blocksToday} of ${blockQuota}`
  return el(
    "header",
    {class: "topbar"},
    el("span", {class: "brand", role: "img", "aria-label": "SimpleX"}),
    el("b", {class: "host"}, location.host),
    el(
      "nav",
      {class: "views"},
      el("button", {class: state.view === "links" ? "view on" : "view", type: "button", onclick: showLinks}, "Links"),
      el("button", {class: state.view === "servers" ? "view on" : "view", type: "button", onclick: showServers}, "Servers"),
    ),
    el("span", {class: "quota"}, quota),
    el("span", {class: "muted"}, name),
    el("button", {class: "button secondary small", type: "button", onclick: logout}, "Log out"),
    themeSwitch(),
  )
}

async function refreshSession() {
  state.session = await getJson("/moderation/api/session")
}

async function loadLinks() {
  const result = await getJson(`/moderation/api/links?list=${state.list}`)
  state.links = result.links
  state.counts = result.counts
  if (!state.links.some((l) => l.linkId === state.selected)) state.selected = state.links[0]?.linkId ?? null
  state.detail = state.selected ? await getJson(`/moderation/api/links/${state.selected}`) : null
}

async function showLinks() {
  state.view = "links"
  if (await load(loadLinks)) renderLinks()
}

function renderLinks() {
  const toolbar = el(
    "div",
    {class: "toolbar"},
    el(
      "div",
      {class: "tabs", role: "tablist"},
      LINK_LISTS.map((l) => el("button", {class: l.value === state.list ? "tab on" : "tab", type: "button", role: "tab", "aria-selected": String(l.value === state.list), onclick: () => selectList(l.value)}, `${l.label} `, el("span", {class: "count"}, state.counts[l.value] ?? 0))),
    ),
    el("button", {class: "button secondary small refresh", type: "button", onclick: showLinks}, "Refresh"),
  )
  const body = state.links.length === 0 ? el("p", {class: "empty"}, emptyText()) : el("div", {class: "panes"}, el("div", {class: "table"}, linkTable()), state.detail && linkDetail(state.detail))
  root.replaceChildren(topBar(), toolbar, body)
}

function emptyText() {
  switch (state.list) {
    case "open":
      return "No open reports. New reports appear here."
    case "blocked":
      return "No links were blocked from this panel."
    case "dismissed":
      return "No reports were dismissed."
  }
}

async function selectList(list) {
  state.list = list
  state.selected = null
  await showLinks()
}

async function selectLink(linkId) {
  state.selected = linkId
  if (await load(async () => (state.detail = await getJson(`/moderation/api/links/${linkId}`)))) renderLinks()
}

function linkTable() {
  return el(
    "table",
    {class: "links"},
    el("thead", {}, el("tr", {}, el("th", {}, "Link"), el("th", {class: "n"}, "Reports"), el("th", {}, "Reasons"), el("th", {}, "Last report"))),
    el(
      "tbody",
      {},
      state.links.map((link) => {
        const profile = linkProfile(link.linkType, link.linkData)
        return el(
          "tr",
          {class: link.linkId === state.selected ? "sel" : null, tabindex: "0", onclick: () => selectLink(link.linkId), onkeydown: (e) => e.key === "Enter" && selectLink(link.linkId)},
          el("td", {}, el("div", {class: "link-cell"}, avatar(profile, profile?.image ? "avatar small blur" : "avatar small"), el("div", {}, el("b", {}, profile?.name ?? "Unnamed"), el("small", {}, LINK_TYPE_LABELS[link.linkType])))),
          el("td", {class: "n"}, totalReports(link.reports)),
          el("td", {}, reasonChips(link.reports)),
          el("td", {class: "muted"}, formatAge(link.lastReportAt)),
        )
      }),
    ),
  )
}

function totalReports(reports) {
  return Object.values(reports).reduce((a, b) => a + b, 0)
}

function reasonChips(reports) {
  return REPORT_REASONS.filter((r) => reports[r.value] > 0).map((r) => el("span", {class: `chip ${r.value}`}, `${REASON_LABELS[r.value]} ${reports[r.value]}`))
}

function linkDetail(link) {
  const profile = linkProfile(link.linkType, link.linkData)
  const image = profile?.image ? el("button", {class: "image-toggle", type: "button", title: "Show image", onclick: (e) => e.currentTarget.classList.toggle("shown")}, avatar(profile, "avatar large blur")) : avatar(profile, "avatar large")
  return el(
    "aside",
    {class: "detail"},
    el("div", {class: "link-cell"}, image, el("div", {}, el("b", {class: "detail-name"}, profile?.name ?? "Unnamed"), el("small", {}, linkMeta(link.linkType, profile)))),
    profile?.fullName && profile.fullName !== profile.name && el("p", {}, profile.fullName),
    profile?.description && el("p", {class: "pre"}, profile.description),
    profile?.welcome && profile.welcome !== profile.description && el("p", {class: "pre muted"}, profile.welcome),
    !profile && el("p", {class: "muted"}, "The link has no profile data."),
    el(
      "dl",
      {class: "facts"},
      el("dt", {}, "Link"),
      el("dd", {class: "mono"}, link.link),
      el("dt", {}, "Link ID"),
      el("dd", {class: "mono"}, link.linkId),
      el("dt", {}, "First report"),
      el("dd", {}, formatDate(link.firstReportAt)),
      el("dt", {}, "Reports"),
      el("dd", {}, totalReports(link.reports), " ", reasonChips(link.reports)),
      link.decision && el("dt", {}, "Decision"),
      link.decision && el("dd", {}, `${decisionLabel(link.decision.action)} by ${link.decision.decidedBy}, ${formatDate(link.decision.decidedAt)}`),
    ),
    el("h3", {}, "Comments"),
    link.comments.length === 0 ? el("p", {class: "muted"}, "No comments.") : el("ul", {class: "comments"}, link.comments.map((c) => el("li", {}, el("small", {class: "muted"}, `${REASON_LABELS[c.reason]} · ${formatAge(c.createdAt)}`), el("p", {class: "pre"}, c.comment)))),
    decisionForm(link),
  )
}

function decisionLabel(action) {
  return {block: "Blocked", unblock: "Unblocked", dismiss: "Dismissed"}[action]
}

function decisionForm(link) {
  const errorLine = el("p", {class: "error", role: "alert", hidden: true})
  if (link.blockReason) {
    const keep = link.list === "open" && el("button", {class: "button secondary", type: "button", onclick: () => decide({type: "block", reason: link.blockReason, notice: null})}, "Keep blocked")
    return el(
      "div",
      {class: "decision"},
      el("p", {class: "muted"}, `Blocked: ${blockReasonLabel(link.blockReason)}`),
      errorLine,
      el("div", {class: "row"}, el("button", {class: "button secondary", type: "button", onclick: () => decide({type: "unblock"})}, "Unblock link"), keep),
    )
  }
  const dismiss = link.list === "open" && el("button", {class: "button secondary", type: "button", onclick: () => decide({type: "dismiss"})}, "Dismiss")
  const reason = el("select", {id: "block-reason", class: "field"}, BLOCK_REASONS.map((r) => el("option", {value: r.value}, r.label)))
  const notice = el("select", {id: "block-notice", class: "field"}, NOTICE_TTLS.map((n) => el("option", {value: n.value}, n.label)))
  return el(
    "div",
    {class: "decision"},
    el("label", {class: "label", for: "block-reason"}, "Reason shown in the apps"),
    reason,
    el("label", {class: "label", for: "block-notice"}, "Prevent the owner's app from creating new links"),
    notice,
    el("small", {class: "muted"}, "Applies to this server, or to all preset servers when this server is preset in the app."),
    errorLine,
    el(
      "div",
      {class: "row"},
      el("button", {class: "button danger", type: "button", onclick: () => decide(blockDecision(reason.value, notice.value))}, "Block link"),
      dismiss,
    ),
  )

  async function decide(decision) {
    try {
      await postJson(`/moderation/api/links/${link.linkId}/decision`, decision)
    } catch (e) {
      if (e instanceof ApiError && e.body.type === "loginRequired") return showLogin(SESSION_ENDED)
      errorLine.textContent = e instanceof ApiError && e.body.type === "quotaReached" ? `The daily limit of ${e.body.quota} blocks is reached. Raise daily_block_queue_quota in the ini file or try tomorrow.` : "The decision was not saved. Try again."
      errorLine.hidden = false
      return
    }
    if (await load(refreshSession)) await showLinks()
  }
}

function blockDecision(reason, noticeValue) {
  const {ttl} = NOTICE_TTLS.find((n) => n.value === noticeValue)
  return {type: "block", reason, notice: ttl === undefined ? null : {ttl}}
}

async function showServers() {
  state.view = "servers"
  if (await load(async () => (state.destinations = (await getJson("/moderation/api/destinations")).destinations))) renderServers()
}

function renderServers(error) {
  const destination = el("input", {id: "destination", class: "field mono", required: true, placeholder: "smp.example.net, *.example.net or 203.0.113.0/24"})
  const reason = el("select", {id: "destination-reason", class: "field"}, BLOCK_REASONS.map((r) => el("option", {value: r.value}, r.label)))
  const errorLine = el("p", {class: "error", role: "alert", hidden: !error}, error)
  const form = el(
    "form",
    {class: "add-destination", onsubmit: (e) => (e.preventDefault(), addDestination())},
    el("div", {class: "stack grow"}, el("label", {class: "label", for: "destination"}, "Server host name or IP address"), destination),
    el("div", {class: "stack"}, el("label", {class: "label", for: "destination-reason"}, "Reason shown in the apps"), reason),
    el("button", {class: "button danger", type: "submit"}, "Stop forwarding"),
  )
  const list = state.destinations.length === 0 ? el("p", {class: "empty"}, "Messages are forwarded to all servers.") : el("div", {class: "table"}, destinationTable(removeDestination))
  root.replaceChildren(
    topBar(),
    el("section", {class: "servers"}, el("h2", {}, "Servers this server does not forward to"), el("p", {class: "muted"}, "Apps that send messages to these servers through this server get an error with the reason. Each operator decides this for its own servers."), form, errorLine, list),
  )

  async function addDestination() {
    try {
      await postJson("/moderation/api/destinations", {destination: destination.value.trim(), reason: reason.value})
    } catch (e) {
      if (e instanceof ApiError && e.body.type === "loginRequired") return showLogin(SESSION_ENDED)
      return renderServers(e instanceof ApiError && e.body.type === "invalidDestination" ? "Enter a host name, *.domain, an IP address or an IP range." : e instanceof ApiError && e.body.type === "duplicate" ? "This server is already in the list." : "The server was not added. Try again.")
    }
    await showServers()
  }

  async function removeDestination(value) {
    if (await load(() => postJson("/moderation/api/destinations/delete", {destination: value}).catch(ignoreNotFound))) await showServers()
  }
}

function blockReasonLabel(reason) {
  return BLOCK_REASONS.find((r) => r.value === reason)?.label
}

function ignoreNotFound(e) {
  if (!(e instanceof ApiError && e.body.type === "notFound")) throw e
}

function destinationTable(remove) {
  return el(
    "table",
    {class: "links"},
    el("thead", {}, el("tr", {}, el("th", {}, "Server"), el("th", {}, "Reason"), el("th", {}, "Added"), el("th", {class: "n"}, "Refused"), el("th", {}))),
    el(
      "tbody",
      {},
      state.destinations.map((d) =>
        el(
          "tr",
          {},
          el("td", {class: "mono"}, d.destination),
          el("td", {}, blockReasonLabel(d.reason)),
          el("td", {class: "muted"}, `${d.createdBy}, ${formatDate(d.createdAt)}`),
          el("td", {class: "n"}, d.refused),
          el("td", {}, el("button", {class: "button secondary small", type: "button", onclick: () => remove(d.destination)}, "Remove")),
        ),
      ),
    ),
  )
}
