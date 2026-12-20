// register.js - Claude Code mod: what only a mod can do for the plugin.
//
// Every hook's logic is the CLI's, through `actual hook <kind> --host
// claude-code` (hooks/actual-hook.sh), and that includes rule briefing: the
// Read, Edit and Write calls and the files a plain shell read names (`cat`,
// `sed -n`, `head`, `grep`, ...), with the session's budget and the line the
// user sees under the call. What is left here draws in Claude Code's own UI
// or answers a gate with a question, which a settings hook can't:
//
//  - the band above the prompt, from `actual session summary --json`;
//  - a transcript row for each check's outcome, from the same summary;
//  - the override dialog a gate's denial raises (override-dialog.js), and the
//    note it hands the agent;
//  - a typed /actual:override, recorded through the mod's own spawn, which the
//    CLI accepts and an agent's shell it refuses.

// The dialog a gate's denial raises, and the recording of a typed override, live
// in their own file; a plugin loads one hooks module, so the hooks that use
// them are registered here.
import {
  offersOverride,
  blockingCall,
  parseListing,
  blockedDetail,
  oneLine,
  denialQuestion,
  readAnswer,
  reasonQuestion,
  whoamiCall,
  parseSignedIn,
  readReason,
  overridePrompt,
  overrideCall,
  parseOverrideRun,
  overrideOutcome,
  isTypedOverride,
  cliPrompt,
  typedOverrideLine,
} from './override-dialog.js';

// `1 rule`, `2 rules`: the brief that names one rule says so.
function counted(n, noun) {
  return `${n} ${noun}${n === 1 ? '' : 's'}`;
}

// A row's three columns: a state in caps, what it amounted to, then the files.
//
// The host draws every one of these as `⏺ actual: <text>` at one dim
// weight -- $.ui.log carries text and nothing else, no colour and no bold -- so
// the only way to make a row findable is its shape. A bar glyph gives a column
// of rows a left edge, and a fixed-width state in caps puts the same word in
// the same place every time, so a scan down the transcript lands on it without
// reading the sentence.
//
// The state is padded to the longest of them, which is why the detail and the
// files line up across rows of different kinds.
const STATE_WIDTH = 11;

function row(state, detail, files) {
  const columns = [state.padEnd(STATE_WIDTH), detail];
  if (files) columns.push(`  ${files}`);
  return `\u258c ${columns.join('  ')}`;
}

// The environment every `actual` this mod runs is given: the plugin's version,
// from its own manifest, which the CLI compares with the oldest plugin it
// supports. hooks/actual-hook.sh exports the same variable.
// A manifest that cannot be read sends none, which the CLI treats as a plugin
// too old to say.
async function cliEnv($) {
  let version;
  try {
    version = JSON.parse(String(await $.fs.read(`${$.plugin.root}/.claude-plugin/plugin.json`)))?.version;
  } catch {
    // Unreadable or not JSON: send nothing.
  }
  return typeof version === 'string' && version ? { ACTUAL_PLUGIN_VERSION: version } : {};
}

// The rules directory to govern against. This has to agree with
// the CLI's hook rules_dir (`actual hook`) exactly, not approximately: brief memory is keyed
// on session_id + agent_id + rules_dir, so any divergence means one read
// briefs twice -- and in a monorepo the mod also governs against the wrong
// rule set. Measured on a fixture whose root and subproject rule sets both
// match one file, before this was forwarded at all: the hook briefed the
// subproject's R-API-001 and the mod, same session, briefed the root's
// R-ROOT-001.
//
// No single mods API call gives that agreement, which four probed layouts
// settled:
//
//   layout                           hook        $.session.root()  repo().root
//   worktree under the project root  worktree    worktree   OK     main repo  X
//   worktree + CLAUDE_PROJECT_DIR    worktree    worktree   OK     main repo  X
//   monorepo subproject as project   subproject  subproject OK     outer repo X
//   launched in a subdirectory       that subdir that subdir OK     git root   X
//
// $.session.root() tracks the session's working directory, so it is right for
// a worktree and right one directory down too: the hook resolves that
// subdirectory as well, because CLAUDE_PROJECT_DIR names it. repo().root is
// the main checkout, so it is wrong in every row.
//
// The last row was recorded the other way round here, on the assumption that
// the hook picks the git root. It does not, and a test that asserted it kept
// the error in place. Measured in a live session: with the subproject as the
// project directory, a Read briefed the subproject's decision and a `cat` of
// the same file briefed two of the root's, 3,296 characters, and the model
// received both.
//
// So the mod asks git the same question the hook asks, and applies the same
// rule: when CLAUDE_PROJECT_DIR and the git toplevel are nested, the deeper
// path is the more specific context and wins; otherwise the active checkout
// does. See repo_root in actual-cli's hook context for why each case is that way.
// One git spawn per session and project root, cached. `/cd` and a worktree
// move change $.session.root() and a shell `cd` does not, so only a real move
// asks again.

