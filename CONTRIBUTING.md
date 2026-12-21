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

## Leave the plugin version alone in your pull request

People install the plugin from a release, not from `main`. The plugin's entry in [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) names a release tag and that tag's commit (`ref` and `sha`), and Claude Code and Codex both install exactly that commit. A change merged to `main` reaches nobody until a release carries it and the entry moves to that release. So a pull request leaves `version` alone in both manifests and adds a line under `## [Unreleased]` in CHANGELOG.md, as [Record each user-facing change](#record-each-user-facing-change-in-changelogmd) describes. A maintainer releases what's on `main` together, as [Release the plugin](#release-the-plugin) describes.

A change to anything under these paths changes what runs in a session, so it needs a CHANGELOG line (release and pin pull requests aside):

- `hooks/`, including `hooks/hooks.json`, `hooks/codex-hooks.json` (which stays empty), `hooks/codex-user-hooks.json` and the mod, `hooks/register.js`
- `amp/`, the Amp adapter
- `skills/`
- `commands/`
- `.claude-plugin/`
- `.codex-plugin/`
- `assets/`, which the Codex manifest names for its logo

When the plugin gains another component either agent loads, such as an `agents/` directory or a `.mcp.json`, add its path to this list. Everything else, including the tests that sit under `hooks/` (`hooks/tests/` and the `*.test.ts` files) and the docs, changes nothing that runs in a session.

To try a change before it's released, load your checkout for one session with `claude --plugin-dir <checkout>`. A marketplace added from your checkout installs the release its entry pins, not your working tree.

Every pull request needs an approving review from someone other than the person who pushed last. A pull request that changes `.claude-plugin/` or `.codex-plugin/`, as every release and pin does, needs that review from a code owner, because [`.github/CODEOWNERS`](.github/CODEOWNERS) owns them. It owns `.github/workflows/` too, since a workflow on `main` can use the app key that tags releases, so a pull request that changes a workflow needs a code owner's review as well.

### Keep the Codex hook entries stable

Codex loads no hooks from the plugin. The CLI copies each release to `~/.actualai/actual/codex-plugin/<version>/`, points `codex-plugin/current` at it, and writes the entries in [`hooks/codex-user-hooks.json`](hooks/codex-user-hooks.json) into the user's `~/.codex/hooks.json`, with `${ACTUAL_CODEX_PLUGIN}` replaced by the path of `current`. Codex trusts each of those entries by its command, timeout, matcher and position, not by the scripts behind it. So a release that changes only the scripts never asks users to trust the hooks again, and one that adds, removes or reorders an entry, or changes its command, matcher or timeout, does. Change those only when the behavior needs it, and say so in the changelog. Two rules hold even then:

- Keep the number of groups each event lists. The CLI rewrites its groups where they stand, so a template with fewer groups for an event moves the user's later groups, which Codex then asks them to trust again.
- Keep every hook script that a released template names, at the same path. A thread that is already running keeps calling the old commands through `current` after the CLI swaps in a new version.

## Release the plugin

Any code owner can release the plugin, whenever `## [Unreleased]` holds changes worth shipping. A release takes two pull requests, merged in order: the release pull request publishes the release, and the pin pull request gives it to people.

### 1. The release pull request

Raise `version` to the same number in [`.claude-plugin/plugin.json`](.claude-plugin/plugin.json) and [`.codex-plugin/plugin.json`](.codex-plugin/plugin.json), since the hook scripts are shared and the hook harness fails when they differ. Move the lines under `## [Unreleased]` to a heading for the new version, `## [X.Y.Z] - YYYY-MM-DD`, dated the day it merges. Title it `chore(release): release X.Y.Z`. Before you merge, check that a published Actual CLI release reaches every minimum CLI version its lines name.

If the Actual CLI's minimum supported version, or the release `hooks/actual-hook.sh` says this plugin needs, has passed the release `hooks/install-cli.sh` installs (`CLI_TAG`), move `CLI_TAG` and its four archive hashes to a newer release, checked with the `minisign` command in that file's comment. After any change to `hooks/install-cli.sh`, run `node amp/embed-installer.mjs`: the Amp adapter carries a copy, which the hook harness checks.

Raise the minor number when the release adds something new, such as a hook, a mod feature or a skill capability; 1.3.0 added the implementation gate. A release of fixes and changes to what already exists raises the patch number, the way 1.4.1 stopped `turn-start.sh` running on a CLI too old for it.

Merging it tags the commit and publishes a GitHub Release, as [Tags and GitHub Releases](#tags-and-github-releases) describes. Nobody installs it yet.

### 2. The pin pull request

Once the release's Tag Release and Release runs have passed, and so its archive is attested and its `SHA256SUMS` signed, open a pull request titled `chore(release): pin the marketplace to vX.Y.Z`. In [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json), set the entry's `ref` to `vX.Y.Z` and its `sha` to the tag's full commit SHA (`git rev-parse 'vX.Y.Z^{commit}'`), and change nothing else. The hook harness checks that the entry is a `url` source pinned to a release tag and its commit, and that the commit is the one the tag names. Keep it a `url` source: Codex has no `github` source type and silently skips an entry it can't read.

Merging it is what reaches people. Claude Code installs the new version through its auto-update or `actual plugin update`, and Codex at the CLI's next daily update. Open it as soon as the Release run has passed and the release carries `SHA256SUMS.minisig`: docs.actual.ai's release job merges the docs pull requests waiting on the release once the GitHub Release exists, so the site describes the release from then on. To take a release back, move the pin to an earlier tag in another pin pull request. Don't move the pin in the release pull request itself. Its commit doesn't exist until it merges, and a `ref` alone would name a tag Tag Release hasn't created yet, which Codex would skip until it did.

## Record each user-facing change in CHANGELOG.md

[CHANGELOG.md](CHANGELOG.md) uses the [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format, as actual-cli's does. Each pull request that the [documentation ADR](docs/adr/dd50a7e0-9a6a-4e55-abdf-8dd77dfba656-update-docs-actual-ai-with-every-user-facing-plugin-change.md) covers adds a line under `## [Unreleased]`, in an `Added`, `Changed` or `Fixed` group. The line says what changed for someone using the plugin and links the docs.actual.ai page that its docs pull request updates:

```markdown
### Changed
- <What changed, for someone using the plugin>. See [<Page title>](https://docs.actual.ai/plugin/<page>)
```

A change that needs a newer Actual CLI names that minimum version in the same line.

The release pull request moves these lines under the new version's heading.

## Tags and GitHub Releases

Merging a release pull request to `main` tags it and publishes a GitHub Release for it. When a push to `main` changes either plugin manifest, [`tag-release.yml`](.github/workflows/tag-release.yml) reads the version and tags the merged commit `v<version>` with the release GitHub App's token. The tag starts [`release.yml`](.github/workflows/release.yml), which publishes a GitHub Release titled with the tag, with the version's section of `CHANGELOG.md` as its notes. The release carries `actual-plugin-v<version>.tar.gz`, every file tracked at the tagged commit under an `actual-plugin-v<version>/` folder, and `SHA256SUMS`, which lists it. Before publishing, the workflow attests both with a [GitHub artifact attestation](https://docs.github.com/en/actions/security-for-github-actions/using-artifact-attestations/using-artifact-attestations-to-establish-provenance-for-builds), which records that `release.yml` built them from that tag. [Verify a release](https://docs.actual.ai/install-plugin#verify-a-release) shows the check.

Once the release is published, the Sign Release job signs its `SHA256SUMS` with the plugin's release key in Cloud KMS and adds `SHA256SUMS.minisig` to it. The job runs in the `release-signing` environment and builds its signing tool, `release-sign`, from the actual-cli commit that `ACTUAL_CLI_SHA` in `release.yml` pins, which must be on actual-cli's `main`; the plugin's public keys are in actual-cli's [`release-keys/plugin/`](https://github.com/actual-software/actual-cli/tree/main/release-keys/plugin). If signing fails, the job opens an issue: re-run the failed jobs. A re-run uses `release.yml` as it is at the tag, so if it fails again, a member of the signing group can sign the release by hand while the run's artifacts last, with `release-sign release vX.Y.Z --product plugin --run <run id>` from an actual-cli checkout; otherwise fix the cause in a pull request and release the next version. Don't pin the marketplace to a release until it carries the signature.

If publishing fails, re-run the run's failed jobs: they attest the same files again and publish. Delete any draft release left for the tag first. Once the run's artifacts have expired, re-run all its jobs instead, which rebuilds the archive. A re-run uses `release.yml` as it is at the tag, so that fixes only a cause outside the workflow, such as a setting or permission. For a bug in `release.yml`, fix it in a pull request and release the next version; the failed version stays a tag with no GitHub Release, and the pin stays where it is.

Tag Release does nothing when the version's tag already exists, as after a manifest change that keeps the version. It fails, and tags nothing, when the two manifests carry different versions, when the version isn't newer than the latest release, or when `CHANGELOG.md` has no notes under the version's heading. A version whose run failed that way gets no tag, so fix the cause in a pull request that raises the version again. Release publishes only a tag that is on `main`, matches both manifests and is newer than the latest release. A tag ending in `-alpha`, `-beta`, `-rc` or `-test`, with or without a number after it, publishes nothing.

A pull request that changes either manifest, `CHANGELOG.md` or a release workflow runs Release as a dry run. It reads the version, writes the notes the release would carry to the run's summary and builds the archive and `SHA256SUMS` and the signing tool at the pinned actual-cli commit, so a missing section, a broken archive or a bad pin shows up before the merge, and it attests and publishes nothing.

## What happens to your pull request

A maintainer reviews your pull request, reproduces the problem it fixes and may ask you for changes. To land it, we open a pull request of our own that starts at your exact commits and adds ours on top, such as a changelog line or a test. Your commits keep you as their author, and our pull request's title and description name you and the pull request it lands.

`main` merges by rebase through a merge queue, so your commits reach `main` with new SHAs and GitHub doesn't mark your pull request as merged. Once ours merges, we close yours with a comment that links it and lists each of your commits' old and new SHAs.

If `main` has moved and your branch conflicts with it, we'll ask you to rebase. If we rebase it for you instead, we keep you as the author, change only the conflicting lines and list them in our pull request's description.

For your commits to count toward your GitHub profile, their email has to be one you've added under GitHub Settings → Emails.
