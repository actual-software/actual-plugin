# Error Catalog Reference

Catalog of the errors the actual CLI can return, grouped by exit code. Load this when troubleshooting a specific error.

Covers actual CLI 0.21.0.

A newer CLI can return an error this catalog doesn't list yet. Match it on its exit code and message, as the [Diagnosis Pattern](#diagnosis-pattern) says. [Not in This Catalog](#not-in-this-catalog) names the errors the CLI defines that a user never sees.

## Table of Contents

- [Error Summary Table](#error-summary-table)
- [Exit Code 2: Setup, Sign-in and Argument Errors](#exit-code-2-setup-sign-in-and-argument-errors)
- [Exit Code 3: Billing and API Errors](#exit-code-3-billing-and-api-errors)
- [Exit Code 1: General Runtime Errors](#exit-code-1-general-runtime-errors)
- [Exit Code 4: User Cancelled](#exit-code-4-user-cancelled)
- [Exit Code 5: I/O Errors](#exit-code-5-io-errors)
- [Exit Codes That Vary](#exit-codes-that-vary)
- [Exit Code 78: Unsupported Version](#exit-code-78-unsupported-version)
- [Not in This Catalog](#not-in-this-catalog)
- [Diagnosis Pattern](#diagnosis-pattern)

## Error Summary Table

| Error | Exit | Category | One-Line Fix |
|-------|------|----------|-------------|
| ClaudeNotFound | 2 | Auth/Setup | Install Claude Code CLI, ensure `claude` is in PATH |
| ClaudeNotAuthenticated | 2 | Auth/Setup | Run `claude auth login` |
| CodexNotFound | 2 | Auth/Setup | Install Codex CLI, ensure `codex` is in PATH |
| CodexNotAuthenticated | 2 | Auth/Setup | Set `OPENAI_API_KEY` or run `codex login` |
| CursorNotFound | 2 | Auth/Setup | Install Cursor CLI, ensure `agent` is in PATH |
| CursorNotAuthenticated | 2 | Auth/Setup | Set `CURSOR_API_KEY` or run `cursor-agent login` |
| ApiKeyMissing | 2 | Auth/Setup | Set `ANTHROPIC_API_KEY` or `OPENAI_API_KEY` |
| CodexCliModelRequiresApiKey | 2 | Auth/Setup | Set `OPENAI_API_KEY` (ChatGPT OAuth only supports default model) |
| NoRunnerAvailable | 2 | Auth/Setup | Install a runner or set an API key — none of the candidates for the given model were usable |
| NotLoggedIn | 2 | Auth/Setup | Run `actual login` (Actual AI platform sign-in; distinct from runner auth) |
| AdrAccessDenied | 2 | Auth/Setup | Run `actual login` again, or ask an admin for a role that can change decisions |
| AdrRepoRequired | 2 | Auth/Setup | `actual repo show` says why; `actual repo link <id \| owner/name>` or `--repo owner/name` picks one |
| AdrPathway | 2 | Auth/Setup | Leave out the command or flag the pathway can't take, or sign in with `actual login` |
| ActualTokenRefused | 2 | Auth/Setup | Do what the message says: replace `ACTUAL_TOKEN`, or unset it or `ACTUAL_API_URL` |
| OrgMismatch | 2 | Auth/Setup | Run the `actual login` the `Fix:` line names, for the organization it names |
| NotAvailable | 2 | Auth/Setup | CLI after 0.21.0. Create a token with `actual auth create-token` and set it as `ACTUAL_TOKEN` |
| InvalidArgument | 2 | Argument | Fix the argument the message names; `--help` lists them |
| RepoNotFound | 2 | Argument | Pass a connected repository to `--repo`, or leave `--repo` out |
| RepoChoice | 2 | Argument | Run what the message names, such as `actual repo show`, then pick the repository |
| BugReportChanged | 2 | Argument | Run `actual report-bug` without `--send` again, then send the new id |
| NotInteractive | 2 | Auth/Setup | Only the user can run it, from their own terminal; the agent never retries it |
| SelfUpdateRefused | 2 | Auth/Setup | Upgrade the way the `Fix:` line says; pass `--yes` or work around a CI refusal only when the user says to |
| CreditBalanceTooLow | 3 | Billing/API | Add credits to your account |
| ApiError | 3 | Billing/API | Check API URL, network, credentials |
| ApiResponseError | 3 | Billing/API | Check API status page, retry later |
| ServiceUnavailable | 3 | Billing/API | API is temporarily updating — retry automatically (10s, 30s, 60s), then fails gracefully |
| AdrCreateUnconfirmed | 3 | Billing/API | Look with `actual adr list` before running `create` again |
| AdrNotFound | 3 | Billing/API | Take the id from `actual adr list` |
| AdrNotAllowed | 3 | Billing/API | Do what the message names first, such as `actual adr restore <id>`, or leave the decision as it is |
| AdrNotSaved | 3 | Billing/API | Nothing was saved: check the network and `actual whoami`, then run it again |
| AdrPublishUnconfirmed | 3 | Billing/API | Run the `actual adr show <id>` the message names before publishing again |
| BugReportNotSent | 3 | Billing/API | Do what the message says, such as wait and send it again |
| RunnerFailed | 1 | Runtime | Check runner output for details |
| RunnerOutputParse | 1 | Runtime | Check model compatibility with runner |
| RunnerTimeout | 1 | Runtime | Increase `invocation_timeout_secs` config |
| ConfigError | 1 | Runtime | Check YAML syntax, run `actual config show` |
| AnalysisEmpty | 1 | Runtime | Check project path and repo content |
| TailoringValidationError | 1 | Runtime | Retry, or use `--no-tailor` |
| InternalError | 1 | Runtime | Report as bug |
| TerminalIOError | 1 | Runtime | Check terminal capabilities |
| AdrInvalid | 1 | Runtime | Fix each reason the message lists, then run it again |
| AdrCheckFailed | 1 | Runtime | Fix each file the report names, then check again |
| AdrDuplicate | 1 | Runtime | Update the decision it names, or pass `--allow-duplicate` when the user wants both |
| SelfUpdateFailed | 1 | Runtime | A failed signature or checksum check is a security report: tell the user. Otherwise do what the `Fix:` line says |
| Sec1KeyUnsupported | 1 | Runtime | Convert the key with the `openssl pkcs8` command the `Fix:` line gives |
| PlanNotConforming | 1 | Status | Not a failure: the check ran and a rule conflicts. Change the plan to follow the rule |
| ImplNotConforming | 1 | Status | Not a failure: the check ran and a rule conflicts. Change the code to follow the rule |
| IoError | 5 | I/O | Check file permissions and disk space |
| UserCancelled | 4 | Status | Intentional cancellation (not an error) |
| SelfUpdateToolFailed | varies | Runtime | The package manager's own status; fix what it printed, then run `actual self-update` again |
| PluginUpdate | varies | Runtime | 2: no agent has the plugin. Otherwise fix what the agent printed, then run it again |
| Unsupported version | 78 | Auth/Setup | No error panel. Run `actual self-update`, or `actual plugin update` when the plugin is too old, then try again |
| Reported | varies | Status | No error panel; the command already printed what happened. `actual whoami` signed out exits 2 |

## Exit Code 2: Setup, Sign-in and Argument Errors

Exit 2 means the command can't run as asked: a tool or sign-in is missing, or an argument or choice is one it can't use. The message says which. Fix it before running the command again.

### ClaudeNotFound

**Cause**: The `claude` binary is not found in PATH.

**Hint**: Install the Claude Code CLI or check that it is in your PATH.

**Diagnosis**:
```bash
which claude
echo $PATH
```

**Fix**: Install Claude Code CLI per its documentation. Ensure the install directory is in PATH.

### ClaudeNotAuthenticated

**Cause**: The Claude Code CLI is installed but not authenticated.

**Hint**: Run `claude auth login` to authenticate.

**Diagnosis**:
```bash
actual auth
claude auth status  # if available
```

**Fix**:
```bash
claude auth login
```

### CodexNotFound

**Cause**: The `codex` binary is not found in PATH.

**Hint**: Install the Codex CLI or check that it is in your PATH.

**Diagnosis**:
```bash
which codex
echo $PATH
```

**Fix**: Install Codex CLI per its documentation.

### CodexNotAuthenticated

**Cause**: The Codex CLI is installed but not authenticated.

**Hint**: Set `OPENAI_API_KEY` or run `codex login`.

**Diagnosis**:
```bash
codex --version  # verify binary works
echo $OPENAI_API_KEY | head -c 7  # check key prefix without revealing it
```

**Fix**:
```bash
# Option 1: API key
export OPENAI_API_KEY="sk-..."
# Option 2: ChatGPT OAuth
codex login
```

### CursorNotFound

**Cause**: The `agent` binary is not found in PATH.

**Hint**: Install the Cursor CLI or check that it is in your PATH.

**Diagnosis**:
```bash
which agent
```

**Fix**: Install Cursor CLI per its documentation.

### CursorNotAuthenticated

**Cause**: The Cursor CLI is installed but not authenticated.

**Hint**: Set `CURSOR_API_KEY` or run `cursor-agent login`.

**Diagnosis**:
```bash
agent --version  # verify binary works
echo $CURSOR_API_KEY | head -c 7  # check key prefix without revealing it
```

**Fix**:
```bash
# Option 1: API key
export CURSOR_API_KEY="..."
# Option 2: OAuth login
cursor-agent login
```

### ApiKeyMissing

**Cause**: The runner requires an API key that is not set, or the provided key was rejected by the API (HTTP 401/403).

**Hint**: The error message and hint both specify exactly which environment variable needs to be set (e.g., `Set ANTHROPIC_API_KEY environment variable or add it to your config file`).

**Diagnosis**:
```bash
# Check which keys are set (without revealing values):
[ -n "$ANTHROPIC_API_KEY" ] && echo "ANTHROPIC_API_KEY: set" || echo "ANTHROPIC_API_KEY: not set"
[ -n "$OPENAI_API_KEY" ] && echo "OPENAI_API_KEY: set" || echo "OPENAI_API_KEY: not set"
```

**Fix**:
```bash
# For anthropic-api runner:
export ANTHROPIC_API_KEY="sk-ant-..."
# For openai-api runner:
export OPENAI_API_KEY="sk-..."
```

Or set in config (stored with 0600 permissions):
```bash
actual config set anthropic_api_key "sk-ant-..."
actual config set openai_api_key "sk-..."
```

### CodexCliModelRequiresApiKey

**Cause**: Using codex-cli with ChatGPT OAuth authentication and an explicit model. OAuth only supports the default model.

**Hint**: Set `OPENAI_API_KEY` to use explicit models with codex-cli.

**Diagnosis**:
```bash
actual config show  # check if model is set
echo $OPENAI_API_KEY | head -c 7  # check if key is set
```

**Fix**: Either remove the explicit model (use default) or set `OPENAI_API_KEY`:
```bash
# Option 1: Use default model
actual config set model ""
# Option 2: Set API key for explicit model support
export OPENAI_API_KEY="sk-..."
```

### NoRunnerAvailable

**Cause**: `actual adr-bot` was called without `--runner` or a `runner` config value, and none of the candidate runners for the given model passed their environment probe. The error message lists each candidate and the reason it was skipped.

**Hint**: Install a runner (e.g. `npm install -g @anthropic-ai/claude-code`) or set an API key (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`).

**Diagnosis**:
```bash
# See exactly which runners were tried and why each failed:
actual adr-bot 2>&1          # stderr shows the "Tried:" list

# Check which binaries are installed:
which claude
which codex
which cursor-agent

# Check which API keys are set:
[ -n "$ANTHROPIC_API_KEY" ] && echo "ANTHROPIC set" || echo "ANTHROPIC not set"
[ -n "$OPENAI_API_KEY" ]    && echo "OPENAI set"    || echo "OPENAI not set"
```

**Fix**: Install at least one runner for the model you are targeting, then re-run:
```bash
# For claude/sonnet models — install Claude Code CLI:
npm install -g @anthropic-ai/claude-code
claude auth login

# Or set the Anthropic API key directly:
export ANTHROPIC_API_KEY="sk-ant-..."

# For gpt/o-series models — set the OpenAI API key:
export OPENAI_API_KEY="sk-..."

# Alternatively, pin a specific runner with --runner to skip auto-detection:
actual adr-bot --runner anthropic-api
```

### NotLoggedIn

**Cause**: No valid Actual AI platform session — you have not run `actual login`, the stored credentials were cleared, or a token refresh failed. Raised by `actual advisor`, and by `actual whoami --check` when the auth server no longer accepts the sign-in. Signed out, `actual whoami` (with or without `--check`) reports "Not signed in to Actual AI" and exits 2. **Distinct from the runner-auth errors above** (`ClaudeNotAuthenticated` / `CodexNotAuthenticated` / `CursorNotAuthenticated`), which concern the coding-agent that `adr-bot` drives — not the platform.

**Display**: "Not signed in to Actual AI"

**Hint**: `actual login`

**Diagnosis**:
```bash
actual whoami   # no network; exit 2 and "Not signed in to Actual AI" when signed out
```

**Fix**:
```bash
actual login                 # browser OAuth; hand off to a human in non-interactive shells
actual login --org <org-id>  # multi-org accounts: pre-select an org
```

A token that has merely expired is refreshed transparently by `advisor`; `NotLoggedIn` means there is no usable session at all. See `platform-advisor.md` for the full OAuth flow and the non-interactive playbook.

### AdrAccessDenied

**Cause**: Actual AI refused an `actual adr` request with HTTP 403: the sign-in lacks the decision scopes, it belongs to another organization, or the member's role can't change decisions.

**Display**: "Actual AI refused the request (HTTP 403): <reason>"

**Hint**: The remedy for the reason: `actual login` to sign in again with the decision scopes or for the organization the decisions belong to, or asking an admin for a role that can change decisions.

**Fix**: Hand `actual login` to the user, since it's interactive, or have them ask an admin of their organization for the role.

### AdrRepoRequired

**Cause**: A signed-in `actual adr create` needs the checkout's repository in Actual AI and couldn't tell which one it is, for example because its first commit matches two repositories (an original and its fork) and no remote or `.actual/repo.json` picks one. The CLI adds a repository that isn't in Actual AI yet by itself, so this isn't a request to connect anything.

**Display**: "Couldn't tell which repository in Actual AI the decision belongs to: <reason>." (`create --all` says "the decisions belong to")

**Hint**: `Run \`actual repo add\` in the repository's checkout, or pass --repo owner/name`

**Fix**: Run `actual repo show` to see what the checkout matched. Ask the user which repository it is, then pass it as `--repo owner/name`, or, with their yes, run `actual repo link <id | owner/name>`, which writes `.actual/repo.json` for them to commit.

### AdrPathway

**Cause**: An `actual adr` command or flag the current pathway can't take. Signed out, the commands work on the files in `docs/adr/`, so the ones that need Actual AI are refused, such as `accept`, `unpublish` and `create --all`, and `create --status draft` on CLI versions without local draft support (including 0.26.0). Signed in, `create --deciders` is refused, since a decision in Actual AI has no Deciders line.

**Display**: Names the command or flag, why it needs the other pathway and what works instead, such as "`--file` sends a decision file to Actual AI, which needs `actual login`. Signed out, a file under docs/adr/ needs no sending: `actual adr check` checks it, and once it's normalized `actual adr refresh` (which the plugin's hooks run) writes its rule file."

**Fix**: Leave the command or flag out, or, when the user wants what only Actual AI does, hand `actual login` to them and run it after they sign in.

### ActualTokenRefused

**Cause**: `ACTUAL_TOKEN` is set but can't be used: it isn't an Actual access token, Actual AI turned it down as expired or revoked, the command would send it to a server other than Actual AI's, or Actual AI refused one request although the token still works. `actual auth create-token` also refuses while `ACTUAL_TOKEN` is set.

**Display**: The message is the remedy, such as "Your ACTUAL_TOKEN has expired or was revoked. On a computer signed in to the actual CLI, run `actual auth create-token --name <name> --scopes adr:query,adr:review` and replace ACTUAL_TOKEN with the new token. If you think it's still valid, run `actual whoami --check`.", "ACTUAL_TOKEN isn't an Actual access token. ...", "ACTUAL_TOKEN works only with Actual AI. Unset ACTUAL_API_URL (or --api-url), or unset ACTUAL_TOKEN to use another server." or "Actual AI refused this request, though your ACTUAL_TOKEN still works. Check that the token's organization is the one this command uses."

**Hint**: None. It replaces `NotLoggedIn`'s `actual login`, which can't help while `ACTUAL_TOKEN` is set.

**Fix**: Do what the message says. A new token is created on a computer where the user is signed in with `actual login`, so hand that step to the user. Never point `ACTUAL_API_URL` or `--api-url` somewhere else to get the token through: the CLI refuses on purpose to send it to any server but Actual AI's.

### OrgMismatch

**Cause**: Actual AI refused a request as cross-organization (HTTP 403): the sign-in belongs to one organization and the request targeted another, or the token carries no usable organization. Raised by `actual advisor`; by `actual repo` and the signed-in `actual adr` commands when Actual AI refuses to list the organization's connected repositories; and by `actual report-bug --send` when the sign-in can't report for its organization or no longer has access to it.

**Display**: "Advisor request denied (HTTP 403): this session is scoped to organization <org>, but you requested organization <org>.", "Advisor request denied: this session is not authorized for the requested organization (HTTP 403)." (also from `actual repo` and `actual adr`) or "Your sign-in can't report for this organization."

**Hint**: Names the sign-in that fixes it, such as `actual login --org <org>  (or drop --org to query <org>)`, `actual login  (for the correct organization)` or `actual login  (for your organization), then show the report again`.

**Fix**: Hand the `actual login` the `Fix:` line names to the user, since it's interactive, or drop the `--org` that targets another organization.

### NotAvailable

Returned by CLIs after 0.21.0.

**Cause**: The auth server doesn't offer the grant a command needs: `actual mint-token` on a server that doesn't issue service-account tokens yet, which app.actual.ai doesn't.

**Display**: "`actual mint-token` isn't available on Actual AI yet"

**Hint**: `On a computer where you're signed in, create a token with \`actual auth create-token --name <agent> --scopes <scopes>\`, then set it as ACTUAL_TOKEN`

**Fix**: Use a personal access token from `actual auth create-token` instead, created by the user on a computer where they're signed in.

### InvalidArgument

**Cause**: A command-line argument the command can't use: a file that isn't one it acts on, a flag value it doesn't know, or a missing argument. Raised by `actual adr normalize`, `actual report-bug`, and `actual rules brief`, `rules select` and `rules scope`.

**Display**: "Argument error: <what's wrong>", such as "Argument error: rules select needs a PLAN or at least one --file"

**Hint**: `Check the command's arguments; \`--help\` lists them`

**Fix**: Fix the argument the message names, using `actual <command> --help`. It isn't a config problem, so `config.yaml` has nothing to do with it.

### RepoNotFound

**Cause**: The `--repo` value named no repository the organization has connected: nothing matched, a short name matches repositories under more than one owner, or the organization has no connected repositories. Raised by `actual advisor` and the signed-in `actual adr` commands.

**Display**: Says which, and lists the repositories to choose from.

**Hint**: `Pass a connected repository name to --repo, or omit --repo to query the whole organization`

**Fix**: Pass one of the listed repositories as `--repo owner/name`, or leave `--repo` out.

### RepoChoice

**Cause**: `actual repo add` or `actual repo link` couldn't tell which repository is meant, such as a checkout whose first commit matches two repositories, or a `link` value that matches none.

**Display**: The reason and the command that settles it, such as "No repository in your organization matches <value>. Run `actual repo show` in its checkout to see its id, or `actual repo add` to add this checkout's repository."

**Hint**: None; the message names the command.

**Fix**: Run the command the message names, ask the user which repository it is, then pass it to `actual repo link <id | owner/name>`.

### BugReportChanged

**Cause**: `actual report-bug --send <id>` was given an id that the report built from its arguments no longer has: the arguments or the sign-in changed since the report was shown. Nothing was sent.

**Display**: "The report changed since it was shown, so nothing was sent"

**Hint**: `Run actual report-bug without --send to show the report again, then send that id`

**Fix**: Show the report to the user again without `--send`, and send the new id once they agree.

### NotInteractive

**Cause**: `actual check-override` was run without a person at a real terminal: no terminal is attached, or the process carries Claude Code's or Codex's markers, so it was started by an agent's shell or a settings hook. It records a person's decision to override a rule, so it refuses. Nothing was overridden.

**Display**: "check-override must be run interactively, from an ordinary terminal — not through a script, an agent's tool call, or a terminal Claude Code itself launched. ..." or "check-override --claude-hook was refused: ..."

**Hint**: None; the message is the remedy.

**Fix**: Don't retry it. An override is the user's choice: they type the plugin's override command as a message in the session, or run `actual check-override` from their own terminal.

### SelfUpdateRefused

**Cause**: `actual self-update` won't replace this copy of `actual`: no one is at a terminal to OK a package-manager upgrade, `CI` is set, `actual` itself started the command, it runs as root, another user owns the binary, it can't write the binary's folder, the copy isn't the package manager's global install, update checks are turned off or the config file couldn't load, there's no release build for the platform, or it was built from source.

**Display**: Says why, such as "actual self-update needs your OK before it runs Homebrew. Run it in your terminal, run actual self-update --yes to upgrade now, or upgrade with Homebrew yourself:", "actual self-update doesn't run under CI, and CI is set." or "Update checks are turned off, so actual self-update won't run."

**Hint**: How to upgrade instead, such as `Install a pinned release in the pipeline instead.`, `Run it from your own terminal.` or `cargo install -f --git https://github.com/actual-software/actual-cli actual-cli`

**Fix**: Nothing was changed. Upgrade the way the `Fix:` line says, or hand the upgrade to the user. `--yes` stands for the user's OK, so pass it only when they say to, and don't unset `CI` or rerun it another way to get past a refusal.

## Exit Code 3: Billing and API Errors

### CreditBalanceTooLow

**Cause**: The API account does not have sufficient credits for the requested operation.

**Hint**: Add credits at your provider's billing page or check your account quota.

**Diagnosis**: Check your account balance at the provider's dashboard (e.g., [Anthropic billing](https://console.anthropic.com/settings/billing) or [OpenAI billing](https://platform.openai.com/settings/organization/billing)).

**Fix**: Add credits. Consider using `--max-budget-usd` to control spending.

### ApiError

**Cause**: The API request failed (network error, invalid URL, authentication rejected by server).

**Hint**: Check your API URL, network connection, and credentials.

**Diagnosis**:
```bash
actual config show  # check api_url
curl -I <api_url>   # test connectivity
```

**Fix**: Verify `api_url` config, check network, ensure credentials are valid.

### ApiResponseError

**Cause**: The API returned an unexpected response (malformed JSON, unexpected status code).

**Hint**: This may be a transient issue. Try again later. If persistent, check the API status page.

**Diagnosis**: Run with `--verbose` and `--show-errors` for detailed error output.

**Fix**: Retry. If persistent, check the API provider's status page.

### ServiceUnavailable

**Cause**: The Actual AI API returned HTTP 503, indicating it is temporarily updating or unavailable.

**Behavior**: The CLI automatically retries 3 times with increasing delays (10s, 30s, 60s), showing live TUI messages during each wait ("Actual AI API is updating — retrying in Xs (N/3)..."). If all retries fail, the error is surfaced as a graceful message.

**Display**: "Actual AI API is being updated and will be available shortly"

**Fix**: Wait a few minutes and re-run. This is a transient condition during API deployments.

### Advisor & Platform API Errors

The `login` and `advisor` commands surface the generic `ApiError` / `ApiResponseError` (exit 3) above, but with platform-specific causes worth calling out:

- **`HTTP 404` from `advisor` ("failed to parse error response")** — the command is pointed at the wrong base URL (e.g. the built-in prod default instead of your intended local/staging endpoint), so the path does not exist and the response body is not the expected error shape. **Fix**: set `ACTUAL_API_URL` or pass `--api-url` (see `platform-advisor.md` → Endpoint Configuration).
- **`HTTP 400` on `org_id` from `advisor`** — the advisor requires a UUID `org_id`; if the signed-in org id is not a UUID, the request is rejected. **Fix**: pass `--org <uuid>`.
- **`HTTP 401`** — surfaced as `NotLoggedIn` (run `actual login`), not as `ApiError`.

These paths are reachable only by the platform commands; `adr-bot`'s `ApiError` / `ApiResponseError` come from the runner/tailoring API instead.

### AdrCreateUnconfirmed

**Cause**: A signed-in `actual adr create` reached Actual AI, but no answer came back, so the decision may have been saved. The CLI never retries it.

**Display**: "The save request was sent, but no answer came back (<error>). The decision may have been saved."

**Hint**: `actual adr list  (look for the decision in this repository's list before you run create again)`

**Fix**: Look for the decision with `actual adr list` before running `create` again. `create --all` stops at that file and lists the files after it under `not_sent`.

### AdrNotFound

**Cause**: No decision has the id given. Signed in, none of the organization's decisions has it; signed out, no file under `docs/adr/` names it in its header. `update` raises it too for a policy id the decision doesn't have.

**Display**: "No decision in your organization has the id <id>.", "No decision file under docs/adr/ has the id <id>." or "Decision <id> has no policy <policy id>; ..."

**Hint**: `actual adr list  (it prints each decision's id)`

**Fix**: Take the decision's id from `actual adr list` and its policy ids from `actual adr show <id>`.

### AdrNotAllowed

**Cause**: The decision's state doesn't allow the change, so nothing was sent or written: publishing a decision that's already active, restoring one that isn't archived, changing an archived one, or signed out, updating a file that isn't accepted or that holds text `update` would drop, or publishing a superseded, deprecated, rejected, retired, obsolete, declined, abandoned or superceded file.

**Display**: What the state allows, such as "Only a draft can be published; this decision is active." or "An archived decision can't be changed; `actual adr restore <id>` brings it back first."

**Fix**: For a superseded, deprecated, rejected, retired, obsolete, declined, abandoned or superceded decision, don't offer to bring it back; do it only when the user asks for it. Otherwise, run what the message names first, such as `actual adr restore <id>` or `actual adr publish <id>`, once the user agrees, or leave the decision as it is. For a file `update` won't write back, edit the file itself; the next `actual adr refresh` brings its rule file in step.

### AdrNotSaved

**Cause**: A signed-in `actual adr create` stopped before Actual AI saved anything: the save couldn't reach Actual AI, or the read of the repository's decisions before it failed.

**Display**: "Could not reach Actual AI, so the decision was not saved: <error>" or "Couldn't read the repository's decisions, so nothing was sent: <error>"

**Fix**: Nothing was saved. Check the network and the sign-in (`actual whoami`), then run the command again.

### AdrPublishUnconfirmed

**Cause**: A signed-in `actual adr publish` of a decision Actual AI grouped was answered, but the decision read back afterwards isn't active, or couldn't be read. Actual AI answers success for a group's publish even when it changed nothing, so the CLI reads it back.

**Display**: "Actual AI answered the publish, but <id> isn't active when read back, so it wasn't published. Run `actual adr show <id>` to see its state." or "... but reading <id> back failed (<error>), so it isn't known whether it was published. ..."

**Fix**: Run the `actual adr show <id>` the message names before publishing again, and tell the user what state the decision is in.

### BugReportNotSent

**Cause**: `actual report-bug --send` didn't send the report: too many reports right now, an installation that takes no reports, or a failure on the way.

**Display**: The message says what to do, such as "Too many reports right now. Wait <n> minutes, then send it again.", "Bug reports can't be sent from this installation. Contact your Actual admin." or "Couldn't reach Actual. Check your connection, then send it again."

**Fix**: Do what the message says, such as wait the minutes it names before sending again.

## Exit Code 1: General Runtime Errors

### RunnerFailed

**Cause**: The runner process exited with a non-zero status.

**Display**: `Runner failed: {message}\nstderr: {stderr}` — stderr output from the subprocess is shown inline.

**Hint**: Check the error details above. For subprocess runners, re-run with --verbose for more output.

**Diagnosis**:
```bash
actual adr-bot --verbose --show-errors  # get detailed output
# stderr from the runner subprocess is now included in the error message
```

**Fix**: Depends on the runner's error message. Common causes: model not available, rate limiting, context too large.

### RunnerOutputParse

**Cause**: The runner produced output that could not be parsed by the CLI.

**Hint**: The model may not be compatible with the runner or may have produced malformed output.

**Diagnosis**: Run with `--verbose` to see raw runner output.

**Fix**: Try a different model. Check `actual models` for known-compatible models.

### RunnerTimeout

**Cause**: The runner did not complete within `invocation_timeout_secs` (default: 600 seconds).

**Hint**: Increase the timeout or use a faster model.

**Diagnosis**:
```bash
actual config show  # check invocation_timeout_secs
```

**Fix**:
```bash
actual config set invocation_timeout_secs 1200  # double the timeout
```

### ConfigError

**Cause**: The configuration file has invalid YAML syntax or invalid values.

**Hint**: Check the config file for syntax errors.

**Diagnosis**:
```bash
actual config path   # find the config file
actual config show   # attempt to parse and display
```

**Fix**: Edit the config file to fix YAML syntax. Or reset:
```bash
# View the file
cat "$(actual config path)"
# Fix the YAML syntax, or delete to reset to defaults
```

### AnalysisEmpty

**Cause**: The analysis step produced no results, usually because the project path is empty or doesn't contain recognizable code.

**Hint**: Check that you're running in the correct directory and that the repo has code content.

**Diagnosis**:
```bash
pwd
ls -la
git log --oneline -5  # verify repo has commits
```

**Fix**: Ensure you're in the right directory. If using `--project`, verify the path exists.

### TailoringValidationError

**Cause**: The tailored output failed validation checks (e.g., the AI produced structurally invalid output).

**Hint**: Retry the sync. If persistent, use `--no-tailor` to skip AI tailoring.

**Fix**:
```bash
# Retry
actual adr-bot
# Or skip tailoring
actual adr-bot --no-tailor
```

### InternalError

**Cause**: An unexpected internal error occurred. This is likely a bug.

**Fix**: Report the error with reproduction steps.

### TerminalIOError

**Cause**: Failed to read from or write to the terminal (e.g., pipe closed, terminal capabilities missing).

**Fix**: Ensure you're running in a proper terminal. Try `--no-tui` to disable TUI mode.

### AdrInvalid

**Cause**: A decision failed a check before it could be saved: the save check `actual adr create` runs on the machine, a `--policy` or `--level` value that doesn't parse, a blank `update --title` or policy statement, or Actual AI's refusal of the content as it saves.

**Display**: "The decision can't be saved: <reason>", with one reason per line when there are several, such as "Add at least one policy."

**Fix**: Fix each reason in the flags or the file, then run the command again. Nothing was written or sent.

### AdrCheckFailed

**Cause**: `actual adr check` found decision files that fail the save check, or `actual adr create --all` didn't save a file. The report printed before the error names each file and why.

**Display**: "<n> of <m> decision files failed the check" from `check`, or "<n> of <m> decision files weren't saved" from `create --all`

**Fix**: Fix each failing file and run `actual adr check` again. After `create --all`, `not_saved` in its `--json` gives each file's reason.

### AdrDuplicate

**Cause**: Signed in, `actual adr create` found decisions in the repository that look like the one it was about to send, or the file it was given is already a decision in Actual AI, so it sent nothing. From CLI 0.23.0, the `create` that writes into `docs/adr/` (signed out, or signed in when the checkout's repository isn't in Actual AI) found decision docs there that look like the new one, so it wrote nothing.

**Display**: "This decision looks like one the repository already has, so nothing was sent:" followed by each look-alike's id and title, or "This file is already decision <id> in Actual AI (...), so nothing was sent." Writing into `docs/adr/`: "This decision looks like one already under docs/adr/, so nothing was written:" ("looks like some" when it names several) followed by each look-alike's path and title

**Hint**: `Run the same command with --allow-duplicate to save it anyway`, or `actual adr show <id>` for a file already saved. Writing into `docs/adr/`: `Run the same command with --allow-duplicate to write it anyway`

**Fix**: Show the user the decision it names (`actual adr show <id>`, or the file it names under `docs/adr/`). Update that one instead, or pass `--allow-duplicate` only when the user wants both.

### SelfUpdateFailed

**Cause**: `actual self-update` didn't upgrade `actual`: it couldn't find the running binary, the latest release or its lock, the download failed its signature or checksum check, it couldn't run the package manager, or the package manager finished but `actual` is still the old version or didn't report one.

**Display**: Says what failed, such as "Couldn't find the latest release: the npm registry didn't answer." or "<manager> finished, but <path> is still actual <version>: ..."

**Hint**: Most of the time, such as `Try again later.`, `Run actual --version to check it.` or `Report it at https://github.com/actual-software/actual-cli/security` when the download failed verification.

**Fix**: A failed verification is a security report, not something to work around: tell the user and don't install the download another way. Otherwise do what the `Fix:` line says, and check the version with `actual --version`.

### Sec1KeyUnsupported

**Cause**: A private key was given in SEC1 form (`BEGIN EC PRIVATE KEY`), which the token signer can't load; it reads PKCS#1 and PKCS#8 only.

**Display**: "SEC1 EC private key ('BEGIN EC PRIVATE KEY'); PKCS#8 is required"

**Hint**: `openssl pkcs8 -topk8 -nocrypt -in <key.pem> -out <key.pk8.pem>`

**Fix**: Convert the key with that command and pass the new file. It's the same key pair, so its registered public key and `--kid` stay as they are.

### PlanNotConforming

**Cause**: Not a failure. `actual plan-check` run directly (without `--claude-hook`) judged the plan and found at least one rule it conflicts with, and exits 1 the way a linter does. With `--claude-hook`, the plugin's plan gate gets a deny as JSON and exit 0 instead, so the gate never sees this.

**Display**: "plan does not conform: <rule id>: <reason>", with each conflicting rule separated by `; `

**Fix**: Change the plan to follow each rule it names, then check again. Don't run `actual check-override`: overriding a rule is the user's choice, and only they can run it (see [NotInteractive](#notinteractive)).

### ImplNotConforming

**Cause**: Not a failure. `actual impl-check` run directly (without `--claude-hook`) judged the diff and found at least one rule it conflicts with, and exits 1 the way a linter does. With `--claude-hook`, the plugin's implementation gate gets a deny as JSON and exit 0 instead.

**Display**: "implementation does not conform: <rule id>: <reason>", with each conflicting rule separated by `; `

**Fix**: Change the code to follow each rule it names, then check again. As for [PlanNotConforming](#plannotconforming), an override is the user's choice.

## Exit Code 4: User Cancelled

### UserCancelled

**Cause**: The user cancelled the operation (e.g., declined a confirmation prompt).

This is not an error. No action needed.

## Exit Code 5: I/O Errors

### IoError

**Cause**: A file I/O operation failed (read, write, create directory).

**Hint**: Check file permissions and available disk space.

**Diagnosis**:
```bash
# Check permissions on output file location
ls -la CLAUDE.md 2>/dev/null || echo "File does not exist"
ls -la . | head -5  # check directory permissions
df -h .  # check disk space
```

**Fix**: Fix file permissions or free disk space.

## Exit Codes That Vary

These errors exit with a code another program chose, so match them on the command and the message, not on the code alone.

### SelfUpdateToolFailed

**Cause**: The Homebrew, npm, bun or pnpm command `actual self-update` ran to upgrade `actual` failed.

**Exit code**: That command's own exit status, or 1 when a signal stopped it.

**Display**: "<command> failed, so actual wasn't upgraded." ("was stopped" in place of "failed" when a signal stopped it)

**Hint**: `Fix the problem it reported above, then run actual self-update again.`

**Fix**: Read what the package manager printed above the error, fix that, then run `actual self-update` again.

### PluginUpdate

**Cause**: `actual plugin update` couldn't update the plugin: Claude Code or Codex isn't installed or on the PATH, neither has the Actual plugin installed, the agent couldn't be run, or the agent's own update command failed.

**Exit code**: 2 when the agent or the plugin isn't found, 1 when the agent couldn't be run, otherwise the agent command's own exit status (1 when a signal stopped it).

**Display**: "Couldn't find Claude Code or Codex on your PATH.", "Neither Claude Code nor Codex has the Actual plugin installed.", "Couldn't run <agent>: <error>" or "<agent> <command> failed, so the Actual plugin in <agent> wasn't updated."

**Hint**: `See https://github.com/actual-software/actual-plugin to install it.` when no agent has the plugin, `Fix the problem it reported above, then try again.` when the agent's command failed, otherwise none.

**Fix**: Install the plugin, or fix what the agent printed, then run `actual plugin update` again.

### Reported

**Cause**: Not a failure. The command already printed what happened, as a status rather than an error, and exits with a code a script can tell apart. In 0.21.0 only `actual whoami` does this, when no one is signed in.

**Exit code**: The command's own; `actual whoami` signed out exits 2.

**Display**: No error panel. `actual whoami` prints "Not signed in to Actual AI. Signed out, `actual adr` works on the decision files under docs/adr/ and the checks run as usual; `actual login` signs in."

**Fix**: None needed. Signed out is a mode: `actual adr` and the checks work on the files in the repository. Hand `actual login` to the user only when they want what needs Actual AI.

## Exit Code 78: Unsupported Version

### Unsupported version

Not an `ActualError`, so it has no error panel and the drift check doesn't track it.

**Cause**: This copy of `actual` is a release older than the oldest one still supported, or a plugin hook started it from an Actual plugin older than the CLI accepts. `actual self-update`, `actual plugin update` and `actual --version` always run.

**Display**: `actual <version> is no longer supported (minimum <version>). Run "actual self-update", then try again.` or `Your Actual plugin <version> is too old for actual <version>. Run "actual plugin update", then restart Claude Code.` (in Codex, start a new thread instead of restarting)

**Fix**: Run what the message names, `actual self-update` or `actual plugin update`, then try again. A build from source only warns.

## Not in This Catalog

The CLI defines these errors, but a user never sees them as an exit code, so they have no entry above:

- `SemgrepNotFound`: never returned. `actual adr-bot` warns and carries on without semgrep.
- `RuleRankInvalid`: handled inside the rule ranking, which falls back to its first pass. It shows as a "Stage 2: failed" line, not as an exit code.
- `RuleCheckInvalid`: retried, then reported as "Could not check" with exit 0, and the plugin's checks let the turn through.

## Diagnosis Pattern

When encountering any error, follow this pattern:

1. **Match**: Identify the error from the CLI output. The CLI prints its message and, for some errors, a `Fix:` line, never the error's name, so match on the exit code and the message, which an entry's **Display** line quotes
2. **Look up**: Find the error in this catalog (use the summary table)
3. **Diagnose**: Run the diagnosis commands listed for that error
4. **Fix**: Apply the fix
5. **Verify**: Re-run the command that failed to confirm the fix worked

For comprehensive environment checks, run `actual doctor`. With no CLI, or one
from before `doctor`, the skill's `scripts/diagnose.sh` says what to install:
```bash
actual doctor
```
