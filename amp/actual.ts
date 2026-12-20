// actual.ts - the Actual.AI Plugin's adapter for Amp.
//
// Install: copy or link this file into `.amp/plugins/` in a repository, or
// `~/.config/amp/plugins/` for every one. It needs the Actual CLI with
// `actual hook`.
//
// Every check, brief and setting is the CLI's. Each Amp event becomes one
// hook kind, sent to `actual hook <kind>` in the neutral form (JSON in, JSON
// out, the same surface `actual mcp` serves), and its answer is acted on:
//
//   Amp event          hook kind      what the answer does
//   agent.start        session_start  its context goes with the thread's first prompt
//                      turn_start     records where the turn starts
//   tool.call (edit)   before_tool    a deny rejects the edit; its brief is appended to the edit's result
//   tool.result (Read) after_tool     the rules governing the file read are appended to its result
//   agent.end          turn_end       a deny sends the agent back with the reason
//
// Amp fires agent.end once the turn is over, so a deny is a steered follow-up
// message, not a block inside the turn. Each repository with `.actual/rules/`
// that the thread works in is checked on its own.
//
// An answer with `checked: false`, or a CLI that is missing or can't answer,
// is never a pass: in a repository with rules, edits are rejected with what
// to fix, and a turn that wasn't checked says so.
import type { PluginAPI } from '@ampcode/plugin'
import { existsSync, statSync } from 'node:fs'
import { dirname, isAbsolute, join, resolve } from 'node:path'

type Answer = { decision: 'allow' | 'deny' | 'continue'; reason?: string; context?: string; notice?: string; checked: boolean }

// Heads the follow-up with the CLI's answer at a turn's end, which says itself
// what the agent should do: revise a conflict, or answer the ADR question.
const FOLLOW_UP = "Actual checked this turn's changes against the repository's architecture rules when it ended. Its answer:"
const MAX_FOLLOW_UPS = 5
const EDIT_TOOLS = new Set(['edit_file', 'create_file', 'apply_patch'])
// Amp has no command a person types into the session, so the deny's last
// sentence, which names the CLI's `/override`, names the terminal command
// instead: only a person in a terminal can override.
const OVERRIDE_START = 'Tell the user they can type `'
const OVERRIDE_END = '(see `actual check-override --help`).'

function ampOverride(reason: string, session: string, repo: string): string {
	const start = reason.lastIndexOf(OVERRIDE_START)
	const end = start < 0 ? -1 : reason.indexOf(OVERRIDE_END, start)
	if (end < 0) return reason
	const sentence = `Tell the user they can override a rule by running \`cd ${repo} && actual check-override --session ${session}\` in an ordinary terminal, which lists the rules blocking this session and asks which to override ${OVERRIDE_END}`
	return reason.slice(0, start) + sentence + reason.slice(end + OVERRIDE_END.length)
}

