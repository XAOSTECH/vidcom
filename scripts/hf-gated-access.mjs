#!/usr/bin/env node

import { spawn } from "node:child_process"
import { existsSync, readdirSync } from "node:fs"
import readline from "node:readline"
import path from "node:path"
import { fileURLToPath } from "node:url"

const scriptDir = path.dirname(fileURLToPath(import.meta.url))
const projectDir = path.dirname(scriptDir)
const url = process.argv.find((arg) => arg.startsWith("--url="))?.slice(6)
const token = process.argv.find((arg) => arg.startsWith("--token="))?.slice(8)

if (!url) {
    console.error("Missing --url")
    process.exit(2)
}

function findChromium() {
    const candidates = [
        path.join(projectDir, "chromium/chrome-linux64/chrome"),
        path.join(projectDir, "chromium/chrome-linux/chrome"),
    ]
    for (const candidate of candidates) {
        if (existsSync(candidate)) return candidate
    }
    const root = path.join(projectDir, "chromium")
    if (existsSync(root)) {
        for (const entry of readdirSync(root, { recursive: true })) {
            if (typeof entry === "string" && entry.endsWith("/chrome")) {
                const candidate = path.join(root, entry)
                if (existsSync(candidate)) return candidate
            }
        }
    }
    return ""
}

async function waitForDebugTarget() {
    for (let attempt = 0; attempt < 40; attempt++) {
        try {
            const response = await fetch("http://127.0.0.1:9222/json")
            if (response.ok) return await response.json()
        } catch {}
        await new Promise((resolve) => setTimeout(resolve, 250))
    }
    throw new Error("Chromium remote debugging target did not start")
}

async function confirmGateTerms(bodyText) {
    const lines = bodyText.split("\n").map((line) => line.trim()).filter(Boolean)
    const headingIndex = lines.findIndex((line) =>
        /you need to agree/i.test(line) ||
        /agree to share/i.test(line) ||
        /request to access/i.test(line)
    )

    console.log("\nRepository gate terms:")
    if (headingIndex >= 0) {
        const relevant = lines.slice(headingIndex, headingIndex + 12)
        console.log(relevant.join("\n"))
    } else {
        console.log(lines.slice(0, 40).join("\n"))
    }

    const rl = readline.createInterface({ input: process.stdin, output: process.stdout })
    const answer = await new Promise((resolve) =>
        rl.question("\nAccept these repository terms and submit the access request? [y/N]: ", resolve)
    )
    rl.close()
    if (!/^y(es)?$/i.test(answer.trim())) {
        console.log("Access request not submitted.")
        return false
    }
    return true
}

const chrome = findChromium()
if (!chrome) {
    console.error("Chromium is not installed. Run: ./scripts/setup-chromium.sh install")
    process.exit(3)
}

const profileDir = path.join(projectDir, "worker-data/huggingface-gated")
const browser = spawn(chrome, [
    "--headless=new",
    "--no-sandbox",
    "--disable-gpu",
    "--disable-dev-shm-usage",
    "--remote-debugging-port=9222",
    `--user-data-dir=${profileDir}`,
    url,
], { stdio: "ignore" })

let targets
try {
    targets = await waitForDebugTarget()
} catch (error) {
    browser.kill("SIGTERM")
    console.error(error.message)
    process.exit(4)
}

const page = targets.find((target) => target.type === "page") || targets[0]
if (!page?.webSocketDebuggerUrl) {
    browser.kill("SIGTERM")
    console.error("No Chromium page target is available")
    process.exit(5)
}

const socket = new WebSocket(page.webSocketDebuggerUrl)
await new Promise((resolve, reject) => {
    socket.onopen = resolve
    socket.onerror = reject
})

let commandId = 0
const pending = new Map()
socket.onmessage = (event) => {
    const message = JSON.parse(event.data)
    if (!message.id) return
    const handler = pending.get(message.id)
    if (!handler) return
    pending.delete(message.id)
    if (message.error) handler.reject(new Error(message.error.message))
    else handler.resolve(message.result)
}

function send(method, params = {}) {
    const id = ++commandId
    return new Promise((resolve, reject) => {
        pending.set(id, { resolve, reject })
        socket.send(JSON.stringify({ id, method, params }))
    })
}

await send("Page.enable")
await send("Runtime.enable")
await send("Network.enable")
if (token) {
    await send("Network.setExtraHTTPHeaders", {
        headers: { Authorization: `Bearer ${token}` },
    })
}

await send("Page.navigate", { url })
await new Promise((resolve) => setTimeout(resolve, 5000))

const initial = await send("Runtime.evaluate", {
    expression: "document.body?.innerText || ''",
    returnByValue: true,
})
const bodyText = initial.result?.value || ""

if (/log in|log on|sign in/i.test(bodyText) && /hugging face/i.test(bodyText)) {
    console.error("The headless worker is not signed into Hugging Face.")
    console.error("Use an existing authenticated browser profile or run: ./scripts/setup-chromium.sh launch")
    socket.close()
    browser.kill("SIGTERM")
    process.exit(6)
}

const agreed = await confirmGateTerms(bodyText)
if (!agreed) {
    socket.close()
    browser.kill("SIGTERM")
    process.exit(0)
}

const buttonResult = await send("Runtime.evaluate", {
    expression: `
        (() => {
            const candidates = [...document.querySelectorAll("button,a")]
            const target = candidates.find((element) =>
                /agree and send request/i.test((element.innerText || "").trim())
            )
            if (!target) return { clicked: false, reason: "gate button not found" }
            target.click()
            return { clicked: true, reason: "" }
        })()
    `,
    returnByValue: true,
})

const button = buttonResult.result?.value
if (!button?.clicked) {
    console.error(button?.reason || "Could not submit the gate request")
    socket.close()
    browser.kill("SIGTERM")
    process.exit(7)
}

await new Promise((resolve) => setTimeout(resolve, 8000))
const final = await send("Runtime.evaluate", {
    expression: "document.body?.innerText || ''",
    returnByValue: true,
})
const finalText = final.result?.value || ""
console.log("\nGate response:")
console.log(finalText.split("\n").map((line) => line.trim()).filter(Boolean).slice(0, 30).join("\n"))

socket.close()
browser.kill("SIGTERM")
