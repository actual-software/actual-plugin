// actual.ts - the Actual.AI Plugin's adapter for Amp.
//
// Install: copy or link this file into `.amp/plugins/` in a repository, or
// `~/.config/amp/plugins/` for every one. It needs the Actual CLI with
// `actual hook`; a thread's first prompt in a repository with rules installs
// it when it's missing, with the copy of hooks/install-cli.sh at the end of
// this file.
//
// Every check, brief and setting is the CLI's. Each Amp event becomes one
// hook kind, sent to `actual hook <kind>` in the neutral form (JSON in, JSON
// out), and its answer is acted on:
//
//   Amp event          hook kind      what the answer does
//   agent.start        session_start  its context goes with the thread's first prompt
//                      turn_start     records where the turn starts
//   tool.call (edit)   before_tool    for each file an edit, a patch or sed -i writes: a deny rejects the call; its brief is appended to the result
//   tool.result (Read) after_tool     the rules governing the file read are appended to its result
//   agent.end          turn_end       a deny sends the agent back only on a completed turn
//
// Amp fires agent.end once the turn is over, so a deny is a steered follow-up
// message, not a block inside the turn. Each repository the thread
// works in is checked against its own rules.
//
// An answer with `checked: false`, or a CLI that is missing or can't answer,
// is never a pass: in a repository with rules, edits are rejected with what
// to fix, and a turn that wasn't checked says so. One with `off: true` was
// switched off by the person, so it says nothing.
import type { AgentEndEvent, PluginAPI, PluginEventContext } from '@ampcode/plugin'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { dirname, isAbsolute, join, resolve } from 'node:path'

type Answer = { decision: 'allow' | 'deny' | 'continue'; reason?: string; context?: string; notice?: string; checked: boolean; off?: boolean; missing?: boolean }
// Nothing checked it, and not because the person switched Actual off.
const unchecked = (a: Answer) => !a.checked && !a.off

// Heads the follow-up with the CLI's answer at a turn's end, which says itself
// what the agent should do: revise a conflict, or answer the ADR question.
const FOLLOW_UP = "Actual checked this turn's changes against the repository's architecture rules when it ended. Its answer:"
const MAX_FOLLOW_UPS = 5
// Amp has no command a person types into the session, so the deny's last
// sentence, which names the CLI's `/override`, names the terminal command
// instead: only a person in a terminal can override. The agent isn't given
// the session, so it can't run the override itself; the person reads the
// whole command in a notice (overrideNotice).
const OVERRIDE_START = 'Tell the user they can type `'
const OVERRIDE_END = '(see `actual check-override --help`).'
const OFF_SWITCH = 'To work here without Actual for now, start Amp with ACTUAL_HOOKS=off.'

function ampOverride(reason: string): string {
	const start = reason.lastIndexOf(OVERRIDE_START)
	const end = start < 0 ? -1 : reason.indexOf(OVERRIDE_END, start)
	if (end < 0) return reason
	const sentence = `Tell the user they can override a rule with the \`actual check-override\` command Actual showed them, run in a separate terminal window ${OVERRIDE_END}`
	// The CLI ends the reason with the session, which only the person's
	// command (overrideNotice) may carry.
	const rest = reason.slice(end + OVERRIDE_END.length).replace(/^\s*Session: \S+?\.(?=\s|$)/, '')
	return reason.slice(0, start) + sentence + rest
}

