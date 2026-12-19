import {
  ApiError,
  COMMENT_MAX_LENGTH,
  REPORT_REASONS,
  avatar,
  el,
  formatDate,
  formatRetry,
  linkMeta,
  linkProfile,
  postJson,
  readFragment,
  reportPageUrl,
  statusPageUrl,
} from "./reports.js"

const main = document.getElementById("report")

window.addEventListener("hashchange", start)
start()

function start() {
  const fragment = readFragment(location.hash)
  switch (fragment.type) {
    case "link":
      return checkLink(fragment.link)
    case "status":
      return showStatus(fragment.statusToken)
    case "empty":
      return showLinkInput()
  }
}

function render(...children) {
  main.replaceChildren(...children)
}

function showLinkInput(error) {
  const input = el("input", {id: "link-input", class: "field", type: "url", required: true, placeholder: "https://smp.example.com/g#…", autocomplete: "off"})
  const form = el(
    "form",
    {class: "stack", onsubmit: (e) => (e.preventDefault(), checkLink(input.value.trim()))},
    el("label", {class: "label", for: "link-input"}, "Link to report"),
    input,
    error && el("p", {class: "error", role: "alert"}, error),
    el("button", {class: "button", type: "submit"}, "Check link"),
  )
  render(el("h1", {}, "Report a link"), el("p", {class: "lead"}, "Paste a group, channel or contact link hosted on this server."), form)
  input.focus()
}

async function checkLink(link) {
  render(el("h1", {}, "Report a link"), el("p", {class: "muted"}, "Checking the link…"))
  try {
    const result = await postJson("/report/api/link", {link})
    switch (result.type) {
      case "hosted":
        return result.blocked ? showAlreadyBlocked(result) : showReportForm(link, result)
      case "otherServer":
        return showOtherServer(link, result.host)
      case "notFound":
        return showNotFound()
    }
  } catch (e) {
    showLinkInput(errorText(e))
  }
}

function linkCard(result) {
  const profile = linkProfile(result.linkType, result.linkData)
  return el(
    "div",
    {class: "link-card"},
    avatar(profile, "avatar"),
    el("div", {class: "link-card-text"}, el("b", {}, profile?.name ?? "Unnamed"), el("small", {}, linkMeta(result.linkType, profile)), profile?.description && el("p", {class: "link-description"}, profile.description)),
  )
}

function showReportForm(link, result) {
  const comment = el("textarea", {id: "comment", class: "field", rows: "4", maxlength: String(COMMENT_MAX_LENGTH)})
  const counter = el("small", {class: "muted counter"}, `0 / ${COMMENT_MAX_LENGTH}`)
  comment.addEventListener("input", () => (counter.textContent = `${comment.value.length} / ${COMMENT_MAX_LENGTH}`))
  const errorLine = el("p", {class: "error", role: "alert", hidden: true})
  const submit = el("button", {class: "button", type: "submit"}, "Send report")
  const form = el(
    "form",
    {class: "stack", onsubmit: (e) => (e.preventDefault(), sendReport())},
    el(
      "fieldset",
      {class: "reasons"},
      el("legend", {class: "label"}, "Reason"),
      REPORT_REASONS.map((r, i) => el("label", {class: "choice"}, el("input", {type: "radio", name: "reason", value: r.value, required: true, id: `reason-${r.value}`, checked: i === 0}), r.label)),
    ),
    el("label", {class: "label", for: "comment"}, "Details (optional)"),
    comment,
    counter,
    errorLine,
    submit,
    el("p", {class: "fine"}, "The operator of this server sees the link, its profile, the reason and your details. Your IP address is kept in memory for one hour to limit the number of reports, and is not saved with the report."),
  )
  render(el("h1", {}, "Report a link"), linkCard(result), el("p", {class: "ok"}, "✓ Hosted on this server"), form)

  async function sendReport() {
    submit.disabled = true
    errorLine.hidden = true
    const reason = form.querySelector("input[name=reason]:checked").value
    try {
      const {statusToken} = await postJson("/report/api/reports", {link, reason, comment: comment.value.trim() || null})
      showSent(statusToken)
    } catch (e) {
      errorLine.textContent = errorText(e)
      errorLine.hidden = false
      submit.disabled = false
    }
  }
}

function showSent(statusToken) {
  const url = statusPageUrl(location.origin, statusToken)
  const field = el("input", {id: "status-link", class: "field mono", readonly: true, value: url})
  const copy = el("button", {class: "button secondary", type: "button", onclick: () => navigator.clipboard.writeText(url).then(() => (copy.textContent = "Copied"))}, "Copy")
  history.replaceState(null, "", `#${new URLSearchParams({status: statusToken})}`)
  render(
    el("h1", {}, "Report sent"),
    el("p", {class: "lead"}, "The operator of this server will review it. Keep this link to see the decision:"),
    el("div", {class: "row"}, field, copy),
    el("p", {class: "fine"}, "Anyone with this link can see the decision. It works until 30 days after the decision."),
  )
}

async function showStatus(statusToken) {
  render(el("h1", {}, "Report status"), el("p", {class: "muted"}, "Loading…"))
  try {
    const {reportedAt, decision} = await postJson("/report/api/status", {statusToken})
    render(el("h1", {}, "Report status"), el("dl", {class: "facts"}, el("dt", {}, "Reported"), el("dd", {}, formatDate(reportedAt)), el("dt", {}, "Decision"), el("dd", {}, decisionText(decision))))
  } catch (e) {
    render(el("h1", {}, "Report status"), el("p", {class: "error", role: "alert"}, e instanceof ApiError && e.body.type === "notFound" ? "This report was not found. Reports are deleted 30 days after the decision." : errorText(e)))
  }
}

function decisionText(decision) {
  if (decision.type === "open") return "Waiting for review"
  switch (decision.action) {
    case "block":
      return `Link blocked on ${formatDate(decision.decidedAt)}`
    case "unblock":
      return `Link unblocked on ${formatDate(decision.decidedAt)}`
    case "dismiss":
      return `Reviewed on ${formatDate(decision.decidedAt)}, the link was not blocked`
  }
}

function showAlreadyBlocked(result) {
  render(el("h1", {}, "Report a link"), linkCard(result), el("p", {class: "lead"}, "This link is already blocked by the operator of this server."))
}

function showOtherServer(link, host) {
  render(
    el("h1", {}, "Report a link"),
    el("p", {class: "lead"}, "This link is hosted on another server: ", el("b", {}, host), ". Only its operator can block it."),
    el("a", {class: "button", href: reportPageUrl(host, link), rel: "noreferrer"}, `Report on ${host}`),
  )
}

function showNotFound() {
  render(el("h1", {}, "Report a link"), el("p", {class: "lead"}, "This link was not found on this server. It may have been deleted."), el("button", {class: "button secondary", type: "button", onclick: reportAnother}, "Report another link"))
}

function reportAnother() {
  history.replaceState(null, "", location.pathname)
  showLinkInput()
}

function errorText(e) {
  if (!(e instanceof ApiError)) return "The server cannot be reached. Check your connection and try again."
  switch (e.body.type) {
    case "invalidLink":
      return "This is not a SimpleX link. Copy the link from the app and try again."
    case "notReportable":
      return "This kind of link cannot be reported. Report a group, channel or contact link."
    case "rateLimited":
      return `Too many reports from your network. Try again in ${formatRetry(e.body.retryAfter)}.`
    case "busy":
      return "This server receives too many reports now. Try again later."
    default:
      return "The report was not sent. Try again later."
  }
}
