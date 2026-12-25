// Tests for amp/actual.ts with a stand-in Amp API and a stub `actual` CLI:
// what the adapter does with each answer, and when the CLI can't answer.
// Not named *.test.ts, which `claude plugin test` would take for a mod test.
// Run with Node 24 or later, which runs TypeScript as it is:
//   node amp/check-actual.ts
import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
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
process.env.HOME = join(work, 'home')

// The stub answers `actual hook <kind>` with $ANSWER_<kind>, and records each call.
const stub = (answers: Record<string, unknown>) => {
	writeFileSync(
		join(bin, 'actual'),
		`#!/usr/bin/env bash\necho "$*" >> "${work}/calls"\n[ "$1" = hook ] || exit 0\ncat >/dev/null\ncase "$2" in\n${Object.entries(answers)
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
const end = (id: string, status: 'done' | 'error' | 'cancelled' = 'done') => handlers['agent.end']({ thread: { id }, status, messages: [] }, ctx)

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

// A failed or cancelled turn may already have committed its changes. Check
// before the next prompt replaces the base, without starting another turn.
for (const status of ['error', 'cancelled'] as const) {
	const id = `T-${status}`
	const interrupt = async (answer: object) => {
		stub({ turn_end: answer })
		notices.length = appended.length = 0
		writeFileSync(join(work, 'calls'), '')
		await start(id)
		assert.equal(await end(id, status), undefined)
		const hooks = readFileSync(join(work, 'calls'), 'utf8').split('\n').filter((line) => line.startsWith('hook turn_'))
		assert.deepEqual(hooks, ['hook turn_start', 'hook turn_end'], status)
		assert.equal(appended.length, 0)
		return [...notices]
	}

	const question = 'Which of these ADRs did you use this turn?'
	const reason = `R-1 is broken in orders.ts:1.\n\nFor the agent: Revise the change.\n\n${question}`
	const report = await interrupt({ decision: 'deny', checked: true, reason })
	assert.equal(report.length, 1)
	assert.match(report[0], status === 'cancelled' ? /^This turn was cancelled\./ : /^This turn ended with an error\./)
	assert.ok(report[0].includes(`${repo}:\nR-1 is broken in orders.ts:1.`))
	assert.ok(report[0].includes(`cd '${repo}' && actual check-override --session amp-${id}`))
	assert.doesNotMatch(report[0], /For the agent|Which of these|sent your agent back/)

	const unknown = await interrupt({ decision: 'deny', checked: true, reason: 'Unrecognized instructions.' })
	assert.equal(unknown.length, 1)
	assert.match(unknown[0], /conflict.*check-override/s)
	assert.doesNotMatch(unknown[0], /Unrecognized instructions/)

	assert.deepEqual(await interrupt({ decision: 'deny', checked: true, reason: question }), [])
	assert.deepEqual(await interrupt({ decision: 'deny', checked: true, reason: `Nothing for you to do: this turn follows your ADRs. ${question}` }), [])
	assert.deepEqual(await interrupt({ decision: 'continue', checked: true, notice: 'impl-check found no diff' }), [])
	assert.deepEqual(await interrupt({ decision: 'continue', checked: true, notice: 'Check passed.' }), ['Check passed.'])
	assert.deepEqual(await interrupt(off), [])
	const warning = [`Actual didn't check this turn's changes in ${repo}: Runner unavailable.`]
	assert.deepEqual(await interrupt({ decision: 'continue', checked: false, reason: 'Runner unavailable.' }), warning)
	assert.deepEqual(await interrupt({ decision: 'deny', checked: false, reason: question, notice: 'Runner unavailable.' }), warning)
}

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