// A deny that only asks which ADRs the turn used, on a turn that passed,
// starts like this (actual-cli's hook/host.rs claude_turn_end): nothing is
// broken, so there is nothing to keep.
const asksOnly = (reason: string) => reason.startsWith('Nothing for you to do:') || reason.startsWith('Which of these ADRs did you use this turn?')
const quote = (path: string) => `'${path.replace(/'/g, `'\\''`)}'`
function overrideCommand(repo: string, session: string): string {
	const rules = process.env.ACTUAL_RULES_DIR
	// The terminal command takes an explicit flag, even when the hooks inherited the setting.
	return `cd ${quote(repo)} && actual check-override --session ${session}` + (rules ? ` --rules-dir=${quote(rules)}` : '')
}

// The CLI runs after cd to the checkout. Keep the actual path intact: a
// symlink followed by .. need not lead back to its lexical parent.
function rulesDir(repo: string): string {
	const dir = process.env.ACTUAL_RULES_DIR || '.actual/rules'
	return isAbsolute(dir) ? dir : `${repo}/${dir}`
}

// Match the CLI's rule_files, including hidden files but excluding a bare
// .md, directories and symlinks. An empty folder must not block edits.
function hasRules(dir: string): boolean {
	try {
		return readdirSync(dir, { withFileTypes: true }).some((entry) => entry.isFile() && entry.name.length > 3 && entry.name.toLowerCase().endsWith('.md'))
	} catch (error) {
		// Only a missing directory means no rules. Leave other I/O failures to the CLI.
		const code = (error as NodeJS.ErrnoException).code
		return code !== 'ENOENT' && code !== 'ENOTDIR'
	}
}

// A prompt can create the rules it needs. As in the CLI's Ctx::refresh,
// only a normalized <root>/.actual/rules is generated from <root>/docs/adr.
// Leave the decision about which records are accepted to the CLI.
function canRefresh(dir: string): boolean {
	const path = resolve(dir)
	return process.env.ACTUAL_ADR_REFRESH !== 'off' && path.endsWith('/.actual/rules') && existsSync(join(dirname(dirname(path)), 'docs', 'adr'))
}

function withBriefs(text: string, briefs: string[]): string {
	if (!briefs.length) return text
	const rules = `<actual-rules note="Architecture rules that govern this file. Follow them; the turn's diff is checked against them when it ends.">\n${briefs.join('\n\n')}\n</actual-rules>`
	return text ? `${text}\n\n${rules}` : rules
}

export default function (amp: PluginAPI) {
	const root = amp.system.workspaceRoot ? amp.helpers.filePathFromURI(amp.system.workspaceRoot) : process.cwd()
	const started = new Set<string>()
	const followUps = new Map<string, number>()
	// Threads told once that their decisions couldn't be refreshed.
	const unrefreshed = new Set<string>()
	// Parallel tools in a thread must wait for the same starting revision.
	type Turn = {
		id: AgentEndEvent['id']
		openings: Map<string, Promise<Answer>>
		told: Set<string>
		delivered: Set<Answer>
		ending?: Promise<void>
		conflicts: string[]
	}
	const turns = new Map<string, Turn>()
	// Several threads can have edits in flight at once.
	const editKey = (thread: string, toolUseID: string) => JSON.stringify([thread, toolUseID])
	const editBriefs = new Map<string, string[]>()

	// The answer of `actual hook <kind>` run in repo, or a not-checked one saying why there is none.
	async function hook(kind: string, repo: string, input: Record<string, unknown>): Promise<Answer> {
		// PATH first, then the folders hooks/actual-hook.sh's find_cli looks in
		// (hooks/tests/run.sh compares them). Exit 92: the CLI failed and
		// doesn't run at all, so it needs reinstalling, not a bug report; 93:
		// missing or not running while it upgrades itself, as actual-hook.sh's
		// updating() tells.
		// Switched off as hooks/actual-hook.sh's hooks_off reads it, even with
		// no CLI to ask, so the off switch the refusals name always works.
		const script = [
			'{ [ "${ACTUAL_PLAN_GATE:-on}" = off ] || [ "${ACTUAL_HOOKS:-}" = off ]; } && { printf %s \'{"decision":"continue","checked":false,"off":true}\'; exit 0; }',
			'cd "$1" || exit 90',
			'dir=${ACTUAL_CONFIG_DIR:-${HOME:-}/.actualai/actual}; [ -n "${ACTUAL_CONFIG:-}" ] && dir=${ACTUAL_CONFIG%/*}',
			`updating() { [ -f "$dir/self-update.lock" ] && command -v perl >/dev/null 2>&1 && perl -MFcntl=:flock -e 'open(my $f, "+<", $ARGV[0]) or exit 1; exit(flock($f, LOCK_EX | LOCK_NB) ? 1 : ($!{EWOULDBLOCK} ? 0 : 1))' "$dir/self-update.lock" 2>/dev/null; }`,
			'cli=$(command -v actual) || for dir2 in "${HOME:-}/.local/bin" /opt/homebrew/bin /usr/local/bin; do [ -x "$dir2/actual" ] && { cli="$dir2/actual"; break; }; done',
			'[ -n "$cli" ] || { updating && exit 93; exit 91; }',
			'out=$(printf %s "$3" | "$cli" hook "$2"); st=$?',
			'[ $st -ne 0 ] && [ $st -ne 2 ] && [ $st -ne 78 ] && ! "$cli" --version </dev/null >/dev/null 2>&1 && { updating && exit 93; exit 92; }',
			'printf %s "$out"; exit $st',
		].join('\n')
		const r = await amp.$`bash -c ${script} actual ${repo} ${kind} ${JSON.stringify({ cwd: repo, ...input })}`
		// The same words as hooks/actual-hook.sh.
		const notChecked = (reason: string): Answer => ({ decision: 'continue', checked: false, reason: `${reason} ${OFF_SWITCH}` })
		if (r.exitCode === 91) return { ...notChecked('Actual can\'t find the actual CLI. Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual".'), missing: true }
		const said = (r.stderr.trim().split('\n').filter(Boolean).pop() ?? '').slice(0, 300)
		if (r.exitCode === 93) return notChecked('The actual CLI is updating right now. Try again in a minute.')
		if (r.exitCode === 92)
			return notChecked('The actual CLI is installed but does not run. Reinstall it the way you installed it, with "brew reinstall actual-software/actual/actual" or "npm install -g @actualai/actual", then try again.')
		if (r.exitCode === 78) return notChecked(said || 'The actual CLI refused to run with this Actual plugin. Run "actual self-update", then start a new thread.')
		if (r.exitCode === 2 && /^error: (unrecognized subcommand|invalid value|unexpected argument)/m.test(r.stderr))
			return notChecked('This Actual plugin needs actual CLI 0.26.0 or later. Upgrade it the way you installed it, with "actual self-update", "brew update && brew upgrade actual-software/actual/actual" or "npm install -g @actualai/actual@latest", then try again.')
		if (r.exitCode !== 0)
			return notChecked(`The actual CLI failed while running this hook (exit ${r.exitCode}${said ? `: ${said}` : ''}). To tell Actual, run actual report-bug --summary "actual hook ${kind} failed" --command "hook ${kind}" --exit-code ${r.exitCode}, which shows the report and sends it only with --send.`)
		try {
			return JSON.parse(r.stdout) as Answer
		} catch {
			return notChecked("Actual's answer couldn't be read.")
		}
	}

	async function checkout(dir: string): Promise<string | null> {
		const r = await amp.$`git -C ${dir} rev-parse --show-toplevel`
		return (r.exitCode === 0 && r.stdout.trim()) || null
	}

	// The git repository holding a file, when it has rule files. A file in a
	// folder that doesn't exist yet belongs to its nearest existing folder's.
	// Share lookups only within one event. A checkout can gain or lose its
	// rules between events, even in the same thread.
	async function governed(file: string, repoOf = new Map<string, string | null>()): Promise<string | null> {
		let dir = existsSync(file) && statSync(file).isDirectory() ? file : dirname(file)
		while (!existsSync(dir) && dirname(dir) !== dir) dir = dirname(dir)
		if (!repoOf.has(dir)) {
			const top = await checkout(dir)
			repoOf.set(dir, top && hasRules(rulesDir(top)) ? top : null)
		}
		return repoOf.get(dir)!
	}

	// Installs the CLI with the installer this file carries (status 0), or says
	// why it couldn't (1, or 3 for a system with no build); null when it did
	// nothing: see hooks/install-cli.sh.
	async function installCli(): Promise<{ status: number; note: string } | null> {
		const file = join(amp.system.cacheDirectory, 'install-cli.sh')
		try {
			mkdirSync(amp.system.cacheDirectory, { recursive: true })
			writeFileSync(file, INSTALLER)
		} catch {
			return null
		}
		const r = await amp.$`bash ${file}`
		const note = r.stdout.trim()
		return r.exitCode === 2 || !note ? null : { status: r.exitCode, note }
	}
	// The CLI keeps one turn start per session, even across rules directories.
	// Preserve the workspace session and give each other checkout a stable one.
	let homeTop: Promise<string> | undefined
	async function session(thread: string, repo: string): Promise<string> {
		homeTop ??= Promise.resolve(amp.$`git -C ${root} rev-parse --show-toplevel`).then((r) => r.stdout.trim())
		if (repo === (await homeTop)) return `amp-${thread}`
		return `amp-${thread}-${createHash('sha256').update(repo).digest('hex')}`
	}
	const abs = (p: string) => (isAbsolute(p) ? p : resolve(root, p))

	async function begin(thread: string, repo: string, prompt?: string): Promise<Answer> {
		const repos = turns.get(thread)?.openings
		const pending = repos?.get(repo)
		if (pending) return pending
		const opening = session(thread, repo).then((id) => hook('turn_start', repo, { session_id: id, prompt }))
		repos?.set(repo, opening)
		try {
			const answer = await opening
			if (unchecked(answer) || answer.decision === 'deny') repos?.delete(repo)
			return answer
		} catch (error) {
			repos?.delete(repo)
			throw error
		}
	}

	amp.on('agent.start', async (event, ctx) => {
		const thread = event.thread.id
		const previous = turns.get(thread)
		// The follow-up continues the turn it answers, as a Stop block does in
		// Claude Code: a turn_start here would open a new turn, and the CLI
		// would no longer accept the answer the follow-up asks for.
		if (event.message.startsWith(FOLLOW_UP) && (!previous || followUps.has(thread))) {
			if (!previous) {
				// After a reload we can't tell which checkouts already have a base.
				// Starting again would drop commits made before the follow-up.
				return { message: { content: 'Actual lost track of this turn after a reload. Ask the user for a new prompt before making edits or commits.' } }
			}
			previous.id = event.id
			previous.ending = undefined
			return {}
		}
		const said: string[] = []
		// Amp can cancel without agent.end. Finish the old check before the CLI
		// replaces its starting revision, even in a workspace outside Git.
		if (previous) {
			previous.ending ??= finish(thread, previous, ctx)
			try {
				await previous.ending
			} catch {
				said.push('Actual could not finish checking the previous turn. Tell the user that its commits may have gone unchecked.')
			}
			if (previous.conflicts.length && process.env.ACTUAL_HOOKS !== 'off' && process.env.ACTUAL_PLAN_GATE !== 'off')
				said.push(`Actual reported these conflicts on the previous interrupted turn. They may have changed since then:\n\n${previous.conflicts.join('\n\n')}`)
		}
		followUps.delete(thread)
		const context = () => said.length ? { message: { content: said.join('\n\n') } } : {}
		const repo = await checkout(root)
		turns.set(thread, { id: event.id, openings: new Map(), told: new Set(), delivered: new Set(), conflicts: [] })
		if (!repo) return context()
		const rules = rulesDir(repo)
		const active = hasRules(rules)
		if (!active && !canRefresh(rules)) return context()
		const first = !started.has(thread)
		started.add(thread)
		let start = first ? await hook('session_start', repo, { session_id: await session(thread, repo), source: 'startup' }) : null
		// Documents alone do not establish that a repository uses Actual.
		// Only install a missing CLI automatically where there are rule files.
		const installed = active && start?.missing ? await installCli() : null
		if (!active && start?.missing) started.delete(thread)
		if (installed) {
			await ctx.ui.notify(installed.note)
			if (installed.status === 0) start = await hook('session_start', repo, { session_id: await session(thread, repo), source: 'startup' })
		}
		if (start?.context) said.push(start.context)
		// The CLI brings itself up to date as a thread starts, as the plugin's
		// session start does in Claude Code and Codex; nothing waits for it.
		if (start && !start.missing && !start.off) void amp.$`bash -c ${'cd "$1" && actual update --auto --budget 20 </dev/null >/dev/null 2>&1'} actual ${repo}`
		const turn = await begin(thread, repo, event.message)
		if (turn.context) {
			said.push(turn.context)
			turns.get(thread)?.delivered.add(turn)
		}
		// Without rules the CLI recorded no starting revision. Rules that arrive
		// during the turn need one, so let the next tool ask again.
		if (!hasRules(rules)) turns.get(thread)?.openings.delete(repo)
		// Every turn, not only the first: the CLI can go missing mid-session,
		// and the agent would otherwise write through the shell instead.
		const failed = installed && installed.status !== 0 && unchecked(turn) ? installed.note : undefined
		const refused = unchecked(turn) ? turn.reason : start && unchecked(start) ? start.reason : undefined
		// A CLI just installed but refused, such as one too old, still says where it went.
		const reason = failed ?? (refused && installed?.status === 0 ? `${installed.note} ${refused}` : refused)
		if (reason && !hasRules(rules)) {
			// Nothing is refused here, and docs/adr/ may be another tool's: once is enough.
			if (!unrefreshed.has(thread)) said.push(`Actual couldn't refresh this repository's decisions. No rule files are available to check edits. Tell the user: ${reason}`)
			unrefreshed.add(thread)
		} else if (reason) {
			said.push(
				`Actual governance is not running in this repository: until the actual CLI works again, edits are refused and nothing is checked against the rules. Do not work around the refusals, such as by changing files with shell commands. Tell the user in your reply: ${reason}`,
			)
		}
		return context()
	})

	amp.on('tool.call', async (event, ctx) => {
		// Every file the call writes: an edit, a patch, or a shell's sed -i.
		const repoOf = new Map<string, string | null>()
		const byRepo = new Map<string, string[]>()
		for (const uri of amp.helpers.filesModifiedByToolCall(event) ?? []) {
			const file = abs(amp.helpers.filePathFromURI(uri))
			const repo = await governed(file, repoOf)
			if (repo) byRepo.set(repo, [...(byRepo.get(repo) ?? []), file])
		}
		// A tool may commit its own edits. Discover the same repositories as
		// agent.end before it runs, including an explicit shell working directory.
		const thread = event.thread.id
		const turn = turns.get(thread)
		const briefs: string[] = []
		const updates: Answer[] = []
		if (turn) {
			const targets = new Set(byRepo.keys())
			const dir = amp.helpers.shellCommandFromToolCall(event)?.dir
			const shellRepo = dir && (await governed(abs(dir), repoOf))
			if (shellRepo) targets.add(shellRepo)
			for (const repo of targets) {
				const mark = await begin(thread, repo)
				if (mark.decision !== 'deny' && !unchecked(mark)) {
					if (mark.context) updates.push(mark)
					continue
				}
				const message = `Actual couldn't record the starting revision in ${repo}: ${mark.reason ?? 'No answer.'}`
				if (byRepo.has(repo)) {
					return { action: 'reject-and-continue', message: `${message} Actual refused the edit. Tell the user what went wrong and fix the problem before retrying. Don't make the edit through the shell.` }
				}
				// Keep the shell available to repair a missing or broken CLI.
				if (turn.told.has(repo)) continue
				turn.told.add(repo)
				await ctx.ui.notify(`${message} Commits may go unchecked. You can use the shell to fix the problem, then retry.`)
			}
		}
		for (const [repo, files] of byRepo) {
			const a = await hook('before_tool', repo, { session_id: await session(event.thread.id, repo), tool_kind: 'edit', files })
			if (a.decision === 'deny' || unchecked(a)) {
				const why = a.checked ? a.reason : `Actual governance is not running in this repository. Tell the user: ${a.reason} Do not change files in other ways, such as with shell commands, until it works.`
				// The patch won't run. Return any earlier checkout's brief here.
				return { action: 'reject-and-continue', message: withBriefs(why ?? 'Actual refused this edit.', briefs) }
			}
			if (!turn && !a.off) {
				// The CLI may only send this brief once per session.
				const reason = 'Actual lost track of this turn. Ask the user for a new prompt before editing. Do not make the edit through the shell.'
				return { action: 'reject-and-continue', message: a.context ? `${reason}\n\n${a.context}` : reason }
			}
			if (a.context) briefs.push(a.context.trim())
		}
		// A refused patch has no result to carry decision updates. Save them
		// for the retry, even when the refusal came from another checkout.
		for (const update of updates) {
			if (!turn || turn.delivered.has(update)) continue
			turn.delivered.add(update)
			briefs.push(update.context!.trim())
		}
		if (briefs.length) editBriefs.set(editKey(event.thread.id, event.toolUseID), briefs)
		return { action: 'allow' }
	})

	amp.on('tool.result', async (event) => {
		// The CLI records each decision when it writes the brief. A retry
		// won't get it again, even if this edit failed or was cancelled.
		const key = editKey(event.thread.id, event.toolUseID)
		const briefs = editBriefs.get(key) ?? []
		editBriefs.delete(key)
		if (event.status !== 'done') {
			if (!briefs.length) return
			return { status: event.status, error: withBriefs(event.error ?? '', briefs), output: event.output }
		}
		const out = event.output as any
		// Shell, Read, apply_patch and edit_file each use a different text field.
		const field = ['output', 'content', 'summary', 'diff'].find((key) => typeof out?.[key] === 'string') ?? null
		const text = typeof out === 'string' ? out : field ? out[field] : null
		if (text === null) {
			if (out === undefined && briefs.length) return { status: 'done', output: withBriefs('', briefs) }
			return
		}
		const files = event.tool === 'Read' && typeof event.input.path === 'string' ? [abs(event.input.path)] : []
		for (const file of files) {
			const repo = await governed(file)
			if (!repo) continue
			const a = await hook('after_tool', repo, { session_id: await session(event.thread.id, repo), tool_kind: 'read', files: [file] })
			if (a.context) briefs.push(a.context.trim())
		}
		// Amp's agents often read with a shell command (cat, head, sed -n); the
		// CLI finds the files a plain read names.
		const shell = amp.helpers.shellCommandFromToolCall(event as any)
		if (shell?.command) {
			const dir = shell.dir ? abs(shell.dir) : root
			const repo = await governed(dir)
			if (repo) {
				const a = await hook('after_tool', repo, { session_id: await session(event.thread.id, repo), cwd: dir, tool_kind: 'shell', command: shell.command })
				if (a.context) briefs.push(a.context.trim())
			}
		}
		if (!briefs.length) return
		const appended = withBriefs(text, briefs)
		return { status: 'done', output: typeof out === 'string' ? appended : { ...out, [field!]: appended } }
	})

	amp.on('agent.end', async (event, ctx) => {
		const thread = event.thread.id
		const turn = turns.get(thread)
		if (!turn) return finish(thread, turn, ctx, event)
		if (turn.id !== event.id) return
		turn.ending ??= finish(thread, turn, ctx, event)
		await turn.ending
		if (turns.get(thread) === turn && !turn.conflicts.length && !followUps.has(thread)) turns.delete(thread)
	})

	async function finish(thread: string, turn: Turn | undefined, ctx: PluginEventContext<'agent.end'>, event?: AgentEndEvent) {
		const interrupted = event?.status !== 'done'
		// The workspace's repository, whose turns agent.start opened, and every
		// repository the turn wrote to or ran a command in. The workspace's is
		// checked even after a turn with no tool calls: changes made outside the
		// agent, such as in a terminal, are still the turn's to answer for.
		const repoOf = new Map<string, string | null>()
		const repos = new Set<string>()
		const home = event && await governed(root, repoOf)
		if (home) repos.add(home)
		for (const c of amp.helpers.toolCallsInMessages(event?.messages ?? []) as any[]) {
			const call = c.call ?? c
			const paths = (amp.helpers.filesModifiedByToolCall(call) ?? []).map((u) => amp.helpers.filePathFromURI(u))
			const shell = amp.helpers.shellCommandFromToolCall(call)
			if (shell?.dir) paths.push(shell.dir)
			for (const p of paths) {
				const repo = await governed(abs(p), repoOf)
				if (repo) repos.add(repo)
			}
		}
		// A revision may only answer a question, with no new tool calls.
		// Its messages then omit the repositories of the original edit.
		for (const repo of turn?.openings.keys() ?? []) {
			if (!repos.has(repo) && (await governed(repo)) === repo) repos.add(repo)
		}
		const denials: string[] = []
		const overrides: string[] = []
		for (const repo of repos) {
			const id = await session(thread, repo)
			const a = await hook('turn_end', repo, { session_id: id }).catch((): Answer => ({
				decision: 'continue', checked: false, reason: 'Amp could not run the check.',
			}))
			if (unchecked(a)) await ctx.ui.notify(`Actual didn't check this turn's changes in ${repo}: ${a.notice ?? a.reason}`)
			else if (a.checked && a.notice && !a.notice.startsWith('impl-check found no diff')) await ctx.ui.notify(a.notice)
			if (a.decision !== 'deny' || !a.reason) continue
			if (interrupted) {
				// Leave the turn stopped. Only the person can act on a conflict.
				if (!a.checked || asksOnly(a.reason)) continue
				// The CLI's hook_deny_reason_for puts instructions and any ADR
				// question after the conflict details. Keep those out of the notice.
				const end = a.reason.lastIndexOf('\n\nFor the agent: ')
				const details = end < 0 ? 'Actual found a conflict with your ADRs.' : a.reason.slice(0, end)
				// The partial-check command can name a saved diff that turn_start discards.
				const history = details.replace(/(\nChecked \d+ of \d+ rules that apply to this diff\.) To check [\s\S]*$/, '$1')
				turn?.conflicts.push(`${repo}:\n${history}`)
				const outcome = !event ? 'The previous turn stopped early' : event.status === 'cancelled' ? 'This turn was cancelled' : 'This turn ended with an error'
				await ctx.ui.notify(`${outcome}. Actual checked the changes in ${repo}:\n${details}\n\nTo review the blocking rules, run this in a separate terminal window:\n\`${overrideCommand(repo, id)}\``)
				continue
			}
			denials.push(`${repo}:\n${ampOverride(a.reason)}`)
			if (!asksOnly(a.reason)) overrides.push(overrideCommand(repo, id))
		}
		if (!denials.length) {
			followUps.delete(thread)
			return
		}
		// Each command on its own line, so it copies whole.
		const keep = `To keep what's still broken, run this in a separate terminal window:\n${overrides.map((c) => `\`${c}\``).join('\n')}`
		const n = (followUps.get(thread) ?? 0) + 1
		if (n > MAX_FOLLOW_UPS) {
			await ctx.ui.notify(`Actual stopped sending your agent back after ${MAX_FOLLOW_UPS} revisions. Ask your agent to fix what's still broken, or keep it.${overrides.length ? `\n${keep}` : ''}`)
			return
		}
		if (overrides.length) await ctx.ui.notify(`Actual sent your agent back over conflicts with your ADRs. ${keep}`)
		followUps.set(thread, n)
		// Steered, so the verdict isn't queued behind messages that arrived during the check.
		await ctx.thread.appendUserMessage({ type: 'user-message', content: `${FOLLOW_UP}\n\n${denials.join('\n\n')}` }, { steer: true })
	}
}

