#!/usr/bin/env python3
"""Run one coding task as two arms with Claude Code and compare them.

Each arm runs `claude -p` in its own scratch copy of the repository's HEAD,
with the Actual.AI plugin loaded and set by its own switches: a folder of
rule files (ACTUAL_RULES_DIR) or no ADRs (ACTUAL_HOOKS=off). The Actual CLI
runs signed out in each arm's own config folder. The report counts tokens,
turns and time the way Actual's demo bakeoff counted them, with each arm's
cost.

Commands: preflight, plan, start, status, wait, report, stop.
Standard library only. Python 3.9 or later, on Linux or macOS.
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

DEFAULT_STOP_USD = 15.0
# What one pair has cost on a mid-size task in earlier measured runs; only
# the estimate uses it, and a repository's own finished pairs replace it.
DEFAULT_TYPICAL_PAIR_USD = 12.0
DEFAULT_TIME_LIMIT_MIN = 40
# The arms' Actual CLI gets an address nothing listens on, so a signed-out
# arm can't reach Actual AI even by accident.
CLOSED_API_URL = "http://127.0.0.1:9"
INSTALLED_PLUGIN_IDS = ("actual@actual-ai", "actual-cli@actual-cli-skills")
DISALLOWED_TOOLS = ("WebFetch", "WebSearch", "Skill")
ARM_LABELS = ("A", "B")
MINUS = "−"
POLL_SECONDS = 2.0

# The arm's environment starts from these names and nothing else, so a
# token for GitHub or Actual AI in the caller's shell never reaches an arm.
PASS_NAMES = {
    "PATH", "HOME", "USER", "LOGNAME", "SHELL", "LANG", "TMPDIR", "TZ",
    "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY",
    "http_proxy", "https_proxy", "no_proxy", "all_proxy",
    "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS", "REQUESTS_CA_BUNDLE",
    "CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK",
    "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
    "CLAUDE_CODE_ENABLE_FUNCTION_HOOKS", "CLOUD_ML_REGION",
    "GOOGLE_APPLICATION_CREDENTIALS", "GOOGLE_CLOUD_PROJECT",
}
PASS_PREFIXES = ("LC_", "ANTHROPIC_", "AWS_", "VERTEX_REGION_")


class EvalError(Exception):
    pass


# ---------------------------------------------------------------- utilities


def now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(value: str | None) -> float | None:
    if not value:
        return None
    try:
        stamp = datetime.datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        return None
    return stamp.replace(tzinfo=datetime.timezone.utc).timestamp()


def write_json(path: Path, data) -> None:
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def read_json(path: Path, default=None):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def read_jsonl(path: Path) -> list:
    rows = []
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                try:
                    row = json.loads(line)
                except ValueError:
                    continue  # a line still being written
                if isinstance(row, dict):
                    rows.append(row)
    except OSError:
        pass
    return rows


def run(cmd: list, cwd: Path | None = None, env: dict | None = None, check: bool = True) -> str:
    proc = subprocess.run(
        cmd, cwd=str(cwd) if cwd else None, env=env, stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    if check and proc.returncode != 0:
        raise EvalError(f"{' '.join(cmd[:3])} failed: {proc.stderr.strip()[:300]}")
    return proc.stdout.strip()


def tool_version(binary: str | None) -> str | None:
    if not binary:
        return None
    try:
        out = run([binary, "--version"], check=False)
    except OSError:
        return None
    match = re.search(r"\d+\.\d+\.\d+", out)
    return match.group(0) if match else None


def version_key(text: str) -> tuple:
    return tuple(int(part) for part in re.findall(r"\d+", text)[:3])


def is_rule_file(path: Path) -> bool:
    # The plugin's own count: a top-level *.md in any case, a regular file
    # and not a symlink, and not a file named just ".md".
    name = path.name.lower()
    return name.endswith(".md") and name != ".md" and path.is_file() and not path.is_symlink()


def rule_files(folder: Path) -> list:
    if not folder.is_dir():
        return []
    return sorted(p for p in folder.iterdir() if is_rule_file(p))


def rules_digest(files: list) -> str:
    digest = hashlib.sha256()
    for path in files:
        digest.update(path.name.encode("utf-8") + b"\0")
        digest.update(path.read_bytes() + b"\0")
    return digest.hexdigest()[:12]


def first_line(text: str, limit: int = 100) -> str:
    line = text.strip().splitlines()[0].strip()
    if len(line) <= limit:
        return line
    return line[:limit].rsplit(" ", 1)[0].rstrip(",.;:") + "\u2026"


def slugify(text: str, words: int = 4) -> str:
    parts = re.findall(r"[a-z0-9]+", text.lower())
    return "-".join(parts[:words])[:40].strip("-") or "task"


def pid_alive(pid: int | None) -> bool:
    if not pid:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


# ------------------------------------------------- counting, the bakeoff way


def usage_tokens(usage: dict | None) -> int:
    """Input, output, cache reads and cache writes for one message's usage."""
    if not usage:
        return 0
    creation = usage.get("cache_creation") or {}
    cache_write = (creation.get("ephemeral_5m_input_tokens") or 0) + (
        creation.get("ephemeral_1h_input_tokens") or 0)
    if not cache_write and "cache_creation_input_tokens" in usage:
        cache_write = usage.get("cache_creation_input_tokens") or 0
    return int((usage.get("input_tokens") or 0) + (usage.get("output_tokens") or 0)
               + (usage.get("cache_read_input_tokens") or 0) + cache_write)


def turn_events(stream: list) -> dict:
    """Turn a Claude Code stream-json run into turn events as the bakeoff did.

    Consecutive assistant lines with one message id form one turn whose usage
    is the last line's. A user line (a tool result or a subagent's prompt)
    ends that turn and is a turn of its own. Subagent messages count too.
    """
    events = []
    pending = None
    init = None
    result = None

    def flush():
        nonlocal pending
        if pending is not None:
            events.append({"role": "assistant", "tokens": usage_tokens(pending["usage"]),
                           "content": pending["content"]})
            pending = None

    for row in stream:
        kind = row.get("type")
        if kind == "system" and row.get("subtype") == "init":
            init = row
        elif kind == "assistant":
            message = row.get("message") or {}
            message_id = message.get("id") or ""
            if pending is not None and pending["id"] != message_id:
                flush()
            if pending is None:
                pending = {"id": message_id, "content": [], "usage": None}
            pending["content"].extend(message.get("content") or [])
            if message.get("usage"):
                pending["usage"] = message["usage"]
        elif kind == "user":
            flush()
            content = (row.get("message") or {}).get("content") or []
            events.append({"role": "user", "tokens": 0,
                           "content": content if isinstance(content, list) else []})
        elif kind == "result":
            flush()
            result = row
    flush()
    return {"events": events, "init": init, "result": result}


