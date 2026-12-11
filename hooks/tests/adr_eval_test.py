#!/usr/bin/env python3
"""Tests for skills/adr-eval/scripts/adr_eval.py.

The counting rule and the verdict, the scratch copies, each arm's rule folder
as a stand-in `actual` reads it, each arm's environment and command, and a
whole pair run end to end with a stand-in `claude`. No network and no real
Claude Code or Actual CLI.

Usage: python3 -B hooks/tests/adr_eval_test.py
"""

import ast
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "skills" / "adr-eval" / "scripts" / "adr_eval.py"
_spec = importlib.util.spec_from_file_location("adr_eval", SCRIPT)
ae = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ae)


def assistant(message_id, blocks, usage=None, parent=None):
    message = {"id": message_id, "content": blocks}
    if usage is not None:
        message["usage"] = usage
    return {"type": "assistant", "message": message, "parent_tool_use_id": parent}


def user(blocks, parent=None):
    return {"type": "user", "message": {"content": blocks}, "parent_tool_use_id": parent}


def usage(inp=0, out=0, read=0, write=0, split=None):
    u = {"input_tokens": inp, "output_tokens": out, "cache_read_input_tokens": read,
         "cache_creation_input_tokens": write}
    if split is not None:
        u["cache_creation"] = {"ephemeral_5m_input_tokens": split[0], "ephemeral_1h_input_tokens": split[1]}
    return u


def result(**fields):
    row = {"type": "result", "subtype": "success", "is_error": False, "duration_ms": 1000, "total_cost_usd": 0.5}
    row.update(fields)
    return row


TEXT = {"type": "text", "text": "working"}
TOOL = {"type": "tool_use", "id": "t1", "name": "Read", "input": {"file_path": "a.py"}}
TOOL_RESULT = {"type": "tool_result", "tool_use_id": "t1", "content": "x = 1"}


class Counting(unittest.TestCase):
    """Turns and tokens the way the demo bakeoff counted them."""

    def test_lines_of_one_message_are_one_turn_with_the_last_usage(self):
        m = ae.stream_metrics([assistant("m1", [TEXT], usage(1, 1)), assistant("m1", [TOOL], usage(1, 5, 10, 2)),
                               result()])
        self.assertEqual(m["turns"], 1)
        self.assertEqual(m["tokens"], 18)

    def test_a_user_line_ends_the_turn_and_is_a_turn(self):
        m = ae.stream_metrics([assistant("m1", [TOOL], usage(2, 2)), user([TOOL_RESULT]),
                               assistant("m2", [TEXT], usage(3, 3)), result()])
        self.assertEqual(m["turns"], 3)
        self.assertEqual(m["tokens"], 10)

    def test_a_message_split_by_a_tool_result_counts_each_piece(self):
        lines = [assistant("m1", [TOOL], usage(10)), user([TOOL_RESULT]), assistant("m1", [TEXT], usage(10))]
        m = ae.stream_metrics(lines + [result()])
        self.assertEqual((m["turns"], m["tokens"]), (3, 20))

    def test_cache_writes_take_the_ephemeral_split_first(self):
        self.assertEqual(ae.usage_tokens(usage(write=100, split=(3, 4))), 7)
        self.assertEqual(ae.usage_tokens(usage(write=100, split=(0, 0))), 100)
        self.assertEqual(ae.usage_tokens(None), 0)

    def test_subagent_messages_count(self):
        lines = [assistant("m1", [TOOL], usage(1)), user([{"type": "text", "text": "subagent prompt"}], parent="t1"),
                 assistant("s1", [TEXT], usage(4), parent="t1"), user([TOOL_RESULT]), result()]
        self.assertEqual(ae.stream_metrics(lines)["turns"], 4)

    def test_hook_and_rate_limit_events_are_not_turns(self):
        lines = [{"type": "system", "subtype": "init", "model": "m-1", "claude_code_version": "9.9.9"},
                 {"type": "system", "subtype": "hook_started"}, {"type": "rate_limit_event"},
                 assistant("m1", [TEXT], usage(1, 1)), {"type": "system", "subtype": "hook_response"}, result()]
        m = ae.stream_metrics(lines)
        self.assertEqual((m["turns"], m["model"], m["claude_code_version"]), (1, "m-1", "9.9.9"))

    def test_the_result_gives_claude_codes_duration_cost_and_how_it_ended(self):
        m = ae.stream_metrics([assistant("m1", [TEXT], usage(1)),
                               result(subtype="error_max_budget_usd", is_error=True, duration_ms=5,
                                      total_cost_usd=7.6)])
        self.assertEqual((m["duration_ms"], m["cost_usd"], m["is_error"]), (5, 7.6, True))
        self.assertFalse(ae.stream_metrics([assistant("m1", [TEXT])])["finished"])


def summary(label, tokens, turns, tangents=None, complete=True, rows=None):
    return {"label": label, "complete": complete, "tokens": tokens, "turns": turns, "elapsed_ms": 1000,
            "tangents": tangents, "cost_usd": 1.0, "rows": rows or []}


PLAN = {"arm_budget_usd": 7.5, "time_limit_min": 40}