const repoRoots = new Map();

// Per process, unlike the maps around it: the first $.session.root() this load
// of the module resolves, which the count's reading at session start makes
// before anything can move the session. CLAUDE_PROJECT_DIR stays there for the
// gates through `/cd`, a worktree move and `/clear`, and this stands in for it.
let launchRoot;

// Every spawn's timeout: the brief hook's own budget in hooks.json.
// $.process.run waits 30 seconds when given none, and the hook time limit does
// not cover it, so a CLI that hangs would hold the band or a dialog that long. A
// spawn that times out does not return: `$.process.run` rejects, as it does
// when the command cannot start, so each caller catches it.
const SPAWN_TIMEOUT_MS = 2000;

function deeperOf(projectDir, gitRoot) {
  if (!projectDir) return gitRoot;
  if (!gitRoot) return projectDir;
  const p = projectDir.replace(/\/+$/, '');
  const g = gitRoot.replace(/\/+$/, '');
  if (g === p) return g;
  if (g.startsWith(`${p}/`)) return g; // worktree: nested under the project
  if (p.startsWith(`${g}/`)) return p; // monorepo: subproject inside the repo
  return g; // unrelated: the active checkout wins
}

async function resolveRepoRoot($, sessionId, cwd) {
  const sessionRoot = await $.session.root();
  if (!launchRoot) launchRoot = sessionRoot;
  const key = `${sessionId}\n${sessionRoot}`;
  if (repoRoots.has(key)) return repoRoots.get(key);
  let gitRoot = null;
  try {
    // Run in the root the answer is cached under, not the caller's cwd: the
    // first call after a move can come from wherever the shell has gone.
    const run = await $.process.run(['git', 'rev-parse', '--show-toplevel'], {
      cwd: sessionRoot || cwd,
      timeoutMs: SPAWN_TIMEOUT_MS,
    });
    if (run.exitCode === 0) gitRoot = (run.stdout ?? '').trim() || null;
  } catch {
    // Not a repository, or no git. Fall through to the project dir.
  }
  // CLAUDE_PROJECT_DIR is set for hook processes, not for a mod, so this read
  // returns nothing in a live session and `deeperOf` fell back to the git root
  // every time -- which is how the mod came to brief a monorepo subproject
  // from the root's rule set while the hook briefed it from the subproject's.
  // The launch root stands in for it. A moved root decides only the cache key
  // and where git runs, which is the part of the gates' answer that follows
  // their cwd.
  const projectDir = (await $.env.get('CLAUDE_PROJECT_DIR')) || launchRoot;
  const root = deeperOf(projectDir || null, gitRoot) ?? cwd;
  repoRoots.set(key, root);
  return root;
}

async function resolveRulesDir($, sessionId, cwd) {
  const override = await $.env.get('ACTUAL_RULES_DIR');
  if (override) return override;
  const root = await resolveRepoRoot($, sessionId, cwd);
  if (!root) return null;
  return `${root.replace(/\/+$/, '')}/.actual/rules`;
}

// The rules directory, but only when it holds a rule file -- rule_files in
// actual-cli's hook context, counting the same way: top-level regular files that are not
// symlinks (the CLI skips symlinks and cannot read a directory or FIFO as a
// rule), whose name ends in .md in any case and is more than `.md` (the CLI's
// is_markdown). A listing's `kind` does not
// follow links (probed on 2.1.336: a directory is 'dir', a FIFO or any symlink
// 'other'), so 'file' is exactly that, and a directory named *.md no longer
// makes a repository governed (#114). Null means
// this repository has nothing to govern against, and every handler below must
// then be a silent no-op: no CLI spawn, no record, no transcript line, no
// pane. Installing the plugin must not be visible in unrelated repositories.
//
// Not cached: a session can commit its first rule file partway through, and
// the hook re-checks on every Read for the same reason. A listing is in-process
// and cheap; the repo root underneath it is already cached per session and
// project root.
async function governedRulesDir($, sessionId, cwd) {
  const rulesDir = await resolveRulesDir($, sessionId, cwd);
  if (!rulesDir) return null;
  let entries;
  try {
    entries = await $.fs.list(rulesDir);
  } catch {
    return null;
  }
  const files = (entries ?? []).filter((entry) => entry.kind === 'file' && entry.name.length > 3 && entry.name.slice(-3).toLowerCase() === '.md');
  return files.length ? rulesDir : null;
}