// hooks/install-cli.sh, copied here by amp/embed-installer.mjs (hooks/tests/run.sh checks the copy).
const INSTALLER = `#!/usr/bin/env bash
# install-cli.sh - Install the actual CLI when it is missing, as a session starts.
#
# Shared by every adapter of this plugin: actual-hook.sh runs it as a Claude
# Code or Codex session starts, and amp/actual.ts carries a copy it runs as an
# Amp thread starts (amp/embed-installer.mjs writes it). It stands
# alone (it sources nothing), and needs only bash 3.2+, curl, tar, and
# sha256sum or shasum. Once installed, the CLI keeps itself up to date
# (\`actual update --auto\`), so this only ever installs.
#
# Prints at most one message for the user on stdout and exits:
#   0  it installed the CLI; the message says where.
#   1  it couldn't; the message says why and how to install it by hand. It is
#      the whole notice: show it as it is.
#   3  this system has no build of the CLI (Windows, musl, glibc before 2.39,
#      another processor):
#      the same, but no install command can help, so the message names what
#      does (WSL 2, a newer Linux, a build from source).
#   2  it did nothing and printed nothing: \`actual\` is on PATH, or in
#      ~/.local/bin, /opt/homebrew/bin or /usr/local/bin, already, ACTUAL_CLI_INSTALL=off, CI is set, it runs as root
#      (the CLI won't update itself as root, so that copy would never update),
#      or it tried in the last 24 hours.
#
# How it installs, picking the way that puts \`actual\` on the PATH:
#   - ~/.local/bin on PATH: the release archive into it, as
#     docs.actual.ai/install-cli#download describes, of the release pinned
#     below (CLI_TAG), over HTTPS only. The archive must match the hash pinned
#     here, which came from that release's signed SHA256SUMS: the release pages
#     can be written by more than the release run, and minisign is rarely
#     installed, so the trust comes with this plugin, not the download. The
#     CLI then updates itself to the latest release, checking each signature.
#   - otherwise, npm whose global bin is on PATH and writable without sudo:
#     \`npm install -g @actualai/actual\`.
#   - otherwise, the release archive into ~/.local/bin anyway, and the message
#     asks the user to add it to PATH. The hooks find it there regardless
#     (actual-hook.sh looks there too).
# Homebrew isn't used: tapping and installing can outrun a session start's
# time limit.
#
# Everything shares a budget of INSTALL_BUDGET seconds, so the hook that runs
# it still finishes inside its own timeout (SessionStart has 50 seconds in
# hooks/hooks.json).

set -uo pipefail

RELEASES=https://github.com/actual-software/actual-releases/releases
INSTALL_BUDGET=18

# The release a download installs, and each archive's SHA-256 from its
# SHA256SUMS, checked against SHA256SUMS.minisig with release-keys/primary.pub
# before they were copied here. Move the pin with
#   minisign -Vm SHA256SUMS -p primary.pub && cat SHA256SUMS
# on that release's files. It must stay at or above the CLI release
# actual-hook.sh says this plugin needs.
CLI_TAG=v0.26.0
pinned_sha256() {
  case "$1" in
    actual-darwin-arm64.tar.gz) printf '%s' c02237058162c44ca713235e290258360db5d328c1e265b7c8427fef40513078 ;;
    actual-darwin-x64.tar.gz) printf '%s' 173caa7e2c1424aa08478b79e029f9376c3cf4f8ceeaceef7025afae821e2c39 ;;
    actual-linux-x64.tar.gz) printf '%s' 4c6fd83c801171fe2e0570d90a7f52921a8e59cd3053bbf032b52561da580e64 ;;
    actual-linux-arm64.tar.gz) printf '%s' 3a6d32a1a4709be1cd7d46a8d9f48afa6a6524206d87702067107adaa5dbbe31 ;;
  esac
}
# The same commands as actual-hook.sh names for a missing CLI.
BY_HAND='Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual".'

[ -n "\${HOME:-}" ] || exit 2
INSTALL_DIR="\${HOME}/.local/bin"

[ "\${ACTUAL_CLI_INSTALL:-on}" = off ] && exit 2
command -v actual >/dev/null 2>&1 && exit 2
# The folders the hooks also look in (find_cli in actual-hook.sh),
# so a Homebrew install off the agent's PATH doesn't get a second copy.
for dir in "$INSTALL_DIR" /opt/homebrew/bin /usr/local/bin; do
  [ -x "\${dir}/actual" ] && exit 2
done
[ -n "\${CI:-}" ] && exit 2
[ "\${EUID:-$(id -u)}" = 0 ] && exit 2

# One try a day. Stamped before trying, so two sessions starting together
# don't both install. A stamp that can't be written only means the next
# session tries again.
stamp="\${ACTUAL_HOOK_CACHE_DIR:-\${XDG_CACHE_HOME:-$HOME/.cache}/actual-skill}/cli-install-tried"
if [ -f "$stamp" ] && [ -n "$(find "$stamp" -mmin -1440 2>/dev/null)" ]; then
  exit 2
fi
{ mkdir -p "\${stamp%/*}" && : >"$stamp"; } 2>/dev/null

deadline=$((SECONDS + INSTALL_BUDGET))

failed() {
  printf "Actual couldn't install its CLI: %s. %s\\n" "$1" "\${2:-$BY_HAND}"
  exit "\${3:-1}"
}

on_path() {
  case ":\${PATH}:" in *":$1:"* | *":$1/:"*) return 0 ;; esac
  return 1
}

# Run "$@" with its output discarded, and stop it, with everything it started,
# once the budget runs out. Each runs in a process group of its own (set -m),
# so the watchdog's kill reaches npm's children too.
within_budget() {
  local limit=$((deadline - SECONDS)) pid watchdog status
  [ "$limit" -gt 0 ] || return 124
  set -m
  "$@" </dev/null >/dev/null 2>&1 &
  pid=$!
  ( sleep "$limit"; kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" ) </dev/null >/dev/null 2>&1 &
  watchdog=$!
  set +m
  wait "$pid"
  status=$?
  kill -- "-$watchdog" 2>/dev/null || kill "$watchdog" 2>/dev/null
  # Reaped here, so bash 3.2 doesn't report the killed job on stderr.
  wait "$watchdog" 2>/dev/null
  return "$status"
}

# curl over HTTPS only, within the budget less PROBE_TIME, which the
# \`--version\` probe after it keeps. Extra arguments go before the URL.
PROBE_TIME=3
fetch() {
  local limit=$((deadline - SECONDS - PROBE_TIME))
  [ "$limit" -gt 0 ] || return 1
  curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 5 --max-time "$limit" "$@" 2>/dev/null
}

sha256_of() {
  local sum rest
  if command -v sha256sum >/dev/null 2>&1; then
    read -r sum rest < <(sha256sum "$1")
  else
    read -r sum rest < <(shasum -a 256 "$1")
  fi
  printf '%s' "$sum"
}

# --- The platforms the CLI has builds for (docs.actual.ai/install-cli#platforms) ---

os=$(uname -s 2>/dev/null)
arch=$(uname -m 2>/dev/null)
case "$os" in
  Darwin) os=darwin ;;
  Linux) os=linux ;;
  *) failed "it runs only on macOS and Linux" "On Windows, run your agent in WSL 2." 3 ;;
esac
case "$arch" in
  x86_64 | amd64) arch=x64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) failed "it runs only on x64 and arm64 processors" "Run your agent on one of those." 3 ;;
esac
if [ "$os" = linux ]; then
  # "glibc 2.41"; musl and other C libraries answer nothing.
  glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null)
  glibc=\${glibc##* }
  major=\${glibc%%.*} minor=\${glibc#*.}
  minor=\${minor%%.*}
  case "\${major}\${minor}" in '' | *[!0-9]*) major=0 minor=0 ;; esac
  if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 39 ]; }; then
    if [ -n "$glibc" ]; then
      reason="it needs glibc 2.39 or later (Ubuntu 24.04, Debian 13 or newer), and this Linux has \${glibc}"
    else
      reason="it needs a Linux that uses glibc 2.39 or later, such as Ubuntu 24.04 or Debian 13"
    fi
    failed "$reason" \\
      'With Rust installed, build it from source with "cargo install --git https://github.com/actual-software/actual-cli.git actual-cli".' 3
  fi
fi

# --- npm, when ~/.local/bin isn't on PATH and npm's global bin is ---

if ! on_path "$INSTALL_DIR" && command -v npm >/dev/null 2>&1; then
  # From $HOME, so a repository's .npmrc can't steer the choice.
  prefix=$(cd "$HOME" && npm prefix -g 2>/dev/null </dev/null)
  if [ -n "$prefix" ] && on_path "\${prefix}/bin" && [ -w "\${prefix}/bin" ] && [ -w "\${prefix}/lib/node_modules" ]; then
    if within_budget npm install -g --no-fund --no-audit --loglevel=error @actualai/actual \\
      && within_budget "\${prefix}/bin/actual" --version; then
      printf '%s\\n' "Installed the Actual CLI with npm. It keeps itself up to date."
      exit 0
    fi
    failed "npm couldn't install it" 'Run "npm install -g @actualai/actual" in your terminal to see why, or install it with "brew install actual-software/actual/actual".'
  fi
fi

# --- The release archive, into ~/.local/bin ---

# An executable may have arrived since the first lookup. A different file
# or a dangling link belongs to the user, even though it can't run.
check_destination() {
  local dest="\${INSTALL_DIR}/actual"
  [ -f "$dest" ] && [ -x "$dest" ] && exit 2
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    failed "the path ~/.local/bin/actual already exists"
  fi
}
check_destination

command -v curl >/dev/null 2>&1 || failed "curl isn't installed"
command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 \\
  || failed "neither sha256sum nor shasum is installed to check the download"
mkdir -p "$INSTALL_DIR" 2>/dev/null && [ -w "$INSTALL_DIR" ] || failed "it can't write to ~/.local/bin"

# Unpack on the same filesystem so the verified file can be hard-linked into place.
work=$(mktemp -d "\${INSTALL_DIR}/.actual-install.XXXXXX" 2>/dev/null) || failed "it can't write to ~/.local/bin"
trap 'rm -rf "$work"' EXIT

archive="actual-\${os}-\${arch}.tar.gz"
fetch -o "\${work}/\${archive}" "\${RELEASES}/download/\${CLI_TAG}/\${archive}" \\
  || failed "the download didn't finish"
[ "$(sha256_of "\${work}/\${archive}")" = "$(pinned_sha256 "$archive")" ] \\
  || failed "the download isn't the release Actual signed"

tar -xzf "\${work}/\${archive}" -C "$work" actual 2>/dev/null && [ -f "\${work}/actual" ] \\
  || failed "the download couldn't be unpacked"
chmod 755 "\${work}/actual"
within_budget "\${work}/actual" --version || failed "the downloaded CLI doesn't run on this system"

# Create the name only if it is still free. Give ln the parent so a directory
# named actual can't turn the destination into actual/actual. The EXIT trap
# removes the temporary name, leaving the new link in place.
if ! ln "\${work}/actual" "\${INSTALL_DIR}/" 2>/dev/null; then
  check_destination
  failed "it couldn't create a hard link in ~/.local/bin"
fi

if on_path "$INSTALL_DIR"; then
  printf '%s\\n' 'Installed the Actual CLI in ~/.local/bin. It keeps itself up to date.'
else
  printf '%s\\n' 'Installed the Actual CLI in ~/.local/bin. It keeps itself up to date. To run actual in your own terminal, add ~/.local/bin to your PATH.'
fi
exit 0
`
// end of hooks/install-cli.sh