def stream_metrics(stream: list) -> dict:
    parsed = turn_events(stream)
    events, result, init = parsed["events"], parsed["result"], parsed["init"] or {}
    metrics = {
        "turns": len(events),
        "tokens": sum(e["tokens"] for e in events),
        "model": init.get("model"),
        "claude_code_version": init.get("claude_code_version"),
        "finished": result is not None,
    }
    if result is not None:
        metrics.update({
            "time_ms": result.get("duration_ms"),
            "cost_usd": result.get("total_cost_usd"),
            "result_subtype": result.get("subtype"),
            "is_error": bool(result.get("is_error")),
        })
    return metrics


def pct(value, base) -> int | None:
    """Whole-percent change of value against base, rounded as Python rounds."""
    if value is None or base is None or not base:
        return None
    return round((value - base) / base * 100)


def classify(tokens_pct, turns_pct, tangents_base, tangents_other) -> str:
    """The bakeoff's rule for 'other' against 'base': win, loss, tie or incomplete."""
    if tokens_pct is None or turns_pct is None:
        return "incomplete"
    tangents_worse = (tangents_base is not None and tangents_other is not None
                      and tangents_other > tangents_base)
    improved = tokens_pct < 0 and turns_pct < 0
    regressed = tokens_pct > 0 or turns_pct > 0 or tangents_worse
    if improved and not tangents_worse:
        return "win"
    if regressed:
        return "loss"
    return "tie"


# ------------------------------------------------------------ presentation


def fmt_int(value) -> str:
    return "–" if value is None else f"{int(value):,}"


def fmt_k(value) -> str:
    if value is None:
        return "–"
    return f"{value / 1_000_000:.1f}M" if value >= 1_000_000 else f"{round(value / 1000)}k"


def fmt_usd(value) -> str:
    if value is None:
        return "–"
    return f"${value:.0f}" if float(value).is_integer() else f"${value:.2f}"


def fmt_duration(ms) -> str:
    if ms is None:
        return "–"
    seconds = int(round(ms / 1000))
    if seconds < 60:
        return f"{seconds}s"
    minutes, seconds = divmod(seconds, 60)
    if minutes < 60:
        return f"{minutes}m {seconds:02d}s"
    hours, minutes = divmod(minutes, 60)
    return f"{hours}h {minutes:02d}m"


def fmt_pct(value) -> str:
    if value is None:
        return "–"
    if value < 0:
        return f"{MINUS}{abs(value)}%"
    return f"+{value}%" if value > 0 else "0%"


def runs_phrase(runs: int) -> str:
    return "a first read from one run per arm" if runs == 1 else f"medians of {runs} runs per arm"


def arm_display(arm: dict) -> str:
    return "no ADRs" if arm["kind"] == "none" else arm["display"]


# -------------------------------------------------------------- the repo


def repo_info(path: Path) -> dict:
    root = Path(run(["git", "-C", str(path), "rev-parse", "--show-toplevel"])).resolve()
    head = run(["git", "-C", str(root), "rev-parse", "HEAD"])
    dirty = bool(run(["git", "-C", str(root), "status", "--porcelain", "--untracked-files=no"], check=False))
    return {"root": str(root), "name": root.name, "head": head, "short": head[:7], "dirty": dirty}


def find_plugin_root() -> Path | None:
    here = Path(__file__).resolve()
    if len(here.parents) > 3:
        candidate = here.parents[3]  # <root>/skills/adr-eval/scripts/adr_eval.py
        if (candidate / ".claude-plugin" / "plugin.json").is_file() and (candidate / "hooks" / "hooks.json").is_file():
            return candidate
    config = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    cached = [p.parent.parent for p in (config / "plugins" / "cache" / "actual-ai" / "actual").glob("*/hooks/hooks.json")]
    if not cached:
        return None
    return max(cached, key=lambda p: version_key(p.name))


def plugin_version(root: Path | None) -> str | None:
    if root is None:
        return None
    return (read_json(root / ".claude-plugin" / "plugin.json", {}) or {}).get("version")


def resolve_arm(label: str, spec: str, root: Path) -> dict:
    spec = spec.strip()
    if spec.lower() in ("none", "no", "off", "no-adrs"):
        return {"label": label, "kind": "none", "spec": "none", "display": "no ADRs"}
    folder = root / ".actual" / "rules" if spec.lower() in ("repo", "this") else Path(os.path.expanduser(spec))
    if not folder.is_absolute():
        folder = root / folder
    folder = folder.resolve()
    files = rule_files(folder)
    if not files:
        raise EvalError(f"arm {label}: {folder} holds no rule files (top-level .md files, as .actual/rules does)")
    try:
        display = str(folder.relative_to(root))
    except ValueError:
        display = str(folder)
    return {"label": label, "kind": "rules", "spec": spec, "path": str(folder), "display": display,
            "count": len(files), "digest": rules_digest(files)}


def past_pair_costs(root: Path, model: str | None) -> list:
    costs = []
    for results in sorted((root / ".actual" / "evals").glob("*/results.json")):
        data = read_json(results, {}) or {}
        if model and data.get("model") not in (None, model):
            continue
        for pair in data.get("pairs", []):
            if pair.get("cost_usd") is not None and pair.get("complete"):
                costs.append(pair["cost_usd"])
    return costs


def build_plan(args) -> dict:
    root = Path(repo_info(Path(args.repo))["root"])
    repo = repo_info(root)
    task_text = Path(args.task_file).read_text(encoding="utf-8").strip()
    if not task_text:
        raise EvalError("the task file is empty")
    arms = [resolve_arm("A", args.a, root), resolve_arm("B", args.b, root)]
    runs = max(1, int(args.runs))
    stop = float(args.stop)
    history = past_pair_costs(root, args.model)
    typical = statistics.median(history) if history else DEFAULT_TYPICAL_PAIR_USD
    claude = shutil.which("claude")
    plugin_root = find_plugin_root()
    return {
        "repo": repo,
        "task": task_text,
        "task_line": first_line(task_text),
        "arms": arms,
        "runs": runs,
        "stop_per_pair_usd": stop,
        "arm_budget_usd": round(stop / 2, 2),
        "time_limit_min": int(args.time_limit),
        "model": args.model,
        "estimate": {
            "pair_usd": round(typical, 2),
            "source": "this repository's finished pairs" if history else "earlier measured pairs",
            "one_run": {"about_usd": round(typical, 2), "stop_usd": stop},
            "three_runs": {"about_usd": round(typical * 3, 2), "stop_usd": stop * 3},
            "this_run": {"about_usd": round(typical * runs, 2), "stop_usd": stop * runs},
        },
        "claude": {"path": claude, "version": tool_version(claude)},
        "actual": {"path": shutil.which("actual"), "version": tool_version(shutil.which("actual"))},
        "plugin": {"root": str(plugin_root) if plugin_root else None, "version": plugin_version(plugin_root)},
    }