export default function (amp: PluginAPI) {
	const root = amp.system.workspaceRoot ? amp.helpers.filePathFromURI(amp.system.workspaceRoot) : process.cwd()
	const repoOf = new Map<string, string | null>()
	const started = new Set<string>()
	const followUps = new Map<string, number>()
	// An edit's brief, from its tool.call to its tool.result.
	const editBriefs = new Map<string, string>()

	// The answer of `actual hook <kind>` run in repo, or a not-checked one saying why there is none.
	async function hook(kind: string, repo: string, input: Record<string, unknown>): Promise<Answer> {
		const script = 'cd "$1" || exit 90; cli=$(command -v actual) || { [ -x "$HOME/.local/bin/actual" ] && cli="$HOME/.local/bin/actual"; } || exit 91; printf %s "$3" | "$cli" hook "$2"'
		const r = await amp.$`bash -c ${script} actual ${repo} ${kind} ${JSON.stringify({ cwd: repo, ...input })}`
		const notChecked = (reason: string): Answer => ({ decision: 'continue', checked: false, reason })
		if (r.exitCode === 91) return notChecked('Actual can\'t find the actual CLI. Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual".')
		const said = r.stderr.trim().split('\n').filter(Boolean).pop() ?? ''
		if (r.exitCode === 2 && /^error: (unrecognized subcommand|invalid value|unexpected argument)/m.test(r.stderr))
			return notChecked('This Actual plugin needs actual CLI 0.25.0 or later. Upgrade it the way you installed it.')
		if (r.exitCode !== 0) return notChecked(`The actual CLI failed (exit ${r.exitCode}${said ? `: ${said.slice(0, 300)}` : ''}).`)
		try {
			return JSON.parse(r.stdout) as Answer
		} catch {
			return notChecked("Actual's answer couldn't be read.")
		}
	}

	// The git repository holding a file, when it has rule files.
	async function governed(file: string): Promise<string | null> {
		const dir = existsSync(file) && statSync(file).isDirectory() ? file : dirname(file)
		if (!repoOf.has(dir)) {
			const r = await amp.$`git -C ${dir} rev-parse --show-toplevel`
			const top = r.exitCode === 0 ? r.stdout.trim() : ''
			repoOf.set(dir, top && existsSync(join(top, '.actual', 'rules')) ? top : null)
		}
		return repoOf.get(dir)!
	}
	const session = (thread: string) => `amp-${thread}`
	const abs = (p: string) => (isAbsolute(p) ? p : resolve(root, p))

	amp.on('agent.start', async (event) => {
		const thread = event.thread.id
		// The follow-up continues the turn it answers, as a Stop block does in
		// Claude Code: a turn_start here would open a new turn, and the CLI
		// would no longer accept the answer the follow-up asks for.
		if (event.message.startsWith(FOLLOW_UP)) return
		followUps.delete(thread)
		const repo = await governed(root)
		if (!repo) return
		const first = !started.has(thread)
		started.add(thread)
		const said: string[] = []
		const start = first ? await hook('session_start', repo, { session_id: session(thread), source: 'startup' }) : null
		if (start?.context) said.push(start.context)
		const turn = await hook('turn_start', repo, { session_id: session(thread), prompt: event.message })
		if (turn.context) said.push(turn.context)
		// Every turn, not only the first: the CLI can go missing mid-session,
		// and the agent would otherwise write through the shell instead.
		const reason = turn.checked ? (start && !start.checked ? start.reason : undefined) : turn.reason
		if (reason)
			said.push(
				`Actual governance is not running in this repository: until the actual CLI works again, edits are refused and nothing is checked against the rules. Do not work around the refusals, such as by changing files with shell commands. Tell the user in your reply: ${reason}`,
			)
		return said.length ? { message: { content: said.join('\n\n') } } : undefined
	})

	amp.on('tool.call', async (event) => {
		if (!EDIT_TOOLS.has(event.tool) || typeof event.input.path !== 'string') return { action: 'allow' }
		const file = abs(event.input.path)
		const repo = await governed(file)
		if (!repo) return { action: 'allow' }
		const a = await hook('before_tool', repo, { session_id: session(event.thread.id), tool_kind: 'edit', files: [file] })
		if (a.decision === 'deny' || !a.checked) {
			const why = a.checked ? a.reason : `Actual governance is not running in this repository. Tell the user: ${a.reason} Do not change files in other ways, such as with shell commands, until it works.`
			return { action: 'reject-and-continue', message: why ?? 'Actual refused this edit.' }
		}
		if (a.context) editBriefs.set(event.toolUseID, a.context.trim())
		return { action: 'allow' }
	})

	amp.on('tool.result', async (event) => {
		if (event.status !== 'done') return void editBriefs.delete(event.toolUseID)
		const out = event.output as any
		const text = typeof out === 'string' ? out : typeof out?.output === 'string' ? out.output : null
		if (text === null) return
		const briefs: string[] = []
		const edit = editBriefs.get(event.toolUseID)
		editBriefs.delete(event.toolUseID)
		if (edit) briefs.push(edit)
		const files = event.tool === 'Read' && typeof event.input.path === 'string' ? [abs(event.input.path)] : []
		for (const file of files) {
			const repo = await governed(file)
			if (!repo) continue
			const a = await hook('after_tool', repo, { session_id: session(event.thread.id), tool_kind: 'read', files: [file] })
			if (a.context) briefs.push(a.context.trim())
		}
		// Amp's agents often read with a shell command (cat, head, sed -n); the
		// CLI finds the files a plain read names.
		const shell = amp.helpers.shellCommandFromToolCall(event as any)
		if (shell?.command) {
			const dir = shell.dir ? abs(shell.dir) : root
			const repo = await governed(dir)
			if (repo) {
				const a = await hook('after_tool', repo, { session_id: session(event.thread.id), cwd: dir, tool_kind: 'shell', command: shell.command })
				if (a.context) briefs.push(a.context.trim())
			}
		}
		if (!briefs.length) return
		const appended = `${text}\n\n<actual-rules note="Architecture rules committed in .actual/rules/ that govern this file. Follow them; the turn's diff is checked against them when it ends.">\n${briefs.join('\n\n')}\n</actual-rules>`
		return { status: 'done', output: typeof out === 'string' ? appended : { ...out, output: appended } }
	})

	amp.on('agent.end', async (event, ctx) => {
		if (event.status !== 'done') return
		// The workspace's repository, whose turns agent.start opened, and every
		// repository the turn wrote to or ran a command in. The workspace's is
		// checked even after a turn with no tool calls: changes made outside the
		// agent, such as in a terminal, are still the turn's to answer for.
		const repos = new Set<string>()
		const home = await governed(root)
		if (home) repos.add(home)
		for (const c of amp.helpers.toolCallsInMessages(event.messages) as any[]) {
			const call = c.call ?? c
			const paths = (amp.helpers.filesModifiedByToolCall(call) ?? []).map((u) => amp.helpers.filePathFromURI(u))
			const shell = amp.helpers.shellCommandFromToolCall(call)
			if (shell?.dir) paths.push(shell.dir)
			for (const p of paths) {
				const repo = await governed(abs(p))
				if (repo) repos.add(repo)
			}
		}
		const denials: string[] = []
		for (const repo of repos) {
			const a = await hook('turn_end', repo, { session_id: session(event.thread.id) })
			if (a.decision === 'deny' && a.reason) denials.push(`${repo}:\n${ampOverride(a.reason, session(event.thread.id), repo)}`)
			if (!a.checked) await ctx.ui.notify(`Actual didn't check this turn's changes in ${repo}: ${a.reason}`)
			else if (a.notice && !a.notice.startsWith('impl-check found no diff')) await ctx.ui.notify(a.notice)
		}
		if (!denials.length) return
		const n = (followUps.get(event.thread.id) ?? 0) + 1
		if (n > MAX_FOLLOW_UPS) {
			await ctx.ui.notify(`Actual: the changes still conflict after ${MAX_FOLLOW_UPS} revisions, so Actual stopped sending them back.`)
			return
		}
		followUps.set(event.thread.id, n)
		// Steered, so the verdict isn't queued behind messages that arrived during the check.
		await ctx.thread.appendUserMessage({ type: 'user-message', content: `${FOLLOW_UP}\n\n${denials.join('\n\n')}` }, { steer: true })
	})
}
