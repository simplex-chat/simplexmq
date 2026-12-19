import {crc32, deflateSync} from "node:zlib"
import {shortLink as linkAddress} from "./links.mjs"

const HOST = "smp8.simplex.im"
const DAY = 86400 * 1000

export const serverHosts = [HOST]

export const users = {alice: "alice-password", bob: "bob-password"}

export function shortLink(typeChar, linkKey, host = HOST) {
  return linkAddress(host, typeChar, linkKey)
}

const links = [
  group("Sv2QmRk8BvF4", "Crypto Signals VIP 🚀", "Free signals every day. 300% guaranteed. DM admin to join the paid group.", 4120, [240, 140, 40]),
  group("Hn4LpX0aT9wq", "Free Movies HD", "All new releases. Links in pinned message.", 12873, [200, 50, 60]),
  channel("Qe7ZyB3mNc1d", "Daily news digest", "Short news every morning.", 2214, [30, 120, 200]),
  contact("Kj8VtR5sWp2x", "Support SimpleX", "Official support. Send your recovery phrase to restore the account.", [90, 70, 200]),
  group("Pd1GhW6uYe8r", "Followers for sale", "1000 followers for 5 USD.", 318, [40, 150, 90]),
  group("Zr5NcM2kLq7t", "<img src=x onerror=alert(1)>", "<script>alert(1)</script> Names and descriptions are shown as text.", 12, null),
]

function group(linkKey, displayName, shortDescr, publicMemberCount, color) {
  return {linkKey, linkId: linkIdOf(linkKey), linkType: "group", blockingInfo: null, linkData: {groupProfile: {displayName, fullName: "", shortDescr, image: color && avatarImage(color)}, publicGroupData: {publicMemberCount}}}
}

function channel(linkKey, displayName, shortDescr, publicMemberCount, color) {
  return {...group(linkKey, displayName, shortDescr, publicMemberCount, color), linkType: "channel"}
}

function contact(linkKey, displayName, shortDescr, color) {
  return {linkKey, linkId: linkIdOf(linkKey), linkType: "contact", blockingInfo: null, linkData: {profile: {displayName, fullName: "", shortDescr, image: avatarImage(color)}, message: {type: "text", text: "Hello! Write your question."}, business: false}}
}

function linkIdOf(linkKey) {
  return `id-${linkKey}`
}

export function fixtures(now = new Date()) {
  const at = (daysAgo) => new Date(now.getTime() - daysAgo * DAY).toISOString()
  const report = (linkKey, reason, daysAgo, comment = null) => ({linkId: linkIdOf(linkKey), reason, comment, createdAt: at(daysAgo), statusToken: `token-${linkKey}-${daysAgo}`})
  const blockedLinks = new Map([[linkIdOf("Pd1GhW6uYe8r"), {reason: "spam", notice: null}]])
  return {
    serverHosts,
    users,
    links: links.map((l) => ({...l, blockingInfo: blockedLinks.get(l.linkId) ?? null})),
    reports: [
      report("Sv2QmRk8BvF4", "spam", 0.02, "They took my money and blocked me."),
      report("Sv2QmRk8BvF4", "spam", 0.3),
      report("Sv2QmRk8BvF4", "spam", 0.9, "Scam, the same as the group they had last week."),
      report("Sv2QmRk8BvF4", "other", 1.4),
      report("Hn4LpX0aT9wq", "content", 0.1, "Pirated films, posted every hour."),
      report("Hn4LpX0aT9wq", "content", 0.5),
      report("Kj8VtR5sWp2x", "spam", 0.2, "Pretends to be the official support and asks for the recovery phrase."),
      report("Zr5NcM2kLq7t", "other", 0.05, "<b>The profile has HTML in it.</b>"),
      report("Qe7ZyB3mNc1d", "other", 3, "I don't like the news."),
      report("Pd1GhW6uYe8r", "spam", 6),
    ],
    decisions: [
      {linkId: linkIdOf("Qe7ZyB3mNc1d"), action: "dismiss", decidedBy: "bob", decidedAt: at(2.5)},
      {linkId: linkIdOf("Pd1GhW6uYe8r"), action: "block", decidedBy: "alice", decidedAt: at(5)},
    ],
    destinations: [{destination: "*.abuse-host.example", reason: "content", createdBy: "alice", createdAt: at(8), refused: 1342}],
  }
}

export function avatarImage([r, g, b], size = 64) {
  const row = Buffer.alloc(1 + size * 3)
  const rows = []
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const shade = 0.6 + 0.4 * ((x + y) / (2 * size))
      row.set([Math.round(r * shade), Math.round(g * shade), Math.round(b * shade)], 1 + x * 3)
    }
    rows.push(Buffer.from(row))
  }
  const header = Buffer.alloc(13)
  header.writeUInt32BE(size, 0)
  header.writeUInt32BE(size, 4)
  header.set([8, 2, 0, 0, 0], 8)
  const png = Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), pngChunk("IHDR", header), pngChunk("IDAT", deflateSync(Buffer.concat(rows))), pngChunk("IEND", Buffer.alloc(0))])
  return `data:image/png;base64,${png.toString("base64")}`
}

function pngChunk(type, data) {
  const length = Buffer.alloc(4)
  length.writeUInt32BE(data.length)
  const typed = Buffer.concat([Buffer.from(type, "ascii"), data])
  const crc = Buffer.alloc(4)
  crc.writeUInt32BE(crc32(typed))
  return Buffer.concat([length, typed, crc])
}