// The switches `actual hook` honours, read through $.env so
// a test can set them. Each is an ACTUAL_* variable or a userConfig row, the
// variable winning in both directions; only a row saved as false turns one off.
// ACTUAL_CLI_SUBPROCESS is not an opt-out but a recursion guard: actual-cli
// runs its conformance judge as a nested `claude -p`, and a judge must weigh
// the rules it was handed, not rules a hook injected into its prompt mid-run.
function switchOn(env, row) {
  if (env === 'on') return true;
  if (env === 'off') return false;
  return row !== false;
}

// Every hook in this plugin: ACTUAL_HOOKS, or ACTUAL_PLAN_GATE=off, its first
// name, or the `allHooks` row. Takes the three variables already read.
function allOff([planGate, hooks, subprocess], options) {
  return planGate === 'off' || !switchOn(hooks, options.allHooks) || subprocess === '1';
}

// Every mods API call is async, including $.env.get. Reading these without
// awaiting compares a Promise to a string -- never equal, so every opt-out
// silently stops working -- and leaks an unhandled rejection per call. Awaited
// together rather than in sequence: the env reads are independent.
async function hooksOff($, options) {
  return allOff(await Promise.all([
    $.env.get('ACTUAL_PLAN_GATE'),
    $.env.get('ACTUAL_HOOKS'),
    $.env.get('ACTUAL_CLI_SUBPROCESS'),
  ]), options);
}

// ── the count above the prompt ──────────────────────────────────────────────
//
// The line `actual session summary` builds from brief memory, such as "Actual
// AI: 3 of 12 ADRs added to context · 2 areas with no ADR", drawn exactly as
// the CLI gives it in the band above the prompt, so the model never reads it.
//
// Read in the background at session start, after each read or write that
// names a file or briefs a shell read, after each main-loop turn,
// and on /clear, compaction, resume and fork. Nothing waits on the CLI, and a call
// that fails or outlasts SPAWN_TIMEOUT_MS keeps the line already shown.

// Per session: the line its band shows, and the refresh that set it. An
// `undefined` line shows nothing (no rule files, or the CLI's line is null).
const sessionCounts = new Map();
let countRefreshes = 0;

// One row: cut at the band's width, never wrapped onto a second.
function fitTo(text, columns) {
  if (!Number.isFinite(columns) || text.length <= columns) return text;
  return columns > 1 ? `${text.slice(0, columns - 1)}\u2026` : '';
}

// A CLI too old to have the subcommand exits non-zero, and one too old to
// build the line answers without it.
async function sessionSummary($, sessionId, rulesDir, repoRoot) {
  const run = await $.process.run(
    ['actual', 'session', 'summary', '--session', sessionId, '--rules-dir', rulesDir, '--json'],
    { cwd: repoRoot, timeoutMs: SPAWN_TIMEOUT_MS, env: await cliEnv($) }
  );
  if (run.exitCode !== 0) return null;
  const { line, turn, last_check: lastCheck } = JSON.parse(run.stdout);
  return line === null || typeof line === 'string' ? { line, turn, lastCheck } : null;
}

// ── a check's outcome in the transcript ─────────────────────────────────────
//
// A block raises the dialog, which says what broke; a pass, a fix and the
// round limit letting a turn through say nothing on their own. So after each
// gate answers, the mod reads the session's latest check from the summary and
// writes its row once: only a check from this turn (the summary's turn), and
// only one it hasn't shown (by `seq`). A CLI from before `last_check` shows
// nothing. Never awaited by the gate.
const shownChecks = new Map();

export function checkRow(lastCheck) {
  const n = lastCheck?.rules_total ?? 0;
  const k = lastCheck?.rules_checked ?? 0;
  const rules = k < n ? `${k} of ${counted(n, 'rule')} checked` : `${counted(k, 'rule')} checked`;
  const what = lastCheck?.gate === 'plan' ? 'the plan follows' : "this turn's changes follow";
  const adrs = (lastCheck?.adrs ?? []).map((t) => `"${oneLine(t)}"`).join(', ');
  switch (lastCheck?.outcome) {
    case 'passed':
      return row('PASSED', `${what} your ADRs \u00b7 ${rules}`);
    case 'fixed':
      return row('FIXED', `${what} your ADRs now \u00b7 ${rules}`);
    case 'let_through':
      return row('LET THROUGH', `${adrs || 'a decision'} still broken; won't block again this session`);
    default:
      return null;
  }
}

