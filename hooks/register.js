// register.js - Claude Code mod: what only a mod can do for the plugin.
//
// Every hook's logic is the CLI's, through `actual hook <kind> --host
// claude-code` (hooks/actual-hook.sh): the checks, rule briefing, and every
// switch. What is left here draws in Claude Code's own UI or asks the person,
// which a settings hook can't, and each piece gets its words from the CLI:
//
//  - the band above the prompt: `actual session summary --host claude-code
//    --json` gives its line;
//  - a row for each check's outcome: the same summary gives it, once per check;
//  - the dialog a check's denial raises: `actual check-override --dialog` gives
//    each question and what the answers come to, one step per call;
//  - a typed /actual:override: recorded through the mod's own spawn, since the
//    CLI refuses records from anything carrying CLAUDECODE, which an agent's
//    shell command and every settings hook inherit and a mod's spawn does not.
//
// Every spawn runs in the session's working folder with CLAUDE_PROJECT_DIR set
// to where the session started and the /plugin rows as CLAUDE_PLUGIN_OPTION_*,
// which is what a settings hook gets, so the CLI finds the same repository and
// rules folder and reads the same switches as the hooks do. Every failure
// leaves things as they were: no row, the band as it was, the denial as the
// check gave it.

// The command as the user types it. Claude Code registers a plugin's commands
// only under `/<plugin>:<command>`, and the CLI names the bare /override.
const OVERRIDE_COMMAND = '/actual:override';

// A prompt that is this plugin's override command, namespaced or bare. Another
// plugin's `/<name>:override` is that plugin's.
const OVERRIDE_PROMPT = /^\s*\/(?:actual:)?override(?=\s|$)/;

// What the agent reads when a typed override got no answer from the CLI.
const NOT_RECORDED =
  'The user typed an override, but the installed actual CLI could not record it from the session (it may be too old). Nothing was overridden. Tell them to update the CLI, or to run `actual check-override` from an ordinary terminal. Do not run it yourself.';

// Every spawn's timeout. $.process.run waits 30 seconds when given none, and
// the hook time limit does not cover it. A spawn that times out or can't start
// rejects, so each caller catches it.
const SPAWN_TIMEOUT_MS = 2000;
const DIALOG_TIMEOUT_MS = 10000;

// The first $.session.root() this load of the module sees, which the band's
// reading at session start makes before anything can move the session. It
// stands in for CLAUDE_PROJECT_DIR, which Claude Code sets for hooks and keeps
// at the launch folder through `/cd`, a worktree move and `/clear`, but not for
// a mod.
let launchRoot;

// The environment a spawn adds: the plugin's version, which the CLI compares
// with the oldest plugin it supports, the launch folder, and the /plugin rows.
async function cliEnv($, options) {
  const env = {};
  try {
    const version = JSON.parse(String(await $.fs.read(`${$.plugin.root}/.claude-plugin/plugin.json`)))?.version;
    if (typeof version === 'string' && version) env.ACTUAL_PLUGIN_VERSION = version;
  } catch {
    // Unreadable or not JSON: the CLI treats no version as a plugin too old to say.
  }
  if (!launchRoot) launchRoot = await $.session.root();
  if (launchRoot) env.CLAUDE_PROJECT_DIR = launchRoot;
  for (const [key, value] of Object.entries(options)) {
    if (['boolean', 'number', 'string'].includes(typeof value) && value !== '') {
      env[`CLAUDE_PLUGIN_OPTION_${key.toUpperCase()}`] = String(value);
    }
  }
  return env;
}

// The CLI as hooks/actual-hook.sh finds it: `actual` when a PATH folder holds
// it, else the first folder installers put it in that does. Claude Code's
// PATH, which a spawn gets, can lack ~/.local/bin, where the plugin installs it.
async function cliCommand($) {
  const has = async dir => Boolean(dir) && (await $.fs.exists(`${dir}/actual`).catch(() => false));
  for (const dir of String((await $.env.get('PATH')) ?? '').split(':')) {
    if (await has(dir)) return 'actual';
  }
  const home = await $.env.get('HOME');
  for (const dir of [home ? `${home}/.local/bin` : '', '/opt/homebrew/bin', '/usr/local/bin']) {
    if (await has(dir)) return `${dir}/actual`;
  }
  return 'actual';
}

