import assert from "node:assert/strict"
import {describe, it} from "node:test"
import {formatAge, formatRetry, linkProfile, readFragment, reportPageUrl, safeImage, statusPageUrl} from "../static/media/reports.js"

const PNG = "data:image/png;base64,iVBORw0KGgo="

describe("safeImage", () => {
  it("accepts PNG and JPEG data URIs", () => {
    assert.equal(safeImage(PNG), PNG)
    assert.equal(safeImage("data:image/jpeg;base64,/9j/4A=="), "data:image/jpeg;base64,/9j/4A==")
    assert.equal(safeImage("data:image/jpg;base64,/9j/4A=="), "data:image/jpg;base64,/9j/4A==")
  })

  it("rejects SVG, remote URLs, scripts and non-strings", () => {
    for (const image of ["data:image/svg+xml;base64,PHN2Zz4=", "https://example.com/a.png", "javascript:alert(1)", " data:image/png;base64,AA", 42, null, undefined, {}]) {
      assert.equal(safeImage(image), null, `accepted ${JSON.stringify(image)}`)
    }
  })
})

describe("linkProfile", () => {
  it("reads the group profile and member count of group and channel links", () => {
    const linkData = {groupProfile: {displayName: "Hikers", fullName: "Hikers club", shortDescr: "Routes", description: "Welcome!", image: PNG}, publicGroupData: {publicMemberCount: 318}}
    for (const linkType of ["group", "channel"]) {
      assert.deepEqual(linkProfile(linkType, linkData), {name: "Hikers", fullName: "Hikers club", description: "Routes", welcome: "Welcome!", image: PNG, memberCount: 318})
    }
  })

  it("reads the contact profile and welcome message of contact links", () => {
    const linkData = {profile: {displayName: "Bob", fullName: "", image: "data:image/svg+xml;base64,AA"}, message: {type: "text", text: "Hi"}, business: false}
    assert.deepEqual(linkProfile("contact", linkData), {name: "Bob", fullName: null, description: null, welcome: "Hi", image: null, memberCount: null})
  })

  it("uses the long description when the short one is missing", () => {
    assert.equal(linkProfile("group", {groupProfile: {displayName: "G", description: "Long"}}).description, "Long")
  })

  it("returns null when the data does not have the profile of the link type", () => {
    assert.equal(linkProfile("group", null), null)
    assert.equal(linkProfile("group", {profile: {displayName: "Bob"}}), null)
    assert.equal(linkProfile("contact", {groupProfile: {displayName: "G"}}), null)
    assert.equal(linkProfile("group", {groupProfile: {displayName: 7}}), null)
  })

  it("ignores a member count that is not an integer", () => {
    assert.equal(linkProfile("group", {groupProfile: {displayName: "G"}, publicGroupData: {publicMemberCount: "100"}}).memberCount, null)
  })
})

describe("report page fragment", () => {
  const link = "simplex:/g#Sv2QmRk8BvF4?h=smp8.simplex.im,abc.onion&p=5223&c=a1b2"

  it("keeps the link intact through the report page address", () => {
    const url = new URL(reportPageUrl("smp8.simplex.im", link))
    assert.equal(url.origin, "https://smp8.simplex.im")
    assert.equal(url.pathname, "/report")
    assert.equal(url.search, "")
    assert.deepEqual(readFragment(url.hash), {type: "link", link})
  })

  it("reads the status token of the status address", () => {
    assert.deepEqual(readFragment(new URL(statusPageUrl("https://smp8.simplex.im", "tok_-123")).hash), {type: "status", statusToken: "tok_-123"})
  })

  it("is empty without parameters", () => {
    assert.deepEqual(readFragment(""), {type: "empty"})
    assert.deepEqual(readFragment("#"), {type: "empty"})
    assert.deepEqual(readFragment("#link="), {type: "empty"})
  })
})

describe("formatting", () => {
  const now = Date.parse("2026-12-19T12:00:00Z")

  it("formats the age of a report", () => {
    assert.equal(formatAge("2026-12-19T11:58:00Z", now), "2 min ago")
    assert.equal(formatAge("2026-12-19T02:00:00Z", now), "10 h ago")
    assert.equal(formatAge("2026-12-14T12:00:00Z", now), "5 days ago")
    assert.equal(formatAge("2026-12-19T12:05:00Z", now), "0 min ago")
  })

  it("formats the time until a retry", () => {
    assert.equal(formatRetry(20), "a minute")
    assert.equal(formatRetry(60), "a minute")
    assert.equal(formatRetry(61), "2 minutes")
    assert.equal(formatRetry(3600), "60 minutes")
  })
})