def plan_problems(plan: dict) -> list:
    problems = []
    if not plan["claude"]["path"]:
        problems.append("Claude Code (`claude`) isn't on PATH; it runs both arms.")
    if not plan["plugin"]["root"]:
        problems.append("No copy of the Actual.AI plugin with its hooks was found to load into the arms.")
    if any(a["kind"] == "rules" for a in plan["arms"]) and not plan["actual"]["path"]:
        problems.append("The Actual CLI (`actual`) isn't on PATH; an arm with ADRs needs it for the plugin's checks.")
    if sys.platform.startswith("win"):
        problems.append("Arms run on Linux and macOS only.")
    return problems


def plan_text(plan: dict) -> str:
    arms = plan["arms"]
    same = [f"Claude Code {plan['claude']['version'] or ''}".strip(),
            plan["model"] or "its default model", "the default filter",
            f"{plan['repo']['name']} at {plan['repo']['short']}"]
    runs = plan["runs"]
    est = plan["estimate"]["this_run"]
    lines = ["Here's the experiment. Nothing has run yet.", ""]
    rows = [("Task", plan["task_line"])]
    for arm in arms:
        if arm["kind"] == "none":
            rows.append((f"Arm {arm['label']}", "no ADRs (the plugin's hooks off)"))
        else:
            rows.append((f"Arm {arm['label']}", f"{arm['display']} ({arm['count']} ADRs)"))
    rows.append(("Same in both", ", ".join(same)))
    rows.append(("Runs", "one per arm: a first read, not a result to quote" if runs == 1
                 else f"{runs} per arm, for a result you'll share"))
    rows.append(("Estimate", f"about {fmt_usd(est['about_usd'])} on your own model account, "
                             f"stopped at {fmt_usd(est['stop_usd'])}"))
    lines += [f"    {name:<13} {value}" for name, value in rows]
    if arms[0].get("digest") and arms[0].get("digest") == arms[1].get("digest"):
        lines += ["", "    Both arms get the same ADRs, so this measures the run-to-run noise."]
    if plan["repo"]["dirty"]:
        lines += ["", "    The copies are of the last commit; uncommitted changes aren't in them."]
    return "\n".join(lines)


# ------------------------------------------------------------- the arms


def arm_env(base: dict, arm: dict, paths: dict) -> dict:
    env = {k: v for k, v in base.items() if k in PASS_NAMES or k.startswith(PASS_PREFIXES)}
    env.update({
        "TERM": "dumb",
        "DISABLE_AUTOUPDATER": "1",
        "ACTUAL_CONFIG_DIR": paths["actual_config"],
        "ACTUAL_HOOK_CACHE_DIR": paths["hook_cache"],
        "ACTUAL_NO_TELEMETRY": "1",
        "ACTUAL_NO_UPDATE_CHECK": "1",
        "ACTUAL_ADR_REFRESH": "off",
        "ACTUAL_UNATTENDED": "on",
        "ACTUAL_OVERRIDE_DIALOG": "off",
        "GIT_CONFIG_GLOBAL": paths["gitconfig"],
        "GIT_CONFIG_NOSYSTEM": "1",
    })
    if arm["kind"] == "none":
        env["ACTUAL_HOOKS"] = "off"
    else:
        env["ACTUAL_HOOKS"] = "on"
        env["ACTUAL_RULES_DIR"] = paths["rules"]
    return env


def arm_command(claude: str, plan: dict, paths: dict, session_id: str) -> list:
    cmd = [claude, "-p", "--output-format", "stream-json", "--verbose",
           "--include-hook-events", "--permission-mode", "bypassPermissions",
           "--setting-sources", "project,local", "--strict-mcp-config",
           "--disallowedTools", *DISALLOWED_TOOLS,
           "--max-budget-usd", f"{plan['arm_budget_usd']:g}",
           "--plugin-dir", plan["plugin"]["root"], "--session-id", session_id]
    if plan["model"]:
        cmd += ["--model", plan["model"]]
    return cmd


def instruction_files_above(path: Path) -> list:
    config = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    found = [str(config / "CLAUDE.md"), str(Path.home() / ".claude" / "CLAUDE.md")]
    for parent in path.parents:
        for name in ("CLAUDE.md", "AGENTS.md", "CLAUDE.local.md", ".claude/CLAUDE.md"):
            if (parent / name).exists():
                found.append(str(parent / name))
    return list(dict.fromkeys(found))


def write_local_settings(copy: Path) -> None:
    settings_path = copy / ".claude" / "settings.local.json"
    settings_path.parent.mkdir(parents=True, exist_ok=True)
    settings = read_json(settings_path, {}) if settings_path.exists() else {}
    if not isinstance(settings, dict):
        settings = {}
    plugins = settings.get("enabledPlugins") if isinstance(settings.get("enabledPlugins"), dict) else {}
    plugins.update({pid: False for pid in INSTALLED_PLUGIN_IDS})
    settings["enabledPlugins"] = plugins
    excludes = settings.get("claudeMdExcludes") if isinstance(settings.get("claudeMdExcludes"), list) else []
    settings["claudeMdExcludes"] = list(dict.fromkeys(excludes + instruction_files_above(copy)))
    settings_path.write_text(json.dumps(settings, indent=2) + "\n", encoding="utf-8")


def remove_adr_files(copy: Path) -> dict:
    removed = {}
    adr_docs = copy / "docs" / "adr"
    if adr_docs.is_dir():
        removed["docs/adr"] = sum(1 for p in adr_docs.rglob("*") if p.is_file())
        shutil.rmtree(adr_docs)
    for dirpath, dirnames, _ in os.walk(copy):
        dirnames[:] = [d for d in dirnames if d not in (".git", "node_modules")]
        rules = Path(dirpath) / ".actual" / "rules"
        if ".actual" in dirnames and rules.is_dir():
            rel = str(rules.relative_to(copy))
            removed[rel] = sum(1 for p in rules.rglob("*") if p.is_file())
            shutil.rmtree(rules)
    return removed


