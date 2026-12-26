// Tests for amp/actual.ts with a stand-in Amp API and a stub `actual` CLI:
// what the adapter does with each answer, and when the CLI can't answer.
// Not named *.test.ts, which `claude plugin test` would take for a mod test.
// Run with Node 24 or later, which runs TypeScript as it is:
//   node amp/check-actual.ts
import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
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
	handlers['tool.call']({ tool, input, toolUseID: `t${++thread}`, thread: { id } }, ctx)
const end = (id: string, status: 'done' | 'error' | 'cancelled' = 'done') => handlers['agent.end']({ thread: { id }, status, messages: [] }, ctx)

// A branch switch can add or remove the first decision without reloading the plugin.
process.env.PATH = withCli
stub({ before_tool: { decision: 'deny', checked: true, reason: 'R-1' } })
const rules = join(repo, '.actual', 'rules')
const saved = join(work, 'saved-rules')
const calls = join(work, 'calls')
const hookCalls = () => readFileSync(calls, 'utf8').split('\n').filter((line) => line.startsWith('hook '))
const turn = async (id: string) => {
	writeFileSync(calls, '')
	await start(id)
	const { action } = await edit(id, { path: join(repo, 'orders.ts') })
	await end(id)
	return { action, hooks: hookCalls() }
}
const withoutRules = { action: 'allow', hooks: [] }
const withRules = { action: 'reject-and-continue', hooks: ['hook session_start', 'hook turn_start', 'hook before_tool', 'hook turn_end'] }
renameSync(rules, saved)
assert.deepEqual(await turn('T-switch'), withoutRules)
renameSync(saved, rules)
assert.deepEqual(await turn('T-switch'), withRules)
assert.deepEqual(await turn('T-new'), withRules)
renameSync(rules, saved)
assert.deepEqual(await turn('T-switch'), withoutRules)
renameSync(saved, rules)
assert.deepEqual(await turn('T-switch'), { ...withRules, hooks: withRules.hooks.slice(1) })

// The first decision can also arrive between the prompt and an edit.
renameSync(rules, saved)
writeFileSync(calls, '')
await start('T-edit')
renameSync(saved, rules)
assert.equal((await edit('T-edit', { path: join(repo, 'orders.ts') })).action, 'reject-and-continue')
await end('T-edit')
assert.deepEqual(hookCalls(), ['hook turn_start', 'hook before_tool', 'hook turn_end'])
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
assert.deepEqual(await start('T-no-generator'), {}, 'Said once, not on every prompt')
process.env.PATH = withCli
const firstPrompt = async (id: string, root: string) => {
	writeFileSync(recorded, '')
	await start(id)
	assert.equal((await edit(id, { path: join(root, 'orders.ts') })).action, 'reject-and-continue')
	await end(id)
	assert.deepEqual(hooks(), ['hook session_start', 'hook turn_start', 'hook before_tool', 'hook turn_end'])
}
// Documents that generate no rule leave the turn without a starting revision,
// so rules that arrive during it still get one before the first edit.
stub({ before_tool: { decision: 'deny', checked: true, reason: 'R-1' } })
writeFileSync(recorded, '')
await start('T-draft')
mkdirSync(join(subproject, '.actual', 'rules'), { recursive: true })
writeFileSync(join(subproject, '.actual', 'rules', 'a.md'), '# A')
await edit('T-draft', { path: join(subproject, 'orders.ts') })
assert.deepEqual(hooks(), ['hook session_start', 'hook turn_start', 'hook turn_start', 'hook before_tool'])
rmSync(join(subproject, '.actual'), { recursive: true })
stub(
	{ before_tool: { decision: 'deny', checked: true, reason: 'R-1' } },
	'dir=${ACTUAL_RULES_DIR:-.actual/rules}; mkdir -p "$dir" && touch "$dir/a.md"',
)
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
await start('T-patch')
const patched = await handlers['tool.call']({ tool: 'apply_patch', input: { files: [join(repo, 'b.ts')] }, toolUseID: 'patch-1', thread: { id: 'T-patch' } })
assert.equal(patched.action, 'allow')
const result = await handlers['tool.result']({ tool: 'apply_patch', status: 'done', toolUseID: 'patch-1', input: {}, output: { summary: 'Updated b.ts', files: ['b.ts'] }, thread: { id: 'T-patch' } })
assert.match(result.output.summary, /^Updated b\.ts\n\n<actual-rules[^]*Rule R-1 governs b\.ts\.\n<\/actual-rules>$/)
assert.deepEqual(result.output.files, ['b.ts'])