// One CLI call: its parsed JSON, or null for no answer, a failure or junk.
async function cli($, options, argv, { stdin, timeoutMs = SPAWN_TIMEOUT_MS } = {}) {
  try {
    const cwd = (await $.session.cwd()) || (await $.session.root());
    const run = await $.process.run([await cliCommand($), ...argv], {
      cwd,
      stdin,
      timeoutMs,
      env: await cliEnv($, options),
    });
    if (run.exitCode !== 0 || !String(run.stdout ?? '').trim()) return null;
    return JSON.parse(run.stdout);
  } catch {
    return null;
  }
}

// ── the band above the prompt, and each check's row ─────────────────────────

// Per session: the line its band shows, the refresh that set it, and the last
// check it wrote a row for.
const sessionCounts = new Map();
const shownChecks = new Map();
let countRefreshes = 0;

// One row: cut at the band's width, never wrapped onto a second.
function fitTo(text, columns) {
  if (!Number.isFinite(columns) || text.length <= columns) return text;
  return columns > 1 ? `${text.slice(0, columns - 1)}\u2026` : '';
}

// Reads the summary in the background and never rejects. The band is asked to
// redraw only when its line changes, since a render answer is cached until
// $.ui.invalidate, and a reading that lands after a newer one is dropped. A
// check's row is written once, by its number.
async function refreshCount($, options, onSpawn) {
  const ticket = ++countRefreshes;
  try {
    const sessionId = await $.session.id();
    if (!sessionId) return;
    onSpawn?.();
    const summary = await cli($, options, ['session', 'summary', '--session', sessionId, '--host', 'claude-code', '--json']);
    if (!summary || !(summary.line === null || typeof summary.line === 'string')) return;
    const seq = summary.last_check?.seq ?? 0;
    if (typeof summary.last_check_row === 'string' && seq > (shownChecks.get(sessionId) ?? 0)) {
      shownChecks.set(sessionId, seq);
      $.ui.log(summary.last_check_row);
    }
    const text = summary.line || undefined;
    const last = sessionCounts.get(sessionId);
    if (last && ticket < last.ticket) return;
    sessionCounts.set(sessionId, { ticket, text });
    if (text !== last?.text) $.ui.invalidate('ui.render');
  } catch {
    // No session: nothing to show.
  }
}

// Per session: the refresh tool calls asked for. A call that asks before the
// CLI call starts is counted by it; one that asks after queues a single rerun,
// so a burst costs one spawn, or two when it straddles one.
const queuedRefreshes = new Map();

function refreshSoon($, sessionId, options) {
  const queued = queuedRefreshes.get(sessionId);
  if (queued) {
    if (queued.spawned) queued.again = true;
    return;
  }
  const state = { spawned: false, again: false };
  queuedRefreshes.set(sessionId, state);
  void (async () => {
    try {
      do {
        state.spawned = state.again = false;
        await refreshCount($, options, () => (state.spawned = true));
      } while (state.again);
    } finally {
      queuedRefreshes.delete(sessionId);
    }
  })();
}

// ── the override dialog ─────────────────────────────────────────────────────

// The note of an override the user chose in the plan gate's dialog, by
// session, until the ExitPlanMode call it let through returns and can carry it.
const overrideNotes = new Map();

// Asks about a gate's denial, one CLI step per question, and resolves to the
// CLI's last answer: `{ deny }` for the denial the agent should read instead,
// `{ pass, note }` once every blocking rule is overridden, or null to leave the
// denial as it is (nothing to ask, a question dismissed, or a CLI that can't).
// Asking stays in the mod, not the agent's AskUserQuestion: the answer comes
// back here, where the agent can't forge it.
async function askAboutDenial($, gate, deny, options) {
  const sessionId = await $.session.id();
  const answers = [];
  for (let step = 0; step < 3; step++) {
    const reply = await cli(
      $,
      options,
      ['check-override', '--claude-hook', '--host', 'claude-code', '--override-command', OVERRIDE_COMMAND, '--gate', gate, '--dialog'],
      {
        stdin: JSON.stringify({ hook_event_name: 'UserPromptSubmit', session_id: sessionId, deny, answers }),
        timeoutMs: DIALOG_TIMEOUT_MS,
      },
    );
    if (typeof reply?.row === 'string') $.ui.log(reply.row);
    const ask = reply?.ask;
    if (!ask) return reply?.pass === true || typeof reply?.deny === 'string' ? reply : null;
    try {
      answers.push(await $.ui.ask(ask.question, { header: ask.header, options: ask.options }));
    } catch {
      return null;
    }
  }
  return null;
}

