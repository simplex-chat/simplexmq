"use strict"

{
  const LISTS = ["new", "review", "reported", "blocked", "processed"]
  const LIST_TITLES = {new: "New", review: "In review", reported: "Reported again", blocked: "Blocked", processed: "Processed"}
  const REASONS = {spam: "Spam", content: "Content", other: "Other"}
  const BLOCK_REASONS = ["spam", "content"]
  const NO_REASON = ["", ""]
  const NO_NOTICE = "0"
  const DEFAULT_NOTICE = "7"
  const NOTICE_DAYS = [[NO_NOTICE, "No notice"], ["1", "1 day"], [DEFAULT_NOTICE, "1 week"], ["30", "1 month"], ["365", "1 year"]]
  const DAY_SECONDS = 86400
  const NOTICE_HINT = "Until the notice expires, the app of the link's owner will not create new addresses, group and channel links on this server."
  const NOTICES_ADD_UP = "The notices of several links of one owner are added up."
  const SESSION_KEY = "smp_admin_session"
  const DOUBLE_CLICK_MS = 500
  const MAX_SHOWN_TEXT = 1000
  const LIST_PAGE = 100
  const MISSING_LINK = "This link does not exist on this server."
  const IMAGE_NOT_SHOWN = "The profile picture is not shown: it is too large, or its format is not supported."
  const CONTACT_LINKS_ONLY = "Only links of SimpleX addresses, groups and channels are accepted"
  const VERIFY_LINK = "The server does not know if this is an address or a one-time invitation. It is recommended to verify this link by connecting to it."
  const VERIFY_LINKS = "For some of these links, the server does not know if they are addresses or one-time invitations. It is recommended to verify them by connecting to them."

  const admin = document.getElementById("admin")
  const title = document.querySelector("h1")

  let shownView = 0
  let shownHash = null
  let commandError = null
  let addedLinks = []
  let typedLinks = ""
  let addReason = NO_REASON[0]
  let addComment = ""
  let listSize = LIST_PAGE
  let blocksLeft = null
  let selected = new Set()
  let reportBack = "#new"

  class AdminError extends Error {
    constructor(error) {
      super(errorMessage(error))
      this.type = error.type
    }
  }

  class BadCommand extends Error {}

  const errorMessage = ({type, data}) => {
    switch (type) {
      case "login": return "Wrong password."
      case "loginLimit": return "Too many wrong passwords, please try again in an hour."
      case "session": return "Log in again."
      case "notFound": return "This link or its reports are not on this server."
      case "list": return `This action is not available for a link in the list ${LIST_TITLES[data]}.`
      case "quota": return data < 0 ? "Blocking is prohibited in the server settings." : `The daily limit of ${data} blocked links is reached.`
      case "comment": return `The comment is longer than ${data} characters.`
      default: return `Server error: ${JSON.stringify(data)}.`
    }
  }

  const session = () => sessionStorage.getItem(SESSION_KEY)

  const sendCommand = async (type, data) => {
    const token = session()
    const response = await fetch(location.pathname + location.search, {
      method: "POST",
      headers: {"Content-Type": "application/json", ...(token ? {Authorization: "Bearer " + token} : {})},
      body: JSON.stringify(data === undefined ? {type} : {type, data})
    })
    if (response.status === 400) throw new BadCommand("The server did not accept this request.")
    if (!response.ok) throw new Error(`Server error: ${response.status}.`)
    const result = await response.json()
    if (result.type !== "error") return result.data
    if (result.data.type === "session" && session() === token) sessionStorage.removeItem(SESSION_KEY)
    throw new AdminError(result.data)
  }

  const send = (type, data) => sendCommand("session", {type, data})

  const h = (tag, props, ...children) => {
    const element = document.createElement(tag)
    for (const [name, value] of Object.entries(props)) {
      if (typeof value === "function") element.addEventListener(name, value)
      else if (value !== undefined) element.setAttribute(name, value)
    }
    element.append(...children.flat().filter((c) => c !== null && c !== ""))
    return element
  }

  const par = (text) => h("p", {class: "reports-text"}, text)
  const errorText = (text) => h("p", {class: "reports-error", role: "alert"}, text)
  const meta = (...content) => h("p", {class: "reports-meta"}, ...content)
  const action = (label, click, danger = false) => h("button", {type: "button", class: "reports-action" + (danger ? " reports-action-danger" : ""), click}, label)
  const profileText = (cls, text) => {
    if (text.length <= MAX_SHOWN_TEXT) return h("p", {class: cls}, text)
    const shown = h("p", {class: cls, tabindex: "-1"}, text.slice(0, MAX_SHOWN_TEXT) + "… ", action("Show all", () => {
      shown.replaceChildren(text)
      shown.focus({preventScroll: true})
    }))
    return shown
  }
  const submitButton = (label) => h("div", {}, h("button", {type: "submit", class: "reports-action"}, label))

  const timeText = (seconds) => new Date(seconds * 1000).toISOString().slice(0, 16).replace("T", " ") + " UTC"
  const reportsText = (n) => n + (n === 1 ? " report" : " reports")
  const reasonText = (reason) => REASONS[reason || "other"]

  const statusText = ({type, data}) => (type === "blocked" ? `blocked (${reasonText(data)})` : type === "review" ? "in review" : type)

  const queueText = (state) => {
    if (!state) return "Deleted"
    const {type, data} = state.queueStatus
    return type === "active" ? "Active" : type === "blocked" ? "Blocked: " + reasonText(data.reason) : "Off"
  }

  const listOf = ({reportStatus: {type}, newReportCount}) => {
    if (type === "new" || type === "review" || type === "blocked") return type
    return newReportCount > 0 ? "reported" : "processed"
  }

  const isBlocked = ({linkState, reported}) => linkState.queueStatus.type === "blocked" || Boolean(reported && listOf(reported) === "blocked")
  const canBlock = (l) => Boolean(l.linkState) && !isBlocked(l)
  const isActive = (l) => canBlock(l) && l.linkState.queueStatus.type === "active"

  const blocksLeftText = () => (blocksLeft === 0 ? "No blocks left today" : blocksLeft === 1 ? "1 block left today" : `${blocksLeft} blocks left today`)

  const blocksLeftNote = (count) => {
    if (blocksLeft === null) return null
    if (blocksLeft === 0) return h("p", {class: "reports-error"}, blocksLeftText() + ".")
    if (count > blocksLeft) return h("p", {class: "reports-error"}, `${blocksLeftText()}: only the first ${blocksLeft} of ${count} links will be blocked.`)
    return meta(blocksLeftText() + ".")
  }

  const isUnverified = (state) => !state.queueMode && !state.content

  const selectInput = (id, options, selected) =>
    h("select", {class: "reports-select", id}, options.map(([value, text]) => h("option", {value, selected: value === selected ? "" : undefined}, text)))

  const dialogField = (label, input) => h("p", {class: "reports-dialog-field"}, h("label", {class: "reports-label", for: input.id}, label), input)

  const commentInput = (id, value, input) => {
    const field = h("textarea", {class: "reports-input", id, rows: "3", maxlength: admin.dataset.maxComment, input})
    field.value = value
    return field
  }

  const confirmStep = ({heading, text, warning, label, danger, fields = [], canConfirm = () => true}) =>
    new Promise((resolve) => {
      const openedAt = performance.now()
      const confirm = () => {
        if (performance.now() - openedAt > DOUBLE_CLICK_MS) dialog.close("ok")
      }
      const confirmButton = action(label, confirm, danger)
      confirmButton.disabled = !canConfirm()
      const dialog = h("dialog", {class: "reports-dialog", "aria-labelledby": "confirm-title", "aria-describedby": "confirm-text", close: () => {
        dialog.remove()
        resolve(dialog.returnValue === "ok")
      }, change: () => {
        confirmButton.disabled = !canConfirm()
      }},
        h("h2", {id: "confirm-title", class: "reports-dialog-title"}, heading),
        h("div", {id: "confirm-text"}, h("p", {}, text), warning ? h("p", {class: "reports-error reports-dialog-warning"}, warning) : null),
        fields,
        h("div", {class: "reports-dialog-buttons"}, action("Cancel", () => dialog.close()), confirmButton)
      )
      document.body.append(dialog)
      dialog.showModal()
    })

  const commonReportReason = (links) => {
    const reasons = new Set(links.map(({reportReason}) => reportReason))
    return reasons.size === 1 ? [...reasons][0] : undefined
  }

  const confirmBlock = async (links, initialComment) => {
    const one = links.length === 1
    const unverified = links.some(({linkState}) => isUnverified(linkState))
    const preselected = commonReportReason(links)
    const reasonOptions = BLOCK_REASONS.map((r) => [r, REASONS[r]])
    const reason = selectInput("confirm-reason", preselected ? reasonOptions : [NO_REASON, ...reasonOptions], preselected)
    const notice = selectInput("confirm-notice", NOTICE_DAYS, DEFAULT_NOTICE)
    const comment = commentInput("confirm-comment", initialComment)
    const confirmed = await confirmStep({
      heading: one ? "Block this link?" : `Block ${links.length} links?`,
      text: one ? "People will not be able to connect with it until you unblock it." : "People will not be able to connect with them until you unblock them.",
      warning: unverified ? (one ? VERIFY_LINK : VERIFY_LINKS) : "",
      label: "Block",
      danger: true,
      fields: [dialogField("Reason", reason), dialogField("Notice", notice), meta(one ? NOTICE_HINT : `${NOTICE_HINT} ${NOTICES_ADD_UP}`), dialogField("Comment", comment), blocksLeftNote(links.length)],
      canConfirm: () => reason.value !== NO_REASON[0]
    })
    if (!confirmed) return null
    return {info: {reason: reason.value, ...(notice.value === NO_NOTICE ? {} : {notice: {ttl: Number(notice.value) * DAY_SECONDS}})}, comment: comment.value}
  }

  const confirmDelete = async (heading, text, permanent, label) =>
    (await confirmStep({heading, text, label: "Continue"})) &&
    (await confirmStep({heading: "Delete permanently?", text: permanent, label, danger: true}))

  const shownEntries = () => [...admin.querySelectorAll(".reports-entry, .reports-entry li")]

  const focusView = (entryIndex) => {
    const entries = shownEntries()
    const element = document.getElementById("password") || entries[Math.min(entryIndex, entries.length - 1)] || admin.querySelector("[aria-current]") || admin.querySelector("a")
    if (element) element.focus({preventScroll: true})
  }

  const showAndFocus = async (entryIndex = -1) => {
    if (await show()) focusView(entryIndex)
  }

  const run = async (command, focusIndex = null) => {
    const hash = shownHash
    const entryIndex = shownEntries().findLastIndex((e) => e.contains(document.activeElement))
    const startedAt = performance.now()
    admin.inert = true
    try {
      await command()
    } catch (e) {
      commandError = e
    }
    await show()
    await new Promise((resolve) => setTimeout(resolve, startedAt + DOUBLE_CLICK_MS - performance.now()))
    admin.inert = false
    focusView(location.hash !== hash ? -1 : focusIndex ?? entryIndex)
  }

  const sendLinks = async (type, links, ...params) => {
    if (links.length === 0) return
    const errors = await send(type, [links, ...params])
    if (links.length === 1 && errors.length === 1) throw new AdminError(errors[0][1])
    if (errors.length > 0) throw new Error(errors.map(([link, error]) => `${link}: ${errorMessage(error)}`).join("\n"))
  }

  const sendBlock = (links, {info, comment}) => sendLinks("block", links.map(({link}) => link), info, comment)

  const blockLink = async (l, comment) => {
    const block = await confirmBlock([l], comment)
    if (block) await run(() => sendBlock([l], block))
  }

  const removeFromReports = async ({linkState, reported}) => {
    const list = listOf(reported)
    const kept = list === "blocked" && linkState
    const text = "The link will be removed from all its reports and will leave the lists. The reports will stay. " + (kept ? "The link will stay blocked." : "The link itself will not be deleted or blocked.")
    if (await confirmStep({heading: "Remove from all reports?", text, label: "Remove from all reports", danger: true})) {
      await run(async () => {
        await send("removeFromReports", reported.reportedQueueId)
        history.replaceState(null, "", "#" + list)
      })
    }
  }

  const deleteReport = async (reportId) => {
    const text = "The report will be deleted for all its links. A link left without reports will leave the lists; a blocked link will stay blocked."
    if (await confirmDelete("Delete this report?", text, "A deleted report cannot be restored.", "Delete report")) {
      await run(async () => {
        await send("deleteReport", reportId)
        history.replaceState(null, "", reportBack)
      })
    }
  }

  const distinctQueues = (links) => {
    const fullLinksFirst = [...links.filter((l) => !l.linkState.content), ...links.filter((l) => l.linkState.content)]
    return [...new Map(fullLinksFirst.map((l) => [l.linkState.queueId, l])).values()]
  }

  const addLinks = (links) => sendLinks("addLinks", links, addReason === "other" ? null : addReason, addComment)

  const reviewWithReason = (button) => {
    button.dataset.needsReason = ""
    button.disabled = addReason === NO_REASON[0]
  }

  const reasonField = () => {
    const select = selectInput("add-reason", [NO_REASON, ...Object.entries(REASONS)], addReason)
    select.addEventListener("change", () => {
      addReason = select.value
      for (const button of admin.querySelectorAll("[data-needs-reason]")) button.disabled = addReason === NO_REASON[0]
    })
    return [h("label", {class: "reports-label", for: "add-reason"}, "Reason"), h("div", {}, select)]
  }

  const commentField = () => {
    const field = commentInput("add-comment", addComment, () => {
      addComment = field.value
    })
    return [h("label", {class: "reports-label", for: "add-comment"}, "Comment"), field]
  }

  const reviewAll = (links) => run(() => addLinks(links.filter(({reported}) => !reported || listOf(reported) !== "review").map(({link}) => link)))

  const blockAll = async (links, comment) => {
    const block = await confirmBlock(links, comment)
    if (block) await run(() => sendBlock(links, block))
  }

  const profileView = ({linkState}) => {
    if (!linkState) return []
    if (!linkState.content) {
      return [meta("Full link: the server has no profile for it."), isUnverified(linkState) ? h("p", {class: "reports-error"}, VERIFY_LINK) : null]
    }
    const {Left: error, Right: c} = linkState.content
    if (!c) return [par("Link data is not available: " + error)]
    const name = c.displayName + (c.fullName && c.fullName !== c.displayName ? ` (${c.fullName})` : "")
    return [
      h("div", {class: "reports-content"},
        c.image && c.image.type === "picture" ? h("span", {class: "reports-picture", tabindex: "0", role: "img", "aria-label": "Blurred picture"}, h("img", {class: "reports-image", alt: "", src: c.image.data})) : null,
        h("div", {}, profileText("reports-name", name), [c.shortDescr, c.description, c.message].filter(Boolean).map((text) => profileText("reports-text", text)), c.image && c.image.type === "notShown" ? meta(IMAGE_NOT_SHOWN) : null))
    ]
  }

  const entryActions = (l, addView, selection, queuePage) => {
    const {link, linkState, reported} = l
    const list = reported ? listOf(reported) : null
    const id = reported && reported.reportedQueueId
    const review = action("Review", () => run(() => (addView ? addLinks([link]) : send("review", id))))
    if (addView) reviewWithReason(review)
    const canReview = canBlock(l) && (list === "new" || (addView && list !== "review"))
    const queueAction = !linkState ? null : isBlocked(l) ? action("Unblock", () => run(() => send("unblock", linkState.queueId))) : action("Block", () => blockLink(l, addView ? addComment : ""), true)
    const canDismiss = list === "new" || list === "review" || list === "reported"
    return h("div", {class: "reports-actions"},
      selection && canBlock(l) ? selection.checkbox(l) : null,
      canReview ? review : null,
      queueAction,
      canDismiss ? action("Dismiss", () => run(() => send("dismiss", id))) : null,
      queuePage && reported ? action("Remove from all reports", () => removeFromReports(l), true) : null)
  }

  const reportText = ({reason, reportedAt, fromAdmin}) => `${fromAdmin ? "Operator · " : ""}${reasonText(reason)} · ${timeText(reportedAt)}`

  const reportItem = (isNew, [reportId, report]) =>
    h("li", {tabindex: "-1"},
      h("div", {class: "reports-item"},
        h("span", {class: "reports-meta"}, isNew ? h("strong", {class: "reports-new"}, "New") : null, `${isNew ? " · " : ""}${reportText(report)}`),
        h("a", {href: "#report=" + reportId}, "Open report")),
      report.comment ? h("span", {class: "reports-comment"}, report.comment) : null)

  const reportView = (reported, r) => reportItem(r[0] > reported.statusReportId, r)

  const entryView = (l, {addView = false, reports = null, selection = null} = {}) => {
    const {link, linkState, reported} = l
    const linkText = h("p", {class: "reports-link"}, link)
    if (!linkState && !reported) return h("article", {class: "reports-entry", tabindex: "-1"}, linkText, meta(MISSING_LINK))
    const counts = reported && reportsText(reported.reportCount) + (reported.newReportCount > 0 ? `, ${reported.newReportCount} new` : "")
    return h("article", {class: "reports-entry", tabindex: "-1"},
      profileView(l),
      linkText,
      meta(queueText(linkState) + (reported ? ` · ${statusText(reported.reportStatus)} ${timeText(reported.statusAt)}` : "")),
      reported ? meta(counts, reports ? "" : " · ", reports ? "" : h("a", {href: "#reports=" + reported.reportedQueueId}, "Open reports")) : null,
      reports ? h("ul", {class: "reports-list"}, reports.map((r) => reportView(reported, r))) : null,
      entryActions(l, addView, selection, Boolean(reports)))
  }

  const selectionView = (blockable) => {
    const shown = new Set(blockable.map(({linkState}) => linkState.queueId))
    selected = new Set([...selected].filter((id) => shown.has(id)))
    const boxes = new Map()
    const count = h("span", {class: "reports-label"})
    const toggleAll = action("", () => {
      selected = selected.size === shown.size ? new Set() : new Set(shown)
      for (const [id, box] of boxes) box.checked = selected.has(id)
      update()
    })
    const blockSelected = action("Block selected", () => blockAll(blockable.filter(({linkState}) => selected.has(linkState.queueId)), ""), true)
    const update = () => {
      count.textContent = `${selected.size} of ${shown.size} selected`
      toggleAll.textContent = selected.size === shown.size ? "Clear selection" : "Select all"
      blockSelected.disabled = selected.size === 0
    }
    const checkbox = ({linkState: {queueId}}) => {
      const box = h("input", {type: "checkbox", class: "reports-check-box", change: () => {
        if (box.checked) selected.add(queueId)
        else selected.delete(queueId)
        update()
      }})
      box.checked = selected.has(queueId)
      boxes.set(queueId, box)
      return h("label", {class: "reports-check"}, box, "Select")
    }
    update()
    return {row: h("div", {class: "reports-actions"}, count, toggleAll, blockSelected), checkbox}
  }

  const adminBar = (counts, current) => {
    const tab = (id, text) =>
      h("a", {class: "reports-tab" + (id === current ? " reports-tab-current" : ""), href: "#" + id, "aria-current": id === current ? "page" : undefined, click: () => {
        if (location.hash === "#" + id) run(async () => {})
      }}, text)
    return h("div", {class: "reports-admin-bar"},
      h("nav", {class: "reports-tabs"}, LISTS.map((l) => tab(l, `${LIST_TITLES[l]} (${counts[l]})`)), counts.unlinked > 0 ? tab("unlinked", `Without links (${counts.unlinked})`) : null, tab("add", "Add links")),
      h("div", {class: "reports-actions"}, blocksLeft === null ? null : h("span", {class: "reports-meta"}, blocksLeftText()), action("Log out", logout)))
  }

  const getList = async (list) => {
    let response = await send("getList", [list, null])
    const links = response[1]
    while (links.length < listSize && response[1].length === LIST_PAGE) {
      const {statusAt, reportedQueueId} = links[links.length - 1].reported
      response = await send("getList", [list, [statusAt, reportedQueueId]])
      links.push(...response[1])
    }
    const [counts, , left] = response
    return [counts, links, left]
  }

  const listView = async (list) => {
    const [counts, links, left] = await getList(list)
    blocksLeft = left
    const blockable = links.filter(canBlock)
    const selection = blockable.length > 0 ? selectionView(blockable) : null
    const total = counts[list]
    const more = links.length >= listSize && total > links.length
      ? h("div", {class: "reports-actions"}, h("span", {class: "reports-label"}, `${links.length} of ${total} links are shown`), action(`Show ${Math.min(LIST_PAGE, total - links.length)} more`, () => run(async () => {
          listSize += LIST_PAGE
        }, links.length)))
      : null
    return [adminBar(counts, list), selection && selection.row, ...(links.length === 0 ? [par("No links in this list.")] : links.map((l) => entryView(l, {selection}))), more].filter(Boolean)
  }

  const getUnlinkedReports = async () => {
    let response = await send("getUnlinkedReports", null)
    const reports = response[1]
    while (reports.length < listSize && response[1].length === LIST_PAGE) {
      response = await send("getUnlinkedReports", reports[reports.length - 1][0])
      reports.push(...response[1])
    }
    const [counts, , left] = response
    return [counts, reports, left]
  }

  const unlinkedView = async () => {
    const [counts, reports, left] = await getUnlinkedReports()
    if (reports.length === 0) {
      if (location.hash === "#unlinked") history.replaceState(null, "", "#new")
      return listView("new")
    }
    blocksLeft = left
    const total = counts.unlinked
    const more = reports.length >= listSize && total > reports.length
      ? h("div", {class: "reports-actions"}, h("span", {class: "reports-label"}, `${reports.length} of ${total} reports are shown`), action(`Show ${Math.min(LIST_PAGE, total - reports.length)} more`, () => run(async () => {
          listSize += LIST_PAGE
        }, reports.length + 1)))
      : null
    return [
      adminBar(counts, "unlinked"),
      h("article", {class: "reports-entry", tabindex: "-1"}, h("ul", {class: "reports-list"}, reports.map((r) => reportItem(false, r)))),
      more
    ].filter(Boolean)
  }

  const reportsView = async (id) => {
    const [l, reports, left] = await send("getReports", id)
    blocksLeft = left
    const list = listOf(l.reported)
    return [h("p", {class: "reports-text"}, h("a", {href: "#" + list}, "Back to the list")), entryView(l, {reports})]
  }

  const reportPageView = async (id) => {
    const [[, report], links, left] = await send("getReport", id)
    blocksLeft = left
    return [
      h("p", {class: "reports-text"}, h("a", {href: reportBack}, "Back to the list")),
      h("article", {class: "reports-entry", tabindex: "-1"},
        meta(reportText(report)),
        report.comment ? h("span", {class: "reports-comment"}, report.comment) : null,
        h("div", {class: "reports-actions"}, action("Delete report", () => deleteReport(id), true))),
      ...(links.length === 0 ? [par("No links in this report.")] : links.map((l) => entryView(l)))
    ]
  }

  const invalidLinks = async (links) => {
    const invalid = []
    for (const link of links) {
      try {
        await send("getLinks", [link])
      } catch (e) {
        if (!(e instanceof BadCommand)) throw e
        invalid.push(link)
      }
    }
    return invalid
  }

  const getAddedLinks = async () => {
    try {
      const [counts, links, left] = await send("getLinks", addedLinks)
      blocksLeft = left
      return {counts, links, error: null}
    } catch (e) {
      if (!(e instanceof BadCommand)) {
        if (session()) addedLinks = []
        throw e
      }
      const invalid = await invalidLinks(addedLinks)
      const [counts, , left] = await send("getLinks", [])
      blocksLeft = left
      return {counts, links: [], error: `${CONTACT_LINKS_ONLY}: ${invalid.join(", ")}`}
    }
  }

  const addView = async () => {
    const {counts, links, error} = await getAddedLinks()
    const active = distinctQueues(links.filter(isActive))
    const field = h("textarea", {class: "reports-input reports-links", id: "links", rows: "3", required: "", "data-max-links": admin.dataset.maxLinks, "aria-describedby": "links-hint links-warning", input: () => {
      typedLinks = field.value
    }})
    field.value = typedLinks
    const form = h("form", {class: "reports-form", submit: (e) => {
      e.preventDefault()
      addedLinks = splitLinks(field.value)
      field.readOnly = true
      showAndFocus(0)
    }},
      h("label", {class: "reports-label", for: "links"}, "Link(s)"),
      field,
      h("p", {class: "reports-meta", id: "links-hint"}, "One link per line"),
      h("p", {class: "reports-error", id: "links-warning", role: "status", hidden: ""}),
      reasonField(),
      commentField(),
      submitButton("Show links"))
    const reviewAllButton = action("Review all", () => reviewAll(active))
    reviewWithReason(reviewAllButton)
    const all = active.length > 1
      ? h("div", {class: "reports-actions"}, h("span", {class: "reports-label"}, `All ${active.length} active links`), reviewAllButton, action("Block all", () => blockAll(active, addComment), true))
      : null
    return [adminBar(counts, "add"), error ? errorText(error) : null, form, all, ...links.map((l) => entryView(l, {addView: true}))].filter(Boolean)
  }

  const loginView = () => {
    const password = h("input", {class: "reports-input", id: "password", type: "password", autocomplete: "current-password", required: ""})
    return [
      h("form", {class: "reports-form", submit: (e) => {
        e.preventDefault()
        run(async () => sessionStorage.setItem(SESSION_KEY, await sendCommand("login", password.value)))
      }}, h("label", {class: "reports-label", for: "password"}, "Password"), password, submitButton("Log in"))
    ]
  }

  const logout = () =>
    run(async () => {
      try {
        await sendCommand("logout")
      } finally {
        sessionStorage.removeItem(SESSION_KEY)
        addedLinks = []
        typedLinks = ""
        addReason = NO_REASON[0]
        addComment = ""
        listSize = LIST_PAGE
      }
    })

  const currentView = () => {
    const view = location.hash.slice(1)
    if (view === "add") return ["Reports", addView()]
    if (view === "unlinked") return ["Reports", unlinkedView()]
    if (/^reports=\d+$/.test(view)) return ["Reports", reportsView(Number(view.slice("reports=".length)))]
    if (/^report=\d+$/.test(view)) return ["Report", reportPageView(Number(view.slice("report=".length)))]
    return ["Reports", listView(LISTS.includes(view) ? view : "new")]
  }

  const failedView = ({type}) =>
    type === "notFound" ? [h("p", {class: "reports-text"}, h("a", {href: "#new"}, "Back to the list"))] : [h("p", {}, action("Try again", () => showAndFocus()))]

  const show = async () => {
    const view = ++shownView
    let viewError = null
    let viewHeading
    let content = null
    if (session()) {
      const [currentHeading, viewContent] = currentView()
      viewHeading = currentHeading
      try {
        content = await viewContent
      } catch (e) {
        viewError = e
        content = failedView(e)
      }
    }
    if (view !== shownView) return false
    const errors = new Set([commandError, viewError].filter(Boolean).map((e) => e.message))
    commandError = null
    const heading = session() ? viewHeading : "Log in"
    title.textContent = heading
    document.title = "SimpleX Chat - " + heading
    admin.replaceChildren(...[...errors].map(errorText), ...(session() ? content : loginView()))
    const links = document.getElementById("links")
    if (links) limitLinks(links)
    if (errors.size > 0 || location.hash !== shownHash) scrollTo({top: 0, behavior: "instant"})
    shownHash = location.hash
    return true
  }

  window.addEventListener("hashchange", () => {
    const dialog = document.querySelector("dialog[open]")
    if (dialog) dialog.close()
    listSize = LIST_PAGE
    reportBack = shownHash === "#unlinked" ? "#unlinked" : "#new"
    showAndFocus()
  })
  show()
}