class Verdict(unittest.TestCase):
    """The bakeoff's win rule: fewer tokens and fewer turns, with no more tangents."""

    def test_an_arm_with_fewer_tokens_and_turns_did_better(self):
        v = ae.verdict(summary("A", 402118, 31), summary("B", 633904, 52), PLAN)
        self.assertEqual((v["winner"], v["headline"]), ("A", "Arm A did better"))
        self.assertIn("Tangents weren't counted: the judge never ran on arm A", v["line"])
        self.assertEqual(ae.verdict(summary("A", 9, 9), summary("B", 5, 5), PLAN)["winner"], "B")

    def test_a_win_says_which_arm_the_judge_failed_on(self):
        b = dict(summary("B", 200, 20), tangents_missing="the judge ended with exit code 1: Not logged in")
        v = ae.verdict(summary("A", 100, 10, tangents=2), b, PLAN)
        self.assertEqual(v["line"], "fewer tokens and fewer turns. Tangents weren't counted: the judge failed on arm B")

    def test_an_arm_counts_tangents_only_when_every_run_was_judged(self):
        def row(run, tangents, error=None):
            return {"run": run, "state": "finished", "finished": True, "is_error": False, "tokens": 10, "turns": 2,
                    "elapsed_ms": 5, "cost_usd": 1.0, "tangents": tangents,
                    "judge": {"tangents": tangents, "error": error, "cost_usd": 0.01}}

        s = ae.summarise_arm("A", [row(1, 1), row(2, 4), row(3, 2)])
        self.assertEqual((s["tangents"], s["tangents_missing"], s["judge_cost_usd"]), (2, None, 0.03))
        s = ae.summarise_arm("A", [row(1, 1), row(2, None, "the judge ran past 5 minutes")])
        self.assertEqual((s["tangents"], s["tangents_missing"]), (None, "the judge ran past 5 minutes"))

    def test_mixed_results_read_no_clear_difference(self):
        v = ae.verdict(summary("A", 512330, 35), summary("B", 582016, 33), PLAN)
        self.assertEqual(v["headline"], "No clear difference")
        self.assertEqual(v["line"], "arm A used fewer tokens (−12%) but more turns (+6%)")

    def test_a_change_under_half_a_percent_is_no_change(self):
        v = ae.verdict(summary("A", 1000, 9), summary("B", 1004, 10), PLAN)
        self.assertEqual(v["headline"], "No clear difference")
        self.assertTrue(v["line"].endswith("to the nearest percent"))
        self.assertEqual(ae.pct(1025, 1000), 2)  # Python rounds half to even

    def test_more_tangents_cancel_a_win(self):
        v = ae.verdict(summary("A", 100, 10, tangents=3), summary("B", 200, 20, tangents=1), PLAN)
        self.assertEqual(v["headline"], "No clear difference")
        self.assertIn("more tangents (3 against 1)", v["line"])
        v = ae.verdict(summary("A", 100, 10, tangents=1), summary("B", 200, 20, tangents=1), PLAN)
        self.assertEqual(v["line"], "fewer tokens and fewer turns, with no more tangents")

    def test_an_unfinished_arm_gets_no_verdict(self):
        row = {"state": "finished", "finished": True, "is_error": True, "result_subtype": "error_max_budget_usd"}
        v = ae.verdict(summary("A", 1, 1), summary("B", None, None, complete=False, rows=[row]), PLAN)
        self.assertEqual(v["headline"], "No verdict")
        self.assertIn("arm B reached its $7.50 budget", v["line"])


def git(cwd, *args):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update({"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"})
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args], cwd=cwd, env=env,
                          check=True, stdout=subprocess.PIPE, text=True).stdout


RULE = "---\nname: db\n---\n\n# Use the repository layer\n\n### Rules\n\n- **R-0001-001** MUST: Queries go through it.\n"
# A rule line with no id, as rule files exported before ids had them; the CLI reads no rule from it.
IDLESS_RULE = RULE.replace("**R-0001-001** MUST:", "**MUST**:")
NO_ID_REASON = "`### Rules` contained no parseable `**<id>** LEVEL: ...` rules"

# A stand-in Actual CLI: `--version`, and `rules ls --json`, which reads rule
# lines the way the CLI does and logs what it was given.
STUB_ACTUAL = textwrap.dedent('''\
    import json, os, re, sys
    args = sys.argv[1:]
    if args == ["--version"]:
        print("actual 0.21.0")
        sys.exit(0)
    assert args[:3] == ["rules", "ls", "--json"], args
    folder = os.path.join(args[3], ".actual", "rules")
    names = sorted(os.listdir(folder))
    with open(os.path.join(os.environ["ACTUAL_CONFIG_DIR"], "config.yaml")) as handle:
        config = handle.read()
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "actual-calls.jsonl"), "a") as log:
        log.write(json.dumps({"root": args[3], "files": names, "config": config,
                              "telemetry": os.environ.get("ACTUAL_NO_TELEMETRY"),
                              "token": "ACTUAL_TOKEN" in os.environ or "GH_TOKEN" in os.environ}) + "\\n")
    documents, errors = [], []
    for name in names:
        with open(os.path.join(folder, name)) as handle:
            text = handle.read()
        path = ".actual/rules/" + name
        if "### Rules" not in text:
            errors.append({"path": path, "issue": {"kind": "missing_rules_section", "line": None,
                                                   "detail": "no `### Rules` section"}})
        elif not re.search(r"^- \\*\\*R-[A-Z0-9-]+\\*\\* (MUST|SHOULD|MAY)", text, re.M):
            errors.append({"path": path, "issue": {"kind": "no_rules", "line": None,
                                                   "detail": "`### Rules` contained no parseable `**<id>** LEVEL: ...` rules"}})
        else:
            documents.append({"path": path})
    print(json.dumps({"rules_dir": folder, "documents": documents, "errors": errors,
                      "summary": {"documents": len(documents), "rules": len(documents), "warnings": 0,
                                  "errors": len(errors)}}))
''')