def copy_git_env(gitconfig: str) -> dict:
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update({"GIT_CONFIG_GLOBAL": gitconfig, "GIT_CONFIG_NOSYSTEM": "1"})
    return env


def make_copy(root: Path, head: str, copy: Path, git_env: dict) -> dict:
    copy.mkdir(parents=True)
    archive = subprocess.Popen(["git", "-C", str(root), "archive", "--format=tar", head],
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    untar = subprocess.run(["tar", "-x", "-f", "-", "-C", str(copy)], stdin=archive.stdout,
                           stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    archive.stdout.close()
    archive.wait()
    if archive.returncode != 0 or untar.returncode != 0:
        raise EvalError(f"copying {root.name} at {head[:7]} failed")
    removed = remove_adr_files(copy)
    write_local_settings(copy)
    run(["git", "init", "-q"], cwd=copy, env=git_env)
    run(["git", "symbolic-ref", "HEAD", "refs/heads/main"], cwd=copy, env=git_env)
    (copy / ".git" / "info").mkdir(exist_ok=True)
    with open(copy / ".git" / "info" / "exclude", "a", encoding="utf-8") as handle:
        handle.write(".claude/settings.local.json\n")
    run(["git", "add", "-A"], cwd=copy, env=git_env)
    commit_env = dict(git_env, GIT_AUTHOR_DATE="2000-01-01T00:00:00Z", GIT_COMMITTER_DATE="2000-01-01T00:00:00Z")
    run(["git", "commit", "-q", "--no-verify", "--allow-empty", "-m", "Base"], cwd=copy, env=commit_env)
    return {"removed": removed, "base": run(["git", "rev-parse", "HEAD"], cwd=copy, env=git_env)}


def prepare_arm(plan: dict, arm: dict, run_no: int, scratch: Path, run_dir: Path) -> dict:
    arm_id = f"{arm['label'].lower()}{run_no}"
    home = scratch / arm_id
    paths = {
        "copy": str(home / plan["repo"]["name"]),
        "actual_config": str(home / "actual"),
        "hook_cache": str(home / "cache"),
        "gitconfig": str(home / "gitconfig"),
        "rules": str(home / "rules"),
    }
    (home / "actual").mkdir(parents=True)
    (home / "cache").mkdir()
    (home / "actual" / "config.yaml").write_text(
        f"api_url: {CLOSED_API_URL}\ntelemetry:\n  enabled: false\n", encoding="utf-8")
    (home / "gitconfig").write_text(
        "[user]\n\tname = Eval arm\n\temail = eval-arm@localhost\n[init]\n\tdefaultBranch = main\n"
        "[commit]\n\tgpgsign = false\n[core]\n\tpager = cat\n", encoding="utf-8")
    git_env = copy_git_env(paths["gitconfig"])
    copied = make_copy(Path(plan["repo"]["root"]), plan["repo"]["head"], Path(paths["copy"]), git_env)
    if arm["kind"] == "rules":
        Path(paths["rules"]).mkdir()
        for src in rule_files(Path(arm["path"])):
            shutil.copyfile(src, Path(paths["rules"]) / src.name)
    record = {"id": arm_id, "label": arm["label"], "run": run_no, "kind": arm["kind"],
              "session_id": str(uuid.uuid4()), "paths": paths, "base": copied["base"],
              "removed": copied["removed"]}
    arm_dir = run_dir / "arms" / arm_id
    arm_dir.mkdir(parents=True)
    write_json(arm_dir / "arm.json", record)
    return record


# ---------------------------------------------------------- run folders


def evals_dir(root: Path) -> Path:
    folder = root / ".actual" / "evals"
    folder.mkdir(parents=True, exist_ok=True)
    ignore = folder / ".gitignore"
    if not ignore.exists():
        ignore.write_text("# Eval runs stay on this machine.\n*\n", encoding="utf-8")
    return folder


def resolve_run_dir(value: str | None, repo: str) -> Path:
    if value:
        path = Path(value).expanduser().resolve()
        if not (path / "run.json").is_file():
            raise EvalError(f"{path} isn't an eval run folder")
        return path
    root = Path(repo_info(Path(repo))["root"])
    runs = sorted(p.parent for p in (root / ".actual" / "evals").glob("*/run.json"))
    if not runs:
        raise EvalError("no eval runs in this repository yet")
    return max(runs, key=lambda p: p.stat().st_mtime)


def load_run(run_dir: Path) -> tuple:
    run_rec = read_json(run_dir / "run.json")
    if not run_rec:
        raise EvalError(f"{run_dir} has no readable run.json")
    state = read_json(run_dir / "state.json", {}) or {}
    arms = [read_json(run_dir / "arms" / arm_id / "arm.json") for arm_id in run_rec["arm_ids"]]
    return run_rec, state, arms


def display_path(run_dir: Path, root: str) -> str:
    try:
        return str(run_dir.relative_to(root))
    except ValueError:
        return str(run_dir)


# ---------------------------------------------------------- the supervisor


def supervise(run_dir: Path) -> None:
    run_rec, state, arms = load_run(run_dir)
    plan = run_rec["plan"]
    limit = plan["time_limit_min"] * 60
    state.update({"state": "running", "supervisor_pid": os.getpid(), "updated_at": now_iso()})
    state.setdefault("arms", {})
    write_json(run_dir / "state.json", state)
    stopped = False
    for run_no in range(1, plan["runs"] + 1):
        if stopped:
            break
        procs = {}
        for arm in (a for a in arms if a["run"] == run_no):
            arm_plan = next(a for a in plan["arms"] if a["label"] == arm["label"])
            env = arm_env(os.environ, arm_plan, arm["paths"])
            cmd = arm_command(plan["claude"]["path"], plan, arm["paths"], arm["session_id"])
            out_dir = run_dir / "arms" / arm["id"]
            with open(run_dir / "task.md", "rb") as task, open(out_dir / "stream.jsonl", "wb") as out, \
                    open(out_dir / "stderr.txt", "wb") as err:
                proc = subprocess.Popen(cmd, cwd=arm["paths"]["copy"], env=env, stdin=task,
                                        stdout=out, stderr=err, start_new_session=True)
            procs[arm["id"]] = (proc, time.time())
            state["arms"][arm["id"]] = {"state": "running", "pid": proc.pid, "started_at": now_iso()}
        write_json(run_dir / "state.json", state)
        while procs:
            time.sleep(POLL_SECONDS)
            stop_now = (run_dir / "stop-requested").exists()
            for arm_id, (proc, started) in list(procs.items()):
                code = proc.poll()
                over = time.time() - started > limit
                if code is None and (over or stop_now):
                    end_process_group(proc)
                    code = proc.returncode
                    state["arms"][arm_id]["state"] = "stopped" if stop_now else "timed out"
                if code is not None:
                    entry = state["arms"][arm_id]
                    if entry["state"] == "running":
                        entry["state"] = "finished"
                    entry.update({"exit_code": code, "ended_at": now_iso()})
                    del procs[arm_id]
                    arm = next(a for a in arms if a["id"] == arm_id)
                    collect_arm_files(run_dir, arm)
            if stop_now:
                stopped = True
            state["updated_at"] = now_iso()
            write_json(run_dir / "state.json", state)
    state.update({"state": "stopped" if stopped else "finished", "updated_at": now_iso(), "ended_at": now_iso()})
    write_json(run_dir / "state.json", state)


def end_process_group(proc: subprocess.Popen) -> None:
    for sig, wait in ((signal.SIGTERM, 10), (signal.SIGKILL, 5)):
        try:
            os.killpg(proc.pid, sig)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            proc.wait(timeout=wait)
            return
        except subprocess.TimeoutExpired:
            continue


def collect_arm_files(run_dir: Path, arm: dict) -> None:
    """Keep the arm's check log, and take its session out of Claude's folders."""
    log = Path(arm["paths"]["actual_config"]) / "enforcement.jsonl"
    if log.is_file():
        shutil.copyfile(log, run_dir / "arms" / arm["id"] / "enforcement.jsonl")
    config = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    for transcript in (config / "projects").glob(f"*/{arm['session_id']}.jsonl"):
        folder = transcript.parent
        others = [p for p in folder.glob("*.jsonl") if p.name != transcript.name]
        if not others:
            shutil.rmtree(folder, ignore_errors=True)
        else:
            transcript.unlink()


# ------------------------------------------------------------- progress


def arm_progress(run_dir: Path, arm: dict, state: dict) -> dict:
    entry = state.get("arms", {}).get(arm["id"], {})
    metrics = stream_metrics(read_jsonl(run_dir / "arms" / arm["id"] / "stream.jsonl"))
    started = parse_iso(entry.get("started_at"))
    ended = parse_iso(entry.get("ended_at"))
    elapsed = None if started is None else int(((ended or time.time()) - started) * 1000)
    return {"id": arm["id"], "label": arm["label"], "run": arm["run"],
            "state": entry.get("state", "waiting"), "elapsed_ms": elapsed, **metrics}


def progress_block(run_dir: Path) -> tuple:
    run_rec, state, arms = load_run(run_dir)
    plan = run_rec["plan"]
    names = {a["label"]: arm_display(a) for a in plan["arms"]}
    width = max(len(n) for n in names.values())
    clock = datetime.datetime.now().strftime("%H:%M")
    lines = []
    rows = [arm_progress(run_dir, arm, state) for arm in arms]
    for i, row in enumerate(rows):
        lead = clock if i == 0 else ""
        label = f"Arm {row['label']}" + (f" run {row['run']}" if plan["runs"] > 1 else "")
        if row["state"] == "waiting":
            detail = "waiting for its turn"
        elif row["state"] == "running":
            detail = (f"{'running':<15} turn {row['turns']:<5} {fmt_k(row['tokens']):>6} tokens  "
                      f"{fmt_duration(row['elapsed_ms']):>7}")
        else:
            word = {"finished": "finished", "timed out": "ran out of time", "stopped": "stopped"}.get(row["state"], row["state"])
            if row["state"] == "finished" and row.get("is_error"):
                word = "stopped early" if "budget" not in str(row.get("result_subtype")) else "hit its budget"
            detail = (f"{word:<15} {row['turns']:>4} turns  {fmt_k(row['tokens']):>6} tokens  "
                      f"{fmt_duration(row.get('time_ms') or row['elapsed_ms']):>7}  {fmt_usd(row.get('cost_usd'))}")
        lines.append(f"{lead:<7} {label}  {names[row['label']]:<{width}}  {detail}")
    spent = sum(r.get("cost_usd") or 0 for r in rows)
    finished = [r for r in rows if r.get("cost_usd") is not None]
    if finished:
        lines.append(f"{'':<7} {fmt_usd(spent)} spent by finished arms, of the "
                     f"{fmt_usd(plan['stop_per_pair_usd'] * plan['runs'])} stop")
    overall = state.get("state", "starting")
    if overall == "running" and not pid_alive(state.get("supervisor_pid")):
        overall = "interrupted"
    lines.append(f"state: {overall}")
    return overall, "\n".join(lines)


# --------------------------------------------------------------- report


def summarise_arm(label: str, rows: list) -> dict:
    complete = [r for r in rows if r.get("finished") and not r.get("is_error") and r["state"] == "finished"]

    def middle(key):
        values = [r[key] for r in complete if r.get(key) is not None]
        return None if not values or len(complete) != len(rows) else int(round(statistics.median(values)))

    return {
        "label": label,
        "complete": len(complete) == len(rows) and bool(rows),
        "tokens": middle("tokens"),
        "turns": middle("turns"),
        "time_ms": middle("time_ms"),
        "tangents": None,  # the judge comes later
        "cost_usd": round(sum(r.get("cost_usd") or 0 for r in rows), 4),
        "rows": rows,
    }


def unfinished_reason(summary: dict, budget: float, limit_min: int) -> str:
    for row in summary["rows"]:
        if row["state"] == "waiting":
            return "never started"
        if row["state"] == "timed out":
            return f"ran past the {limit_min}-minute limit"
        if row["state"] == "stopped":
            return "was stopped"
        if not row.get("finished"):
            return "ended before Claude Code reported a result"
        if "budget" in str(row.get("result_subtype")):
            return f"reached its {fmt_usd(budget)} budget"
        if row.get("is_error"):
            return f"ended with an error ({row.get('result_subtype')})"
    return "didn't finish"


def verdict(a: dict, b: dict, plan: dict) -> dict:
    budget = plan["arm_budget_usd"]
    for s in (a, b):
        if not s["complete"]:
            return {"winner": None, "headline": "No verdict",
                    "line": f"arm {s['label']} {unfinished_reason(s, budget, plan['time_limit_min'])}, "
                            "so there's nothing to compare yet"}
    tok, trn = pct(a["tokens"], b["tokens"]), pct(a["turns"], b["turns"])
    if tok is None or trn is None:
        return {"winner": None, "headline": "No verdict", "line": "an arm recorded no tokens or turns"}
    a_wins = classify(tok, trn, b["tangents"], a["tangents"]) == "win"
    b_wins = classify(pct(b["tokens"], a["tokens"]), pct(b["turns"], a["turns"]), a["tangents"], b["tangents"]) == "win"
    counted = a["tangents"] is not None and b["tangents"] is not None
    if a_wins or b_wins:
        win, lose = (a, b) if a_wins else (b, a)
        tail = ""
        if counted:
            tail = ", with fewer tangents" if win["tangents"] < lose["tangents"] else ", with no more tangents"
        line = f"fewer tokens and fewer turns{tail}"
        if not counted:
            line += ". Tangents aren't counted yet"
        return {"winner": win["label"], "headline": f"Arm {win['label']} did better", "line": line}

    def phrase(value, noun):
        if value < 0:
            return f"fewer {noun} ({fmt_pct(value)})"
        if value > 0:
            return f"more {noun} ({fmt_pct(value)})"
        return f"as many {noun}"

    if tok < 0 and trn < 0:
        line = f"arm A used fewer tokens and fewer turns but had more tangents ({a['tangents']} against {b['tangents']})"
    elif tok > 0 and trn > 0:
        line = f"arm B used fewer tokens and fewer turns but had more tangents ({b['tangents']} against {a['tangents']})"
    elif tok == 0 and trn == 0:
        line = "both arms used as many tokens and turns, to the nearest percent"
    else:
        joint = "but" if (tok < 0 < trn or trn < 0 < tok) else "and"
        line = f"arm A used {phrase(tok, 'tokens')} {joint} {phrase(trn, 'turns')}"
        if tok == 0 or trn == 0:
            line += ", to the nearest percent"
    return {"winner": None, "headline": "No clear difference", "line": line}


def table_rows(a: dict, b: dict) -> list:
    tangent_note = "not counted yet"
    if a["tangents"] is not None and b["tangents"] is not None:
        diff = a["tangents"] - b["tangents"]
        tangent_cmp = "same" if diff == 0 else (f"{abs(diff)} fewer" if diff < 0 else f"{diff} more")
        tangents = (str(a["tangents"]), str(b["tangents"]), tangent_cmp)
    else:
        tangents = (tangent_note, tangent_note, "")
    return [
        ("Tokens", fmt_int(a["tokens"]), fmt_int(b["tokens"]), fmt_pct(pct(a["tokens"], b["tokens"]))),
        ("Turns", fmt_int(a["turns"]), fmt_int(b["turns"]), fmt_pct(pct(a["turns"], b["turns"]))),
        ("Time", fmt_duration(a["time_ms"]), fmt_duration(b["time_ms"]), fmt_pct(pct(a["time_ms"], b["time_ms"]))),
        ("Tangents",) + tangents,
        ("Cost", fmt_usd(a["cost_usd"]), fmt_usd(b["cost_usd"]), ""),
    ]


def check_counts(run_dir: Path, arms: list) -> dict:
    counts = {}
    for arm in arms:
        rounds = read_jsonl(run_dir / "arms" / arm["id"] / "enforcement.jsonl")
        counts[arm["id"]] = {"rounds": len(rounds),
                             "blocked": sum(1 for r in rounds if r.get("decision") == "block")}
    return counts


def save_diffs(run_dir: Path, arms: list) -> dict:
    changed = {}
    for arm in arms:
        copy = Path(arm["paths"]["copy"])
        if not (copy / ".git").is_dir():
            continue
        env = copy_git_env(arm["paths"]["gitconfig"])
        run(["git", "add", "-A"], cwd=copy, env=env, check=False)
        patch = run(["git", "diff", "--cached", "--binary", arm["base"]], cwd=copy, env=env, check=False)
        (run_dir / "arms" / arm["id"] / "diff.patch").write_text(patch + ("\n" if patch else ""), encoding="utf-8")
        names = run(["git", "diff", "--cached", "--name-only", arm["base"]], cwd=copy, env=env, check=False)
        changed[arm["id"]] = len([n for n in names.splitlines() if n.strip()])
    return changed


def build_report(run_dir: Path) -> dict:
    run_rec, state, arms = load_run(run_dir)
    plan = run_rec["plan"]
    rows = {arm["id"]: arm_progress(run_dir, arm, state) for arm in arms}
    summaries = {label: summarise_arm(label, [rows[a["id"]] for a in arms if a["label"] == label])
                 for label in ARM_LABELS}
    a, b = summaries["A"], summaries["B"]
    pairs = []
    for run_no in range(1, plan["runs"] + 1):
        pair = [rows[a_["id"]] for a_ in arms if a_["run"] == run_no]
        complete = all(r["state"] == "finished" and r.get("finished") and not r.get("is_error") for r in pair)
        pairs.append({"run": run_no, "complete": complete,
                      "cost_usd": round(sum(r.get("cost_usd") or 0 for r in pair), 4)})
    model = next((r.get("model") for r in rows.values() if r.get("model")), plan["model"])
    return {"plan": plan, "state": state.get("state"), "summaries": summaries,
            "verdict": verdict(a, b, plan), "pairs": pairs, "model": model,
            "claude_code_version": next((r.get("claude_code_version") for r in rows.values()
                                         if r.get("claude_code_version")), plan["claude"]["version"]),
            "checks": check_counts(run_dir, arms), "arms": arms, "created_at": run_rec["created_at"]}


def terminal_summary(rep: dict, run_dir: Path) -> str:
    plan = rep["plan"]
    a, b = rep["summaries"]["A"], rep["summaries"]["B"]
    v = rep["verdict"]
    total = a["cost_usd"] + b["cost_usd"]
    stop = plan["stop_per_pair_usd"] * plan["runs"]
    lines = [f"{v['headline']}: {v['line']}.",
             f"{runs_phrase(plan['runs']).capitalize()}. Cost {fmt_usd(total)} of the {fmt_usd(stop)} stop.", ""]
    names = {s["label"]: arm_display(next(x for x in plan["arms"] if x["label"] == s["label"])) for s in (a, b)}
    col = max(18, len(names["A"]) + 2, len(names["B"]) + 2)
    lines.append(f"{'':<14}{'Arm A':<{col}}{'Arm B':<{col}}A against B")
    lines.append(f"{'':<14}{names['A']:<{col}}{names['B']:<{col}}")
    for name, va, vb, cmp in table_rows(a, b):
        lines.append(f"  {name:<12}{va:<{col}}{vb:<{col}}{cmp}".rstrip())
    lines += ["", "T4 shows how directly each arm worked, not whether it got the task right.",
              "Both diffs are in the report folder for you to read.", "",
              f"  Report   {display_path(run_dir, plan['repo']['root'])}/report.md"]
    if plan["runs"] == 1 and v["headline"] != "No verdict":
        three = 3 * total if total else plan["estimate"]["three_runs"]["about_usd"]
        lines.append(f"  Next     run three per arm (about {fmt_usd(round(three, 2))}) before you quote this")
    return "\n".join(lines)


def report_markdown(rep: dict, run_dir: Path, changed: dict) -> str:
    plan = rep["plan"]
    a, b = rep["summaries"]["A"], rep["summaries"]["B"]
    v = rep["verdict"]
    total = a["cost_usd"] + b["cost_usd"]
    stop = plan["stop_per_pair_usd"] * plan["runs"]
    arm_plans = {x["label"]: x for x in plan["arms"]}
    out = [f"# A/B eval: {plan['task_line']}", "",
           f"**{v['headline']}**: {v['line']}.",
           f"{runs_phrase(plan['runs']).capitalize()}. Cost {fmt_usd(total)} of the {fmt_usd(stop)} stop.", "",
           f"| | Arm A: {arm_display(arm_plans['A'])} | Arm B: {arm_display(arm_plans['B'])} | A against B |",
           "|---|---|---|---|"]
    out += [f"| {n} | {va} | {vb} | {c} |" for n, va, vb, c in table_rows(a, b)]
    out += ["", "T4 shows how directly each arm worked, not whether it got the task right. "
                "Each arm's changes are in `arms/<arm>/diff.patch` in this folder.", ""]
    if plan["runs"] > 1 or any(not s["complete"] for s in (a, b)):
        out += ["## Each run", "", "| Arm | Run | State | Tokens | Turns | Time | Cost |", "|---|---|---|---|---|---|---|"]
        for s in (a, b):
            for r in s["rows"]:
                out.append(f"| {s['label']} | {r['run']} | {r['state']}"
                           f"{' (' + str(r.get('result_subtype')) + ')' if r.get('is_error') else ''} | "
                           f"{fmt_int(r['tokens'])} | {fmt_int(r['turns'])} | {fmt_duration(r.get('time_ms'))} | "
                           f"{fmt_usd(r.get('cost_usd'))} |")
        out.append("")
    first = rep["arms"][0]
    removed = ", ".join(f"`{k}` ({n} files)" for k, n in first["removed"].items()) or "nothing"
    out += ["## The task", ""] + [f"> {line}" if line else ">" for line in plan["task"].splitlines()] + [""]
    out += ["## How it ran", "",
            f"- **Repository:** {plan['repo']['name']} at `{plan['repo']['short']}`, copied once per arm and run; "
            "uncommitted changes weren't copied.",
            f"- **Same in both:** Claude Code {rep['claude_code_version'] or ''}, {rep['model'] or 'its default model'}, "
            f"the Actual.AI plugin {plan['plugin']['version'] or ''} with its default filter, "
            f"each arm stopped at {fmt_usd(plan['arm_budget_usd'])} and {plan['time_limit_min']} minutes.",
            f"- **Removed from every copy:** {removed}, so each arm sees only its own ADRs."]
    for label in ARM_LABELS:
        arm = arm_plans[label]
        if arm["kind"] == "none":
            out.append(f"- **Arm {label}:** no ADRs, the plugin's hooks off (`ACTUAL_HOOKS=off`).")
        else:
            rounds = sum(c["rounds"] for k, c in rep["checks"].items() if k.startswith(label.lower()))
            blocked = sum(c["blocked"] for k, c in rep["checks"].items() if k.startswith(label.lower()))
            out.append(f"- **Arm {label}:** {arm['count']} rule files from `{arm['display']}` "
                       f"(sha256 `{arm['digest']}`), through `ACTUAL_RULES_DIR`; the plugin's checks ran "
                       f"{rounds} rounds and blocked {blocked}. Their model calls aren't in the cost.")
    for arm_id, count in sorted(changed.items()):
        out.append(f"- **Files changed, {arm_id}:** {count}")
    out += [f"- **Started:** {rep['created_at']}", "",
            "## How it's counted", "",
            "Tokens are input, output, cache reads and cache writes summed over the arm's messages, "
            "subagents included. Turns are the arm's assistant messages plus its user lines (tool results "
            "and subagent prompts), counted the way Actual's demo bakeoff counted them. Time is Claude "
            "Code's own duration for the run, and cost its own figure at API prices. An arm did better "
            "when it used fewer tokens and fewer turns than the other, with no more tangents, after "
            "rounding each change to a whole percent; anything else reads as no clear difference.", ""]
    return "\n".join(out)


# -------------------------------------------------------------- commands


def cmd_preflight(args) -> int:
    problems = []
    try:
        repo = repo_info(Path(args.repo))
    except EvalError:
        repo = None
        problems.append("This folder isn't inside a git repository with a commit; the arms copy its last commit.")
    claude = shutil.which("claude")
    actual = shutil.which("actual")
    plugin_root = find_plugin_root()
    info = {
        "repo": repo,
        "rules": None,
        "claude": {"path": claude, "version": tool_version(claude)},
        "actual": {"path": actual, "version": tool_version(actual)},
        "plugin": {"root": str(plugin_root) if plugin_root else None, "version": plugin_version(plugin_root)},
        "python": ".".join(str(n) for n in sys.version_info[:3]),
        "platform": sys.platform,
    }
    if repo:
        folder = Path(repo["root"]) / ".actual" / "rules"
        info["rules"] = {"path": ".actual/rules", "count": len(rule_files(folder))}
    if not claude:
        problems.append("Claude Code (`claude`) isn't on PATH; it runs both arms.")
    if not plugin_root:
        problems.append("No copy of the Actual.AI plugin with its hooks was found to load into the arms.")
    if not actual:
        problems.append("The Actual CLI (`actual`) isn't on PATH; an arm with ADRs needs it.")
    if sys.platform.startswith("win"):
        problems.append("Arms run on Linux and macOS only.")
    info["ok"] = not problems
    info["problems"] = problems
    print(json.dumps(info, indent=2))
    return 0 if info["ok"] else 1


def cmd_plan(args) -> int:
    plan = build_plan(args)
    problems = plan_problems(plan)
    if args.json:
        print(json.dumps(dict(plan, problems=problems), indent=2))
    else:
        print(plan_text(plan))
        for problem in problems:
            print(f"\nCan't run yet: {problem}")
    return 1 if problems else 0


def cmd_start(args) -> int:
    plan = build_plan(args)
    problems = plan_problems(plan)
    if problems:
        raise EvalError(" ".join(problems))
    root = Path(plan["repo"]["root"])
    folder = evals_dir(root)
    stamp = datetime.datetime.now().strftime("%Y-%m-%d-%H%M")
    base = f"{stamp}-{args.slug or slugify(plan['task_line'])}"
    run_dir, n = folder / base, 2
    while run_dir.exists():
        run_dir, n = folder / f"{base}-{n}", n + 1
    run_dir.mkdir()
    (run_dir / "task.md").write_text(plan["task"] + "\n", encoding="utf-8")
    scratch = Path(tempfile.mkdtemp(prefix="actual-adr-eval-")).resolve()
    arms = []
    try:
        for run_no in range(1, plan["runs"] + 1):
            for arm in plan["arms"]:
                arms.append(prepare_arm(plan, arm, run_no, scratch, run_dir))
    except Exception:
        shutil.rmtree(scratch, ignore_errors=True)
        raise
    write_json(run_dir / "run.json", {"created_at": now_iso(), "plan": plan, "scratch": str(scratch),
                                      "arm_ids": [a["id"] for a in arms]})
    write_json(run_dir / "state.json", {"state": "starting", "updated_at": now_iso(), "arms": {}})
    with open(run_dir / "supervisor.log", "ab") as log:
        subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "_supervise", str(run_dir)],
                         cwd=str(run_dir), stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                         start_new_session=True)
    print(json.dumps({"run_dir": str(run_dir), "display": display_path(run_dir, str(root)),
                      "arms": [a["id"] for a in arms], "started_at": now_iso()}, indent=2))
    return 0