// The CLI records each decision once, as soon as before_tool writes its
// answer. If the patch fails, neither a read nor a retry can recover it.
const patchCall = (thread: string, toolUseID: string, files = [join(repo, 'b.ts')]) =>
	({ tool: 'apply_patch', thread: { id: thread }, toolUseID, input: { files } })
const ruleBlock = result.output.summary.slice('Updated b.ts\n\n'.length)

// edit_file returns a diff and the range it changed, without a summary.
const single = { tool: 'edit_file', thread: { id: 'T-edit' }, toolUseID: 'single', input: { path: join(repo, 'b.ts') } }
const changed = { diff: '```diff\n-old\n+new\n```', lineRange: [3, 5] }
await start(single.thread.id)
assert.equal((await handlers['tool.call'](single)).action, 'allow')
assert.deepEqual(await handlers['tool.result']({ ...single, status: 'done', output: changed }), {
	status: 'done', output: { diff: changed.diff + '\n\n' + ruleBlock, lineRange: [3, 5] },
})

for (const status of ['error', 'cancelled'] as const) {
	const call = patchCall('T-patch', status)
	const output = { files: [], code: 1 }
	const error = 'Patch did not apply.\nOriginal line changed.'
	assert.equal((await handlers['tool.call'](call)).action, 'allow')
	const failed = await handlers['tool.result']({ ...call, status, error, output })
	assert.deepEqual(failed, { status, error: error + '\n\n' + ruleBlock, output })
	assert.equal(await handlers['tool.result']({ ...call, status, error }), undefined)
	// No pending brief means the original result stands, even on a read.
	assert.equal(await handlers['tool.result']({ ...call, tool: 'Read', status, input: { path: join(repo, 'b.ts') }, error }), undefined)
}

// A tool ID belongs to its thread. Finish two calls in reverse order.
const first = patchCall('T-first', 'same')
const second = patchCall('T-second', 'same')
await start(first.thread.id)
await start(second.thread.id)
assert.equal((await handlers['tool.call'](first)).action, 'allow')
stub({ before_tool: { decision: 'continue', checked: true, context: 'Rule R-2.' } })
assert.equal((await handlers['tool.call'](second)).action, 'allow')
const stopped = await handlers['tool.result']({ ...second, status: 'cancelled' })
assert.equal(stopped.status, 'cancelled')
assert.match(stopped.error, /^<actual-rules[^]*\nRule R-2\.\n<\/actual-rules>$/)
assert.doesNotMatch(stopped.error, /R-1/)
const finished = await handlers['tool.result']({ ...first, status: 'done', output: 'Saved' })
assert.deepEqual(finished, { status: 'done', output: 'Saved\n\n' + ruleBlock })

// A successful edit can also have no output to append to.
const empty = patchCall('T-empty', 'empty')
await start(empty.thread.id)
assert.equal((await handlers['tool.call'](empty)).action, 'allow')
assert.deepEqual(await handlers['tool.result']({ ...empty, status: 'done' }), { status: 'done', output: stopped.error })

