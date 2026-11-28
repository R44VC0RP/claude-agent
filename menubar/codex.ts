// Reads the ChatGPT plan limits of the Codex CLI's login through its app server (`codex app-server`, JSON-RPC over
// stdio). No prompt is sent, and no token passes through here: Codex reads its own login.
import { spawn } from "node:child_process"
import { accessSync, constants } from "node:fs"
import os from "node:os"
import path from "node:path"
import which from "which"

interface Window {
  usedPercent: number
  windowDurationMins?: number | null
  resetsAt?: number | null
}

interface Snapshot {
  limitId?: string | null
  limitName?: string | null
  primary?: Window | null
  secondary?: Window | null
}

interface ResetCredit {
  status: string
  expiresAt?: number | null
}

function find() {
  const found = which.sync("codex", { nothrow: true })
  if (found) return found
  const file = path.join(os.homedir(), ".local", "bin", "codex")
  try {
    accessSync(file, constants.X_OK)
    return file
  } catch {
    return undefined
  }
}

function label(window: Window) {
  const minutes = window.windowDurationMins
  if (minutes === 300) return "5-hour"
  if (minutes === 10080) return "Weekly"
  if (!minutes) return "Limit"
  return minutes % 1440 === 0 ? `${minutes / 1440}-day` : `${Math.round(minutes / 60)}-hour`
}

export async function read(timeoutMs: number) {
  const executable = process.env.CODEX_PATH || find()
  if (!executable) return undefined
  const child = spawn(executable, ["app-server"], { stdio: ["pipe", "pipe", "ignore"] })
  const pending = new Map<number, (message: { result?: any; error?: { message?: string } }) => void>()
  let buffer = ""
  child.stdout.setEncoding("utf8")
  child.stdout.on("data", (chunk: string) => {
    buffer += chunk
    for (let end = buffer.indexOf("\n"); end >= 0; end = buffer.indexOf("\n")) {
      const line = buffer.slice(0, end).trim()
      buffer = buffer.slice(end + 1)
      if (!line) continue
      try {
        const message = JSON.parse(line)
        if (typeof message.id === "number") pending.get(message.id)?.(message)
      } catch {}
    }
  })
  let next = 1
  const call = (method: string, params: unknown) =>
    new Promise<any>((resolve, reject) => {
      const id = next++
      pending.set(id, (message) => (message.error ? reject(new Error(message.error.message)) : resolve(message.result)))
      child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n")
    })
  const timeout = new Promise<never>((_, reject) =>
    setTimeout(() => reject(new Error("Codex did not answer within 30 seconds")), timeoutMs),
  )
  try {
    return await Promise.race([
      (async () => {
        await call("initialize", { clientInfo: { name: "claude-limits", title: "Claude Limits", version: "1.0" } })
        child.stdin.write(JSON.stringify({ jsonrpc: "2.0", method: "initialized" }) + "\n")
        const account = (await call("account/read", {}))?.account
        if (!account || account.type !== "chatgpt") {
          return {
            provider: "openai",
            email: account?.email,
            limits: [],
            error: "Codex is not signed in with ChatGPT. Run: codex login",
          }
        }
        const rates = await call("account/rateLimits/read", null)
        const snapshots: Snapshot[] = Object.values(rates?.rateLimitsByLimitId ?? { codex: rates?.rateLimits })
        const limits = snapshots.flatMap((snapshot) =>
          [snapshot.primary, snapshot.secondary].flatMap((window) => {
            if (!window) return []
            const name = label(window)
            const scope =
              snapshot.limitName ?? (snapshot.limitId && snapshot.limitId !== "codex" ? snapshot.limitId : undefined)
            return [
              {
                id: `openai:${snapshot.limitId ?? "codex"}:${window.windowDurationMins ?? ""}`,
                label: scope ? `${name} ${scope}` : name,
                percent: window.usedPercent,
                resetsAt: window.resetsAt ? new Date(window.resetsAt * 1000).toISOString() : undefined,
              },
            ]
          }),
        )
        const held: ResetCredit[] = (rates?.rateLimitResetCredits?.credits ?? []).filter(
          (credit: ResetCredit) => credit.status === "available",
        )
        const expiries = held.map((credit) => credit.expiresAt).filter((at): at is number => typeof at === "number")
        const count = rates?.rateLimitResetCredits?.availableCount ?? held.length
        const plan = account.planType && account.planType !== "unknown" ? account.planType : undefined
        return {
          provider: "openai",
          email: account.email,
          plan: plan ? `ChatGPT ${plan[0].toUpperCase()}${plan.slice(1)}` : "ChatGPT",
          limits,
          resets: count
            ? {
                count,
                firstExpires: expiries.length ? new Date(Math.min(...expiries) * 1000).toISOString() : undefined,
              }
            : undefined,
        }
      })(),
      timeout,
    ])
  } catch (error) {
    return { provider: "openai", limits: [], error: error instanceof Error ? error.message : String(error) }
  } finally {
    child.kill()
  }
}