def cmd_status(args) -> int:
    run_dir = resolve_run_dir(args.run, args.repo)
    _, block = progress_block(run_dir)
    print(block)
    return 0


def cmd_wait(args) -> int:
    run_dir = resolve_run_dir(args.run, args.repo)
    deadline = time.time() + max(0, args.seconds)
    while True:
        overall, block = progress_block(run_dir)
        if overall in ("finished", "stopped", "interrupted") or time.time() >= deadline:
            print(block)
            return 0
        time.sleep(min(5.0, max(0.5, deadline - time.time())))


def cmd_report(args) -> int:
    run_dir = resolve_run_dir(args.run, args.repo)
    overall, _ = progress_block(run_dir)
    if overall in ("starting", "running"):
        raise EvalError("the arms are still running; wait for them first")
    rep = build_report(run_dir)
    changed = save_diffs(run_dir, rep["arms"])
    (run_dir / "report.md").write_text(report_markdown(rep, run_dir, changed), encoding="utf-8")
    summaries = {k: {kk: vv for kk, vv in s.items() if kk != "rows"} for k, s in rep["summaries"].items()}
    write_json(run_dir / "results.json", {
        "schema": 1, "model": rep["model"], "verdict": rep["verdict"], "arms": summaries,
        "runs": [r for s in rep["summaries"].values() for r in s["rows"]],
        "pairs": rep["pairs"], "checks": rep["checks"], "files_changed": changed,
    })
    run_rec = read_json(run_dir / "run.json", {}) or {}
    scratch = run_rec.get("scratch")
    if scratch and not args.keep and Path(scratch).name.startswith("actual-adr-eval-"):
        shutil.rmtree(scratch, ignore_errors=True)
    print(terminal_summary(rep, run_dir))
    return 0


