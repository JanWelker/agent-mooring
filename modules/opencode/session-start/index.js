import { execFile } from "node:child_process"
import { promisify } from "node:util"

const run = promisify(execFile)

// A server can host many conversations. Refresh shared skills once at the
// start of a conversation and keep the environment summary stable for it.
export default {
  id: "mooring-session-start",
  async setup(ctx) {
    const summaries = new Map()
    const refreshSkills = process.env.MOORING_MODULES?.split(/\s+/).includes("skills")
    function summary(sessionID) {
      if (!summaries.has(sessionID)) {
        if (summaries.size >= 256) summaries.delete(summaries.keys().next().value)
        const result = run("/usr/local/bin/mooring-session-start", [], { timeout: 30000 })
          .then(async ({ stdout }) => {
            if (refreshSkills) await ctx.skill.reload().catch(() => {})
            return stdout.trim()
          })
          .catch(() => "")
        summaries.set(sessionID, result)
      }
      return summaries.get(sessionID)
    }
    await ctx.session.hook("prompt", async ({ sessionID }) => {
      await summary(sessionID)
    })
    await ctx.session.hook("context", async ({ sessionID, system }) => {
      const text = await summary(sessionID)
      if (text) system.push({ type: "text", text })
    })
  },
}
