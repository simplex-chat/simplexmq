import assert from "node:assert/strict"
import {after, before, describe, it} from "node:test"
import {fixtures, shortLink} from "../mock/fixtures.mjs"
import {createMockServer} from "../mock/server.mjs"
import {MockStore} from "../mock/store.mjs"
import {findChrome, launchBrowser} from "./cdp.mjs"

const chromePath = findChrome()

describe("pages in Chrome", {skip: chromePath ? false : "Chrome is not found; set CHROME to its path"}, () => {
  let server
  let browser
  let base

  before(async () => {
    server = createMockServer(new MockStore(fixtures()))
    await new Promise((resolve) => server.listen(0, "localhost", resolve))
    base = `http://localhost:${server.address().port}`
    browser = await launchBrowser(chromePath)
  })

  after(async () => {
    await browser?.close()
    server?.close()
  })

  const reportUrl = (link) => `${base}/report#${new URLSearchParams({link})}`

  it("sends a report and shows the status link", async () => {
    const page = await browser.newPage()
    await page.goto(reportUrl(shortLink("g", "Sv2QmRk8BvF4")))
    await page.waitFor(`document.querySelector("#report form")`)
    assert.equal(await page.evaluate(`document.querySelector(".link-card b").textContent`), "Crypto Signals VIP 🚀")
    assert.equal(await page.evaluate(`document.querySelector(".link-card small").textContent`), "Group · 4120 members")
    await page.evaluate(`document.getElementById("reason-content").click(); document.getElementById("comment").value = "Scam"; document.querySelector("#report button[type=submit]").click()`)
    await page.waitFor(`document.getElementById("status-link")`)
    const statusLink = await page.evaluate(`document.getElementById("status-link").value`)
    assert.match(statusLink, /\/report#status=[\w-]+$/)
    assert.deepEqual(page.problems, [])
    const statusPage = await browser.newPage()
    await statusPage.goto(statusLink)
    await statusPage.waitFor(`document.querySelector(".facts")`)
    assert.equal(await statusPage.evaluate(`document.querySelectorAll(".facts dd")[1].textContent`), "Waiting for review")
    assert.deepEqual(statusPage.problems, [])
  })

  it("shows names and descriptions from link data as text", async () => {
    const page = await browser.newPage()
    await page.goto(reportUrl(shortLink("g", "Zr5NcM2kLq7t")))
    await page.waitFor(`document.querySelector(".link-card")`)
    assert.equal(await page.evaluate(`document.querySelector(".link-card b").textContent`), "<img src=x onerror=alert(1)>")
    assert.equal(await page.evaluate(`document.querySelectorAll("img[src=x], script:not([src])").length`), 0)
    assert.deepEqual(page.problems, [])
  })

  it("sends users to the report page of the server that hosts the link", async () => {
    const page = await browser.newPage()
    const link = "simplex:/g#Key?h=smp.example.net"
    await page.goto(reportUrl(link))
    await page.waitFor(`document.querySelector("#report a.button")`)
    assert.equal(await page.evaluate(`document.querySelector("#report a.button").href`), `https://smp.example.net/report#${new URLSearchParams({link})}`)
    assert.deepEqual(page.problems, [])
  })

  it("asks for a link when the address has none, and explains an invalid one", async () => {
    const page = await browser.newPage()
    await page.goto(`${base}/report`)
    await page.waitFor(`document.getElementById("link-input")`)
    await page.evaluate(`document.getElementById("link-input").value = "https://example.com/page"; document.querySelector("#report button").click()`)
    await page.waitFor(`document.querySelector("#report .error")`)
    assert.match(await page.evaluate(`document.querySelector("#report .error").textContent`), /not a SimpleX link/)
    assert.deepEqual(page.problems, [])
  })

  it("returns to the link form from a link that is not found, each time", async () => {
    const page = await browser.newPage()
    await page.goto(`${base}/report`)
    for (const linkKey of ["Unknown1", "Unknown2"]) {
      await page.waitFor(`document.getElementById("link-input")`)
      await page.evaluate(`document.getElementById("link-input").value = ${JSON.stringify(shortLink("g", linkKey))}; document.querySelector("#report button[type=submit]").click()`)
      await page.waitFor(`document.querySelector("#report button.secondary")`)
      await page.evaluate(`document.querySelector("#report button.secondary").click()`)
    }
    await page.waitFor(`document.getElementById("link-input")`)
    assert.equal(await page.evaluate(`location.hash`), "")
    assert.deepEqual(page.problems, [])
  })

  it("follows the system theme until the user switches it, and keeps the choice on other pages", async () => {
    const page = await browser.newPage({colorScheme: "dark"})
    const theme = `({dark: document.documentElement.classList.contains("dark"), background: getComputedStyle(document.body).backgroundColor, stored: localStorage.getItem("theme")})`
    await page.goto(`${base}/report`)
    await page.waitFor(`document.getElementById("link-input")`)
    assert.deepEqual(await page.evaluate(theme), {dark: true, background: "rgb(0, 8, 50)", stored: null})
    await page.evaluate(`document.querySelector(".site .theme-switch").click()`)
    assert.deepEqual(await page.evaluate(theme), {dark: false, background: "rgb(243, 250, 255)", stored: "light"})
    await page.goto(`${base}/moderation`)
    await page.waitFor(`document.getElementById("login-name")`)
    assert.deepEqual(await page.evaluate(theme), {dark: false, background: "rgb(243, 250, 255)", stored: "light"})
    await page.evaluate(`document.querySelector(".login .theme-switch").click()`)
    assert.deepEqual(await page.evaluate(theme), {dark: true, background: "rgb(0, 8, 50)", stored: "dark"})
    assert.deepEqual(page.problems, [])
  })

  it("logs in, blocks a link and adds a server that is not forwarded to", async () => {
    const page = await browser.newPage({width: 1440})
    await page.goto(`${base}/moderation`)
    await page.waitFor(`document.getElementById("login-name")`)
    await page.evaluate(`document.getElementById("login-name").value = "alice"; document.getElementById("login-password").value = "wrong"; document.querySelector(".login button[type=submit]").click()`)
    await page.waitFor(`!document.querySelector(".login .error").hidden`)
    await page.evaluate(`document.getElementById("login-password").value = "alice-password"; document.querySelector(".login button[type=submit]").click()`)
    await page.waitFor(`document.querySelector(".links tbody tr")`)
    assert.equal(await page.evaluate(`document.querySelectorAll(".links tbody tr").length`), 4)
    assert.equal(await page.evaluate(`[...document.querySelectorAll(".links img.avatar")].every((img) => img.classList.contains("blur") && img.src.startsWith("data:image/png;base64,"))`), true)
    assert.equal(await page.evaluate(`document.querySelector(".quota").textContent`), "Blocks today: 0 of 20")
    await page.evaluate(`[...document.querySelectorAll(".links tbody tr")].find((tr) => tr.querySelector("b").textContent === "Free Movies HD").click()`)
    await page.waitFor(`document.querySelector(".detail-name")?.textContent === "Free Movies HD"`)
    await page.evaluate(`document.getElementById("block-reason").value = "content"; document.getElementById("block-notice").value = "30d"; document.querySelector(".decision .danger").click()`)
    await page.waitFor(`document.querySelector(".quota")?.textContent === "Blocks today: 1 of 20"`)
    assert.equal(await page.evaluate(`document.querySelectorAll(".links tbody tr").length`), 3)
    await page.evaluate(`[...document.querySelectorAll(".view")].find((b) => b.textContent === "Servers").click()`)
    await page.waitFor(`document.getElementById("destination")`)
    await page.evaluate(`document.getElementById("destination").value = "smp.bad.example"; document.querySelector(".add-destination button").click()`)
    await page.waitFor(`[...document.querySelectorAll(".servers td.mono")].some((td) => td.textContent === "smp.bad.example")`)
    assert.deepEqual(page.problems, [])
  })
})
