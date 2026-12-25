// Tests for amp/actual.ts with a stand-in Amp API and a stub `actual` CLI:
// what the adapter does with each answer, and when the CLI can't answer.
// Not named *.test.ts, which `claude plugin test` would take for a mod test.
// Run with Node 24 or later, which runs TypeScript as it is:
//   node amp/check-actual.ts
import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'

// The real path, as git reports it: macOS's temporary folder is a symlink.
const work = realpathSync(mkdtempSync(join(tmpdir(), 'actual-amp-test-')))
const repo = join(work, 'repo')
mkdirSync(join(repo, '.actual', 'rules'), { recursive: true })
writeFileSync(join(repo, '.actual', 'rules', 'a.md'), '# A\n\n**R-1** MUST: x.\n')
spawnSync('git', ['init', '-q', repo])
const bin = join(work, 'bin')
mkdirSync(bin)
// Nothing here installs a CLI or reaches the network.
process.env.ACTUAL_CLI_INSTALL = 'off'
delete process.env.ACTUAL_RULES_DIR
delete process.env.ACTUAL_ADR_REFRESH
process.env.HOME = join(work, 'home')

// The stub answers `actual hook <kind>` with $ANSWER_<kind>, and records each call.
const stub = (answers: Record<string, unknown>, onStart = ':') => {
	writeFileSync(
		join(bin, 'actual'),
		`#!/usr/bin/env bash\necho "$*" >> "${work}/calls"\n[ "$1" = hook ] || exit 0\ncat >/dev/null\nif [ "$2" = session_start ]; then ${onStart}; fi\ncase "$2" in\n${Object.entries(answers)
			.map(([kind, answer]) => `  ${kind}) printf '%s' '${JSON.stringify(answer).replace(/'/g, `'\\''`)}' ;;`)
			.join('\n')}\n  *) printf '{"decision":"continue","checked":true}' ;;\nesac\n`,
	)
	chmodSync(join(bin, 'actual'), 0o755)
}
const withCli = `${bin}:/usr/bin:/bin`
const noCli = '/usr/bin:/bin'

const $ = async (strings: TemplateStringsArray, ...values: unknown[]) => {
	const argv: string[] = []
	strings.forEach((s, i) => {
		argv.push(...s.split(/\s+/).filter(Boolean))
		if (i < values.length) argv.push(String(values[i]))
	})
	const r = spawnSync(argv[0], argv.slice(1), { encoding: 'utf8' })
	return { exitCode: r.status ?? 1, stdout: r.stdout ?? '', stderr: r.stderr ?? '' }
}
const handlers: Record<string, Function> = {}
const amp: any = {
	on: (name: string, fn: Function) => (handlers[name] = fn),
	$,
	system: { workspaceRoot: pathToFileURL(repo).href, cacheDirectory: join(work, 'cache') },
	helpers: {
		filePathFromURI: (u: string) => new URL(u).pathname,
		shellCommandFromToolCall: () => null,
		toolCallsInMessages: () => [],
		// As Amp's: the files an edit, create or patch writes.
		filesModifiedByToolCall: (call: any) => (call.input.files ?? (call.input.path ? [call.input.path] : null))?.map((p: string) => pathToFileURL(p).href) ?? null,
	},
}
;(await import('./actual.ts')).default(amp)

let thread = 0
const notices: string[] = []
const appended: string[] = []
const ctx = {
	ui: { notify: async (m: string) => void notices.push(m) },
	thread: { appendUserMessage: async (m: any) => void appended.push(m.content) },
}
const start = (id: string) => handlers['agent.start']({ thread: { id }, message: 'hi' }, ctx)
const edit = (id: string, input: Record<string, unknown>, tool = 'create_file') =>
	handlers['tool.call']({ tool, input, toolUseID: `t${++thread}`, thread: { id } })
const end = (id: string) => handlers['agent.end']({ thread: { id }, status: 'done', messages: [] }, ctx)

// The CLI runs in the checkout, even when Amp itself was launched elsewhere.
// A configured directory replaces the default for the entire turn.
const policy = "packages/team's rules [2]"
const selected = join(repo, policy)
const defaults = join(repo, '.actual', 'rules')
const recorded = join(work, 'calls')
const hooks = () => readFileSync(recorded, 'utf8').split('\n').filter((line) => line.startsWith('hook '))
mkdirSync(dirname(selected), { recursive: true })
renameSync(defaults, selected)
process.env.PATH = withCli
stub({
	before_tool: { decision: 'deny', checked: true, reason: 'R-1' },
	after_tool: { decision: 'continue', checked: true, context: 'R-1 governs orders.ts.' },
	turn_end: { decision: 'deny', checked: true, reason: 'R-1' },
})
for (const [i, dir] of [policy, selected].entries()) {
	process.env.ACTUAL_RULES_DIR = dir
	const id = 'T-policy-' + i
	writeFileSync(recorded, '')
	notices.length = appended.length = 0
	await start(id)
	const read = await handlers['tool.result']({
		tool: 'Read', thread: { id }, toolUseID: 'read-' + id, status: 'done', input: { path: join(repo, 'orders.ts') }, output: 'orders',
	})
	assert.ok(read, 'Expected a brief from the configured rules directory')
	assert.match(read.output, /R-1 governs orders.ts/)
	assert.doesNotMatch(read.output, /\.actual\/rules/)
	assert.equal((await edit(id, { path: join(repo, 'orders.ts') })).action, 'reject-and-continue')
	await end(id)
	assert.deepEqual(hooks(), ['hook session_start', 'hook turn_start', 'hook after_tool', 'hook before_tool', 'hook turn_end'])
	const command = notices.join('\n').match(/`(cd .+?)`/)?.[1]
	assert.ok(command)
	// Record the arguments as the terminal would parse them, without performing an override.
	const argv = spawnSync('bash', ['-c', 'actual() { printf "%s\\n" "$PWD" "$@"; }\n' + command], { encoding: 'utf8' })
	assert.equal(argv.status, 0)
	assert.deepEqual(argv.stdout.trim().split('\n'), [repo, 'check-override', '--session', 'amp-' + id, '--rules-dir=' + dir])
	assert.equal(appended.length, 1)
	assert.doesNotMatch(appended[0], /--session|--rules-dir/)
}
process.env.PATH = noCli
assert.equal((await edit('T-missing', { path: join(repo, 'orders.ts') })).action, 'reject-and-continue')
renameSync(selected, defaults)
assert.equal((await edit('T-unselected', { path: join(repo, 'orders.ts') })).action, 'allow')

// Only regular Markdown files count, including hidden ones.
mkdirSync(selected)
mkdirSync(join(selected, 'folder.md'))
writeFileSync(join(selected, '.MD'), '')
symlinkSync(join(defaults, 'a.md'), join(selected, 'link.md'))
assert.equal((await edit('T-empty', { path: join(repo, 'orders.ts') })).action, 'allow')
writeFileSync(join(selected, '.architecture.Md'), '# A')
assert.equal((await edit('T-hidden', { path: join(repo, 'orders.ts') })).action, 'reject-and-continue')
process.env.ACTUAL_RULES_DIR = ''
assert.equal((await edit('T-default', { path: join(repo, 'orders.ts') })).action, 'reject-and-continue')
delete process.env.ACTUAL_RULES_DIR
notices.length = appended.length = 0

// An accepted decision can be checked in without its generated rule.
// Let the first prompt refresh it, then discover the new rule on the edit.
process.env.PATH = withCli
const subproject = join(repo, 'payments')
mkdirSync(join(subproject, 'docs', 'adr'), { recursive: true })
writeFileSync(join(subproject, 'docs', 'adr', 'a.md'), '# A\n')
process.env.ACTUAL_RULES_DIR = 'payments/./.actual/rules/'
stub(
	{ before_tool: { decision: 'deny', checked: true, reason: 'R-1' } },
	'dir=${ACTUAL_RULES_DIR:-.actual/rules}; mkdir -p "$dir" && touch "$dir/a.md"',
)
writeFileSync(recorded, '')
process.env.ACTUAL_ADR_REFRESH = 'off'
await start('T-no-refresh')
assert.deepEqual(hooks(), [])
delete process.env.ACTUAL_ADR_REFRESH

// Without a CLI there is no way to refresh or infer rules from the documents.
process.env.PATH = noCli
const pending = await start('T-no-generator')
assert.ok(pending?.message, 'Expected a notice when the CLI cannot refresh decisions')
assert.match(pending.message.content, /refresh/)
assert.doesNotMatch(pending.message.content, /edits are refused/)
assert.equal((await edit('T-no-generator', { path: join(subproject, 'orders.ts') })).action, 'allow')
process.env.PATH = withCli
const firstPrompt = async (id: string, root: string) => {
	writeFileSync(recorded, '')
	await start(id)
	assert.equal((await edit(id, { path: join(root, 'orders.ts') })).action, 'reject-and-continue')
	await end(id)
	assert.deepEqual(hooks(), ['hook session_start', 'hook turn_start', 'hook before_tool', 'hook turn_end'])
}
await firstPrompt('T-no-generator', subproject)
delete process.env.ACTUAL_RULES_DIR
renameSync(defaults, join(work, 'original'))
renameSync(join(subproject, 'docs'), join(repo, 'docs'))
await firstPrompt('T-fresh', repo)
renameSync(join(repo, 'docs'), join(subproject, 'docs'))

// No CLI: an edit into a folder that doesn't exist yet, or a patch, is refused.
process.env.PATH = noCli
for (const [tool, input] of [
	['create_file', { path: join(repo, 'src', 'new', 'a.ts') }],
	['apply_patch', { files: [join(repo, 'b.ts')] }],
] as const) {
	const r = await edit('T-none', input, tool)
	assert.equal(r.action, 'reject-and-continue', `${tool}: ${JSON.stringify(r)}`)
	assert.match(r.message, /can't find the actual CLI/)
}
const told = await start('T-none')
assert.match(told.message.content, /governance is not running/)

// Switched off with no CLI at all: the edit goes through, with nothing said.
process.env.ACTUAL_HOOKS = 'off'
assert.equal((await edit('T-off-none', { files: [join(repo, 'b.ts')] }, 'apply_patch')).action, 'allow')
assert.deepEqual(await start('T-off-none'), {})
delete process.env.ACTUAL_HOOKS

// Switched off: the agent is told nothing, the edit goes through, and no turn notice.
process.env.PATH = withCli
const off = { decision: 'continue', reason: 'Actual is switched off here, so nothing was checked.', checked: false, off: true }
stub({ session_start: off, turn_start: off, before_tool: off, turn_end: off })
notices.length = 0
assert.deepEqual(await start('T-off'), {})
assert.equal((await edit('T-off', { path: join(repo, 'c.ts') })).action, 'allow')
await end('T-off')
assert.equal(notices.length, 0)

// A patch's brief arrives with its result, whose text is its summary.
stub({ before_tool: { decision: 'continue', checked: true, context: 'Rule R-1 governs b.ts.' } })
const patched = await handlers['tool.call']({ tool: 'apply_patch', input: { files: [join(repo, 'b.ts')] }, toolUseID: 'patch-1', thread: { id: 'T-patch' } })
assert.equal(patched.action, 'allow')
const result = await handlers['tool.result']({ tool: 'apply_patch', status: 'done', toolUseID: 'patch-1', input: {}, output: { summary: 'Updated b.ts', files: ['b.ts'] }, thread: { id: 'T-patch' } })
assert.match(result.output.summary, /^Updated b\.ts\n\n<actual-rules[^]*Rule R-1 governs b\.ts\.\n<\/actual-rules>$/)
assert.deepEqual(result.output.files, ['b.ts'])

// A conflict at the turn's end: the agent is sent back without the override
// command, which only the person reads.
stub({
	turn_end: {
		decision: 'deny',
		reason: 'R-1 is broken. Tell the user they can type `/override R-1 why` (see `actual check-override --help`). Session: amp-T-deny.',
		checked: true,
	},
})
notices.length = 0
await end('T-deny')
assert.equal(appended.length, 1)
assert.doesNotMatch(appended[0], /--session|amp-T-deny/)
assert.match(appended[0], /separate terminal window/)
assert.ok(notices.some((n) => n.includes(`\`cd '${repo}' && actual check-override --session amp-T-deny\``)), notices.join('\n'))