async function reportCheck($) {
  try {
    const [cwd, sessionId] = await Promise.all([$.session.cwd(), $.session.id()]);
    if (!sessionId) return;
    const rulesDir = await governedRulesDir($, sessionId, cwd);
    if (!rulesDir) return;
    const repoRoot = await resolveRepoRoot($, sessionId, cwd);
    const summary = await sessionSummary($, sessionId, rulesDir, repoRoot);
    const last = summary?.lastCheck;
    if (!last || last.turn !== summary.turn || (shownChecks.get(sessionId) ?? 0) >= last.seq) return;
    shownChecks.set(sessionId, last.seq);
    const line = checkRow(last);
    if (line) $.ui.log(line);
  } catch {
    // No CLI, a timeout, output that did not parse: no row.
  }
}

// The reason an exception was recorded with, as the row names it.
const REASON_WORDS = {
  misread: 'the check misread the change',
  'not-here': "the ADR doesn't apply here",
  'adr-wrong': 'the ADR is wrong',
  'adr-outdated': 'the ADR is out of date',
  accepted: 'kept as is',
};

function exceptionRow(rules, keys, why) {
  const titles = [...new Set(rules.map((r) => (r?.title ? `"${oneLine(r.title)}"` : oneLine(r?.rule_id))).filter(Boolean))];
  const named = titles.length ? titles.join(', ') : keys.map((k) => k.split('::').pop()).join(', ');
  const code = String(why ?? '').trim().split(/\s+/)[0];
  const reason = REASON_WORDS[code] ?? (why ? oneLine(why).slice(0, 80) : 'no reason given');
  return row('EXCEPTION', `${named} won't block again this session \u00b7 reason: ${reason}`);
}

// Never rejects. The rules directory is the one the briefs are filed under,
// so the line counts the decisions the CLI recorded for this session: what it
// was briefed. A refresh that lands after a newer
// one leaves the newer line, and the band is asked to redraw only when its
// line changes, because a render answer is cached until
// $.ui.invalidate.
async function refreshCount($, options, onSpawn) {
  const ticket = ++countRefreshes;
  try {
    if ((await $.env.get('ACTUAL_CLI_SUBPROCESS')) === '1') return;
    const [cwd, sessionId] = await Promise.all([$.session.cwd(), $.session.id()]);
    if (!sessionId) return;
    // Every hook switched off hides the band too: no CLI call, and a line
    // already shown is cleared, as for a repository with nothing to govern.
    const rulesDir = (await hooksOff($, options)) ? null : await governedRulesDir($, sessionId, cwd);
    let text;
    if (rulesDir) {
      const repoRoot = await resolveRepoRoot($, sessionId, cwd);
      onSpawn?.();
      const summary = await sessionSummary($, sessionId, rulesDir, repoRoot);
      if (!summary) return;
      text = summary.line || undefined;
    }
    const last = sessionCounts.get(sessionId);
    if (last && ticket < last.ticket) return;
    sessionCounts.set(sessionId, { ticket, text });
    if (text !== last?.text) $.ui.invalidate('ui.render');
  } catch {
    // A spawn that rejected (no CLI, past the timeout) or output that did not
    // parse: the band keeps what it showed.
  }
}

// Per session: the refresh tool calls asked for. A call that asks before the
// CLI call starts is counted by it; one that asks after queues a single rerun,
// so a burst costs one spawn, or two when it straddles one.
const areaRefreshes = new Map();

function refreshAreas($, sessionId, options) {
  const queued = areaRefreshes.get(sessionId);
  if (queued) {
    if (queued.spawned) queued.again = true;
    return;
  }
  const state = { spawned: false, again: false };
  areaRefreshes.set(sessionId, state);
  void (async () => {
    try {
      do {
        state.spawned = state.again = false;
        await refreshCount($, options, () => (state.spawned = true));
      } while (state.again);
    } finally {
      areaRefreshes.delete(sessionId);
    }
  })();
}

// The note of an override the user chose in the plan gate's dialog, by session,
// until the ExitPlanMode call it let through returns and can carry it.
const overrideNotes = new Map();