// A later repository may refuse the patch before there is a tool result.
const other = join(work, 'other')
mkdirSync(join(other, '.actual', 'rules'), { recursive: true })
writeFileSync(join(other, '.actual', 'rules', 'other.md'), '# Other\n\n**R-2** MUST: y.\n')
assert.equal(spawnSync('git', ['init', '-q', other]).status, 0)
for (const refusal of [
	{ decision: 'deny', checked: true, reason: 'Edit refused.' },
	{ decision: 'continue', checked: false, reason: 'Check unavailable.' },
]) {
	writeFileSync(join(bin, 'actual'), `#!/usr/bin/env bash
cat >/dev/null
if [ "$2" != before_tool ]; then
  echo '{"decision":"continue","checked":true}'
elif [ -f .actual/rules/other.md ]; then
  echo '${JSON.stringify(refusal)}'
else
  echo '{"decision":"continue","checked":true,"context":"Rule R-1 governs b.ts."}'
fi
`)
	const call = patchCall('T-both', refusal.decision, [join(repo, 'b.ts'), join(other, 'c.ts')])
	await start(call.thread.id)
	const rejected = await handlers['tool.call'](call)
	assert.equal(rejected.action, 'reject-and-continue')
	assert.ok(rejected.message.includes(refusal.reason))
	assert.ok(rejected.message.endsWith('\n\n' + ruleBlock))
	assert.equal(rejected.message.split('<actual-rules').length, 2)
	assert.equal(await handlers['tool.result']({ ...call, status: 'error' }), undefined)
}
assert.equal(appended.length, 0)
assert.equal(notices.length, 0)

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
	const command = status === 'error' ? '--diff-file /saved.diff --max-rules 90' : '--max-rules 90'
	const reason = `R-1 is broken in orders.ts:1.\nChecked 40 of 90 rules that apply to this diff. To check all 90, run \`actual impl-check ${command}\`.\nChecked with claude-cli (model).\n\nFor the agent: Revise the change.\n\n${question}`
	const report = await interrupt({ decision: 'deny', checked: true, reason })
	assert.equal(report.length, 1)
	assert.match(report[0], status === 'cancelled' ? /^This turn was cancelled\./ : /^This turn ended with an error\./)
	assert.ok(report[0].includes(`${repo}:\nR-1 is broken in orders.ts:1.`))
	assert.ok(report[0].includes(`cd '${repo}' && actual check-override --session amp-${id}`))
	assert.doesNotMatch(report[0], /For the agent|Which of these|sent your agent back/)
	assert.deepEqual(await start(`${id}-other`), {})
	const previous = (await start(id)).message.content
	assert.match(previous, /R-1 is broken in orders.ts:1/)
	assert.match(previous, /Checked 40 of 90 rules/)
	assert.doesNotMatch(previous, /For the agent|Which of these|check-override|amp-T-|To check all|impl-check|saved.diff/)
	stub({})
	await end(id)
	assert.deepEqual(await start(id), {})
	await end(id)

	const unknown = await interrupt({ decision: 'deny', checked: true, reason: 'Unrecognized instructions.' })
	assert.equal(unknown.length, 1)
	assert.match(unknown[0], /conflict.*check-override/s)
	assert.doesNotMatch(unknown[0], /Unrecognized instructions/)
	process.env.ACTUAL_HOOKS = 'off'
	assert.deepEqual(await start(id), {})
	await end(id)
	delete process.env.ACTUAL_HOOKS

	assert.deepEqual(await interrupt({ decision: 'deny', checked: true, reason: question }), [])
	assert.deepEqual(await interrupt({ decision: 'deny', checked: true, reason: `Nothing for you to do: this turn follows your ADRs. ${question}` }), [])
	assert.deepEqual(await interrupt({ decision: 'continue', checked: true, notice: 'impl-check found no diff' }), [])
	assert.deepEqual(await interrupt({ decision: 'continue', checked: true, notice: 'Check passed.' }), ['Check passed.'])
	assert.deepEqual(await interrupt(off), [])
	const warning = [`Actual didn't check this turn's changes in ${repo}: Runner unavailable.`]
	assert.deepEqual(await interrupt({ decision: 'continue', checked: false, reason: 'Runner unavailable.' }), warning)
	assert.deepEqual(await interrupt({ decision: 'deny', checked: false, reason: question, notice: 'Runner unavailable.' }), warning)
	assert.deepEqual(await start(id), {})
}

