import {mkdirSync, writeFileSync} from "node:fs"
import {join, resolve} from "node:path"
import {findChrome, launchBrowser} from "../test/cdp.mjs"
import {fixtures, shortLink} from "./fixtures.mjs"
import {createMockServer} from "./server.mjs"
import {MockStore} from "./store.mjs"

const PHONE = {width: 390, height: 844}
const DESKTOP = {width: 1440, height: 900}

const outputDir = process.argv[2]
const chromePath = findChrome()
if (!outputDir || !chromePath) {
  console.error("Usage: CHROME=<path to Chrome> node mock/screenshots.mjs <output folder>")
  process.exit(1)
}
mkdirSync(outputDir, {recursive: true})

const server = createMockServer(new MockStore(fixtures()))
await new Promise((done) => server.listen(0, "localhost", done))
const base = `http://localhost:${server.address().port}`
const browser = await launchBrowser(chromePath)

const reportUrl = (link) => `${base}/report#${new URLSearchParams({link})}`

async function save(page, name) {
  if (page.problems.length > 0) throw new Error(`${name}: ${page.problems.join("; ")}`)
  const file = join(outputDir, `${name}.png`)
  writeFileSync(file, await page.screenshot())
  console.log(resolve(file))
}

async function reportForm(name, colorScheme) {
  const page = await browser.newPage({...PHONE, colorScheme})
  await page.goto(reportUrl(shortLink("g", "Sv2QmRk8BvF4")))
  await page.waitFor(`document.querySelector("#report form")`)
  await page.evaluate(`document.getElementById("comment").value = "Asked me to pay for access, then removed me."; document.getElementById("comment").dispatchEvent(new Event("input"))`)
  await save(page, name)
  return page
}

async function reportSent(name, page) {
  await page.evaluate(`document.querySelector("#report button[type=submit]").click()`)
  await page.waitFor(`document.getElementById("status-link")`)
  await save(page, name)
}

async function reportOtherServer(name) {
  const page = await browser.newPage(PHONE)
  await page.goto(reportUrl("simplex:/g#Key?h=smp.example.net"))
  await page.waitFor(`document.querySelector("#report a.button")`)
  await save(page, name)
}

async function panel(loginName, linksName, colorScheme) {
  const page = await browser.newPage({...DESKTOP, colorScheme})
  await page.goto(`${base}/moderation`)
  await page.waitFor(`document.getElementById("login-name")`)
  if (loginName) await save(page, loginName)
  await page.evaluate(`document.getElementById("login-name").value = "alice"; document.getElementById("login-password").value = "alice-password"; document.querySelector(".login button[type=submit]").click()`)
  await page.waitFor(`document.querySelector(".links tbody tr")`)
  await save(page, linksName)
  return page
}

async function panelServers(name, page) {
  await page.evaluate(`[...document.querySelectorAll(".view")].find((b) => b.textContent === "Servers").click()`)
  await page.waitFor(`document.getElementById("destination")`)
  await save(page, name)
}

try {
  await reportSent("1-03-report-sent", await reportForm("1-01-report-form", "light"))
  await reportForm("1-02-report-form-dark", "dark")
  await reportOtherServer("1-04-report-other-server")
  await panelServers("1-07-panel-servers", await panel("1-05-panel-login", "1-06-panel-links", "light"))
  await panel(null, "1-08-panel-links-dark", "dark")
} finally {
  server.close()
  await browser.close()
}