def stub_actual(folder: Path, body: str = STUB_ACTUAL) -> str:
    path = folder / "actual"
    path.write_text(f"#!{sys.executable}\n{body}")
    path.chmod(0o755)
    return str(path)


def write_rules(folder: Path, files: dict) -> Path:
    folder.mkdir(parents=True)
    for name, text in files.items():
        (folder / name).write_text(text)
    return folder


def make_repo(base: Path) -> Path:
    repo = base / "shop"
    for rel, text in {"src/app.py": "x = 1\n", "docs/adr/0001-db.md": "# Use the repository layer\n",
                      ".actual/rules/db.md": RULE, "pkg/.actual/rules/ui.md": "---\nname: ui\n---\n",
                      "CLAUDE.md": "Run make test.\n", ".claude/settings.json": "{}\n"}.items():
        path = repo / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    git(repo.parent, "init", "-q", str(repo))
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "init")
    return repo


class Copies(unittest.TestCase):
    def test_a_copy_holds_the_commit_without_adr_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(Path(tmp))
            (repo / "src" / "app.py").write_text("x = 2\n")  # uncommitted, so not copied
            gitconfig = Path(tmp) / "gitconfig"
            gitconfig.write_text("[user]\n\tname = Eval arm\n\temail = eval-arm@localhost\n")
            copy = Path(tmp) / "arm" / "shop"
            head = git(repo, "rev-parse", "HEAD").strip()
            made = ae.make_copy(repo, head, copy, ae.copy_git_env(str(gitconfig)))
            self.assertEqual(made["removed"], {"docs/adr": 1, ".actual/rules": 1, "pkg/.actual/rules": 1})
            self.assertFalse((copy / "docs" / "adr").exists())
            self.assertFalse((copy / ".actual" / "rules").exists())
            self.assertEqual((copy / "src" / "app.py").read_text(), "x = 1\n")
            self.assertTrue((copy / "CLAUDE.md").is_file())
            self.assertEqual(git(copy, "rev-list", "--count", "HEAD").strip(), "1")
            self.assertEqual(git(copy, "status", "--porcelain"), "")
            settings = json.loads((copy / ".claude" / "settings.local.json").read_text())
            self.assertIs(settings["enabledPlugins"]["actual@actual-ai"], False)
            self.assertTrue(any(p.endswith("CLAUDE.md") for p in settings["claudeMdExcludes"]))

    def test_an_arm_folder_needs_rule_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(Path(tmp))
            actual = stub_actual(Path(tmp))
            arm = ae.resolve_arm("A", "repo", repo, actual)
            self.assertEqual((arm["kind"], arm["count"], arm["files"], arm["display"]), ("rules", 1, 1, ".actual/rules"))
            self.assertEqual(ae.resolve_arm("B", "none", repo, None)["kind"], "none")
            with self.assertRaises(ae.EvalError):
                ae.resolve_arm("B", "docs/missing", repo, actual)