// What the override dialog needs to record against the gates' own context: the
// session, and the rules directory and repository root they checked against.
// Null where governance is off or nothing is governed, as for the gates.
async function overrideContext($, options) {
  if (await hooksOff($, options)) return null;
  const [cwd, sessionId] = await Promise.all([$.session.cwd(), $.session.id()]);
  if (!sessionId) return null;
  const rulesDir = await governedRulesDir($, sessionId, cwd);
  if (!rulesDir) return null;
  const repoRoot = await resolveRepoRoot($, sessionId, cwd);
  return { sessionId, cwd, repoRoot, rulesDir, env: await cliEnv($) };
}

// One `check-override --claude-hook` through the mod's own spawn, which the CLI
// accepts and an agent's shell it refuses. Null when it recorded nothing.
async function runOverride($, ctx, prompt, via, gate) {
  try {
    const { argv, init } = overrideCall(ctx, prompt, via, gate);
    return parseOverrideRun(await $.process.run(argv, init));
  } catch {
    return null;
  }
}

// Whether a denial raises the override dialog. On by default; the
// `overrideDialog` userConfig row or ACTUAL_OVERRIDE_DIALOG turns it off, env
// winning as for every other setting. Off, the agent reads the denial as the
// gates relay it and revises on its own; a typed /actual:override still works.
// Unattended mode turns it off whatever those say, since nobody is there to
// answer it.
async function overrideDialogOn($, options) {
  if (await unattendedOn($, options)) return false;
  const env = await $.env.get('ACTUAL_OVERRIDE_DIALOG');
  if (env === 'off') return false;
  if (env === 'on') return true;
  return options.overrideDialog !== false;
}

// Unattended mode, as `actual hook permission_request` reads it: ACTUAL_UNATTENDED=on or =off,
// or the `unattended` userConfig row when the variable is unset. Off by default.
async function unattendedOn($, options) {
  const env = await $.env.get('ACTUAL_UNATTENDED');
  if (env === 'on') return true;
  if (env === 'off') return false;
  return options.unattended === true;
}

// Asks the user about a gate's denial and records what they chose; see
// override-dialog.js. Resolves to `{ pass, note }` or `{ text }`, and to the
// denial untouched on any failure, either question dismissed, or the dialog
// turned off.
async function askAboutDenial($, gate, reason, options) {
  if (!(await overrideDialogOn($, options))) return { text: reason };
  if (!offersOverride(reason)) return { text: reason };
  const ctx = await overrideContext($, options);
  if (!ctx) return { text: reason };
  // The rules to list come from the CLI's session state, not the deny text.
  let listing = null;
  try {
    const { argv, init } = blockingCall(ctx, gate);
    listing = parseListing(await $.process.run(argv, init));
  } catch {
    listing = null;
  }
  const q = denialQuestion(gate, reason, listing?.keys ?? null, listing?.question ?? null);
  if (!q) return { text: reason };
  const detail = blockedDetail(listing.rules);
  if (detail) $.ui.log(row('BLOCKED', detail));
  let answer;
  try {
    answer = await $.ui.ask(q.question, { header: q.header, options: q.options });
  } catch {
    return { text: reason };
  }
  const read = readAnswer(q, answer);
  if (!read.targets) return { text: read.text };
  // Whether the typed reason leaves this machine decides how the question words it.
  let signedIn = null;
  try {
    const { argv, init } = whoamiCall(ctx);
    signedIn = parseSignedIn(await $.process.run(argv, init));
  } catch {
    signedIn = null;
  }
  const rq = reasonQuestion(signedIn);
  let why;
  try {
    why = readReason(await $.ui.ask(rq.question, { header: rq.header, options: rq.options }));
  } catch {
    return { text: reason };
  }
  const answers = [];
  for (const target of read.targets) {
    answers.push(await runOverride($, ctx, overridePrompt(target, why), 'dialog', gate));
  }
  const outcome = overrideOutcome(q, read.targets, answers);
  return outcome.pass ? { ...outcome, row: exceptionRow(listing.rules, q.keys, why) } : outcome;
}