/** Whether a submitted prompt is the user's own override command: one Claude
 * Code stamps as typed (the prompt box, or Remote Control), never one a plugin
 * or a task submitted. */
export function isTypedOverride(e) {
  const kind = e?.origin?.kind;
  return (kind === 'composer' || kind === 'bridge') && OVERRIDE_PROMPT.test(e?.text ?? '');
}

export function register(on, options = {}) {
  // The plan gate is `actual hook before_tool` on PreToolUse:ExitPlanMode, and
  // its answer is what next resolves to: a deny raises the dialog.
  on('classic.PreToolUse', { tool: 'ExitPlanMode' }, async ($, e, next) => {
    const r = await next(e);
    void refreshCount($, options);
    if (typeof r?.deny !== 'string') return r;
    try {
      const settled = await askAboutDenial($, 'plan', r.deny, options);
      if (settled?.pass) {
        // The call goes on to the plan's approval. The agent is told by the
        // tool.call hook below, since a PreToolUse answer's additionalContext
        // did not reach the model once the call went on (probed on 2.1.287).
        if (settled.note) overrideNotes.set(await $.session.id(), settled.note);
        const { deny: _deny, ...rest } = r;
        return rest;
      }
      return settled?.deny ? { ...r, deny: settled.deny } : r;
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

  // The implementation gate is `actual hook turn_end` on Stop; a block is its
  // denial. A turn that ends has no tool result to carry a note, so only the
  // user is told, by the CLI's row.
  on('classic.Stop', async ($, e, next) => {
    const r = await next(e);
    void refreshCount($, options);
    if (typeof r?.block !== 'string') return r;
    try {
      const settled = await askAboutDenial($, 'impl', r.block, options);
      if (settled?.pass) {
        const { block: _block, ...rest } = r;
        return rest;
      }
      return settled?.deny ? { ...r, block: settled.deny } : r;
    } catch {
      return r;
    }
  });

  // A typed /actual:override, recorded through the mod's own spawn. What the
  // CLI says goes to the agent with the prompt, where commands/override.md
  // tells it what to do.
  on('prompt.submit', async ($, e, next) => {
    if (!isTypedOverride(e)) return next(e);
    try {
      const sessionId = await $.session.id();
      const reply = await cli(
        $,
        options,
        ['check-override', '--claude-hook', '--host', 'claude-code', '--override-command', OVERRIDE_COMMAND],
        {
          stdin: JSON.stringify({ hook_event_name: 'UserPromptSubmit', session_id: sessionId, prompt: e.text }),
          timeoutMs: DIALOG_TIMEOUT_MS,
        },
      );
      const said = reply?.hookSpecificOutput?.additionalContext;
      const line = typeof said === 'string' && said ? said : NOT_RECORDED;
      return next({ ...e, context: [...(e.context ?? []), line] });
    } catch {
      return next(e);
    }
  });

  on('session.start', async ($, e, next) => {
    // The band's first reading belongs here: at startup classic.SessionStart
    // fires before the session binds.
    void refreshCount($, options);
    return next(e);
  });

  // A subagent's turn ends inside its parent's, whose own end refreshes.
  on('turn.complete', ($, e, next) => {
    if (e.agentId === undefined) void refreshCount($, options);
    return next(e);
  });

  // Every start once its hook has run, which on a machine without the CLI
  // installs it, so the band doesn't wait for the first turn to end. At
  // startup the reading above may already have shown it.
  on('classic.SessionStart', async ($, e, next) => {
    const r = await next(e);
    void refreshCount($, options);
    return r;
  });

  // The brief hook records what it briefed and the folders a read reached,
  // which can move the band, and a plan is a single turn, so turn.complete is
  // too late. A Read, Edit or Write names a file; a shell call counts only once
  // the hook briefed it, since most read nothing.
  on('classic.PostToolUse', async ($, e, next) => {
    const r = await next(e);
    try {
      const named = ['Read', 'Edit', 'Write'].includes(e?.tool_name);
      if (named || (e?.tool_name === 'Bash' && r?.additionalContext?.length)) {
        refreshSoon($, await $.session.id(), options);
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