class RuleFolders(unittest.TestCase):
    """An arm's ADRs are the rule documents the Actual CLI reads in its folder, not the files there."""

    PLAN = {"task_line": "Add paging.", "claude": {"version": "2.1.999"}, "model": None, "runs": 1,
            "repo": {"name": "shop", "short": "abc1234", "dirty": False},
            "estimate": {"this_run": {"about_usd": 12, "stop_usd": 15}}}

    def test_a_folder_the_cli_reads_no_adrs_from_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(Path(tmp))
            write_rules(repo / "drafts" / "rules", {f"{n:04d}-db.md": IDLESS_RULE for n in range(1, 6)})
            with self.assertRaises(ae.EvalError) as caught:
                ae.resolve_arm("A", "drafts/rules", repo, stub_actual(Path(tmp)))
            message = str(caught.exception)
            self.assertIn("arm A: the Actual CLI reads no ADRs from ", message)
            self.assertTrue(message.endswith(
                f"rules (5 rule files), so the arm would run with none: {NO_ID_REASON} "
                "(0001-db.md, 0002-db.md, 0003-db.md and 2 more)"), message)

    def test_a_partly_readable_folder_counts_what_the_cli_reads_and_names_the_rest(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(Path(tmp))
            write_rules(repo / "drafts" / "rules", {"db.md": RULE, "ui.md": IDLESS_RULE, "notes.md": "# Notes\n"})
            arm = ae.resolve_arm("A", "drafts/rules", repo, stub_actual(Path(tmp)))
            self.assertEqual((arm["count"], arm["files"]), (1, 3))
            self.assertEqual([(e["file"], e["kind"]) for e in arm["errors"]],
                             [("notes.md", "missing_rules_section"), ("ui.md", "no_rules")])
            text = ae.plan_text(dict(self.PLAN, arms=[arm, ae.resolve_arm("B", "none", repo, None)]))
            self.assertIn("drafts/rules (1 ADR; the Actual CLI can't read 2 of its 3 files)", text)
            self.assertIn("    Arm A runs without the rule files the Actual CLI can't read:\n"
                          "      no `### Rules` section (notes.md)\n"
                          f"      {NO_ID_REASON} (ui.md)", text)

    def test_a_cli_that_fails_or_prints_no_rule_set_reads_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(Path(tmp))
            for n, (body, said) in enumerate([
                    ("import sys\nsys.stderr.write('error: unexpected argument\\n')\nsys.exit(2)\n",
                     "`actual rules ls` exited 2: error: unexpected argument"),
                    ("print('actual 0.21.0')\n", "`actual rules ls` printed no rule set: actual 0.21.0")]):
                stubs = Path(tmp) / f"bin{n}"
                stubs.mkdir()
                with self.assertRaises(ae.EvalError) as caught:
                    ae.resolve_arm("A", "repo", repo, stub_actual(stubs, body))
                self.assertIn("arm A: the Actual CLI couldn't read ", str(caught.exception))
                self.assertTrue(str(caught.exception).endswith(said), str(caught.exception))
            with self.assertRaises(ae.EvalError) as caught:
                ae.resolve_arm("A", "repo", repo, None)
            self.assertIn("the Actual CLI (`actual`) isn't on PATH", str(caught.exception))

    def test_the_cli_reads_a_copy_of_the_arms_files_signed_out(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(Path(tmp))
            folder = write_rules(repo / "drafts" / "rules", {"db.md": RULE, "notes.txt": "x\n"})
            write_rules(folder / "old", {"ui.md": RULE})
            (folder / "link.md").symlink_to(folder / "db.md")
            with mock.patch.dict(os.environ, {"ACTUAL_TOKEN": "made-up", "GH_TOKEN": "made-up"}):
                arm = ae.resolve_arm("A", "drafts/rules", repo, stub_actual(Path(tmp)))
            self.assertEqual((arm["count"], arm["files"], arm["errors"]), (1, 1, []))
            call = json.loads((Path(tmp) / "actual-calls.jsonl").read_text())
            self.assertEqual(call["files"], ["db.md"])
            self.assertIn("api_url: http://127.0.0.1:9\n", call["config"])
            self.assertEqual((call["telemetry"], call["token"]), ("1", False))
            self.assertFalse(Path(call["root"]).exists())


class Preflight(unittest.TestCase):
    def test_the_repositorys_adrs_are_the_ones_the_cli_reads(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp).resolve()
            repo = make_repo(tmp)
            (repo / ".actual" / "rules" / "ui.md").write_text(IDLESS_RULE)
            stubs = tmp / "bin"
            stubs.mkdir()
            env = {"PATH": f"{stubs}{os.pathsep}/usr/bin{os.pathsep}/bin", "HOME": str(tmp), "LANG": "C.UTF-8"}

            def preflight():
                proc = subprocess.run([sys.executable, "-B", str(SCRIPT), "preflight", "--repo", str(repo)], env=env,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=60)
                return json.loads(proc.stdout)

            stub_actual(stubs)
            info = preflight()
            self.assertEqual(info["rules"], {"path": ".actual/rules", "files": 2, "count": 1, "errors": [
                {"file": "ui.md", "kind": "no_rules", "detail": NO_ID_REASON}]})
            stub_actual(stubs, "import sys\nsys.exit(3)\n")
            info = preflight()
            self.assertIsNone(info["rules"]["count"])
            self.assertIn("The Actual CLI couldn't read .actual/rules: `actual rules ls` exited 3: no output.",
                          info["problems"])


class Arms(unittest.TestCase):
    PATHS = {"copy": "/s/a1/shop", "actual_config": "/s/a1/actual", "hook_cache": "/s/a1/cache",
             "gitconfig": "/s/a1/gitconfig", "rules": "/s/a1/rules"}
    # Made-up values only: an arm's environment is checked by name.
    BASE = {"PATH": "/bin", "HOME": "/home/u", "USER": "u", "LC_ALL": "C", "ANTHROPIC_API_KEY": "made-up",
            "AWS_REGION": "made-up", "ACTUAL_TOKEN": "made-up", "ACTUAL_UNATTENDED": "off", "GH_TOKEN": "made-up",
            "CLAUDECODE": "1", "CLAUDE_CODE_SESSION_ID": "made-up", "ACTUAL_CONFIG": "/home/u/cfg.yaml"}

    def test_an_arm_with_adrs_gets_the_rules_folder_and_a_signed_out_cli(self):
        env = ae.arm_env(self.BASE, {"kind": "rules"}, self.PATHS)
        for name in ("ACTUAL_TOKEN", "ACTUAL_CONFIG", "GH_TOKEN", "CLAUDECODE", "CLAUDE_CODE_SESSION_ID"):
            self.assertFalse(name in env, name)
        for name in ("PATH", "HOME", "LC_ALL", "ANTHROPIC_API_KEY", "AWS_REGION"):
            self.assertTrue(name in env, name)
        self.assertEqual((env["ACTUAL_HOOKS"], env["ACTUAL_RULES_DIR"]), ("on", "/s/a1/rules"))
        self.assertEqual(env["ACTUAL_CONFIG_DIR"], "/s/a1/actual")
        self.assertEqual((env["ACTUAL_ADR_REFRESH"], env["ACTUAL_NO_TELEMETRY"], env["ACTUAL_NO_UPDATE_CHECK"]),
                         ("off", "1", "1"))
        self.assertEqual((env["ACTUAL_UNATTENDED"], env["GIT_CONFIG_GLOBAL"]), ("on", "/s/a1/gitconfig"))

    def test_an_arm_with_no_adrs_turns_the_hooks_off(self):
        env = ae.arm_env(self.BASE, {"kind": "none"}, self.PATHS)
        self.assertEqual(env["ACTUAL_HOOKS"], "off")
        self.assertFalse("ACTUAL_RULES_DIR" in env, "ACTUAL_RULES_DIR")

    def test_the_command_loads_the_plugin_and_keeps_user_settings_out(self):
        plan = {"arm_budget_usd": 7.5, "plugin": {"root": "/p"}, "model": "m-1"}
        cmd = ae.arm_command("/bin/claude", plan, self.PATHS, "sid")
        joined = " ".join(cmd)
        for part in ("-p --output-format stream-json --verbose", "--permission-mode bypassPermissions",
                     "--setting-sources project,local", "--strict-mcp-config",
                     "--disallowedTools WebFetch WebSearch Skill", "--max-budget-usd 7.5", "--plugin-dir /p",
                     "--session-id sid", "--model m-1"):
            self.assertIn(part, joined)


class Judge(unittest.TestCase):
    """The bakeoff's tangents judge: its prompt, its answer and the count."""

    EVENTS = [
        {"role": "assistant", "tokens": 1, "content": [{"type": "thinking", "thinking": "hidden"},
                                                       {"type": "text", "text": "x" * 450}]},
        {"role": "user", "tokens": 0, "content": [{"type": "tool_result", "content": "y" * 250, "is_error": True}]},
        {"role": "assistant", "tokens": 1, "content": [{"type": "thinking", "thinking": "only thinking"}]},
        {"role": "assistant", "tokens": 1, "content": [{"type": "tool_use", "name": "Bash",
                                                        "input": {"command": "z" * 200}}]},
        {"role": "user", "tokens": 0, "content": [{"type": "tool_result", "content": [{"type": "text", "text": "ok"}]}]},
    ]

    def test_the_prompt_is_the_bakeoffs_with_a_note_on_the_arms_adrs(self):
        with_adrs, shown = ae.judge_prompt("Add a 'health' check.", True, self.EVENTS)
        without, _ = ae.judge_prompt("Add a 'health' check.", False, self.EVENTS)
        self.assertTrue(with_adrs.startswith(
            "You are grading a coding agent's work on a feature request. Be DISCERNING —\n"))
        self.assertIn("\n  \"Add a 'health' check.\"\n", with_adrs)  # quoted as the bakeoff quoted it
        self.assertIn("This is the agent's 'treatment' run in HEADLESS mode", with_adrs)
        self.assertIn("This is the agent's 'baseline' run in HEADLESS mode", without)
        self.assertIn("loaded through the Actual.AI plugin", with_adrs)
        self.assertIn("Note: the agent has NO injected ADR rules — only what's already in the repository.", without)
        for text in (with_adrs, without):
            self.assertIn("Label every assistant turn that appears. Skip user/tool turns.\n\nTRANSCRIPT:\n", text)
        self.assertEqual(with_adrs.split("TRANSCRIPT:")[1], without.split("TRANSCRIPT:")[1])
        self.assertEqual(shown, [0, 3])

    def test_the_transcript_shows_each_turn_as_the_bakeoff_did(self):
        prompt, _ = ae.judge_prompt("task", False, self.EVENTS)
        expected = "\n".join([
            "", "--- turn 0 (assistant) ---", "  text: " + "x" * 400 + "…",
            "", "--- turn 1 (user) ---", "  tool_result [ERROR]: " + "y" * 200 + "…",
            "", "--- turn 3 (assistant) ---", "  tool_use Bash(" + json.dumps({"command": "z" * 200})[:150] + ")",
            "", "--- turn 4 (user) ---", '  tool_result: [{"type": "text", "text": "ok"}]'])
        self.assertEqual(prompt.split("TRANSCRIPT:\n", 1)[1], expected)

    def test_an_answer_parses_from_a_fence_or_around_prose(self):
        fenced = '```json\n[{"turn": 0, "label": "wrong_path", "rationale": "tests nobody asked for"}]\n```'
        self.assertEqual(ae.parse_labels(fenced),
                         [{"turn": 0, "label": "wrong_path", "rationale": "tests nobody asked for"}])
        prose = 'Here are the labels:\n[{"turn": 3, "label": "guess"}, {"turn": "4", "label": "productive"}, 7]'
        self.assertEqual(ae.parse_labels(prose), [{"turn": 3, "label": "other", "rationale": ""}])
        for bad in ('{"turn": 0}', "no labels"):
            with self.assertRaises(ValueError):
                ae.parse_labels(bad)

    def test_tangents_are_wrong_paths_and_convention_violations_on_shown_turns(self):
        items = [{"turn": 0, "label": "wrong_path", "rationale": "a"}, {"turn": 0, "label": "productive", "rationale": "b"},
                 {"turn": 1, "label": "wrong_path", "rationale": "a tool turn"},
                 {"turn": 3, "label": "convention_violation", "rationale": "c"},
                 {"turn": 5, "label": "clarifying_question", "rationale": "d"},
                 {"turn": 9, "label": "wrong_path", "rationale": "no such turn"}]
        counted = ae.count_labels(items, [0, 3, 5, 7])
        self.assertEqual((counted["tangents"], counted["labelled"], counted["assistant_turns"]), (2, 3, 4))
        self.assertEqual(counted["labels"], {"clarifying_question": 1, "convention_violation": 1, "wrong_path": 1})
        self.assertEqual([i["turn"] for i in counted["turns"]], [0, 3, 5])

    def test_the_answer_is_the_result_printed_alone_or_among_events(self):
        alone = {"type": "result", "result": "[]", "total_cost_usd": 0.01}
        self.assertEqual(ae.judge_answer(json.dumps(alone)), alone)
        self.assertEqual(ae.judge_answer(json.dumps([{"type": "system"}, alone])), alone)
        with self.assertRaises(ValueError):
            ae.judge_answer(json.dumps([{"type": "system"}]))

    def test_the_judge_runs_haiku_with_no_tools_and_none_of_the_users_setup(self):
        cmd = ae.judge_command("/bin/claude")
        self.assertEqual(cmd[cmd.index("--tools") + 1], "")
        joined = " ".join(cmd)
        for part in ("-p --output-format json --no-session-persistence", "--setting-sources project,local",
                     "--strict-mcp-config", "--model claude-haiku-4-5-20251001"):
            self.assertIn(part, joined)
        env = ae.judge_env(Arms.BASE)
        self.assertEqual(env["ACTUAL_HOOKS"], "off")
        for name in ("ACTUAL_TOKEN", "GH_TOKEN", "CLAUDECODE", "ACTUAL_CONFIG"):
            self.assertFalse(name in env, name)
        self.assertTrue("ANTHROPIC_API_KEY" in env)

    def test_a_judge_that_fails_or_labels_nothing_counts_no_tangents(self):
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp)
            out = run_dir / "arms" / "b1"
            out.mkdir(parents=True)
            lines = [assistant("m1", [TEXT], usage(1)), result()]
            (out / "stream.jsonl").write_text("".join(json.dumps(line) + "\n" for line in lines))
            (out / "judge-prompt.txt").write_text("prompt")
            (out / "judge-output.json").write_text("")
            (out / "judge-stderr.txt").write_text("Not logged in\nmore\n")
            plan, arm = {"task": "t"}, {"id": "b1", "kind": "none"}
            record = ae.finish_judge(run_dir, plan, arm, 1)
            self.assertEqual((record["tangents"], record["error"]),
                             (None, "the judge ended with exit code 1: Not logged in"))

            def answer(labels):
                (out / "judge-output.json").write_text(json.dumps(
                    {"type": "result", "is_error": False, "result": json.dumps(labels), "total_cost_usd": 0.002,
                     "modelUsage": {"claude-haiku-4-5-20251001": {}}}))
                return ae.finish_judge(run_dir, plan, arm, 0)

            record = answer([])
            self.assertEqual((record["tangents"], record["cost_usd"]), (None, 0.002))
            self.assertIn("labelled none of the 1 assistant turns", record["error"])
            record = answer([{"turn": 0, "label": "wrong_path", "rationale": "r"}])
            self.assertEqual((record["tangents"], record["error"], record["model"]),
                             (1, None, "claude-haiku-4-5-20251001"))
            self.assertEqual(json.loads((out / "judge.json").read_text())["labels"], {"wrong_path": 1})


STUB_CLAUDE = textwrap.dedent('''\
    #!{python}
    import json, os, re, sys
    if "--version" in sys.argv:
        print("2.1.999 (Claude Code)")
        sys.exit(0)
    prompt = sys.stdin.read()
    here = os.path.dirname(os.path.abspath(__file__))
    rules = os.environ.get("ACTUAL_RULES_DIR")
    with open(os.path.join(here, "calls.jsonl"), "a") as log:
        log.write(json.dumps({{"argv": sys.argv[1:], "cwd": os.getcwd(), "prompt": prompt,
                              "hooks": os.environ.get("ACTUAL_HOOKS"),
                              "rules": sorted(os.listdir(rules)) if rules else None,
                              "copy_has_rules": os.path.isdir(".actual/rules"),
                              "token": "ACTUAL_TOKEN" in os.environ}}) + "\\n")
    if "--tools" in sys.argv:  # the judge: a wrong path on the first turn of an arm with no ADRs
        project = re.sub(r"[^A-Za-z0-9]", "-", os.getcwd())
        os.makedirs(os.path.join(os.environ["HOME"], ".claude", "projects", project, "memory"))
        turns = [int(t) for t in re.findall(r"--- turn (\\d+) \\(assistant\\) ---", prompt)]
        first_wrong = "'baseline' run" in prompt
        labels = [{{"turn": t, "label": "wrong_path" if first_wrong and i == 0 else "productive",
                    "rationale": "step %d" % t}} for i, t in enumerate(turns)]
        print(json.dumps({{"type": "result", "subtype": "success", "is_error": False, "result": json.dumps(labels),
                          "duration_ms": 10, "total_cost_usd": 0.01,
                          "modelUsage": {{"claude-haiku-4-5-20251001": {{}}}}}}))
        sys.exit(0)
    open("done.txt", "w").write("done\\n")
    n = 2 if os.environ.get("ACTUAL_HOOKS") == "on" else 4
    u = {{"input_tokens": 10, "output_tokens": 5, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 20}}
    print(json.dumps({{"type": "system", "subtype": "init", "model": "stub-model", "claude_code_version": "2.1.999"}}))
    for i in range(n):
        text = {{"type": "text", "text": "step %d" % i}}
        print(json.dumps({{"type": "assistant", "message": {{"id": "m%d" % i, "content": [text], "usage": u}}}}))
        print(json.dumps({{"type": "user", "message": {{"content": [{{"type": "tool_result"}}]}}}}))
    print(json.dumps({{"type": "result", "subtype": "success", "is_error": False,
                      "duration_ms": 1000 * n, "total_cost_usd": 0.25 * n}}))
''')


class PairRun(unittest.TestCase):
    """start, wait and report on a real copy, with a stand-in claude."""

    def test_a_pair_runs_end_to_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp).resolve()
            repo = make_repo(tmp)
            stubs = tmp / "bin"
            stubs.mkdir()
            (stubs / "claude").write_text(STUB_CLAUDE.format(python=sys.executable))
            (stubs / "claude").chmod(0o755)
            stub_actual(stubs)
            home = tmp / "home"
            home.mkdir()
            task = tmp / "task.txt"
            task.write_text("Add a health check endpoint.\n")
            env = {"PATH": f"{stubs}{os.pathsep}/usr/bin{os.pathsep}/bin", "HOME": str(home), "LANG": "C.UTF-8",
                   "ACTUAL_TOKEN": "made-up"}

            def call(*args):
                proc = subprocess.run([sys.executable, "-B", str(SCRIPT), *args], cwd=repo, env=env,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=120)
                self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
                return proc.stdout

            plan = call("plan", "--a", "repo", "--b", "none", "--task-file", str(task))
            self.assertIn("about $12 on your own model account, stopped at $15", plan)
            self.assertIn(" .actual/rules (1 ADR)\n", plan)
            started = json.loads(call("start", "--a", "repo", "--b", "none", "--task-file", str(task), "--slug", "t"))
            run_dir = Path(started["run_dir"])
            self.assertTrue(started["display"].startswith(".actual/evals/"))
            self.assertEqual((repo / ".actual" / "evals" / ".gitignore").read_text().splitlines()[-1], "*")
            self.assertIn("state: finished", call("wait", str(run_dir), "--seconds", "60"))
            status = call("status", str(run_dir))
            self.assertIn("$0.50  0 tangents", status)
            self.assertIn("$1  1 tangent\n", status)
            out = call("report", str(run_dir))
            self.assertTrue(out.startswith("Arm A did better: fewer tokens and fewer turns, with fewer tangents."), out)
            self.assertIn("Cost $1.52 of the $15 stop.", out)

            calls = [json.loads(line) for line in (stubs / "calls.jsonl").read_text().splitlines()]
            arm_calls = [c for c in calls if "--tools" not in c["argv"]]
            by_hooks = {c["hooks"]: c for c in arm_calls}
            self.assertEqual(sorted(by_hooks), ["off", "on"])
            self.assertEqual(by_hooks["on"]["rules"], ["db.md"])
            self.assertIsNone(by_hooks["off"]["rules"])
            for c in arm_calls:
                self.assertEqual(c["prompt"], "Add a health check endpoint.\n")
                self.assertFalse(c["copy_has_rules"])
                self.assertFalse(c["token"])
                self.assertNotEqual(Path(c["cwd"]).resolve(), repo)
            judge_calls = [c for c in calls if "--tools" in c["argv"]]
            self.assertEqual(len(judge_calls), 2)
            for c in judge_calls:
                self.assertEqual(c["argv"][c["argv"].index("--model") + 1], "claude-haiku-4-5-20251001")
                self.assertEqual((c["hooks"], c["token"], c["rules"]), ("off", False, None))
                self.assertTrue(Path(c["cwd"]).name.startswith("actual-adr-eval-judge-"))
                self.assertFalse(Path(c["cwd"]).exists())
                self.assertIn("\n  'Add a health check endpoint.'\n", c["prompt"])
            self.assertEqual([p.name for p in (home / ".claude" / "projects").iterdir() if "judge" in p.name], [])

            results = json.loads((run_dir / "results.json").read_text())
            arm_a, arm_b = results["arms"]["A"], results["arms"]["B"]
            self.assertEqual((arm_a["turns"], arm_a["tokens"], arm_a["duration_ms"], arm_a["tangents"]), (4, 270, 2000, 0))
            self.assertIsInstance(arm_a["elapsed_ms"], int)
            self.assertEqual({k for r in results["runs"] for k in r if k.endswith("_ms")}, {"elapsed_ms", "duration_ms"})
            self.assertEqual((arm_b["turns"], arm_b["tokens"], arm_b["tangents"]), (8, 540, 1))
            self.assertEqual(results["verdict"]["winner"], "A")
            self.assertEqual(results["files_changed"], {"a1": 1, "b1": 1})
            self.assertEqual([p["cost_usd"] for p in results["pairs"]], [1.52])
            self.assertEqual(json.loads((run_dir / "arms" / "b1" / "judge.json").read_text())["turns"][0],
                             {"turn": 0, "label": "wrong_path", "rationale": "step 0"})
            report = (run_dir / "report.md").read_text()
            self.assertIn("| Tokens | 270 | 540 | −50% |", report)
            self.assertIn("| Tangents | 0 | 1 | 1 fewer |", report)
            self.assertIn("- **Arm B, turn 0, wrong path:** step 0", report)
            self.assertIn("Assistant turns it labelled: a1 2 of 2, b1 4 of 4.", report)
            self.assertIn("- **Arm A:** 1 ADR the Actual CLI read from 1 rule file in `.actual/rules` (sha256 ", report)
            self.assertIn("+done", (run_dir / "arms" / "a1" / "diff.patch").read_text())
            scratch = json.loads((run_dir / "run.json").read_text())["scratch"]
            self.assertFalse(Path(scratch).exists())


