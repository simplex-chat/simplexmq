import assert from "node:assert/strict"
import {describe, it} from "node:test"
import {parseDestination, parseShortLink} from "../mock/links.mjs"

describe("parseShortLink", () => {
  it("parses server-scheme links of each contact link type", () => {
    assert.deepEqual(parseShortLink("https://smp8.simplex.im/g#Sv2Q"), {linkType: "group", hosts: ["smp8.simplex.im"], linkKey: "Sv2Q"})
    assert.deepEqual(parseShortLink("https://smp8.simplex.im/c#Sv2Q"), {linkType: "channel", hosts: ["smp8.simplex.im"], linkKey: "Sv2Q"})
    assert.deepEqual(parseShortLink("https://smp8.simplex.im/a#Sv2Q?c=kh"), {linkType: "contact", hosts: ["smp8.simplex.im"], linkKey: "Sv2Q"})
    assert.deepEqual(parseShortLink("https://smp8.simplex.im/r#Sv2Q"), {linkType: "relay", hosts: ["smp8.simplex.im"], linkKey: "Sv2Q"})
  })

  it("adds the hosts of the h parameter after the host of the address", () => {
    assert.deepEqual(parseShortLink("https://smp8.simplex.im/g#K?h=abc.onion").hosts, ["smp8.simplex.im", "abc.onion"])
    assert.deepEqual(parseShortLink("simplex:/g#K?h=smp.example.net,abc.onion&p=5223").hosts, ["smp.example.net", "abc.onion"])
  })

  it("parses invitation links with their link ID", () => {
    assert.deepEqual(parseShortLink("https://smp8.simplex.im/i#LinkId/Key"), {linkType: "invitation", hosts: ["smp8.simplex.im"], linkKey: "Key"})
  })

  it("rejects links without a server, of unknown types or other strings", () => {
    for (const link of ["simplex:/g#K", "https://smp8.simplex.im/x#K", "https://smp8.simplex.im/g", "https://smp8.simplex.im/i#OnlyId", "hello", ""]) {
      assert.equal(parseShortLink(link), null, `parsed ${link}`)
    }
  })
})

describe("parseDestination", () => {
  it("accepts host names, wildcard domains, IPv4 addresses and ranges", () => {
    assert.equal(parseDestination("SMP.Example.net "), "smp.example.net")
    assert.equal(parseDestination("*.example.net"), "*.example.net")
    assert.equal(parseDestination("203.0.113.7"), "203.0.113.7")
    assert.equal(parseDestination("203.0.113.0/24"), "203.0.113.0/24")
  })

  it("rejects other values", () => {
    for (const value of ["example", "*.net", "256.1.1.1", "10.0.0.0/33", "a b.net", "http://example.net", "*"]) {
      assert.equal(parseDestination(value), null, `accepted ${value}`)
    }
  })
})
