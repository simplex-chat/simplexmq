const CONTACT_LINK_TYPES = {a: "contact", c: "channel", g: "group", r: "relay"}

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

const DOMAIN = /^(\*\.)?([a-z0-9-]+\.)+[a-z0-9-]+$/
const IPV4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(\/(\d{1,2}))?$/

export function parseDestination(value) {
  const destination = value.trim().toLowerCase()
  const ip = IPV4.exec(destination)
  if (ip) {
    const octetsValid = ip.slice(1, 5).every((o) => Number(o) <= 255)
    const prefixValid = ip[6] === undefined || Number(ip[6]) <= 32
    return octetsValid && prefixValid ? destination : null
  }
  return DOMAIN.test(destination) ? destination : null
}