class Progress(unittest.TestCase):
    def test_a_finished_arm_shows_judging_then_its_tangents(self):
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp)
            plan = {"runs": 1, "stop_per_pair_usd": 15.0,
                    "arms": [{"label": "A", "kind": "rules", "display": ".actual/rules"},
                             {"label": "B", "kind": "none", "display": "no ADRs"}]}
            ae.write_json(run_dir / "run.json", {"plan": plan, "arm_ids": ["a1", "b1"]})
            for arm_id, label in (("a1", "A"), ("b1", "B")):
                (run_dir / "arms" / arm_id).mkdir(parents=True)
                ae.write_json(run_dir / "arms" / arm_id / "arm.json", {"id": arm_id, "label": label, "run": 1})
                lines = [assistant("m1", [TEXT], usage(1)), result()]
                (run_dir / "arms" / arm_id / "stream.jsonl").write_text("".join(json.dumps(x) + "\n" for x in lines))
            ae.write_json(run_dir / "arms" / "b1" / "judge.json", {"tangents": 2, "error": None})
            arms = {"a1": {"state": "finished", "judge": "running"}, "b1": {"state": "finished", "judge": "done"}}
            ae.write_json(run_dir / "state.json", {"state": "running", "supervisor_pid": os.getpid(), "arms": arms})
            _, block = ae.progress_block(run_dir)
            self.assertIn("$0.50  judging", block)
            self.assertIn("$0.50  2 tangents", block)
            self.assertTrue(block.endswith("state: running"))