// A new prompt must not move the base while the previous check is reading it.
const checking = Promise.withResolvers<void>()
const release = Promise.withResolvers<void>()
const shellRunner = amp.$
amp.$ = async (strings: TemplateStringsArray, ...values: unknown[]) => {
	if (values.includes('turn_end')) {
		checking.resolve()
		await release.promise
	}
	return shellRunner(strings, ...values)
}
stub({ turn_end: { decision: 'deny', checked: true, reason: 'Late conflict.\n\nFor the agent: revise.' } })
await start('T-wait')
writeFileSync(calls, '')
const pendingEnd = end('T-wait', 'cancelled')
await checking.promise
const nextPrompt = start('T-wait')
await start('T-independent')
assert.deepEqual(hookCalls(), ['hook session_start', 'hook turn_start'])
release.resolve()
await pendingEnd
assert.match((await nextPrompt).message.content, /Late conflict/)
assert.deepEqual(hookCalls().slice(2), ['hook turn_end', 'hook turn_start'])
amp.$ = shellRunner

// A completed denial waiting for its follow-up is not a missing end.
await end('T-wait')
writeFileSync(calls, '')
assert.deepEqual(await start('T-wait'), {})
assert.deepEqual(hookCalls(), ['hook turn_start'])

// A continuation can itself stop without an end event.
await end('T-wait')
const waiting = { id: 'T-wait' }
writeFileSync(calls, '')
await handlers['agent.start']({ thread: waiting, id: 'revision', message: appended.at(-1) }, ctx)
assert.match((await start('T-wait')).message.content, /Late conflict/)
await handlers['agent.end']({ thread: waiting, id: 'revision', status: 'done', messages: [] }, ctx)
assert.deepEqual(hookCalls(), ['hook turn_end', 'hook turn_start'])

// A rejected check must not block every later prompt in this thread.
amp.$ = async (strings: TemplateStringsArray, ...values: unknown[]) => {
	if (values.includes('turn_end')) throw new Error('executor unavailable')
	return shellRunner(strings, ...values)
}
notices.length = 0
await end('T-wait', 'error')
assert.ok(notices.some(message => message.includes("didn't check")))
amp.$ = shellRunner
assert.deepEqual(await start('T-wait'), {})
stub({})
await end('T-wait')
assert.deepEqual(await start('T-wait'), {})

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

