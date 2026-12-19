export const REPORT_REASONS = [
  {value: "spam", label: "Spam or scam"},
  {value: "content", label: "Illegal content"},
  {value: "other", label: "Other"},
]

export const BLOCK_REASONS = [
  {value: "spam", label: "Spam"},
  {value: "content", label: "Content violates conditions of use"},
]

export const LINK_TYPE_LABELS = {
  group: "Group",
  channel: "Channel",
  contact: "Contact address",
}

export const LINK_LISTS = [
  {value: "open", label: "Open"},
  {value: "blocked", label: "Blocked"},
  {value: "dismissed", label: "Dismissed"},
]

export const COMMENT_MAX_LENGTH = 500

const IMAGE_PREFIXES = ["data:image/png;base64,", "data:image/jpeg;base64,", "data:image/jpg;base64,"]

export class ApiError extends Error {
  constructor(status, body) {
    super(body.type)
    this.status = status
    this.body = body
  }
}

export async function postJson(path, body) {
  return requestJson(path, {method: "POST", body: JSON.stringify(body)})
}

export async function getJson(path) {
  return requestJson(path, {method: "GET"})
}

async function requestJson(path, init) {
  const response = await fetch(path, {
    ...init,
    headers: {"Content-Type": "application/json"},
    credentials: "same-origin",
  })
  const body = await response.json().catch(() => ({type: "unavailable"}))
  if (!response.ok) throw new ApiError(response.status, body)
  return body
}

export function safeImage(image) {
  return typeof image === "string" && IMAGE_PREFIXES.some((prefix) => image.startsWith(prefix)) ? image : null
}

export function linkProfile(linkType, linkData) {
  const profile = linkType === "contact" ? linkData?.profile : linkData?.groupProfile
  if (typeof profile?.displayName !== "string") return null
  return {
    name: profile.displayName,
    fullName: textOrNull(profile.fullName),
    description: textOrNull(profile.shortDescr) ?? textOrNull(profile.description),
    welcome: linkType === "contact" ? textOrNull(linkData.message?.text) : textOrNull(profile.description),
    image: safeImage(profile.image),
    memberCount: Number.isInteger(linkData.publicGroupData?.publicMemberCount) ? linkData.publicGroupData.publicMemberCount : null,
  }
}

export function linkMeta(linkType, profile) {
  const members = Number.isInteger(profile?.memberCount) ? `${profile.memberCount} members` : null
  return [LINK_TYPE_LABELS[linkType], members].filter(Boolean).join(" · ")
}

function textOrNull(value) {
  return typeof value === "string" && value.trim() !== "" ? value : null
}

export function reportPageUrl(host, link) {
  return `https://${host}/report#${new URLSearchParams({link})}`
}

export function statusPageUrl(origin, statusToken) {
  return `${origin}/report#${new URLSearchParams({status: statusToken})}`
}

export function readFragment(hash) {
  const params = new URLSearchParams(hash.replace(/^#/, ""))
  const status = params.get("status")
  if (status) return {type: "status", statusToken: status}
  const link = params.get("link")
  if (link) return {type: "link", link}
  return {type: "empty"}
}

export function formatDate(iso) {
  return new Date(iso).toLocaleString(undefined, {dateStyle: "medium", timeStyle: "short"})
}

export function formatAge(iso, now = Date.now()) {
  const minutes = Math.max(0, Math.round((now - Date.parse(iso)) / 60000))
  if (minutes < 60) return `${minutes} min ago`
  const hours = Math.round(minutes / 60)
  if (hours < 48) return `${hours} h ago`
  return `${Math.round(hours / 24)} days ago`
}

export function formatRetry(seconds) {
  const minutes = Math.ceil(seconds / 60)
  return minutes <= 1 ? "a minute" : `${minutes} minutes`
}

export function el(tag, attrs = {}, ...children) {
  const node = document.createElement(tag)
  for (const [name, value] of Object.entries(attrs)) {
    if (value === null || value === undefined || value === false) continue
    if (name.startsWith("on")) node.addEventListener(name.slice(2), value)
    else if (value === true) node.setAttribute(name, "")
    else node.setAttribute(name, value)
  }
  for (const child of children.flat()) {
    if (child === null || child === undefined || child === false) continue
    node.append(child instanceof Node ? child : String(child))
  }
  return node
}

export function themeSwitch() {
  return el("button", {class: "theme-switch", type: "button", title: "Switch theme", "aria-label": "Switch theme"})
}

export function avatar(profile, className) {
  if (profile?.image) return el("img", {class: className, src: profile.image, alt: ""})
  const initial = profile?.name?.trim()?.[0]?.toUpperCase() ?? "?"
  return el("span", {class: `${className} avatar-initial`, "aria-hidden": "true"}, initial)
}
