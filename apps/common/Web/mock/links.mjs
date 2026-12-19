const CONTACT_LINK_TYPES = {a: "contact", c: "channel", g: "group", r: "relay"}
const IPV4_MAX_PREFIX = 32

export function parseShortLink(link) {
  const match = /^(?:simplex:\/|https:\/\/([^/?#]+)\/)([acgri])\/?#([^?]+)(?:\?(.*))?$/.exec(link)
  if (!match) return null
  const [, urlHost, typeChar, fragment, query] = match
  const params = new URLSearchParams(query ?? "")
  const hosts = [urlHost, ...(params.get("h")?.split(",") ?? [])].filter(Boolean)
  if (hosts.length === 0) return null
  if (typeChar === "i") {
    const [linkId, linkKey] = fragment.split("/")
    return linkId && linkKey ? {linkType: "invitation", hosts, linkKey} : null
  }
  return {linkType: CONTACT_LINK_TYPES[typeChar], hosts, linkKey: fragment}
}

export function shortLink(host, typeChar, linkKey) {
  return `https://${host}/${typeChar}#${linkKey}`
}

export function linkTypeChar(linkType) {
  return Object.keys(CONTACT_LINK_TYPES).find((c) => CONTACT_LINK_TYPES[c] === linkType)
}

const DOMAIN = /^(\*\.)?([a-z0-9-]+\.)+[a-z][a-z0-9-]*$/
const IPV4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:\/(\d{1,2}))?$/

export function parseDestination(value) {
  const destination = value.trim().toLowerCase()
  const ip = IPV4.exec(destination)
  if (ip) {
    const address = ip.slice(1, 5).map(Number)
    const prefix = ip[5] === undefined ? IPV4_MAX_PREFIX : Number(ip[5])
    if (address.some((octet) => octet > 255) || prefix > IPV4_MAX_PREFIX) return null
    return prefix === IPV4_MAX_PREFIX ? address.join(".") : `${address.join(".")}/${prefix}`
  }
  return DOMAIN.test(destination) ? destination : null
}
