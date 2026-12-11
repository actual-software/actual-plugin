---
name: adr-eval
description: >-
  Run an A/B eval of ADRs on one coding task: Claude Code does the task
  twice, once per arm, each in its own scratch copy of the repository with
  the actual CLI signed out, where one arm gets an ADR set (this
  repository's .actual/rules or another folder of rule files) and the other
  a second set or no ADRs. Reports which arm did better on tokens, turns,
  time and tangents, counted the way Actual's published demo figures were,
  with each arm's cost, after showing the estimate and asking before anything runs,
  and saves report.md under .actual/evals/. Use when asked whether ADRs
  help an agent with a task, to compare two ADR sets or a rewording, to A/B
  test or eval ADRs, or to measure ADRs against none. Don't use it to check
  a plan or code against the rules (the plugin's checks do that), to write
  or bootstrap ADRs (adr-draft, adr-bootstrap) or to review a pull request.
---

# A/B eval of ADRs

Run one task twice with Claude Code, once per arm, and compare how directly each arm worked. Each arm works in its own scratch copy of the repository's last commit, with the Actual.AI plugin set by its own switches: a folder of rule files, or no ADRs at all. The report leads with a one-line verdict and the run's cost, then the T4 numbers for each arm (tokens, turns, time and tangents), so nobody has to read two transcripts side by side. Nothing runs, and nothing is spent, before the person agrees to the estimate.

Every command below runs the bundled `scripts/adr_eval.py` with `python3`, by its absolute path under this skill's folder (the folder this file is in), from the repository's root. It's written `EVAL` here.

## Check the tools

```bash
python3 "$EVAL" preflight --repo .
```

It prints JSON. When `ok` is false, tell the person each entry of `problems` in plain words and stop: the arms need Claude Code (`claude`), a copy of the Actual.AI plugin with its hooks and, for an arm with ADRs, the Actual CLI (`actual`). `rules.count` is how many ADRs the Actual CLI reads from this repository's `.actual/rules/`, which is how the plugin reads them in an arm. When `rules.errors` lists files, tell the person the CLI can't read them, with each one's `detail`: an arm with this repository's ADRs runs without them. When `repo.dirty` is true, say before the estimate that the arms get the last commit, without the uncommitted changes.

## Take the task

The task comes with the request, as a prompt or a ticket:

- **A prompt.** Use the person's words as they are.
- **A GitHub issue.** Read it with `gh issue view <link or number> --json title,body` and make its title and body the prompt.
- **Another tracker.** Read the ticket with a tool you already have, or ask the person to paste its text, and use its title and body.

Write the prompt to a file outside the repository, such as one from `mktemp`, and show it to the person as both arms will get it. Keep it to the outcome the person asked for. Add nothing the ADRs say: a hint in the prompt hands both arms the answer and hides the difference the eval is there to show. With no task in the request, ask for one and stop there.

## Pick the arms

Ask one interactive question per arm, **Which ADRs should arm A get?** and **Which ADRs should arm B get?** (`AskUserQuestion` in Claude Code, both questions in one call; without the tool, ask in your reply and end your turn on it). Each has three answers:

1. **This repository's ADRs:** `.actual/rules`, N ADRs, the set the plugin checks today. Offer it only when `rules.count` is above 0; it's the recommended answer for arm A.
2. **Another folder:** a folder of rule files, such as a rewritten set to compare.
3. **No ADRs:** the plugin's hooks off for this arm, as a baseline. It's the recommended answer for arm B.

For **Another folder**, take the path the person types. It must hold rule files the way `.actual/rules/` does: top-level `.md` files the Actual CLI wrote. ADR documents, such as the ones in `docs/adr/`, aren't rule files; `actual adr refresh` writes the rule files for them. `plan` and `start` read each arm's folder with the Actual CLI and stop, giving the CLI's reason for each file, on a folder it reads no ADRs from, such as rule files whose rule lines carry no ids (`- **MUST**: ...` where the CLI reads `- **R-0001-001** MUST: ...`); tell the person why in plain words and ask the arm question again. Pass the answers as `--a` and `--b`: `repo`, `none` or the folder's path. The same set on both arms is allowed, and measures how much two runs differ on their own.

## Show the estimate and ask

```bash
python3 "$EVAL" plan --repo . --a <repo|none|folder> --b <repo|none|folder> --task-file <file> [--model <model>]
```

Show what it printed as it is. `plan --json` gives the same plan with the numbers for both answers below (`estimate.one_run` and `estimate.three_runs`). Then ask one interactive question, **Start the run?**, with three answers:

1. **Run one pair:** about the `one_run` estimate, stopped at $15.
2. **Run three per arm:** about the `three_runs` estimate, stopped at $45, for a result the person will share.
3. **Change the arms:** back to the arm questions.

The arms run on the person's own model account. Each arm stops at half the pair's stop, after the turn that takes it past, so a pair can end a little above its stop. Pass `--model` only when the person names a model; the same model then runs both arms. Run nothing before the person picks one of the first two answers.

## Run and watch

```bash
python3 "$EVAL" start --repo . --a <…> --b <…> --task-file <file> --runs <1|3> [--model <model>]
```

`start` makes the scratch copies, which can take a few minutes in a large repository, starts both arms at once in the background and prints JSON with `run_dir`. Tell the person the arms started and that you'll post a line every few minutes, then wait for them:

```bash
python3 "$EVAL" wait <run_dir> --seconds 240
```

Each `wait` prints one progress block: a line per arm with its turns, tokens and time so far, the cost of the arms that finished, and last a `state:` line. Once an arm finishes, a judge model reads its transcript, so its line reads `judging` for a minute or so and then gives its tangents. Pass the block on as it is, and run `wait` again until that line reads `state: finished`, `state: stopped` or `state: interrupted`. The arms keep running if this session ends: `status <run_dir>` shows where they are, and `report <run_dir>` reports on them later. `stop <run_dir>` ends a run early.

## Report

```bash
python3 "$EVAL" report <run_dir>
```

It writes `report.md`, `results.json` and each arm's `diff.patch` into the run folder under `.actual/evals/`, removes the scratch copies and prints a summary. A finished arm whose judge never ran, such as after an interrupted run, is judged first, which takes a minute or so. Show that summary as it is, verdict first: which arm did better, "No clear difference", or "No verdict" when an arm didn't finish. Add no verdict of your own. T4 shows how directly each arm worked, not whether it got the task right, so offer to read the two diffs with the person when they want to know which change is right. `report.md` lists each tangent with the judge's reason. A verdict from one run per arm is a first read; suggest three runs per arm before anyone quotes it.

## What each arm gets

- **A scratch copy** of the repository's last commit, in the system's temporary folder outside the repository, with `docs/adr/` and every `.actual/rules/` removed so the arm's only ADRs are its own. Agent instruction files such as `CLAUDE.md` stay, the same in both arms.
- **The plugin, set by its own switches.** An arm with ADRs gets a copy of its folder's rule files through `ACTUAL_RULES_DIR`; an arm with none gets `ACTUAL_HOOKS=off`.
- **The Actual CLI, signed out,** in a config folder of its own: no sign-in, no telemetry, no rule-file refresh, no update check, and an address for Actual AI where nothing listens.
- **Claude Code without the person's own setup:** no user settings, hooks, plugins, MCP servers or user `CLAUDE.md`, no web or skill tools, and a git identity of its own. It keeps the person's Claude sign-in.
- **No permission prompts.** Claude Code's permission checks are off in each arm, so it carries out every tool call without asking, commands included. The copy is its working folder, not a sandbox: a command can reach the rest of the machine, so suggest an eval only for a task the person would let an agent do unattended.
- **A stop:** half the pair's stop each, and 40 minutes.

## How it's counted

The T4 numbers count the way Actual's demo bakeoff counted them, so results sit beside its published figures. Tokens are input, output, cache reads and cache writes over the arm's messages, subagents included. Turns are the arm's assistant messages plus its user lines, which are tool results and subagent prompts. Time is the arm's wall clock from start to finish; `results.json` also keeps Claude Code's own duration (`duration_ms`), which leaves out time the arm spends waiting on a background subagent. Cost is Claude Code's own figure at API prices. Tangents are the assistant turns the bakeoff's judge labels a wrong path or a broken convention: once an arm finishes, Claude Haiku 4.5 reads its transcript in one call with no tools and labels every assistant turn with the bakeoff's rubric, told whether the arm had ADRs. An arm did better when it used fewer tokens and fewer turns than the other with no more tangents, each change rounded to a whole percent first; anything else reads "No clear difference". With three runs per arm, each arm's medians are compared. The judge's calls cost a few cents an arm and are in the run's cost. The plugin's checks in an arm with ADRs call a model too; those calls aren't in the cost, and the report gives their count.

## Requirements

- **Claude Code** (`claude`), signed in. It runs both arms.
- **The Actual CLI** (`actual`), for an arm with ADRs.
- **Python 3.9 or later**, `git` and `tar`, on Linux or macOS.
