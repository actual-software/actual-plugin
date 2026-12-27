# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]
### Fixed
- When an Amp turn fails or you cancel it, Actual checks the changes it left behind, including commits. If Amp skips the check, Actual catches up at your next prompt in the same session. You see any conflicts or a warning if the check couldn't run. The turn stays stopped. See [Plan and change checks](https://docs.actual.ai/concepts/plan-and-change-checks)
- Amp picks up rules you add or remove without a restart and uses the folder you set in `ACTUAL_RULES_DIR`. With the CLI installed, the first prompt can generate missing rules from accepted decisions in the workspace checkout. Thanks to @myousefi2016 (#249, #254). See [Install the plugin](https://docs.actual.ai/install-plugin#amp).
- Amp now checks commits in each checkout your agent edits or uses as a shell working directory, even if the workspace itself is outside Git. If Actual can’t record the starting revision, Amp refuses edits there and leaves shell commands available for repairs. Thanks to @myousefi2016 (#251). See [Install the plugin](https://docs.actual.ai/install-plugin#amp).
- Amp now shows your agent the applicable rules alongside a successful `edit_file` diff or an edit error. When Amp reports a cancellation, the plugin includes the rules in that result too. If one repository refuses a patch, the refusal includes rules already collected from the others. Thanks @myousefi2016 for [#261](https://github.com/actual-software/actual-plugin/pull/261). See [Amp](https://docs.actual.ai/install-plugin#amp)

### Fixed
- The adr-bootstrap and adr-draft skills no longer treat “take the recommended options” as permission to accept decisions. Signed in, decisions you chose to create without picking a status stay drafts. Thanks @benw5483 ([#94](https://github.com/actual-software/actual-plugin/pull/94)). See [Your picks](https://docs.actual.ai/plugin/skills/adr-bootstrap#your-picks)

### Changed
- In the `actual` skill, the `actual impl-check` row now notes that piped stdin is read until it closes (and an empty pipe counts as nothing to check even on a dirty tree), so callers in piped shells should add `< /dev/null`. Thanks @georgeu2000. See [impl-check](https://docs.actual.ai/cli/impl-check).

### Added
- The first Claude Code or Codex session you start tells you once that the Actual CLI sends telemetry for free reports about ADR use and effectiveness, and how to turn it off, which also stops your agent's end-of-turn question about which decisions it used, so it no longer runs the `actual rules report-use` command the plugin approves for that answer. When you sign in with `ACTUAL_TOKEN` or to another organization, a session start says once what signing in changes. Nothing is shown on a resume, compact, clear or fork, in a `claude -p` run or unattended mode, or with telemetry off. The CLI shows it through `actual hook session_start`, so it needs the Actual CLI release after 0.26.0. Prompted by @pdej7 in [#158](https://github.com/actual-software/actual-plugin/issues/158). See [Privacy and telemetry](https://docs.actual.ai/resources/privacy-and-telemetry)

### Fixed
- When a session starts without the CLI, the plugin leaves an existing file or link at `~/.local/bin/actual` in place, even if it appears during the download. See [Install the CLI](https://docs.actual.ai/install-cli)

## [4.0.0] - 2026-12-23

### Added
- With Actual CLI 0.25.0 or later, plan checks skip decisions written only for languages your plan doesn't touch. Your agent ends each implementation plan with a line such as `Languages: [typescript, sql]`, naming the languages of the files it will create or edit, and the check also counts the files the plan names. Before you approve a plan, check the line: if it leaves out a language the plan will edit, ask your agent to fix it. Otherwise the plan isn't checked against that language's decisions, though the check at the end of each turn still applies them. The agent is asked for the line only while the plan check is on, in Claude Code and Codex. See [Decisions and rule files](https://docs.actual.ai/concepts/decisions-and-rule-files#languages)
- When a session starts and the Actual CLI isn't installed, the plugin installs it for you: a release Actual signed, in `~/.local/bin`, or with npm when that's how your PATH is set up. You see where it went, or why it couldn't be installed and the command to install it yourself. It tries at most once a day, skips CI and root, and `ACTUAL_CLI_INSTALL=off` turns it off. If the CLI it installs is too old for the plugin, you still see where it went, with what to run. After that the CLI keeps itself up to date, as before. See [Install the CLI](https://docs.actual.ai/install-cli)
- With Actual CLI 0.26.0 or later, you can switch the checks, briefing and unattended mode for every agent at once with `actual config set hooks.<switch> <true|false>`, including agents with no settings form, such as Amp. An `ACTUAL_` variable still wins. See [Settings](https://docs.actual.ai/plugin/settings)
- An Amp plugin, `amp/actual.ts`: Amp checks each turn's changes against your rules, sends your agent back when they conflict, and briefs the rules on the files it reads and edits. When the Actual CLI is missing, it installs it on a thread's first prompt, as the plugin does in Claude Code and Codex, and tells you where it went. Each thread's first prompt also has the CLI bring itself up to date. When a check sends your agent back, you see the `actual check-override` command that keeps what's still broken, to run in a separate terminal; your agent isn't given it, and the CLI refuses to run it from Amp's shell. Switching Actual off, with `ACTUAL_HOOKS=off` or `actual config set hooks.enabled false`, keeps Amp quiet. Needs Actual CLI 0.26.0 or later, the first with `actual hook`. See [Install the plugin](https://docs.actual.ai/install-plugin)
- With Actual CLI 0.26.0 or later, `actual check-override` run in a terminal without `--rule` lists the rules blocking your session and asks which to override, so the command your agent gives you runs as printed. See [Overrides](https://docs.actual.ai/guides/overrides)

### Changed
- With Actual CLI 0.26.0 or later, when the end-of-turn check sent your agent back and the next turn changes nothing, the check lets the turn through with a notice instead of sending it back again. A change made during the turn, including one from a terminal, still blocks. See [Plan and change checks](https://docs.actual.ai/concepts/plan-and-change-checks)
- In Claude Code, the questions the plugin asks when a check denies, what your answers record, the row each check's outcome leaves in the transcript and the actual skill's `diagnose.sh` now come from the Actual CLI (`actual check-override --dialog`, `actual session summary` and `actual doctor`), so they update with the CLI. The plugin only draws them. The dialog now also appears when a denial names four or more rules with long explanations; before, Claude Code refused the question and your agent got the denial with no dialog. Needs Actual CLI 0.26.0 or later. See [Overrides](https://docs.actual.ai/guides/overrides)
- In Claude Code, the Actual CLI now briefs the rules for files your agent reads with shell commands such as `cat` or `sed -n`, through the plugin's hook, as it does for the Read tool, edits and Codex. The line saying what a brief carried now shows under the tool call, as `Actual AI: briefed 2 ADRs · 7 rules · src/a.ts`, instead of as a separate row. The `/rules-brief` pane and the `Rule brief: log the budget each call` row are gone, and `ACTUAL_HOOK_DEBUG` no longer adds notes. A shell command is briefed when it's a plain read (`cat`, `head`, `tail`, `sed -n`, `grep`, `rg` and similar, at most two files), not whenever Claude Code marks it read-only. Needs Actual CLI 0.26.0 or later. See [Hooks](https://docs.actual.ai/plugin/hooks)
- The plugin's hooks now run inside the Actual CLI: every hook calls `actual hook <kind>`, which runs the checks and the rule brief and answers your agent itself. A brief on a read or an edit takes about 20 ms instead of 35 to 60 ms. Needs Actual CLI 0.26.0 or later, the first with `actual hook`. With an older CLI, in a repository with rule files, edits, plans and the end of each turn are refused with what to run, and your prompts still reach your agent, so you can ask it to upgrade the CLI. The plugin has an older CLI update itself as a session starts, but not in CI, as root or with update checks off: there, upgrade the CLI before the plugin. In Codex the hook entries change, so Codex asks you once to trust them again; choose to trust them, since until you do, Actual's hooks don't run. One `Stop` hook now runs both checks. `ACTUAL_TURN_START_LOG` no longer writes a log. See [Hooks](https://docs.actual.ai/plugin/hooks)

## [3.8.0] - 2026-12-18

### Added
- The actual skill's `diagnose.sh` now lists the plugin's settings as your shell sees them: each `ACTUAL_` switch, its value or "not set", and what that value does, such as "on (default)" or "ignored: accepts on/off". Switches that turn a check off or approve plans for you, such as `ACTUAL_HOOKS=off` or `ACTUAL_UNATTENDED=on`, come first. Rows under `/plugin` aren't visible to the script, and it says so (#223). See [Settings](https://docs.actual.ai/plugin/settings)
- With Actual CLI 0.24.0 or later, when the CLI finds that a plugin update doesn't match the release Actual published, or couldn't check it, your agent tells you as the next session starts or resumes, with what to run, in any repository. In Claude Code you also hear when Actual turned the plugin off in Codex (#141). See [Install the plugin](https://docs.actual.ai/install-plugin#how-updates-are-checked)
- Codex sessions (Codex 0.166 or later) now tell Actual AI when they end, as Claude Code sessions do, and when you're signed in, how many tokens each model used in the session. Codex asks you once to trust the new hook. See [Hooks](https://docs.actual.ai/plugin/hooks)

### Changed
- Your agent no longer tells you that Actual AI will open a pull request to write or update your rule files after you save or change a decision. Actual AI doesn't open those pull requests any more, and `actual adr refresh` writes the rule files. See [Decisions and rule files](https://docs.actual.ai/concepts/decisions-and-rule-files)

### Fixed
- Signed out, the adr-draft skill, and the adr-bootstrap skill that creates through it, pass `--status accepted` when you say yes to an ADR, so it governs at once as the skill told you. On CLI versions that default agent-created decisions to drafts, `create` without an explicit status writes no rule file. If the CLI still returns a draft, the skill tells you the ADR doesn't govern yet. See [The adr-draft skill](https://docs.actual.ai/plugin/skills/adr-draft)
- When `actual adr discover` lists a rule file whose header names no decision, your agent now tells you that no refresh updates or removes it while the checks still enforce it, and asks whether to delete it or keep it; it deletes the file only if you say so. Needs the Actual CLI release after 0.23.0, which lists these files. See [Rule files that name no decision](https://docs.actual.ai/cli/adr#rule-files-that-name-no-decision)
- A Windows line-ending setting (`core.autocrlf`) no longer makes your copy of the plugin differ from the release, including a copy installed before this release once it updates (#141). See [Install the plugin](https://docs.actual.ai/install-plugin#how-updates-are-checked)
- When the end-of-turn check blocks and you choose **Fix it** in the dialog, your agent fixes only the lines it changed in this task. Whether you choose **Fix it** or type your own answer, if a quoted line isn't one it changed, it leaves that line alone and asks you what to do. The check looks at every uncommitted change in the checkout, so in a checkout another person or agent also works in, it can quote their lines. Before, choosing **Fix it** could make your agent rewrite or delete another person's or agent's uncommitted work. Your choice still outranks an earlier "build it exactly as asked". The dialog's fallback question for older CLIs now reads "The changes in this working tree break…", as newer CLIs word it. Reported by @yashgix in [actual-cli#1179](https://github.com/actual-software/actual-cli/issues/1179). See [Overrides](https://docs.actual.ai/guides/overrides)
- With Actual CLI newer than 0.23.0, when you're signed out, or signed in where your repository isn't in Actual AI, and a decision's scope names a path that matches no file, such as `servcies/**` in a repository with `services/`, your agent shows you the CLI's warning and the command that fixes it, and tells you the checks don't apply the decision until a file matches its scope, before and after it creates the decision. Before, it could pass the warning on and still tell you the checks enforce the decision at once. Reported by @Tj-Github30 in [actual-cli#1154](https://github.com/actual-software/actual-cli/issues/1154) ([#216](https://github.com/actual-software/actual-plugin/issues/216)). See [adr-draft](https://docs.actual.ai/plugin/skills/adr-draft)
- The actual skill's settings reference now matches the plugin: it lists all 13 rows under `/plugin` with the environment variable each one stands for, covers `ACTUAL_RULES_BRIEF_NOTICE=off` for Codex, and says that `ACTUAL_TURN_START_LOG` only writes a log file and doesn't change what the hook adds to your prompt. Before, it named 8 of the rows and said the turn-start hook stays fully silent. Thanks @sairam-prasad, and @Habieeb for the report (#172). See [Settings](https://docs.actual.ai/plugin/settings)

## [3.7.11] - 2026-12-16

### Added
- Each GitHub Release now carries `actual-plugin-vX.Y.Z.tar.gz`, the plugin's files at that version, and a `SHA256SUMS`, both with a GitHub attestation that this repository's release workflow built them from the release's tag. Check a download with the command in Verify a release; it checks the file you download, not the plugin your agent installed. Thanks @hisourav4u (#147). See [Verify a release](https://docs.actual.ai/install-plugin#verify-a-release)
- Each GitHub Release now also carries `SHA256SUMS.minisig`, a signature from the plugin's release key, so you can check that a download's `SHA256SUMS` is the one Actual published. Thanks @hisourav4u (#148). See [Verify a release](https://docs.actual.ai/install-plugin#verify-a-release)

### Changed
- With Actual CLI 0.23.0 or later, when you're signed out, or signed in where your repository isn't in Actual AI, and a new decision looks like one already under `docs/adr/`, your agent shows you the match and asks what to do, and writes the new one only if you say to keep both. Before, it could tell you that keeping both needed a sign-in. Requested by @Tj-Github30 in [#201](https://github.com/actual-software/actual-plugin/issues/201). See [adr-draft](https://docs.actual.ai/plugin/skills/adr-draft)
- When you ask the `actual` skill to run `actual adr-bot`, it first tells you adr-bot is deprecated and offers `actual adr create`, or `actual adr normalize --all --legacy` for the ADRs adr-bot already wrote, and runs adr-bot only if you still want it. See [The actual skill](https://docs.actual.ai/plugin/skills/actual)
- The plugin now updates only to published releases, so every copy of a version is the same and each update comes with its release notes. You don't need to do anything: the install commands are the same, and your current install keeps working and updates to the next release. See [Install the plugin](https://docs.actual.ai/install-plugin)

### Fixed
- In a repository with rule files, a missing, broken or outdated Actual CLI no longer blocks your prompts, so you can ask your agent to install or upgrade it in the same session. Your agent is told the checks aren't running and what to run, and runs it only if you ask. Edits and plans are still refused until the CLI works, and your next prompt after that is checked as usual, with no restart. When the CLI itself refuses to run, because it or your plugin is too old, your prompts are still blocked with its message until you run what it says. Before, every prompt was blocked, even one asking to reinstall the CLI, so the only fix was another terminal. Thanks @sairam-prasad, @austinborn for the report, and @Sowmya9826 for the review (#188). See [When the plugin blocks](https://docs.actual.ai/plugin/hooks#when-the-plugin-blocks)
- The Actual skill knows that a decision whose header status a person edits to `proposed`, `pending`, `review`, `open` or `wip` is a draft, and one edited to `retired`, `obsolete`, `declined`, `abandoned` or `superceded` is set aside, so neither governs: `actual adr refresh` removes its rule file, and `actual adr publish` accepts the draft and refuses the set-aside one. Needs Actual CLI newer than 0.22.0. See [Decisions and rule files](https://docs.actual.ai/concepts/decisions-and-rule-files#accepted-or-draft)
- If `CLICOLOR_FORCE` is set in your environment, even to `0`, and a check can't run with your settings (for example `ACTUAL_IMPL_CHECK_MAX_ROUNDS=0`), your plan or turn now goes through with a note that it wasn't checked. Before, the check blocked the plan, or blocked the end of every turn with no limit, and showed color codes as the reason. Thanks @Shreyas2409 (#190). See [Fail-open behavior](https://docs.actual.ai/plugin/hooks#fail-open-behavior)
- The Actual skill's diagnostics distinguish a failed config path lookup from a missing file, label detached HEAD, and recognize bare Git repositories. See [Actual skill](https://docs.actual.ai/plugin/skills/actual)
- If `ACTUAL_RULES_DIR` names your `.actual/rules` folder with a doubled `/` or an extra `/.`, such as `.actual/rules/.` or `<repo>/.actual/rules//`, the rule files now refresh as they do for the plain path. Before, they never refreshed, so decisions published in Actual AI or added to `docs/adr/` didn't reach the checks and briefing. Reported by @Sowmya9826 (#204). See [Settings](https://docs.actual.ai/plugin/settings#environment-switches)
- In a checkout with a long path, tool calls now refresh the rule files at most once per five-minute window (or the interval you set with `ACTUAL_ADR_REFRESH_EVERY`), and what a refresh has for your agent, such as rule files written or removed, reaches it at the next prompt or session start. Before, at such a path tool calls refreshed on every call or never, and that news never reached your agent. Thanks @abhipatel27 (#194). See [The rule file refresh](https://docs.actual.ai/plugin/hooks#the-rule-file-refresh)

## [3.7.10] - 2026-12-12

### Fixed
- A turn whose changes follow your ADRs no longer ends with "Stop hook reported a problem". The end-of-turn question about which ADRs your agent used now reaches it as feedback, which Claude Code shows as "Stop hook says". Before, it arrived as a block, which Claude Code reports as a problem even though the message said there was nothing for you to do. A turn that breaks a rule still reports a problem, as before. On Claude Code before 2.1.196 the question still arrives as a block. Reported by @Tj-Github30. See [Hooks](https://docs.actual.ai/plugin/hooks#claude-code)

## [3.7.9] - 2026-12-11

### Changed
- A long Claude Code session with many `/clear`s or forks no longer keeps using more memory: `/rules-brief` keeps the reads of your 20 most recently used sessions since you started Claude Code. A `/resume` to an older session shows no reads in the pane; briefing itself is unchanged. Thanks @Habieeb (#185). See [Rule briefs](https://docs.actual.ai/guides/rule-briefs)

### Fixed
- The actual skill now explains the errors from actual CLI 0.21.0 it was missing, such as an argument error, a `--repo` that names no connected repository, an `ACTUAL_TOKEN` the CLI won't use and `actual self-update` refusing to run, with each one's exit code and fix. It says which exit codes vary and which errors are findings rather than failures, such as `actual plan-check` finding a conflict, and says which CLI version it covers. Reported by @Habieeb (#184). See [The actual skill](https://docs.actual.ai/plugin/skills/actual)
- Choosing "Fix it" when a check blocks your changes now gets them fixed, even if you told Claude earlier in the session to build it exactly as asked. Before, Claude kept your code as it was and the check blocked it again. If Claude isn't sure you chose "Fix it", it now asks you. Reported by @Shweta488 (#167). See [Overrides](https://docs.actual.ai/guides/overrides)
- When the plugin asks you to upgrade or reinstall the actual CLI, it now names the command for how you installed it when you reach `actual` through a link: one you added yourself, such as `~/.local/bin/actual` pointing at bun's or Homebrew's `actual`, or one to pnpm's `actual`. It does the same when Homebrew's or npm's package folder is on your PATH. Before, it named Homebrew's and npm's commands, which could install a second copy beside yours. Thanks @Habieeb (#180). See [When the plugin blocks](https://docs.actual.ai/plugin/hooks#when-the-plugin-blocks)

## [3.7.6] - 2026-12-09

### Fixed
- Tool calls that run at the same time, such as a batch of parallel Reads, now refresh the rule files once per five-minute window, as the docs say. Before, each of them could start its own refresh when the window had just run out. Reported by @Habieeb (#139), fixed by @hisourav4u (#143). See [Hooks](https://docs.actual.ai/plugin/hooks#the-rule-file-refresh)

## [3.7.5] - 2026-12-08

### Fixed
- Rule files whose names start with a dot, such as `.architecture.md`, or end in capitals, such as `architecture.MD`, now count, as they do for the actual CLI. In a repository whose rule files were all named that way, the plugin used to check and brief nothing; now it checks your agent's plans and changes there, and asks you to install the CLI when it's missing. In Claude Code, a file named just `.md` no longer counts. Thanks @Habieeb (#134). See [When the plugin blocks](https://docs.actual.ai/plugin/hooks#when-the-plugin-blocks)

## [3.7.4] - 2026-12-08

### Fixed
- When you keep a change the checks blocked, the "Why keep it?" question now says where your reason goes. Signed out, it says the reason stays in a log on your machine; signed in, that your organization's admins can see it too. Before, it always said admins could see it, even when the reason never left your machine. Reported by @saikumar040060 (#124). See [Overrides](https://docs.actual.ai/guides/overrides)

## [3.7.3] - 2026-12-07

### Fixed
- When the actual CLI takes too long, the plugin now stops all of the work that call started, not only the process it ran. With an npm install, `actual` is a launcher that runs the real CLI as a child, and a rule file refresh stopped at its time limit kept running in that child and could rewrite `.actual/rules/` after the hook had moved on. Now the rule files stay as they are until the next refresh, as the docs say. Work the CLI deliberately leaves running, such as its background refresh, still finishes. Reported by @Habieeb (#130). See [Hooks](https://docs.actual.ai/plugin/hooks#the-rule-file-refresh)

## [3.7.2] - 2026-12-07

### Changed
- When you're signed out, your agent no longer offers to publish a superseded, deprecated or rejected decision, so the checks don't enforce it beside the decision that replaced it. Your agent leaves it as it is, edits the file by hand when you ask to change it, and brings it back only when you ask. Needs Actual CLI 0.20.2 or later. See [Write and draft decisions](https://docs.actual.ai/guides/write-and-draft-decisions)

## [3.7.1] - 2026-12-07

### Fixed
- In `claude -p` and other runs that print only the agent's last message, the end-of-turn ADR question no longer replaces the agent's answer. After a turn that changed files, the agent used to answer the question and then write a line about it, and that line was all `claude -p` printed. Where only the last message is read (Claude Code started with `-p` or `--print`, or unattended mode on), the question now asks the agent to end by repeating its answer, or on a turn the check blocked, by giving it again updated for the fix; an interactive session gets the question as before. On macOS, an interactive session whose prompt has a standalone `-p` or `--print` in it, such as `mkdir -p`, can repeat its answer after each turn that changes files; set `ACTUAL_PRINT_MODE=off` to stop that. `ACTUAL_PRINT_MODE=on` or `=off` decides it by hand. See [Hooks](https://docs.actual.ai/plugin/hooks) and [Settings](https://docs.actual.ai/plugin/settings)

## [3.7.0] - 2026-12-07

### Added
- In Codex, your agent's answer to the ADR question (`actual rules report-use`) no longer asks you to approve a command on every turn that changes files. The plugin approves exactly that command, with only its own flags, for this session and this repository, as it already does in Claude Code, when your agent asks to run it outside the sandbox. Any other command still asks, and so does a network-access request Codex attributes to it. Codex adds one hook entry for it, a `PermissionRequest` hook on `Bash`, so your next Codex thread asks you to review the plugin's hooks once: choose **Trust all and continue**. See [Hooks](https://docs.actual.ai/plugin/hooks) and [Codex](https://docs.actual.ai/guides/codex)

## [3.6.2] - 2026-12-07

### Fixed
- A folder, symlink or anything else named `*.md` under `.actual/rules/` that isn't a regular file no longer counts as a rule file; the actual CLI reads no rule from it either. Before, a repository with only such an entry was treated as governed, so without the CLI installed your prompts were blocked. A rule file that is a symlink, which the CLI skips, no longer counts either. Reported by @Habieeb (#114). See [When the plugin blocks](https://docs.actual.ai/plugin/hooks#when-the-plugin-blocks)

## [3.6.1] - 2026-12-07

### Fixed
- When your repository's path has a space, an accented letter or another character beyond letters, digits and `._/:=@+,-`, such as `~/My Projects/app`, the agent's answer to the end-of-turn ADR question no longer waits for your permission (or is denied and lost in `claude -p`). It's approved only for this session's repository and a rules folder inside it. A path with a `'`, `"` or `\` in it still asks you. See [Hooks](https://docs.actual.ai/plugin/hooks)

## [3.6.0] - 2026-12-02

### Changed
- Your decisions reach Actual AI and your teammates without GitHub. Signed in, in a repository with decisions, the actual CLI adds it to Actual AI by itself and shares the decisions in `docs/adr/` with your team; your agent tells you once, with how to undo it. When it can't, or `CI` is set, the checks keep following `docs/adr/` and your agent tells you to run `actual repo add`. If an admin removed the repository, your agent says so and adds it back only when you ask. Your agent no longer asks you to connect a repository, and can use `actual repo show` (which repository a checkout uses), `actual repo add` and `actual repo link`, which writes `.actual/repo.json` for you to commit. Actual AI's pull request that writes rule files comes only for a repository connected to GitHub. Needs actual 0.20.0 or later. See [Install the plugin](https://docs.actual.ai/install-plugin), [Hooks](https://docs.actual.ai/plugin/hooks) and [Write and draft decisions](https://docs.actual.ai/guides/write-and-draft-decisions)

## [3.5.5] - 2026-12-02

### Changed
- The plugin now needs actual 0.19.2 or later, the first release that updates a bun or pnpm install itself. In a repository with rule files, an older CLI is blocked with the command for how it was installed, such as `pnpm add -g '@actualai/actual@>=0.19.2'` or `bun add -g @actualai/actual@latest`, and after that one upgrade the CLI keeps itself current. When a session starts with a CLI older than the plugin needs, the plugin first clears what the CLI's update check remembers, its registry answer and today's tries, so a Homebrew, npm or downloaded 0.19.0 or 0.19.1 that would have waited up to a day for its next check upgrades as the session starts and isn't blocked. Prompts don't retry it. Plugin version 3.5.5. See [Install the plugin](https://docs.actual.ai/install-plugin#requirements) and [When the plugin blocks](https://docs.actual.ai/plugin/hooks#when-the-plugin-blocks)

## [3.5.4] - 2026-12-02

### Changed
- Installing the plugin is now one clear path for you and your agent. The README's Getting started says the plugin does nothing without the actual CLI, so installing the plugin includes installing it, and ends with running `/actual:adr-bootstrap` in each repository. It says every setting works as it is, so the installer's options form or "not yet set" note needs nothing from you, and it moves signing in, Claude Code's auto-update and adding one decision by hand under Optional. When you ask your agent to install the plugin or the CLI, the `actual` skill installs the CLI as part of it, with npm or Homebrew.
- In Claude Code, in a repository without rules, the first prompt of each session tells the agent when the actual CLI is missing, which used to go unsaid while the plugin did nothing. If you asked it to install or set up Actual, it installs the CLI as part of that; otherwise it mentions it once and offers. See [Install the plugin](https://docs.actual.ai/install-plugin)

## [3.5.1] - 2026-12-02

### Fixed
- When the actual CLI is older than the plugin needs, or installed but doesn't run, the message names the command for how you installed it: Homebrew, npm, bun (`bun add -g @actualai/actual@latest`) or pnpm (`pnpm add -g '@actualai/actual@>=0.19.1'`, so a minimum release age can't pick an older release). Before, it named Homebrew's and npm's commands, and npm's installs a second copy beside a bun or pnpm one. A release build you downloaded is told to run `actual self-update`, which replaces it with the signed release, as the CLI reports for itself from 0.19.0 (`actual version --json`). Anything it can't tell, such as a build from source, keeps naming both. Plugin version 3.5.1. See [Hooks](https://docs.actual.ai/plugin/hooks#when-the-plugin-blocks)

## [3.5.0] - 2026-12-02

### Changed
- adr-bootstrap's survey for the decisions your ADRs don't cover, its third step, also reads `.claude/rules/`, beside the code, its history and your coding-agent sessions. A rule there that states an architectural or cross-cutting decision no ADR covers becomes a draft that names the file it came from; adr-bot's copies of its own ADRs, and rules about how your agent works, are left out. Once the drafts you pick are created as accepted ADRs, it offers to remove the rules they now carry from `.claude/rules/`, so Claude Code doesn't keep loading a second copy that won't change with the ADR; a rule whose ADR is a draft stays. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap)
- When adr-draft deletes an ADR, it names any copy of it under `.claude/rules/`, such as the one adr-bot wrote, which `actual adr delete` doesn't touch, and asks in the same question whether to remove that too. See [adr-draft](https://docs.actual.ai/plugin/skills/adr-draft)
- When you ask the actual skill to convert adr-bot's ADRs with `actual adr normalize --legacy`, it offers, once each is converted as accepted, to remove its `.claude/rules/` copy, which would repeat it. See [The actual skill](https://docs.actual.ai/plugin/skills/actual)

## [3.4.0] - 2026-12-02

### Changed
- adr-bootstrap sets up the ADRs a repository already has before it drafts new ones, in three steps. First it looks in `docs/adr/` and in the folders other ADR tools use (adr-tools' `doc/adr/` or the folder `.adr-dir` names, MADR's `docs/decisions/`, log4brains' `adrFolder`, Backstage's `backstage.io/adr-location`, and `docs/adrs/`, `docs/architecture/decisions/`, `architecture/decisions/`, `adr/` and `decisions/`), and asks once whether to convert every ADR the CLI reads on its own. On a yes it moves the ones outside `docs/adr/` there with `git mv`, points the tool's setting at `docs/adr/`, and runs `actual adr normalize`, whose own model writes the policies of a decision written as prose. Next it goes through the ADRs that still have questions with you. Last, whatever happened before, it asks whether to draft ADRs for what they don't cover. Plugin version 3.4.0. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap)
- When the session-start refresh finds ADRs in another format and no decision governing the repository, your agent offers adr-bootstrap, which converts them before it drafts anything, and the `actual` skill answers that recommendation the same way. It used to offer `actual adr normalize` alone and keep adr-bootstrap out. Each offer is still made once a session and starts only on a yes. See [Hooks](https://docs.actual.ai/plugin/hooks)
- adr-bootstrap no longer has you read and tick every draft. It lists each in one line (title, MUST and SHOULD counts, scope) and asks once: Accept all (recommended), Review one by one (Accept, Edit or Skip, with the full text only there), or Choose some. Past about 15 drafts it groups them by area and asks per group, and for 100 or more, or whenever you'd rather choose in your editor, it writes a review file under `docs/adr/drafts/` with a `keep` column and creates what you keep. The review only adds files there, each marked so `normalize` leaves it alone, and removes only the ones it lists; a later run offers to finish or remove a review left unfinished. Converting many files with `normalize` asks a question shared by many files once, grouped the same way, instead of once per file. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap#your-picks)
- adr-bootstrap no longer caps its foundation set at ten ADRs. It drafts one for every decision in scope that warrants an ADR, ranked by how much code each governs, and a large set is answered as the line above describes: Accept all, group by group, or in a review file. A pattern the code follows only in part is drafted only when it's clear which way the code is going, and is otherwise named in the report as undecided. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap)

## [3.2.1] - 2026-12-02

### Changed
- The `actual` skill's links to the Actual CLI's documentation (ADR commands, adr-bot and the Advisor, further reading) point to docs.actual.ai, where those pages moved. This repository's docs pages, which only pointed there, are removed; the README, AGENTS.md and CLAUDE.md point to docs.actual.ai, and the decisions stay in `docs/adr/`. See [The actual skill](https://docs.actual.ai/plugin/skills/actual)

## [3.2.0] - 2026-12-01

### Changed
- When a check blocks in Claude Code, the dialog says which architecture decision the work breaks, by title, each rule with its level and where the check found it, and a link to the decision in Actual AI for a connected checkout. Its choices are "Fix it: Claude changes the code to follow your ADRs (Recommended)" and "Keep my changes: record an exception for this session" ("revises the plan" and "Keep my plan" for a plan), and the second question asks "why keep it?". Transcript rows say what happened: `BLOCKED` with the decision and where, `EXCEPTION` for what won't block again and why, `PASSED` or `FIXED` with how many rules were checked, and `LET THROUGH` when the round limit let a turn end over a conflict. The plugin now needs actual 0.19.1 or later. [Hooks](https://docs.actual.ai/plugin/hooks)
- In Codex, a session that starts or resumes in a repository with ADRs says "Actual AI checks this repository's changes against its N ADRs."

## [3.1.1] - 2026-12-01

### Fixed
- After a compaction or `/clear` in Claude Code, rules are briefed again on the next read of a file they govern. They were dropped from the agent's context but still counted as shown, so they never came back. The per-session briefing cap now starts over at a compaction or clear too, so a session that reached it is briefed again. In Codex, where the CLI keeps the cap, that needs an Actual CLI newer than 0.19.0. Plugin version 3.1.1. See [Hooks](https://docs.actual.ai/plugin/hooks)

## [3.1.0] - 2026-12-01

### Added
- Switches to turn off the plugin's hooks, all at once or one at a time: the plan check, the check of each turn's changes, rule briefing on file reads and rule briefing on file writes. Each is a row under `/plugin` and a variable, `ACTUAL_HOOKS`, `ACTUAL_PLAN_CHECK`, `ACTUAL_IMPL_CHECK`, `ACTUAL_RULES_BRIEF_READS` and `ACTUAL_RULES_BRIEF_WRITES`, set to `off`. `ACTUAL_PLAN_GATE=off` and `ACTUAL_RULES_BRIEF=off` work as before.

### Changed
- Turning off every hook (`ACTUAL_HOOKS=off`, `ACTUAL_PLAN_GATE=off` or the "Hooks: run Actual's hooks" row) now also hides the session summary row above the prompt in Claude Code, which used to stay. When the CLI can't govern a session, the message now names `ACTUAL_HOOKS=off` as the way to work without Actual. Plugin version 3.1.0. See [Settings](https://docs.actual.ai/plugin/settings)

## [3.0.0] - 2026-12-01

### Changed

- Codex's suggested prompt for the plugin is now "Show which ADRs govern this repository."
- The plugin needs `actual` 0.19.0 or later. In a repository with rules, a missing `actual` CLI, one that cannot run, or one older than that now blocks the session's prompts, plans, edits and turn ends with what to install or run, instead of an offer the agent could pass over. A CLI that refuses this plugin's version (actual 0.19.0 or later) is shown the same way. The message names the Homebrew and npm upgrade commands. Each of these messages also names `ACTUAL_PLAN_GATE=off`, which still turns it off. While actual is updating itself, you're told to try again in a minute instead. [Hooks](https://docs.actual.ai/plugin/hooks)
- In Claude Code and Codex, with actual 0.19.0 or later, the CLI keeps itself and the plugin up to date: it checks as each new session starts, waiting at most 20 seconds, and a new plugin version loads in your next session. Set `ACTUAL_NO_UPDATE_CHECK=1` to turn this off. [Install the plugin](https://docs.actual.ai/install-plugin)
- In Codex you trust the plugin's hooks once; a plugin update asks again only when it changes the hooks themselves. The hooks now live in your own `~/.codex/hooks.json`, after any hooks of yours. Run `actual plugin update` once after installing or updating to this version to turn the hooks on. Until then the hooks don't run. [Install the plugin](https://docs.actual.ai/install-plugin#codex-plugin)

## [2.2.2] - 2026-12-01

### Changed
- The plugin's homepage, the CLI install offer and the `actual` skill's documentation list point to docs.actual.ai, and this repository's README and docs pages now link there. See [Install the CLI](https://docs.actual.ai/install-cli) and [Install the plugin](https://docs.actual.ai/install-plugin)

## [2.2.1] - 2026-12-01

### Changed
- The `actual` skill's normalize steps answer the new `deciders` question as a string, and show the reason a `scope` question gives when Actual CLI found that a model's scope missed a path a policy names or reached only configuration or docs files. Needs an Actual CLI newer than 0.18.0 for those questions. See [actual adr normalize](https://docs.actual.ai/cli/adr#actual-adr-normalize)

## [2.2.0] - 2026-12-01

### Added
- Reads and writes outside the gates are briefed with your task in mind. With Actual CLI 0.19.0 or later, your first prompt of a session that says what the task is (20 characters or more) has your configured model score the rules it matches, in the background, so the prompt isn't held up; the plan and implementation checks add the scores their own rank gives against the plan and the diff, at no extra cost. When a file is governed by more decisions than a brief carries, the brief then names the ones the task is about first, and the ones scored unrelated last, where it used to order them by the file's path alone. It only reorders what the path search found: nothing is dropped or added. One model call per session, off the prompt's path, and the ranking keeps rule ids and scores only, never your prompt. Set `ACTUAL_PROMPT_RANK=off` to skip the call. Plugin version 2.2.0. See [Rule briefs](https://docs.actual.ai/guides/rule-briefs) and [Settings](https://docs.actual.ai/plugin/settings), updated in [docs#29](https://github.com/actual-software/docs/pull/29)

## [2.1.3] - 2026-12-01

### Changed
- The plugin marketplace lists austin@actual.ai as its contact address

## [2.1.1] - 2026-12-01

### Fixed
- In a repository with hundreds of ADRs that aren't normalized, the prompt hook no longer times out on every prompt: it reads the refresh's report in linear time, 1.2 s instead of 13 s for a report of about 200 KB. A report a hook claimed and then was killed before reading is handed on at the next prompt instead of being left behind. See [Hooks](https://docs.actual.ai/plugin/hooks#the-rule-file-refresh)

## [2.1.0] - 2026-12-01

### Changed
- When `docs/adr/` holds ADRs in another format, the plugin offers to convert them with `actual adr normalize` instead of offering `adr-bootstrap`, which drafted them again beside the originals. The `adr-bootstrap` skill now converts those files first, after a dry run and only on your yes, and drafts only decisions they don't already cover. The offer to convert needs Actual CLI newer than 0.18.0; with an older CLI, `adr-bootstrap` still converts first when it runs. See [ADRs in another format](https://docs.actual.ai/plugin/skills/adr-bootstrap#adrs-in-another-format)
- When `docs/adr/` holds many files written elsewhere, such as hundreds a tool generated, `adr-bootstrap` offers a foundation set drafted from them as well as converting them all. The drafts name the files they came from, and once they're created it offers to move the originals out of `docs/adr/` with `git mv`, only on your yes. See [ADRs in another format](https://docs.actual.ai/plugin/skills/adr-bootstrap#adrs-in-another-format)

## [2.0.0] - 2026-12-01

### Changed

- The plugin's ids follow its name: plugin `actual-cli` is now `actual`, marketplace `actual-cli-skills` is now `actual-ai`, and the repository is `actual-software/actual-plugin`. See [Install the plugin](https://docs.actual.ai/install-plugin)
- The override command is `/actual:override`, and the checks' denials name it that way whichever Actual CLI wrote them. See [Slash command](https://docs.actual.ai/plugin/slash-command) and [Hooks](https://docs.actual.ai/plugin/hooks)
- The drafting skills run as `/actual:adr-draft` and `/actual:adr-bootstrap` in Claude Code. See [The adr-draft skill](https://docs.actual.ai/plugin/skills/adr-draft) and [The adr-bootstrap skill](https://docs.actual.ai/plugin/skills/adr-bootstrap)
- The `actual` and `adr-draft` skills show a signed-out rule id with eight hex digits of the decision id, such as `R-0B6F2A1E-001`, the form Actual CLI 0.18.0 prints and `actual adr update` takes. Needs Actual CLI 0.18.0. See [Write and draft decisions](https://docs.actual.ai/guides/write-and-draft-decisions) and [The actual skill](https://docs.actual.ai/plugin/skills/actual)

## [1.15.0] - 2026-11-29

### Changed
- The plan and implementation gates rank the candidate rules before they judge. With Actual CLI 0.18.0 or later, `plan-check` and `impl-check` run from the gates ask your configured model to score the rules their first pass found, whenever it found more than the check judges, and the judge then reads only the rules that scored as applying: over 25 merged pull requests, a larger share of the rules judged were ones that govern the change. The rank keeps to 35 seconds and falls back to the first pass when it misses, and the gates' hook timeout is now 200 seconds (was 180) to make room for it. Set `ACTUAL_GATE_RANK=off` to skip the rank and keep the judge as each check's only model call. See [Settings](https://docs.actual.ai/plugin/settings) and [Hooks](https://docs.actual.ai/plugin/hooks)

## [1.14.0] - 2026-11-27

### Added
- Before anything else, every hook except the session-end one brings `.actual/rules/` in step with your decisions, the accepted ADRs in `docs/adr/` signed out and your decisions in Actual AI signed in, so a newly published decision reaches the checks and briefing within minutes. On tool calls it runs at most once every five minutes per repository. `ACTUAL_ADR_REFRESH=off` turns it off and `ACTUAL_ADR_REFRESH_EVERY` sets the interval in seconds. Needs Actual CLI 0.17.0; signed in, a repository whose decisions Actual AI can't read within a second keeps its rule files until the CLI release that reads only what changed. See [Hooks](https://docs.actual.ai/plugin/hooks#the-rule-file-refresh)
