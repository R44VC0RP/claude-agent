export * as ClaudeActivity from "./activity.js"

import { mkdirSync, renameSync, rmSync, writeFileSync } from "node:fs"
import os from "node:os"
import path from "node:path"
import { Effect } from "effect"

// Which Claude accounts this OpenCode process is sending requests to right now, for the menu bar app. Each process
// writes its own file, named by its pid, so several OpenCode servers never write the same file.
const FOLDER = path.join(os.homedir(), ".local", "state", "opencode-claude-agent", "activity")
const FILE = path.join(FOLDER, `${process.pid}.json`)

interface State {
  readonly active: Map<string, number>
  exitHook: boolean
}

// On globalThis, so the counts survive a reload of this plugin while requests from the old code are still running.
const state: State = ((globalThis as Record<symbol, unknown>)[Symbol.for("opencode.claude-agent.activity")] ??= {
  active: new Map<string, number>(),
  exitHook: false,
}) as State

function write() {
  try {
    if (state.active.size === 0) {
      rmSync(FILE, { force: true })
      return
    }
    mkdirSync(FOLDER, { recursive: true })
    const temporary = `${FILE}.tmp`
    const accounts = Object.fromEntries(state.active)
    writeFileSync(temporary, JSON.stringify({ pid: process.pid, updatedAt: Date.now(), accounts }))
    renameSync(temporary, FILE)
  } catch {
    // The menu bar only loses its activity marker.
  }
}

/** Counts one request on an account folder while `effect` runs. `dir` is undefined for the usual login. */
export function track<A, E, R>(dir: string | undefined, effect: Effect.Effect<A, E, R>) {
  const key = dir ?? path.join(os.homedir(), ".claude")
  return Effect.acquireUseRelease(
    Effect.sync(() => {
      if (!state.exitHook) {
        state.exitHook = true
        process.once("exit", () => rmSync(FILE, { force: true }))
      }
      state.active.set(key, (state.active.get(key) ?? 0) + 1)
      write()
    }),
    () => effect,
    () =>
      Effect.sync(() => {
        const count = (state.active.get(key) ?? 1) - 1
        if (count > 0) state.active.set(key, count)
        else state.active.delete(key)
        write()
      }),
  )
}
