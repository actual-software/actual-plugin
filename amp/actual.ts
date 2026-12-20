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
import { existsSync, mkdirSync, statSync, writeFileSync } from 'node:fs'
import { dirname, isAbsolute, join, resolve } from 'node:path'

type Answer = { decision: 'allow' | 'deny' | 'continue'; reason?: string; context?: string; notice?: string; checked: boolean; missing?: boolean }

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
		if (r.exitCode === 91) return { ...notChecked('Actual can\'t find the actual CLI. Install it with "brew install actual-software/actual/actual" or "npm install -g @actualai/actual".'), missing: true }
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
	const session = (thread: string) => `amp-${thread}`
	const abs = (p: string) => (isAbsolute(p) ? p : resolve(root, p))

	amp.on('agent.start', async (event, ctx) => {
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
		let start = first ? await hook('session_start', repo, { session_id: session(thread), source: 'startup' }) : null
		// A thread that starts with no CLI installs it, and the user hears what happened.
		const installed = start?.missing ? await installCli() : null
		if (installed) {
			await ctx.ui.notify(installed.note)
			if (installed.status === 0) start = await hook('session_start', repo, { session_id: session(thread), source: 'startup' })
		}
		if (start?.context) said.push(start.context)
		const turn = await hook('turn_start', repo, { session_id: session(thread), prompt: event.message })
		if (turn.context) said.push(turn.context)
		// Every turn, not only the first: the CLI can go missing mid-session,
		// and the agent would otherwise write through the shell instead.
		const failed = installed && installed.status !== 0 && !turn.checked ? installed.note : undefined
		const refused = turn.checked ? (start && !start.checked ? start.reason : undefined) : turn.reason
		// A CLI just installed but refused, such as one too old, still says where it went.
		const reason = failed ?? (refused && installed?.status === 0 ? `${installed.note} ${refused}` : refused)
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
		// A shell or edit result carries its text in output; Read's carries the file in content.
		const field = typeof out?.output === 'string' ? 'output' : typeof out?.content === 'string' ? 'content' : null
		const text = typeof out === 'string' ? out : field ? out[field] : null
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
		return { status: 'done', output: typeof out === 'string' ? appended : { ...out, [field!]: appended } }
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
CLI_TAG=v0.23.0
pinned_sha256() {
  case "$1" in
    actual-darwin-arm64.tar.gz) printf '%s' 34362b62b12e8455dfd33fc8f745866bfd0aa0a5fe41cec4d2d49619bcc45345 ;;
    actual-darwin-x64.tar.gz) printf '%s' ff8e5b6affccd6bffbac17b36c9baa91b8bcabfc854fd5be7d102b6356eeeccc ;;
    actual-linux-x64.tar.gz) printf '%s' 2ac504040e5e9b18f09a83b9e5842ece2f683bdf08190801a198003104bade14 ;;
    actual-linux-arm64.tar.gz) printf '%s' c75f9299609a3ea967706cbc834c72fee5955e3a31829d09b4f04743b269b030 ;;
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

command -v curl >/dev/null 2>&1 || failed "curl isn't installed"
command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 \\
  || failed "neither sha256sum nor shasum is installed to check the download"
mkdir -p "$INSTALL_DIR" 2>/dev/null && [ -w "$INSTALL_DIR" ] || failed "it can't write to ~/.local/bin"

# Everything is unpacked next to its final place, so the last step is one rename.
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
mv -f "\${work}/actual" "\${INSTALL_DIR}/actual" || failed "it can't write to ~/.local/bin"

if on_path "$INSTALL_DIR"; then
  printf '%s\\n' 'Installed the Actual CLI in ~/.local/bin. It keeps itself up to date.'
else
  printf '%s\\n' 'Installed the Actual CLI in ~/.local/bin. It keeps itself up to date. To run actual in your own terminal, add ~/.local/bin to your PATH.'
fi
exit 0
`
// end of hooks/install-cli.sh
