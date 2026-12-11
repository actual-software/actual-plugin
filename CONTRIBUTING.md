# Contributing

## Start with a Prompt Request

The most useful contribution is a clear problem, so we ask you to open a [Prompt Request](https://github.com/actual-software/actual-plugin/issues/new?template=prompt_request.yml) before you write code. A Prompt Request is an issue that says what's wrong or missing and what should be true instead. You don't need to be a developer or know how to write prompts. A prompt, a prototype branch, logs or a failing test help, but none of them is required.

Here's what happens to it:

1. **Refine.** A maintainer reads it, reproduces or investigates it, and replies with what we found, a proposed scope and acceptance criteria. We settle the scope together in the issue. While that's open, the issue carries `status: needs refinement`.
2. **Approve.** A maintainer decides whether the change fits the plugin's direction. `status: approved` means yes. If it doesn't fit, we say why and close it.
3. **Implement.** Once the scope and criteria are settled, a maintainer adds `status: ready for agent`. Only then does a coding agent build it, working in our development environment under this repository's rules, tests and architecture decisions.
4. **Review.** The agent opens a pull request that links your issue and shows how each acceptance criterion was checked. A maintainer reviews it and decides whether to merge, as with any pull request.
5. **Credit.** The pull request names you, and its commits carry a `Co-authored-by` trailer with your GitHub account, so the change counts toward your profile even though you didn't write the code.

Bug reports follow the same steps. Use the [Bug report](https://github.com/actual-software/actual-plugin/issues/new?template=bug_report.yml) form when something that should work doesn't.

We still accept pull requests. If you've already written a fix, open it, and link the issue it solves if there is one; [What happens to your pull request](#what-happens-to-your-pull-request) says how we land it. For anything bigger than a small fix, a Prompt Request first saves you building something we'd ask you to change. We're trying this way of contributing for a couple of months and will revisit it based on how it goes.

## Bump the plugin version in every user-facing pull request

The plugin ships to two agents, Claude Code and Codex, and each updates an installed copy only when the manifest's `version` changes. Claude Code compares `version` in [`.claude-plugin/plugin.json`](.claude-plugin/plugin.json) with the installed copy, for auto-update and for `claude plugin update`. Codex reads [`.codex-plugin/plugin.json`](.codex-plugin/plugin.json) and installs each version into a cache folder of its own, `~/.codex/plugins/cache/<marketplace>/<plugin>/<version>/`, so it keeps running the old folder until the version moves. A change merged without a new version reaches people who install afterwards, and nobody who already has the plugin gets it until a later pull request raises the version. Merging to `main` is the release.

The hook scripts are shared, so the two manifests carry one version, and a pull request raises both together; the hook harness fails when they differ. A pull request that changes anything under these paths raises it, in the same pull request:

- `hooks/`, including `hooks/lib/`, `hooks/hooks.json`, `hooks/codex-hooks.json` (which stays empty), `hooks/codex-user-hooks.json` and the mod, `hooks/register.js`
- `skills/`
- `commands/`
- `.claude-plugin/`
- `.codex-plugin/`
- `assets/`, which the Codex manifest names for its logo
- `.mcp.json`, which registers the MCP server (`hooks/mcp-server.sh`)

When the plugin gains another component either agent loads, such as an `agents/` directory or a `.mcp.json`, add its path to this list.

Everything else can merge without a bump, because none of it changes what runs in a session. That covers the tests that sit under `hooks/` (`hooks/tests/` and the `*.test.ts` files) and the docs.

Every pull request needs an approving review from someone other than the person who pushed last. A pull request that raises the version needs that review from a code owner, because [`.github/CODEOWNERS`](.github/CODEOWNERS) owns `.claude-plugin/` and `.codex-plugin/`. It owns `.github/workflows/` too, since a workflow on `main` can use the app key that tags releases, so a pull request that changes a workflow needs a code owner's review as well.

### Keep the Codex hook entries stable

Codex loads no hooks from the plugin. The CLI copies each release to `~/.actualai/actual/codex-plugin/<version>/`, points `codex-plugin/current` at it, and writes the entries in [`hooks/codex-user-hooks.json`](hooks/codex-user-hooks.json) into the user's `~/.codex/hooks.json`, with `${ACTUAL_CODEX_PLUGIN}` replaced by the path of `current`. Codex trusts each of those entries by its command, timeout, matcher and position, not by the scripts behind it. So a release that changes only the scripts never asks users to trust the hooks again, and one that adds, removes or reorders an entry, or changes its command, matcher or timeout, does. Change those only when the behavior needs it, and say so in the changelog. Two rules hold even then:

- Keep the number of groups each event lists. The CLI rewrites its groups where they stand, so a template with fewer groups for an event moves the user's later groups, which Codex then asks them to trust again.
- Keep every hook script that a released template names, at the same path. A thread that is already running keeps calling the old commands through `current` after the CLI swaps in a new version.

### Choosing the number

Raise the minor number for something new, such as a hook, a mod feature or a skill capability; 1.3.0 added the implementation gate. A fix, or a change to something that already exists, raises the patch number, the way 1.4.1 stopped `turn-start.sh` running on a CLI too old for it. Bump in a commit of its own on top of the change, `chore(release): bump plugin version to X.Y.Z`, so the history shows where each release starts.

### Check the number again before you merge

Two pull requests that raise the version to the same number merge without a conflict, because git sees the same edit on both sides. The second to merge ships under a version people may already have. Anyone who updated between the two merges doesn't get it until the version moves again. So before you merge, compare your `version` with the one on `main`, and raise it again if `main` already has it.

## Record each user-facing change in CHANGELOG.md

[CHANGELOG.md](CHANGELOG.md) uses the [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format, as actual-cli's does. Each pull request that the [documentation ADR](docs/adr/dd50a7e0-9a6a-4e55-abdf-8dd77dfba656-update-docs-actual-ai-with-every-user-facing-plugin-change.md) covers adds a line under `## [Unreleased]`, in an `Added`, `Changed` or `Fixed` group. The line says what changed for someone using the plugin and links the docs.actual.ai page that its docs pull request updates:

```markdown
### Changed
- <What changed, for someone using the plugin>. See [<Page title>](https://docs.actual.ai/plugin/<page>)
```

A change that needs a newer Actual CLI names that minimum version in the same line.

Merging to `main` is the release, so the commit that bumps the version also moves the lines under `## [Unreleased]` to a heading for the new version, `## [X.Y.Z] - YYYY-MM-DD`, dated the day it merges. When you raise the number again before merging, change the heading with it.

## Tags and GitHub Releases

Merging a version bump to `main` also tags it and publishes a GitHub Release for it. When a push to `main` changes either plugin manifest, [`tag-release.yml`](.github/workflows/tag-release.yml) reads the version and tags the merged commit `v<version>` with the release GitHub App's token. The tag starts [`release.yml`](.github/workflows/release.yml), which publishes a GitHub Release titled with the tag, with the version's section of `CHANGELOG.md` as its notes.

Tag Release does nothing when the version's tag already exists, as after a manifest change that keeps the version. It fails, and tags nothing, when the two manifests carry different versions, when the version isn't newer than the latest release, or when `CHANGELOG.md` has no notes under the version's heading. A version whose run failed that way gets no tag, so fix the cause in a pull request that raises the version again. Release publishes only a tag that is on `main`, matches both manifests and is newer than the latest release. A tag ending in `-alpha`, `-beta`, `-rc` or `-test`, with or without a number after it, publishes nothing.

A pull request that changes either manifest, `CHANGELOG.md` or a release workflow runs Release as a dry run. It reads the version and writes the notes the release would carry to the run's summary, so a missing section shows up before the merge, and it publishes nothing.

## What happens to your pull request

A maintainer reviews your pull request, reproduces the problem it fixes and may ask you for changes. To land it, we open a pull request of our own that starts at your exact commits and adds ours on top, such as the version bump, a changelog line or a test. Your commits keep you as their author, and our pull request's title and description name you and the pull request it lands.

`main` merges by rebase through a merge queue, so your commits reach `main` with new SHAs and GitHub doesn't mark your pull request as merged. Once ours merges, we close yours with a comment that links it and lists each of your commits' old and new SHAs.

If `main` has moved and your branch conflicts with it, we'll ask you to rebase. If we rebase it for you instead, we keep you as the author, change only the conflicting lines and list them in our pull request's description.

For your commits to count toward your GitHub profile, their email has to be one you've added under GitHub Settings → Emails.