export function register(on, options = {}) {
  // The plan gate is `actual hook before_tool` on PreToolUse:ExitPlanMode, and its answer is
  // what next resolves to: a deny raises the override dialog
  // (override-dialog.js). Every failure there leaves the answer as it was.
  on('classic.PreToolUse', { tool: 'ExitPlanMode' }, async ($, e, next) => {
    const r = await next(e);
    void reportCheck($);
    if (typeof r?.deny !== 'string') return r;
    try {
      const settled = await askAboutDenial($, 'plan', r.deny, options);
      if (settled.pass) {
        // Every blocking rule overridden: the call goes on to the plan's
        // approval. The agent is told by the tool.call hook below, since a
        // PreToolUse answer's additionalContext did not reach the model once
        // the call went on to the approval (probed on 2.1.287); the user by a
        // transcript line.
        if (settled.note) {
          overrideNotes.set(await $.session.id(), settled.note);
        }
        if (settled.row) $.ui.log(settled.row);
        const { deny: _deny, ...rest } = r;
        return rest;
      }
      return settled.text === r.deny ? r : { ...r, deny: settled.text };
    } catch {
      return r;
    }
  });

  // Hands the agent the note of a dialog override with the plan's approval:
  // a tool result's context is what the model reads after it.
  on('tool.call', { tool: 'ExitPlanMode' }, async ($, e, next) => {
    const r = await next(e);
    try {
      const sessionId = await $.session.id();
      const note = overrideNotes.get(sessionId);
      if (!note) return r;
      overrideNotes.delete(sessionId);
      if (r?.deny !== undefined || r?.isError || r?.result === undefined) return r;
      return { ...r, context: [...(r.context ?? []), note] };
    } catch {
      return r;
    }
  });

  // The implementation gate is `actual hook turn_end` on Stop; a block is its denial.
  on('classic.Stop', async ($, e, next) => {
    const r = await next(e);
    void reportCheck($);
    if (typeof r?.block !== 'string') return r;
    try {
      const settled = await askAboutDenial($, 'impl', r.block, options);
      if (settled.pass) {
        // The turn ends with no tool result to carry a note, so only the user
        // is told, by the same transcript line the plan path writes.
        if (settled.row) $.ui.log(settled.row);
        const { block: _block, ...rest } = r;
        return rest;
      }
      return settled.text === r.block ? r : { ...r, block: settled.text };
    } catch {
      return r;
    }
  });

  // A typed /actual:override is recorded here, not by a settings hook: the
  // CLI refuses to record one from anything carrying CLAUDECODE, which a
  // settings hook does, as an agent's shell does. The CLI reads it as the bare
  // /override. What the CLI says goes to the agent with the prompt, where
  // commands/override.md tells it what to do.
  on('prompt.submit', async ($, e, next) => {
    if (!isTypedOverride(e)) return next(e);
    try {
      const ctx = await overrideContext($, options);
      if (!ctx) return next(e);
      const line = typedOverrideLine(await runOverride($, ctx, cliPrompt(e.text), 'prompt'));
      return next({ ...e, context: [...(e.context ?? []), line] });
    } catch {
      return next(e);
    }
  });

  on('session.start', async ($, e, next) => {
    // The count's first reading belongs here: at startup classic.SessionStart
    // fires before the session binds.
    void refreshCount($, options);
    return next(e);
  });

  // A subagent's turn ends inside its parent's, whose own end refreshes.
  on('turn.complete', ($, e, next) => {
    if (e.agentId === undefined) void refreshCount($, options);
    return next(e);
  });

  // Every later start in this process: /clear, compaction, resume and fork.
  // session.start fires once per process and sees none of them.
  on('classic.SessionStart', async ($, e, next) => {
    if (e.source !== 'startup') void refreshCount($, options);
    return next(e);
  });

  // The brief hook records what it briefed and the folders it read, which can
  // move the band, and a plan is a single turn, so turn.complete is too late.
  // A Read, Edit or Write names a file; a shell call counts only once the hook
  // briefed it, since most run no read.
  on('classic.PostToolUse', async ($, e, next) => {
    const r = await next(e);
    try {
      const named = ['Read', 'Edit', 'Write'].includes(e?.tool_name);
      if (named || (e?.tool_name === 'Bash' && r?.additionalContext?.length)) {
        refreshAreas($, await $.session.id(), options);
      }
    } catch {
      // No session: nothing to refresh.
    }
    return r;
  });

  // Claude Code's surveys and every other plugin share this band: the rows
  // beneath are kept, and a survey has the band to itself.
  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const theirs = await next(e);
    if (e.props.hasSurvey) return theirs;
    const text = sessionCounts.get(await $.session.id())?.text;
    const row = text ? fitTo(text, e.props.bodyColumns) : '';
    if (!row) return theirs;
    const { Box, Text } = $.ui.resolve(e);
    return Box({ flexDirection: 'column', children: [Text({ children: [row] }), theirs] });
  });
}