class WallClock(unittest.TestCase):
    """Time is each arm's wall clock, not Claude Code's duration_ms."""

    # An arm that hands work to a background subagent ends with two result rows, and
    # their duration_ms leaves out the wait (the 2026-12-11 calibration run's b1: 27 s of 205 s).
    STREAMS = {
        "a1": [assistant("m1", [TEXT], usage(1)), result(duration_ms=134333)],
        "b1": [assistant("m1", [TOOL], usage(1)), user([TOOL_RESULT]), assistant("m2", [TEXT], usage(1)),
               result(duration_ms=17160, num_turns=3), result(duration_ms=27339, num_turns=6)],
    }

    def make_run(self, run_dir, arms_state, supervisor_pid=None):
        plan = {"runs": 1, "stop_per_pair_usd": 15.0,
                "arms": [{"label": "A", "kind": "rules", "display": ".actual/rules"},
                         {"label": "B", "kind": "none", "display": "no ADRs"}]}
        ae.write_json(run_dir / "run.json", {"plan": plan, "arm_ids": ["a1", "b1"]})
        for arm_id, label in (("a1", "A"), ("b1", "B")):
            (run_dir / "arms" / arm_id).mkdir(parents=True)
            ae.write_json(run_dir / "arms" / arm_id / "arm.json", {"id": arm_id, "label": label, "run": 1})
            (run_dir / "arms" / arm_id / "stream.jsonl").write_text(
                "".join(json.dumps(x) + "\n" for x in self.STREAMS[arm_id]))
        ae.write_json(run_dir / "state.json", {"state": "finished", "supervisor_pid": supervisor_pid,
                                               "arms": arms_state})
        _, state, arms = ae.load_run(run_dir)
        return state, arms

    def test_time_is_the_wall_clock_when_two_results_end_the_stream(self):
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp)
            state, arms = self.make_run(run_dir, {
                "a1": {"state": "finished", "started_at": "2026-12-11T01:35:31Z", "ended_at": "2026-12-11T01:37:49Z"},
                "b1": {"state": "finished", "started_at": "2026-12-11T01:35:31Z", "ended_at": "2026-12-11T01:38:56Z"},
            })
            rows = [ae.arm_progress(run_dir, arm, state) for arm in arms]
            self.assertEqual([(r["elapsed_ms"], r["duration_ms"]) for r in rows], [(138000, 134333), (205000, 27339)])
            a, b = (ae.summarise_arm(r["label"], [r]) for r in rows)
            self.assertEqual((b["elapsed_ms"], b["duration_ms"]), (205000, 27339))
            self.assertIn(("Time", "2m 18s", "3m 25s", "−33%"), ae.table_rows(a, b))
            _, block = ae.progress_block(run_dir)
            self.assertIn("2m 18s  $0.50", block)
            self.assertIn("3m 25s  $0.50", block)

    def test_an_arm_with_no_recorded_end_counts_only_while_the_supervisor_runs_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp)
            state, arms = self.make_run(run_dir, {"a1": {"state": "stopped", "started_at": ae.now_iso()},
                                                  "b1": {"state": "running", "started_at": ae.now_iso()}})
            self.assertEqual([ae.arm_progress(run_dir, arm, state)["elapsed_ms"] for arm in arms], [None, None])
            state["supervisor_pid"] = os.getpid()
            stopped, running = (ae.arm_progress(run_dir, arm, state)["elapsed_ms"] for arm in arms)
            self.assertIsNone(stopped)
            self.assertGreaterEqual(running, 0)


class Python39(unittest.TestCase):
    def test_the_script_parses_as_python_3_9(self):
        ast.parse(SCRIPT.read_text(), feature_version=(3, 9))


if __name__ == "__main__":
    unittest.main(verbosity=1)
