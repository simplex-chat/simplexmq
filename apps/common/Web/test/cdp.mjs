import {spawn} from "node:child_process"
import {existsSync, mkdtempSync, rmSync} from "node:fs"
import {tmpdir} from "node:os"
import {join} from "node:path"

const CHROME_PATHS = ["/usr/bin/google-chrome", "/usr/bin/chromium", "/usr/bin/chromium-browser", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"]
const WAIT_TIMEOUT = 5000

export function findChrome() {
  return [process.env.CHROME, ...CHROME_PATHS].find((path) => path && existsSync(path)) ?? null
}

export async function launchBrowser(chromePath) {
  const profile = mkdtempSync(join(tmpdir(), "server-web-chrome-"))
  const chrome = spawn(chromePath, ["--headless=new", "--no-sandbox", "--disable-gpu", "--hide-scrollbars", "--remote-debugging-port=0", `--user-data-dir=${profile}`, "about:blank"], {stdio: ["ignore", "ignore", "pipe"]})
  const endpoint = await new Promise((resolve, reject) => {
    let output = ""
    chrome.stderr.on("data", (data) => {
      output += data
      const match = /DevTools listening on (ws:\/\/\S+)/.exec(output)
      if (match) resolve(match[1])
    })
    chrome.on("exit", (code) => reject(new Error(`Chrome exited with code ${code}: ${output}`)))
  })
  const socket = new WebSocket(endpoint)
  await new Promise((resolve, reject) => {
    socket.addEventListener("open", resolve, {once: true})
    socket.addEventListener("error", reject, {once: true})
  })
  const pending = new Map()
  const listeners = new Set()
  let nextId = 1
  socket.addEventListener("message", ({data}) => {
    const message = JSON.parse(data)
    const request = pending.get(message.id)
    if (request) {
      pending.delete(message.id)
      if (message.error) request.reject(new Error(message.error.message))
      else request.resolve(message.result)
    } else {
      for (const listener of listeners) listener(message)
    }
  })
  const send = (method, params = {}, sessionId) =>
    new Promise((resolve, reject) => {
      const id = nextId++
      pending.set(id, {resolve, reject})
      socket.send(JSON.stringify({id, method, params, sessionId}))
    })

  return {
    async newPage({width = 1280, height = 900, colorScheme = "light"} = {}) {
      const {browserContextId} = await send("Target.createBrowserContext")
      const {targetId} = await send("Target.createTarget", {url: "about:blank", browserContextId})
      const {sessionId} = await send("Target.attachToTarget", {targetId, flatten: true})
      const call = (method, params) => send(method, params, sessionId)
      const problems = []
      const loads = []
      listeners.add((message) => {
        if (message.sessionId !== sessionId) return
        if (message.method === "Runtime.exceptionThrown") problems.push(message.params.exceptionDetails.exception?.description ?? message.params.exceptionDetails.text)
        if (message.method === "Log.entryAdded" && message.params.entry.level === "error" && message.params.entry.source !== "network") problems.push(message.params.entry.text)
        if (message.method === "Page.loadEventFired") loads.splice(0).forEach((resolve) => resolve())
      })
      await Promise.all([call("Page.enable"), call("Runtime.enable"), call("Log.enable")])
      await call("Emulation.setDeviceMetricsOverride", {width, height, deviceScaleFactor: 1, mobile: width < 600})
      await call("Emulation.setEmulatedMedia", {features: [{name: "prefers-color-scheme", value: colorScheme}]})

      const evaluate = async (expression) => {
        const {result, exceptionDetails} = await call("Runtime.evaluate", {expression, awaitPromise: true, returnByValue: true})
        if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text)
        return result.value
      }
      return {
        problems,
        evaluate,
        async goto(url) {
          const loaded = new Promise((resolve) => loads.push(resolve))
          await call("Page.navigate", {url})
          await loaded
        },
        async waitFor(expression) {
          const found = await evaluate(`new Promise((resolve) => {
            const check = () => Boolean(${expression})
            if (check()) return resolve(true)
            const observer = new MutationObserver(() => check() && (observer.disconnect(), clearTimeout(timer), resolve(true)))
            const timer = setTimeout(() => (observer.disconnect(), resolve(false)), ${WAIT_TIMEOUT})
            observer.observe(document, {subtree: true, childList: true, attributes: true, characterData: true})
          })`)
          if (!found) throw new Error(`Timed out waiting for ${expression}`)
        },
        async screenshot() {
          const {cssContentSize} = await call("Page.getLayoutMetrics")
          const clip = {x: 0, y: 0, width: cssContentSize.width, height: cssContentSize.height, scale: 1}
          const {data} = await call("Page.captureScreenshot", {format: "png", captureBeyondViewport: true, clip})
          return Buffer.from(data, "base64")
        },
      }
    },
    async close() {
      const exited = new Promise((resolve) => chrome.once("exit", resolve))
      send("Browser.close")
      await exited
      rmSync(profile, {recursive: true, force: true})
    },
  }
}