def cmd_stop(args) -> int:
    run_dir = resolve_run_dir(args.run, args.repo)
    (run_dir / "stop-requested").write_text(now_iso() + "\n", encoding="utf-8")
    state = read_json(run_dir / "state.json", {}) or {}
    if not pid_alive(state.get("supervisor_pid")):
        for arm_id, entry in state.get("arms", {}).items():
            if entry.get("state") == "running" and pid_alive(entry.get("pid")):
                try:
                    os.killpg(entry["pid"], signal.SIGTERM)
                except (ProcessLookupError, PermissionError):
                    pass
                entry["state"] = "stopped"
        state["state"] = "stopped"
        write_json(run_dir / "state.json", state)
    print(f"Asked the run in {run_dir} to stop.")
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(prog="adr_eval.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)

    pre = sub.add_parser("preflight", help="check the repository and the tools the arms need")
    pre.add_argument("--repo", default=".")

    for name in ("plan", "start"):
        p = sub.add_parser(name, help="show the experiment and its estimate" if name == "plan" else "start both arms")
        p.add_argument("--repo", default=".")
        p.add_argument("--a", required=True, help="arm A's ADRs: repo, none, or a folder of rule files")
        p.add_argument("--b", required=True, help="arm B's ADRs: repo, none, or a folder of rule files")
        p.add_argument("--task-file", required=True, help="a file holding the prompt both arms get")
        p.add_argument("--runs", type=int, default=1, help="runs per arm (1, or 3 for a result to quote)")
        p.add_argument("--stop", type=float, default=DEFAULT_STOP_USD, help="dollars a pair may spend")
        p.add_argument("--model", default=None, help="the model both arms use")
        p.add_argument("--time-limit", type=int, default=DEFAULT_TIME_LIMIT_MIN, help="minutes per arm")
        if name == "plan":
            p.add_argument("--json", action="store_true")
        else:
            p.add_argument("--slug", default=None, help="a short name for the run folder")

    for name in ("status", "wait", "report", "stop"):
        p = sub.add_parser(name)
        p.add_argument("run", nargs="?", help="the run folder (default: this repository's latest run)")
        p.add_argument("--repo", default=".")
        if name == "wait":
            p.add_argument("--seconds", type=int, default=240, help="the longest to wait before printing")
        if name == "report":
            p.add_argument("--keep", action="store_true", help="keep the scratch copies")

    sup = sub.add_parser("_supervise")
    sup.add_argument("run")

    args = parser.parse_args(argv)
    try:
        if args.command == "_supervise":
            supervise(Path(args.run))
            return 0
        return {"preflight": cmd_preflight, "plan": cmd_plan, "start": cmd_start, "status": cmd_status,
                "wait": cmd_wait, "report": cmd_report, "stop": cmd_stop}[args.command](args)
    except EvalError as exc:
        print(f"adr-eval: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