// A deny that only asks which ADRs a passing turn used goes to the agent,
// and the person isn't told of conflicts that don't exist.
stub({ turn_end: { decision: 'deny', reason: 'Nothing for you to do: this turn follows your ADRs. Which of these ADRs did you use this turn?', checked: true } })
notices.length = 0
appended.length = 0
await end('T-ask')
assert.equal(appended.length, 1)
assert.equal(notices.length, 0)

// A CLI that doesn't run at all needs reinstalling, not a bug report.
writeFileSync(join(bin, 'actual'), '#!/usr/bin/env bash\nexit 1\n')
const broken = await edit('T-broken', { path: join(repo, 'd.ts') })
assert.match(broken.message, /installed but does not run/)
assert.doesNotMatch(broken.message, /report-bug/)

// While the CLI upgrades itself, npm or Homebrew may remove it for a moment.
process.env.PATH = noCli
process.env.ACTUAL_CONFIG_DIR = join(work, 'cfg')
mkdirSync(join(work, 'cfg'))
writeFileSync(join(work, 'cfg', 'self-update.lock'), '')
const holder = spawn('perl', ['-MFcntl=:flock', '-e', 'open(my $f, "+<", $ARGV[0]) or die; flock($f, LOCK_EX) or die; $| = 1; print "held\\n"; sleep 10', join(work, 'cfg', 'self-update.lock')])
await new Promise((ok) => holder.stdout.once('data', ok))
const upgrading = await edit('T-upd', { path: join(repo, 'e.ts') })
holder.kill()
assert.match(upgrading.message, /updating right now/)

console.log('amp/actual.ts: all cases pass')
