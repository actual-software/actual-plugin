// Tests for what hooks/register.js does with a check's denial and a typed
// override. The CLI owns the dialog's words and what the answers come to
// (`actual check-override --dialog`); the mod asks each question it gets back,
// hands the answers to the next call, and applies the last reply.
//
// The test's own hooks stand for what sits beneath the mod: the plan check's
// answer to PreToolUse:ExitPlanMode, the implementation check's to Stop, the
// dialog's answers (the AskUserQuestion call $.ui.ask makes), and the CLI.
import { expect, mock, test } from 'claude-code/testing'
import type { On } from 'claude-code'

const ROOT = '/repo'
const CWD = '/repo/src'
const SESSION = 'session-1'
const DENY = 'DECISION R-AUTH-001 (MUST): reason — rule: "statement" — plan: "span"'

type Reply = Record<string, unknown> | null
type Step = { argv: readonly string[]; stdin: any; env: any; cwd: any }

const ask = (question: string, options: string[]) => ({ ask: { question, header: 'ADR conflict', options }, row: `asked ${question}` })

function world(
  on: On,
  options: {
    planDeny?: string
    stopBlock?: string
    // The dialog's answers, in order; a `null` dismisses it.
    answers?: (string | null)[]
    // What `check-override --dialog` replies, given the answers so far; null
    // fails the call.
    dialog?: (answers: string[]) => Reply
    // What a typed override's `check-override` call prints; null fails it.
    typed?: Reply
    summaries?: Record<string, unknown>[]
  } = {},
) {
  mock.env(on, {})
  const asked: any[] = []
  const steps: Step[] = []
  const typed: Step[] = []
  const logs: string[] = []
  const answers = [...(options.answers ?? [])]
  on('ui.log', (_$: any, e: any) => {
    logs.push(typeof e === 'string' ? e : (e?.text ?? JSON.stringify(e)))
    return { value: undefined }
  })
  on('session.id', () => ({ value: SESSION }))
  on('session.root', () => ({ value: ROOT }))
  on('session.cwd', () => ({ value: CWD }))
  on('fs.read', ($, e) => {
    if (String(e.path).endsWith('/.claude-plugin/plugin.json')) return { value: '{"name":"actual","version":"9.8.7"}' }
    throw new Error(`ENOENT: ${e.path}`)
  })
  const ran = (reply: Reply) => ({
    value: { exitCode: reply ? 0 : 2, stdout: reply ? JSON.stringify(reply) : '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false },
  })
  on('process.run', ($, e) => {
    const step = { argv: e.argv, stdin: JSON.parse(e.init?.stdin ?? '{}'), env: e.init?.env, cwd: e.init?.cwd }
    if (e.argv[1] === 'session') return ran(options.summaries?.shift() ?? null)
    if (e.argv.includes('--dialog')) {
      steps.push(step)
      return ran(options.dialog?.(step.stdin.answers) ?? null)
    }
    if (e.argv[1] === 'check-override') {
      typed.push(step)
      return ran(options.typed ?? null)
    }
    return ran(null)
  })
  on('classic.PreToolUse', ($, e: any) => (e.tool === 'ExitPlanMode' && options.planDeny ? { deny: options.planDeny } : {}))
  on('classic.Stop', () => (options.stopBlock ? { block: options.stopBlock } : {}))
  on('tool.call', ($, e: any) => {
    if (e.tool === 'AskUserQuestion') {
      const q = e.questions[0]
      asked.push(q)
      const answer = answers.shift()
      if (answer === null || answer === undefined) return { deny: 'The user dismissed the dialog.' }
      return { ref: 1, result: { questions: e.questions, answers: { [q.question]: answer } }, text: answer }
    }
    return { ref: 1, result: { plan: 'p' }, text: 'approved' }
  })
  on('prompt.submit', ($, e) => e)
  return { asked, steps, typed, logs }
}

const exitPlan = ($: any) => $.tool.call({ tool: 'ExitPlanMode', plan: 'p', tool_use_id: 'x1' })
const settle = () => new Promise(resolve => setTimeout(resolve, 20))

// Keep, then a reason, then the CLI records the override and lets the plan go.
const keepThenWhy = (answers: string[]): Reply =>
  answers.length === 0 ? ask('Keep or fix?', ['Fix it', 'Keep my plan'])
  : answers.length === 1 ? ask('Why?', ['Misread', 'Accepted'])
  : { pass: true, note: 'The user overrode doc::R-AUTH-001.', row: 'OVERRIDDEN R-AUTH-001' }

test('a plan denial: each question the CLI asks, answered, and the plan goes on with the note', async ($, on) => {
  const w = world(on, { planDeny: DENY, answers: ['Keep my plan', 'Misread'], dialog: keepThenWhy })
  const r: any = await exitPlan($)
  expect(w.asked.map(q => [q.question, q.options.map((o: any) => o.label ?? o)])).toEqual([
    ['Keep or fix?', ['Fix it', 'Keep my plan']],
    ['Why?', ['Misread', 'Accepted']],
  ])
  // Every step carries the denial and the answers so far, for the denying gate.
  expect(w.steps.map(s => s.stdin)).toEqual([
    { hook_event_name: 'UserPromptSubmit', session_id: SESSION, deny: DENY, answers: [] },
    { hook_event_name: 'UserPromptSubmit', session_id: SESSION, deny: DENY, answers: ['Keep my plan'] },
    { hook_event_name: 'UserPromptSubmit', session_id: SESSION, deny: DENY, answers: ['Keep my plan', 'Misread'] },
  ])
  expect(w.steps[0].argv).toEqual([
    'actual', 'check-override', '--claude-hook', '--host', 'claude-code', '--override-command', '/actual:override', '--gate', 'plan', '--dialog',
  ])
  expect([w.steps[0].cwd, w.steps[0].env.CLAUDE_PROJECT_DIR]).toEqual([CWD, ROOT])
  expect(w.logs).toEqual(['asked Keep or fix?', 'asked Why?', 'OVERRIDDEN R-AUTH-001'])
  // The approval the call went on to carries the note to the agent.
  expect(r.deny).toBeUndefined()
  expect(r.context).toEqual(['The user overrode doc::R-AUTH-001.'])
})

test('a plan denial answered "Fix it": the agent reads the denial the CLI rewrote', async ($, on) => {
  const w = world(on, {
    planDeny: DENY,
    answers: ['Fix it'],
    dialog: a => (a.length ? { deny: `${DENY}\nThe user chose to revise.` } : ask('Keep or fix?', ['Fix it', 'Keep my plan'])),
  })
  const r: any = await exitPlan($)
  expect(w.asked.length).toBe(1)
  expect(String(r.deny ?? r.text)).toContain('The user chose to revise.')
})

for (const [label, answers, dialog] of [
  ['a dismissed question', [null], keepThenWhy],
  ['a CLI that cannot answer', [], () => null],
  ['a CLI with nothing to ask', [], () => ({})],
] as const) {
  test(`${label} leaves the plan denial as the check gave it`, async ($, on) => {
    world(on, { planDeny: DENY, answers: [...answers], dialog })
    const r: any = await exitPlan($)
    expect(String(r.deny ?? r.text)).toBe(DENY)
  })
}

test('a Stop block: an override lets the turn end, sent with --gate impl', async ($, on) => {
  const w = world(on, { stopBlock: DENY, answers: ['Keep my plan', 'Misread'], dialog: keepThenWhy })
  const r: any = await $.classic.Stop({ stop_hook_active: false } as any)
  expect(w.steps[0].argv).toContain('impl')
  expect(r?.block).toBeUndefined()
})

test('a Stop block answered "Fix it": the turn goes on with the denial the CLI rewrote', async ($, on) => {
  world(on, { stopBlock: DENY, answers: ['Fix it'], dialog: a => (a.length ? { deny: 'revise' } : ask('Keep or fix?', ['Fix it'])) })
  const r: any = await $.classic.Stop({ stop_hook_active: false } as any)
  expect(r.block).toBe('revise')
})

test("a check's row is written once, by its number, as the CLI words it", async ($, on) => {
  const row = (seq: number, text?: string) => ({ line: null, last_check: { seq }, last_check_row: text })
  const w = world(on, { summaries: [row(4, 'PASSED one'), row(4, 'PASSED one'), row(5), row(6, 'FIXED two')] })
  for (let i = 0; i < 4; i++) {
    await $.classic.Stop({ stop_hook_active: false } as any)
    await settle()
  }
  expect(w.logs).toEqual(['PASSED one', 'FIXED two'])
})

// ── a typed override ─────────────────────────────────────────────────────────

const typedPrompt = (text: string, kind = 'composer') => ({ text, wait: false, origin: { kind } }) as any

test("a typed override is recorded by the mod's spawn and the CLI's words reach the agent", async ($, on) => {
  const reply = { hookSpecificOutput: { hookEventName: 'UserPromptSubmit', additionalContext: 'Recorded via /actual:override.' } }
  const w = world(on, { typed: reply })
  const r: any = await $.prompt.submit(typedPrompt('/actual:override R-AUTH-001 reviewed'))
  expect(w.typed.map(t => [t.argv, t.stdin])).toEqual([
    [
      ['actual', 'check-override', '--claude-hook', '--host', 'claude-code', '--override-command', '/actual:override'],
      { hook_event_name: 'UserPromptSubmit', session_id: SESSION, prompt: '/actual:override R-AUTH-001 reviewed' },
    ],
  ])
  expect(r.context).toEqual(['Recorded via /actual:override.'])
})

test('a typed override the CLI cannot record: the agent is told nothing was', async ($, on) => {
  world(on, { typed: null })
  const r: any = await $.prompt.submit(typedPrompt('/override all'))
  expect(r.context[0]).toContain('could not record it from the session')
})

test("an override a plugin submitted, an ordinary prompt, or another plugin's :override records nothing", async ($, on) => {
  const w = world(on)
  await $.prompt.submit(typedPrompt('/actual:override all', 'plugin'))
  await $.prompt.submit(typedPrompt('how does an override work?'))
  await $.prompt.submit(typedPrompt('/other-plugin:override something'))
  expect(w.typed).toEqual([])
})