// Two independent repositories below a workspace, with no Git root of its own.
// Record the actual HEAD seen by each hook, including after a tool commits.
const peers = ['orders', 'payments'].map((name) => join(work, name))
const git = (dir: string, ...args: string[]) => {
	const r = spawnSync('git', ['-C', dir, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', ...args], { encoding: 'utf8' })
	assert.equal(r.status, 0, r.stderr)
	return r.stdout.trim()
}
for (const dir of peers) {
	mkdirSync(join(dir, '.actual', 'rules'), { recursive: true })
	writeFileSync(join(dir, '.actual', 'rules', 'a.md'), '# A\n\n**R-1** MUST: x.\n')
	git(dir, 'init', '-q')
	git(dir, 'add', '.')
	git(dir, 'commit', '-qm', dir)
}
const log = join(work, 'revisions')
writeFileSync(log, '')
writeFileSync(join(bin, 'actual'), `#!/usr/bin/env bash
[ "$1" = hook ] || exit 0
printf '["%s","%s",%s]\\n' "$2" "$(git rev-parse HEAD)" "$(cat)" >> "${log}"
if [ "$2" = before_tool ] && [ -e "${work}/brief" ]; then
	rm "${work}/brief"
	printf '{"decision":"continue","checked":true,"context":"Use Postgres."}'
	exit 0
fi
if [ "$2" = turn_end ] && [ "$PWD" = "${peers[1]}" ] && [ -e "${work}/deny" ]; then
	rm "${work}/deny"
	printf '{"decision":"deny","checked":true,"reason":"R-1 is broken."}'
	exit 0
fi
printf '{"decision":"continue","checked":true}'
`)
process.env.PATH = withCli
let failingRepo: string | undefined
const loadPeers = async () => (await import('./actual.ts')).default({
	...amp,
	$: async (strings: TemplateStringsArray, ...values: unknown[]) => {
		if (failingRepo && values.includes(failingRepo) && values.includes('turn_end')) throw new Error('executor unavailable')
		return shellRunner(strings, ...values)
	},
	system: { ...amp.system, workspaceRoot: pathToFileURL(work).href },
	helpers: {
		...amp.helpers,
		shellCommandFromToolCall: (call: any) => call.tool === 'shell_command' ? call.input : null,
		toolCallsInMessages: (messages: any[]) => messages,
	},
})
await loadPeers()
type Entry = [string, string, { cwd: string; session_id: string }]
const entries = (): Entry[] => readFileSync(log, 'utf8').trim().split('\n').filter(Boolean).map((line) => JSON.parse(line))
const payments = peers[1]
const files = peers.map((dir) => join(dir, 'orders.ts'))
const heads = () => peers.map((dir) => git(dir, 'rev-parse', 'HEAD'))
const initial = heads()
const patch = { tool: 'apply_patch', input: { files } }
const shell = { tool: 'shell_command', input: { dir: payments, command: 'git commit -am update' } }
const finish = (id: string) => handlers['agent.end']({ thread: { id }, status: 'done', messages: [{ call: patch }, { call: shell }] }, ctx)
await start('T-both')
assert.equal((await edit('T-both', patch.input, patch.tool)).action, 'allow')
for (const dir of peers) {
	writeFileSync(join(dir, 'orders.ts'), 'export const value = 1\n')
	git(dir, 'add', 'orders.ts')
	git(dir, 'commit', '-qm', 'update')
}
await edit('T-both', shell.input, shell.tool)
writeFileSync(join(work, 'deny'), '')
appended.length = 0
notices.length = 0
await finish('T-both')
const records = entries()
assert.deepEqual(records.filter(([kind]) => kind === 'turn_start').map(([, head]) => head), initial)
assert.deepEqual(records.filter(([kind]) => kind === 'turn_end').map(([, head]) => head), heads())
// The CLI stores one starting revision per session, independent of the rules directory.
const sessions = peers.map((dir) => {
	const ids = new Set(records.filter(([, , e]) => e.cwd === dir).map(([, , e]) => e.session_id))
	assert.equal(ids.size, 1)
	return [...ids][0]
})
assert.notEqual(sessions[0], sessions[1])
assert.ok(notices.some((s) => s.includes('--session ' + sessions[1])))

// A follow-up with no tools still checks the committed work against its original base.
writeFileSync(log, '')
assert.equal(appended.length, 1)
await handlers['agent.start']({ thread: { id: 'T-both' }, message: appended[0] }, ctx)
await end('T-both')
assert.deepEqual(entries().map(([kind, , e]) => [kind, e.session_id]), sessions.map((id) => ['turn_end', id]))

// A new prompt needs a fresh base. Concurrent tools in one repository share it.
writeFileSync(log, '')
await start('T-both')
await Promise.all([edit('T-both', shell.input, shell.tool), edit('T-both', { path: files[1] })])
await start('T-other')
await edit('T-other', shell.input, shell.tool)
const marks = entries().filter(([kind]) => kind === 'turn_start')
assert.deepEqual(marks.map(([, head]) => head), Array(2).fill(git(payments, 'rev-parse', 'HEAD')))
assert.equal(marks[0][2].session_id, sessions[1])
assert.notEqual(marks[1][2].session_id, sessions[1])

// Amp omitted agent.end after a commit outside the workspace's Git root.
writeFileSync(files[1], 'export const value = 2\n')
git(payments, 'commit', '-qam', 'interrupted')
writeFileSync(join(work, 'deny'), '')
writeFileSync(log, '')
notices.length = 0
const revisions = appended.length
const recovered = await start('T-both')
assert.ok(recovered.message.content.includes(payments))
assert.equal(notices.length, 1)
assert.equal(appended.length, revisions)
await edit('T-both', shell.input, shell.tool)
assert.deepEqual(entries().map(([kind, head, e]) => [kind, head, e.session_id]),
	['turn_end', 'turn_start'].map(kind => [kind, heads()[1], sessions[1]]))

// One checkout's failed check must not hide the other checkout's conflict.
await start('T-partial')
await edit('T-partial', patch.input, patch.tool)
writeFileSync(join(work, 'deny'), '')
notices.length = 0
failingRepo = peers[0]
assert.ok((await start('T-partial')).message.content.includes(payments))
failingRepo = undefined
assert.ok(notices.some(message => message.includes("didn't check") && message.includes(peers[0])))

// Reloading the adapter during a revision must not invalidate a person's override.
await loadPeers()
writeFileSync(log, '')
await finish('T-both')
assert.deepEqual(entries().map(([, , e]) => e.session_id), sessions)

// A reload loses the list of already-open checkouts. Don't replace a base
// or let a follow-up commit in a new checkout without one.
writeFileSync(join(work, 'brief'), '')
await handlers['agent.start']({ thread: { id: 'T-both' }, message: appended[0] }, ctx)
const lost = await edit('T-both', { path: files[0] })
assert.equal(lost.action, 'reject-and-continue')
assert.match(lost.message, /new prompt/)
assert.match(lost.message, /Use Postgres/)
assert.ok(!entries().some(([kind]) => kind === 'turn_start'))
await start('T-both')
assert.equal((await edit('T-both', { path: files[0] })).action, 'allow')

// A working brief can't recover the base of a missed commit. Refuse the
// whole patch, leave the shell available for repairs and retry after recovery.
stub({})
await start('T-repair')
assert.equal((await edit('T-repair', { path: files[0] })).action, 'allow')
stub({ turn_start: { decision: 'continue', checked: false, reason: 'Cannot read HEAD.' } })
notices.length = 0
for (let i = 0; i < 2; i++) assert.equal((await edit('T-repair', shell.input, shell.tool)).action, 'allow')
assert.equal(notices.length, 1)
assert.ok(notices[0].includes(payments))
assert.match(notices[0], /unchecked.*fix/i)
const refused = await edit('T-repair', patch.input, patch.tool)
assert.equal(refused.action, 'reject-and-continue')
assert.match(refused.message, /Cannot read HEAD/)
assert.match(refused.message, /Tell the user.*retry.*shell/i)
stub({ turn_start: { decision: 'continue', checked: true, context: 'Updated storage decisions.' } })
const retry = { ...patch, thread: { id: 'T-repair' }, toolUseID: 'retry' }
assert.equal((await handlers['tool.call'](retry, ctx)).action, 'allow')
const repaired = await handlers['tool.result']({ ...retry, status: 'done', output: 'ok' })
assert.match(repaired.output, /Updated storage decisions/)

// The first checkout's news survives a refusal in the second checkout.
await start('T-news')
writeFileSync(join(bin, 'actual'), `#!/usr/bin/env bash
if [ "$2" = turn_start ] && [ "$PWD" = "${payments}" ]; then exit 3; fi
printf '{"decision":"continue","checked":true,"context":"Orders changed."}'
`)
const news = { ...patch, thread: { id: 'T-news' }, toolUseID: 'news' }
assert.equal((await handlers['tool.call'](news, ctx)).action, 'reject-and-continue')
stub({})
assert.equal((await handlers['tool.call'](news, ctx)).action, 'allow')
assert.match((await handlers['tool.result']({ ...news, status: 'done', output: 'ok' })).output, /Orders changed/)

console.log('amp/actual.ts: all cases pass')
