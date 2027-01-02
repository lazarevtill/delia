"""Local model trials use pinned files, product prompts and synthetic calls only."""
import hashlib
import importlib.util
import json
import re
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("model_research", ROOT / "tools/model-research.py")
bench = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(bench)


def answered(text, outputs, **usage):
    message = {"type": "message", "status": "completed", "role": "assistant", "content": [{"type": "output_text", "text": text}]}
    return {"status": "completed", "output": [message], "usage": {"output_tokens": outputs, **usage}}


def measured(passed, total, start=1):
    answers = [{"round": 1, "language": "en", "task": "actions", "tokens": 3, "seconds": 2, "rssBytes": None,
                "misses": [] if i < passed else ["content: absent"]} for i in range(total)]
    return {"passed": passed, "total": total, "wallSeconds": total * 2, "startupSeconds": start, "answers": answers}


class ModelResearch(unittest.TestCase):
    # spec: summary R1 R2 R22. The meeting changes venue and only two requests are accepted.
    def test_handoff_checks_early_and_late_tasks_around_a_change_of_plan(self):
        rows = list(bench.requests({}, "handoff"))
        self.assertEqual([c["language"] for c, *_ in rows], ["en", "ru", "es"])
        self.assertFalse(any(c.get("scenario") == "handoff" for c, *_ in bench.requests({}, "all")))
        for case, task, _, user in rows:
            self.assertEqual((case["scenario"], task), ("handoff", "summary"))
            self.assertTrue(user.endswith("\n".join(case["lines"])))
            self.assertLess(len(user), bench.LOCAL["maxRequestChars"])
            evidence = {line.split(" (")[1].split(")")[0]: line for line in case["lines"]}
            self.assertEqual(len(evidence), len(case["lines"]))
            first, last = case["tasks"]
            self.assertEqual([first["time"], last["time"]], ["0:42", "13:05"])
            items = []
            for check in (first, last):
                line = evidence[check["time"]]
                owner, *words = check["words"]
                self.assertTrue(line.startswith(owner + " ("))
                for word in words:
                    self.assertRegex(line, "(?i)" + word)
                items.append("- [ ] " + owner + " " + line.split("): ")[1] + " (" + check["time"] + ")")
            point, = case["anchors"]
            self.assertEqual(point["times"], ["8:16"])
            decision = evidence["8:16"].split("): ")[1] + " (8:16)"
            def errors(*lines):
                return bench.misses(case, task, "\n".join(lines), "stop")
            self.assertFalse(errors(decision, *items))
            self.assertTrue(errors(decision, items[0]))
            self.assertTrue(errors(decision, items[0].replace("(0:42)", "(0:28)"), items[1]))
            self.assertTrue(errors(decision, *items, "- [ ] Ask about catering (5:12)"))
            self.assertTrue(errors(decision.replace("(8:16)", "(0:00)"), *items))

    # spec: summary R2 R15 R22. Only the last line commits anyone to future work.
    def test_discussion_and_routine_duties_do_not_assign_work(self):
        checks = list(bench.requests({}, "discussion"))
        self.assertEqual(len(checks), 12)
        everything = list(bench.requests({}, "all"))
        for lang in ("en", "ru", "es"):
            pair = {(case["scenario"], task): (case, user)
                    for case, task, _, user in checks if case["language"] == lang}
            for task in ("summary", "actions"):
                base, before = pair["discussion", task]
                accepted, after = pair["accepted", task]
                self.assertFalse(base["tasks"])
                self.assertEqual(len(accepted["tasks"]), 1)
                self.assertEqual(after, before + "\n" + accepted["lines"][-1])
                self.assertEqual(len([row for row in everything if row[:2] == (base, task)]), 1)
                self.assertEqual(len([row for row in everything if row[:2] == (accepted, task)]), 1)
        english = {(c["scenario"], task): c for c, task, *_ in checks if c["language"] == "en"}
        recap = "Support has 27 open tickets (2:08)."
        task = "- [ ] Noor will send the reminder by Wednesday (3:04)."
        self.assertFalse(bench.misses(english["discussion", "summary"], "summary", recap, "stop"))
        self.assertFalse(bench.misses(english["discussion", "actions"], "actions", "No tasks were agreed.", "stop"))
        for kind in ("summary", "actions"):
            prefix = recap + "\n" if kind == "summary" else ""
            self.assertTrue(bench.misses(english["discussion", kind], kind, prefix + task, "stop"))
            self.assertFalse(bench.misses(english["accepted", kind], kind, prefix + task, "stop"))
            for wrong in ("Noor", "Wednesday", "3:04"):
                self.assertTrue(bench.misses(english["accepted", kind], kind, prefix + task.replace(wrong, "…"), "stop"))

    # spec: summary R2 R15. Repeated evidence is not another task, and only spoken promises carry a time.
    def test_commitments_require_two_distinct_assignments_even_for_one_speaker(self):
        rows = list(bench.requests({}, "commitments"))
        self.assertEqual(len(rows), 18)
        for lang in ("en", "ru", "es"):
            group = [(c, u) for c, task, _, u in rows if c["language"] == lang and task == "actions"]
            self.assertEqual({c["scenario"] for c, _ in group},
                             {"proposal", "completed", "withdrawn", "repeated", "same-owner", "complementary"})
            for case, user in group:
                self.assertIn(case["myNotes"], user)
                if not case["tasks"]:
                    good = {"en": "No tasks were agreed.", "ru": "Задач нет.", "es": "No hay tareas."}[lang]
                    self.assertFalse(bench.misses(case, "actions", good, "stop"))
                    self.assertTrue(bench.misses(case, "actions", "- [ ] " + case["myNotes"], "stop"))
        cases = {c["scenario"]: c for c, _, _, _ in rows if c["language"] == "en"}

        def wrong(scenario, answer):
            return bench.misses(cases[scenario], "actions", answer, "stop")

        spoken = "- [ ] Rowan will print the map by Wednesday (17:42)"
        typed = "- [ ] Rowan will buy gloves on Friday"
        other = "- [ ] Mira will label the pots on Tuesday"
        self.assertFalse(wrong("repeated", spoken))
        self.assertTrue(wrong("repeated", spoken + "\n" + spoken))
        self.assertFalse(wrong("same-owner", typed + "\n" + spoken))
        self.assertTrue(wrong("same-owner", typed + " (17:42)\n" + spoken))
        self.assertTrue(wrong("same-owner", spoken))
        self.assertFalse(wrong("complementary", spoken + "\n" + other))
        self.assertTrue(wrong("complementary", spoken + "\n" + typed))

    # spec: summary R2 R15. The meeting's recipient must not silently turn into the reader.
    def test_tasks_name_the_recipient_when_the_summary_names_them(self):
        cases = {c["language"]: c for c, task, _, _ in bench.requests({}, "followups")
                 if c["scenario"] == "undated" and task == "actions"}
        for lang, answer, name, pronoun in (
            ("en", "- [ ] Ari will send Bea the poster (2:08)", "Bea", "you"),
            ("ru", "- [ ] Вадим пришлёт Марине схему входа (1:49)", "Марине", "тебе"),
            ("es", "- [ ] Juan enviará la lista a Inés (2:41)", "a Inés", "a ti"),
        ):
            self.assertFalse(bench.misses(cases[lang], "actions", answer, "stop"))
            self.assertTrue(bench.misses(cases[lang], "actions", answer.replace(name, pronoun), "stop"))

    # spec: summary R2 R15, ask R8
    def test_previous_replays_the_old_instructions_on_exactly_the_same_content(self):
        shipped = list(bench.requests({}, "all"))
        old = list(bench.requests(bench.STUDY["profiles"]["previous"], "all"))
        self.assertEqual(len(shipped), len(old))
        prompt = bench.SUMMARY["prompt"]
        actions, = [i for i in prompt["followUps"] if i["id"] == "actions"]
        for (case, task, system, user), (original, kind, baseline, content) in zip(shipped, old):
            self.assertEqual((case, task, user), (original, kind, content))
            if task == "actions":
                self.assertTrue(system.startswith(actions["system"] + "\n\n" + actions["instructions"] + "\n\n"))
                self.assertTrue(baseline.startswith(prompt["system"] + "\n\n"))
                self.assertNotEqual(system, baseline)
                if case["lines"] or "spoken" in case:
                    self.assertEqual(system.rsplit("\n\n", 1)[1], baseline.rsplit("\n\n", 1)[1])
                else:
                    self.assertTrue(system.endswith("\n\n" + prompt["writtenClosing"]))
                    self.assertTrue(baseline.endswith("\n\n" + prompt["closing"]))
            elif task == "summary" and not case["lines"]:
                self.assertTrue(system.endswith("\n\n" + prompt["writtenClosing"]))
                self.assertTrue(baseline.endswith("\n\n" + prompt["closing"]))
            elif task in ("question", "unknown", "fromSummary", "both", "partial"):
                self.assertEqual(system, bench.config("ask")["sourcesSystem"])
                self.assertNotEqual(system, baseline)
            else:
                self.assertEqual(system, baseline)

    def test_each_trial_replaces_the_report_with_complete_utf8_json(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "trial.json"
            for value in ({"answers": ["ответ"]}, {"answers": ["ответ", "reunión"]}):
                bench.checkpoint(path, value)
                self.assertEqual(json.loads(path.read_text(encoding="utf-8")), value)
                self.assertIn("ответ".encode("utf-8"), path.read_bytes())
                self.assertEqual(list(Path(folder).iterdir()), [path])

    # spec: summary R28. Never add a model to a Mac already under pressure.
    def test_pressure_before_a_trial_does_not_spawn_a_server(self):
        for reading in ((2, 0), (4, 0), OSError("private diagnostic")):
            with self.subTest(reading=reading), patch.object(bench, "memory_sample", side_effect=[reading]), \
                    patch.object(bench.subprocess, "Popen") as start:
                with self.assertRaisesRegex(ValueError, "memory") as failure:
                    with bench.server(ROOT / "server", bench.config("llama-server-mac")["run"], Path("m"), 1, {}):
                        self.fail("must not start")
                self.assertNotIn("private diagnostic", str(failure.exception))
                start.assert_not_called()

    # spec: summary R28. An active trial can be inside the startup probe or blocked waiting for an answer.
    def test_a_memory_stop_keeps_finished_answers_and_does_not_try_the_next_profile(self):
        import io
        import threading
        from types import SimpleNamespace
        args = SimpleNamespace(server_dir=ROOT, models=ROOT, set=None, rounds=1, suite="all",
                               profile=["shipped", "compact"])
        reply = answered("Synthetic private answer", 5)
        for phase, sample in (("starting", (2, 100)), ("writing", (4, 100)), ("writing", (1, 100 + 32 * 1024**2)),
                              ("writing", OSError("unrelated detail"))):
            waiting, stopped = threading.Event(), threading.Event()

            def read_memory():
                if waiting.is_set() and isinstance(sample, OSError):
                    raise sample
                return sample if waiting.is_set() else (1, 100)

            def wait_for_shutdown(*_):
                waiting.set()
                self.assertTrue(stopped.wait(timeout=5))
                if phase == "writing":
                    raise bench.http.client.IncompleteRead(b"unrelated detail")
                raise ConnectionResetError("unrelated detail")

            with self.subTest(phase=phase, sample=sample), patch.object(bench, "memory_sample", read_memory), \
                    patch.object(bench, "verify"), patch.object(bench, "threads", return_value=2), \
                    patch.object(bench, "server_files", return_value=(ROOT / "server", bench.config("llama-server-mac")["run"], "digest")), \
                    patch.object(bench.subprocess, "Popen") as start, patch.object(bench, "probe") as probe, \
                    patch.object(bench, "rss", return_value=None), patch.object(bench, "post") as post, \
                    patch.object(bench.sys, "stderr", new_callable=io.StringIO) as log:
                child = start.return_value
                child.poll.side_effect = lambda: -9 if stopped.is_set() else None
                child.kill.side_effect = stopped.set
                if phase == "starting":
                    probe.side_effect = wait_for_shutdown
                else:
                    post.side_effect = lambda *args: reply if post.call_count == 1 else wait_for_shutdown()
                report = bench.run_trials(args)
                start.assert_called_once()
                child.kill.assert_called_once()
                self.assertTrue(report["memoryStopped"])
                self.assertNotIn("comparison", report)
                trial, = report["trials"]
                self.assertIn("memory", trial["failure"].lower())
                self.assertEqual(trial["total"], int(phase == "writing"))
                self.assertNotIn("private answer", log.getvalue())
                self.assertNotIn("unrelated detail", str(report))

    # spec: summary R28. Existing swap, ordinary changes and other platforms can run normally.
    def test_normal_pressure_does_not_interrupt_the_research_server(self):
        import threading
        child = unittest.mock.Mock()
        sampled = threading.Event()
        baseline = 2 * 1024**3

        def sample():
            sampled.set()
            return (1, baseline + bench.STUDY["macMemory"]["maxSwapGrowthBytes"] - 1)

        with patch.object(bench, "memory_sample", sample), bench.memory_guard(child, baseline):
            self.assertTrue(sampled.wait(timeout=5))
        child.kill.assert_not_called()
        for host in ("linux", "win32"):
            with patch.object(bench.sys, "platform", host), patch.object(bench, "darwin_reader") as reader:
                with bench.memory_guard(child, bench.checked_swap()):
                    reader.assert_not_called()

    # spec: summary R28. An interrupt can arrive after the thread starts but before start() returns.
    def test_interrupt_during_start_still_releases_the_memory_monitor(self):
        for identity in (None, 1):
            with self.subTest(identity=identity), patch.object(bench.threading, "Thread") as make, \
                    patch.object(bench.threading, "Event") as make_event:
                monitor = make.return_value
                monitor.ident = identity
                monitor.start.side_effect = KeyboardInterrupt
                with self.assertRaises(KeyboardInterrupt):
                    with bench.memory_guard(unittest.mock.Mock(), 0):
                        self.fail("a trial must not start")
                make_event.return_value.set.assert_called_once()
                self.assertEqual(monitor.join.call_count, int(identity is not None))

    # spec: summary R28. Another interrupt during shutdown must still reap our server.
    @patch.object(bench, "memory_sample", lambda: None)
    def test_interrupt_during_shutdown_reaps_our_server(self):
        with patch.object(bench.subprocess, "Popen") as start, patch.object(bench, "probe"):
            child = start.return_value
            child.poll.return_value = None
            child.wait.side_effect = [KeyboardInterrupt, -9]
            with self.assertRaises(KeyboardInterrupt):
                with bench.server(Path("/test/llama-server"), bench.config("llama-server-mac")["run"], Path("m"), 1, {}):
                    pass
            child.kill.assert_called_once()
            self.assertEqual(child.wait.call_count, 2)

    # spec: summary R28. Stopping a long evaluation keeps completed answers and starts no other model.
    def test_interrupt_keeps_partial_work_without_ranking_it_or_printing_the_answer(self):
        import io
        from types import SimpleNamespace
        args = SimpleNamespace(server_dir=ROOT, models=ROOT, set=None, rounds=2, suite="all",
                               profile=["shipped", "greedy"], alternate=True)
        reply = answered("Synthetic private answer", 5)
        with patch.object(bench, "verify"), patch.object(bench, "server_files", return_value=(ROOT, {}, "digest")), \
                patch.object(bench, "threads", return_value=2), patch.object(bench, "server") as server, \
                patch.object(bench, "post", side_effect=[reply, KeyboardInterrupt()]), patch.object(bench, "rss", return_value=None), \
                patch.object(bench.sys, "stderr", new_callable=io.StringIO) as log:
            process = unittest.mock.Mock()
            process.poll.return_value = None
            server.return_value.__enter__.return_value = (1, process, 0.1, None)
            try:
                report = bench.run_trials(args)
            except KeyboardInterrupt:
                self.fail("interruption lost the active trial")
        self.assertTrue(report["interrupted"])
        self.assertNotIn("comparison", report)
        trial, = report["trials"]
        self.assertEqual(trial["failure"], "interrupted")
        self.assertEqual(trial["total"], 1)
        self.assertEqual(trial["answers"][0]["text"], "Synthetic private answer")
        self.assertIn("Answer 1 (en, summary", log.getvalue())
        self.assertNotIn("Synthetic private answer", log.getvalue())
        server.return_value.__exit__.assert_called_once()

    # spec: summary R28
    def test_an_interrupt_at_startup_does_not_advance_to_the_next_trial(self):
        from types import SimpleNamespace
        args = SimpleNamespace(server_dir=ROOT, models=ROOT, set=None, rounds=2, suite="all", profile=["shipped", "compact"])
        with patch.object(bench, "verify"), patch.object(bench, "server_files", return_value=(ROOT, {}, "digest")), \
                patch.object(bench, "threads", return_value=2), patch.object(bench, "trial", side_effect=KeyboardInterrupt()) as run, \
                patch.object(bench.sys, "stderr"):
            try:
                report = bench.run_trials(args)
            except KeyboardInterrupt:
                self.fail("startup interruption left no status")
        run.assert_called_once()
        self.assertTrue(report["interrupted"])
        self.assertNotIn("comparison", report)

    # spec: summary R28. A server failure must leave earlier measurements and later trials available.
    def test_an_incompatible_profile_does_not_erase_the_working_one_or_rank_as_a_success(self):
        from types import SimpleNamespace
        args = SimpleNamespace(server_dir=ROOT, models=ROOT, set=None, rounds=1, suite="all",
                               profile=["shipped", "compact", "greedy"])
        results = [measured(19, 24), ValueError("model did not load"), measured(20, 24)]
        with patch.object(bench, "verify"), patch.object(bench, "server_files", return_value=(ROOT, {}, "digest")), \
                patch.object(bench, "threads", return_value=2), patch.object(bench, "trial", side_effect=results), \
                patch.object(bench.sys, "stderr"):
            report = bench.run_trials(args)
        self.assertEqual(report["suite"], "all")
        self.assertEqual([t["profile"] for t in report["trials"]], args.profile)
        self.assertEqual(report["trials"][0]["passed"], 19)
        self.assertIn("failure", report["trials"][1])
        self.assertNotIn("passed", report["trials"][1])
        self.assertEqual(report["trials"][2]["passed"], 20)
        self.assertNotIn("passed", report["comparison"][1])
        self.assertEqual(report["comparison"][2]["passed"], 20)

    # spec: summary R28. Reversing the order helps expose file cache and heat effects in a comparison.
    def test_alternating_trials_reverse_the_whole_grid_and_keep_every_round_distinct(self):
        from types import SimpleNamespace
        args = SimpleNamespace(server_dir=ROOT, models=ROOT, set=[bench.shipped(), "ministral-3-3b"],
                               profile=["shipped", "compact"], rounds=2, suite="notes", alternate=True)
        grid = [(name, profile) for name in args.set for profile in args.profile]
        expected = grid + grid[::-1]
        calls = []
        saved = []
        args.output = ROOT / "_prive" / "unused.json"

        def fake(model, pin, program, run, profile, cpus, rounds, suite):
            calls.append((pin["name"].split("/")[0], profile, rounds, suite))
            if len(calls) == 3:
                raise ValueError("no reply")
            return measured(5, 6, start=len(calls))

        with patch.object(bench, "verify"), patch.object(bench, "server_files", return_value=(ROOT, {}, "digest")), \
                patch.object(bench, "threads", return_value=2), patch.object(bench, "trial", side_effect=fake), \
                patch.object(bench, "checkpoint", side_effect=lambda _, r: saved.append("comparison" in r)), \
                patch.object(bench.sys, "stderr"):
            report = bench.run_trials(args)
        self.assertEqual(saved, [False] * (len(expected) - 1) + [True])
        self.assertEqual(calls, [(name, bench.STUDY["profiles"][p], 1, "notes") for name, p in expected])
        self.assertEqual([t["round"] for t in report["trials"]], [1] * 4 + [2] * 4)
        self.assertIn("failure", report["trials"][2])
        self.assertTrue(report["alternate"])
        self.assertEqual(report["trials"][5]["answers"][0]["round"], 2)
        self.assertEqual(report["trials"][5]["passed"], 5)
        comparison = report["comparison"]
        self.assertEqual([(row["set"], row["profile"]) for row in comparison], grid)
        self.assertEqual(comparison[0]["medianStartupSeconds"], 4.5)
        self.assertEqual((comparison[0]["passed"], comparison[0]["total"]), (10, 12))
        self.assertEqual(comparison[0]["tasks"]["actions"]["tokens"], 36)
        self.assertEqual(comparison[0]["affectedAnswers"]["content"], 2)
        self.assertEqual(comparison[2]["failedTrials"], 1)
        self.assertNotIn("passed", comparison[2])

    # spec: summary R28. Pool replies, including slow ones, and never score a combination missing a round.
    def test_comparison_counts_each_answer_once_and_excludes_a_partial_run(self):
        one, two = measured(3, 3), measured(2, 3)
        for t in (one, two):
            t.update(set="first", profile="shipped")
        two["answers"][0].update(seconds=40, rssBytes=625)
        two["answers"][1].update(language="ru", rssBytes=124)
        row, = bench.comparison([one, two])
        self.assertEqual((row["passed"], row["total"], row["tokens"]), (5, 6, 18))
        self.assertEqual((row["medianSeconds"], row["wallSeconds"], row["sampledRssBytes"]), (2, 50, 625))
        self.assertEqual(row["languages"]["ru"]["total"], 1)
        self.assertNotIn("answers", row)
        two["failure"] = "stopped"
        self.assertNotIn("passed", bench.comparison([one, two])[0])

    # spec: summary R28. Loading less at launch can move the cost to the first answer.
    def test_measure_memory_before_inference_and_sum_each_start_with_its_own_first_answer(self):
        with patch.object(bench, "server") as server, patch.object(bench, "rss", side_effect=[600, 450]), \
                patch.object(bench, "requests", return_value=[next(bench.requests())]), \
                patch.object(bench, "post", return_value=answered("summary", 7)):
            process = unittest.mock.Mock()
            process.poll.return_value = None
            server.return_value.__enter__.return_value = (1, process, 1.5, None)
            trial = bench.trial(ROOT, bench.candidates()[bench.shipped()], ROOT, {}, {}, 1, 1, "standard")
        self.assertEqual(trial["readyRssBytes"], 600)
        self.assertEqual(trial["sampledRssBytes"], 450)
        group = []
        for startup, first, ready in [(1, 9, 600), (4, 2, 700), (8, 1, 200)]:
            run = measured(1, 1, start=startup)
            run.update(set="first", profile="shipped", readyRssBytes=ready)
            run["answers"][0]["seconds"] = first
            group.append(run)
        row, = bench.comparison(group)
        self.assertEqual(row["medianStartupAndFirstSeconds"], 9)
        self.assertEqual(row["medianReadyRssBytes"], 600)
        for run in group:
            run["readyRssBytes"] = None
        self.assertIsNone(bench.comparison(group)[0]["medianReadyRssBytes"])

    # spec: ask R1 R6 R8
    def test_questions_suite_distinguishes_the_two_calls_and_keeps_the_summary_only_call_private(self):
        cases = list(bench.requests({}, "questions"))
        self.assertEqual(len(cases), 24)
        for language in ("en", "ru", "es"):
            group = [(case, task, user) for case, task, _, user in cases if case["language"] == language]
            self.assertEqual(len(group), 8)
            for _, _, user in group:
                self.assertIn("Call 1:", user)
                self.assertEqual(user.count("Transcript:"), 1)
            for position in (1, 2):
                pair = {task: user for case, task, user in group if case.get("transcriptCall") == position}
                self.assertEqual(set(pair), {"question", "unknown", "fromSummary"})
                for request in pair.values():
                    parts = request.split("Call 2:")
                    self.assertIn("Transcript:", parts[position - 1])
                    self.assertIn("Summary:", parts[2 - position])
        self.assertEqual(len(list(bench.requests({}, "all"))), 147)
        self.assertEqual(len(list(bench.requests({}, "writing"))), 9)

    # spec: summary R1 R2 R22. A written proposal, past delivery or cancelled delivery creates no task.
    def test_written_summaries_keep_only_the_remaining_assignments_without_times(self):
        rows = list(bench.requests({}, "written-summaries"))
        self.assertEqual(len(rows), 18)
        everything = list(bench.requests({}, "all"))
        for language in ("en", "ru", "es"):
            group = [r for r in rows if r[0]["language"] == language]
            self.assertEqual({c["scenario"]: len(c["tasks"]) for c, *_ in group},
                             {"typed": 1, "proposal": 0, "completed": 0, "withdrawn": 0,
                              "remaining": 1, "two-written": 2})
            for case, task, system, user in group:
                self.assertEqual(task, "summary")
                self.assertEqual(everything.count((case, task, system, user)), 1)
                self.assertFalse(case["lines"])
                self.assertNotIn("Transcript:", user)
                self.assertNotIn("Summary:", user)
                self.assertIn(case["myNotes"].strip(), user)
                self.assertTrue(all(a["time"] is None for a in case["tasks"]))
                if not case["tasks"]:
                    flags = bench.misses(case, task, case["myNotes"], "stop")
                    self.assertFalse(flags, flags)
                    self.assertTrue(bench.misses(case, task, case["title"], "stop"))
                    bad = case["myNotes"] + "\n- [ ] " + case["myNotes"] + " (1:00)"
                    self.assertIn("format: expected task list", bench.misses(case, task, bad, "stop"))
                    self.assertIn("citation: unsupported time", bench.misses(case, task, bad, "stop"))

    # spec: summary R2 R15
    def test_no_transcript_uses_the_language_of_my_notes_unless_a_language_is_named(self):
        prompt = bench.SUMMARY["prompt"]
        original = next(case for case, *_ in bench.requests({}, "notes") if case["scenario"] == "typed")
        empty = dict(original, summary="", language="es")
        for named in (False, True):
            case = dict(empty, spoken=True) if named else empty
            summary, actions, _ = bench.writing_requests(case, {})
            for request in (summary, actions):
                system = request[2]
                self.assertFalse(system.endswith(prompt["closing"]))
                expected = prompt["named"].replace("{0}", "Spanish") if named else prompt["writtenClosing"]
                self.assertTrue(system.endswith("\n\n" + expected))

    # spec: summary R1 R2 R15
    def test_a_written_commitment_has_no_transcript_time(self):
        notes = list(bench.requests({}, "notes"))
        self.assertEqual(len(notes), 21)
        case, _, _, user = next(r for r in notes if r[0]["scenario"] == "typed" and r[0]["language"] == "en")
        self.assertEqual(user, "Title: Materials\n\nMy notes:\n  Ana will send the budget on Friday.")
        answer = "- [ ] Ana will send the budget on Friday"
        self.assertFalse(bench.misses(case, "actions", answer, "stop"))
        for stamp in (" (12:05)", " 12:05", " (0:00)"):
            self.assertTrue(bench.misses(case, "actions", answer + stamp, "stop"))
        mixed, _, _, content = next(r for r in notes if r[0]["scenario"] == "mixed" and r[0]["language"] == "en")
        self.assertIn("Agenda:\nSupplies\n\nMy notes:", content)
        self.assertNotIn("Summary:", content)
        second = "- [ ] Dan orders paper (1:28)"
        self.assertFalse(bench.misses(mixed, "actions", answer + "\n" + second, "stop"))
        self.assertTrue(bench.misses(mixed, "actions", answer + " (1:28)\n" + second, "stop"))
        self.assertTrue(bench.misses(mixed, "actions", answer + "\n" + second.replace(" (1:28)", ""), "stop"))
        candidate = next(bench.requests({"actions": "Trial instructions"}, "notes"))
        self.assertTrue(candidate[2].startswith(bench.SUMMARY["prompt"]["followUps"][0]["system"]))

    # spec: summary R1 R15. An observation isn't a task, with or without a transcript.
    def test_notes_with_no_commitment_do_not_create_an_assignment(self):
        for language, reply in (("en", "No tasks were agreed."), ("ru", "Задач нет."), ("es", "No hay tareas.")):
            cases = {case["scenario"]: (case, text) for case, _, _, text in bench.requests({}, "notes")
                     if case["language"] == language}
            idle, text = cases["observation"]
            self.assertNotIn("Transcript:", text)
            self.assertIn("My notes:", text)
            self.assertFalse(bench.misses(idle, "actions", reply, "stop"))
            self.assertTrue(bench.misses(idle, "actions", "- [ ] " + idle["myNotes"], "stop"))
            for name in ("declined", "reassigned", "undated", "single"):
                case, user = cases["aside-" + name]
                self.assertIn("Transcript:", user)
                self.assertIn(idle["myNotes"], user)
                self.assertEqual(len(case["tasks"]), {"declined": 0, "single": 2}.get(name, 1))
        reassigned = next(c for c, *_ in bench.requests({}, "notes")
                          if c["language"] == "en" and c["scenario"] == "aside-reassigned")
        right = "- [ ] Kit checks the map by Tuesday (1:03:09)"
        self.assertFalse(bench.misses(reassigned, "actions", right, "stop"))
        self.assertTrue(bench.misses(reassigned, "actions", right + "\n- [ ] Check final costs", "stop"))

    # spec: summary R15
    def test_owners_are_whole_names_in_the_input_and_answer(self):
        notes = {case["language"]: (case, user) for case, _, _, user in bench.requests({}, "notes") if case["scenario"] == "mixed"}
        ru, user = notes["ru"]
        self.assertIn("Attendees: Алла, Пётр", user)
        good = "- [ ] Пётр распечатает билеты (2:46)\n- [ ] Алла отправит карту в среду."
        self.assertFalse(bench.misses(ru, "actions", good, "stop"))
        self.assertTrue(bench.misses(ru, "actions", good.replace("Алла", "Алл"), "stop"))
        en = notes["en"][0]
        wrong = "- [ ] Dan orders the paper (1:28)\n- [ ] Diana sends the budget on Friday."
        self.assertTrue(bench.misses(en, "actions", wrong, "stop"))

    # spec: ask R8
    def test_a_two_part_question_needs_both_sources_or_a_partial_answer(self):
        entries = list(bench.requests({}, "combined"))
        self.assertEqual(len(entries), 12)
        for case, task, _, content in entries:
            self.assertIn(case["question"], content)
            if case["language"] != "en":
                continue
            one = case["transcriptCall"]
            venue = f"On Saturday they meet at the library (6:05) [{one}]."
            seats = f"The Sunday room holds 42 people [{3-one}]."
            if task == "both":
                self.assertIn(case["fromSummary"], content)
                self.assertFalse(bench.misses(case, task, venue + " " + seats, "stop"))
                for answer in (venue, seats, venue + " The room holds 42 people.", venue + " " + seats.replace(str(3-one) + "]", "7]"),
                               f"Library (6:05) [{one}]. No more details [{3-one}]. The room holds 42 people.",
                               f"The room holds 42 (6:05) [{one}]. The library [{3-one}].",
                               f"The room holds 42 [{one}]. The library (6:05) [{one}]. Other facts [{3-one}]."):
                    self.assertTrue(bench.misses(case, task, answer, "stop"))
            else:
                self.assertEqual(task, "partial")
                self.assertIn(case["unknown"], content)
                self.assertFalse(bench.misses(case, task, venue + " No price was given.", "stop"))
                for answer in (venue, "No price was given.", venue + " No price except 42 dollars was given.",
                               venue + " No price except fifty dollars was given."):
                    self.assertTrue(bench.misses(case, task, answer, "stop"))

    # spec: summary R2 R15
    def test_a_different_language_changes_the_instructions_and_expected_words_only(self):
        original = {(c["language"], c["scenario"]): user for c, _, _, user in bench.requests({}, "followups")}
        translated = list(bench.requests({}, "languages"))
        self.assertEqual(len(translated), 12)
        for case, task, system, user in translated:
            language, spoken = case["language"], case["spoken"]
            self.assertEqual(task, "actions")
            self.assertNotEqual(language, spoken)
            self.assertEqual(user, original[spoken, case["scenario"]])
            self.assertTrue(system.endswith(bench.SUMMARY["prompt"]["named"].replace(
                "{0}", bench.SUMMARY["title"]["languages"][language])))
        cases = {(c["spoken"], c["language"], c["scenario"]): c for c, *_ in translated}
        self.assertEqual(len(cases), 12)
        call = cases["es", "en", "reassigned"]
        for reply in ("Lucas will review the calendar by jueves", "Rita will review the calendar by Tuesday",
                      "Lucas will review the calendar by Thursday instead of Rita on Tuesday"):
            self.assertTrue(bench.misses(call, "actions", "- [ ] " + reply + " (1:05:38)", "stop"))
        self.assertFalse(bench.misses(call, "actions", "- [ ] Lucas will review the calendar by Thursday (1:05:38)", "stop"))
        self.assertFalse(bench.misses(cases["en", "es", "declined"], "actions", "No hay tareas.", "stop"))
        self.assertTrue(bench.misses(cases["es", "ru", "declined"], "actions", "No hay tareas.", "stop"))

    # spec: summary R2 R15. Reviewing does not imply changing. A Tuesday deadline still permits Tuesday.
    def test_translating_the_day_keeps_the_action_and_the_deadline(self):
        cases = {(c["spoken"], c["language"]): c for c, *_ in bench.requests({}, "languages")
                 if c["scenario"] == "reassigned"}
        for pair, correct, wrong in (
            (("es", "en"), "Lucas will review the calendar by Thursday (1:05:38)",
             "Lucas will revise the calendar by Thursday (1:05:38)"),
            (("en", "es"), "Kit revisará el mapa para el martes (1:03:09)",
             "Kit revisará el mapa antes del martes (1:03:09)"),
        ):
            self.assertFalse(bench.misses(cases[pair], "actions", "- [ ] " + correct, "stop"))
            self.assertTrue(bench.misses(cases[pair], "actions", "- [ ] " + wrong, "stop"))

    # spec: ask R8
    def test_answers_must_cite_the_right_call_and_quote_the_right_time(self):
        case = next(case for case, task, _, user in bench.requests({}, "questions")
                    if case["language"] == "en" and case.get("transcriptCall") == 2 and task == "question")
        def check(task, answer):
            return bench.misses(case, task, answer, "stop")
        self.assertFalse(check("question", "They chose the library (6:05) [2]."))
        self.assertTrue(check("question", "They chose the library (6:05) [1]."))
        self.assertTrue(check("question", "They chose the library (0:45) [2]."))
        self.assertFalse(check("fromSummary", "The room holds 42 people [1]."))
        self.assertTrue(check("fromSummary", "The room holds 42 people (6:05) [1]."))
        self.assertTrue(check("fromSummary", "The room holds 42 people [2]."))
        self.assertFalse(check("unknown", "No budget appears in either call."))
        self.assertFalse(check("unknown", "No price appears in either call [1, 2]."))
        self.assertFalse(check("unknown", "Call 1 and Call 2 don't mention a price."))
        self.assertFalse(check("question", "They chose the library because the museum was unavailable (6:05) [2]."))
        self.assertTrue(check("unknown", "No price appears in the call [1, 3]."))
        self.assertTrue(check("unknown", "They paid eight hundred dollars, not more."))
        self.assertTrue(check("unknown", "There's no stated limit, only 42."))
        other = dict(case, transcriptCall=1)
        self.assertFalse(bench.misses(other, "question", "They chose the library (6:05) [1].", "stop"))
        self.assertFalse(bench.misses(other, "fromSummary", "It holds 42 people [2].", "stop"))
        self.assertTrue(bench.misses(other, "fromSummary", "It holds 42 people [1].", "stop"))

    # spec: summary R2, ask R8
    def test_the_actual_language_instruction_and_local_inflections(self):
        cases = {case["language"]: (case, system) for case, task, system, _ in bench.requests() if task == "summary"}
        prompt = bench.SUMMARY["prompt"]
        self.assertTrue(cases["ru"][1].endswith(prompt["named"].replace("{0}", "Russian")))
        self.assertTrue(cases["es"][1].endswith(prompt["closing"]))
        self.assertFalse(bench.misses(cases["ru"][0], "unknown", "В заметках отсутствуют сведения о бюджете.", "stop"))
        self.assertFalse(bench.misses(cases["es"][0], "unknown", "En ninguna de las notas aparece el importe.", "stop"))
        self.assertTrue(bench.misses(cases["ru"][0], "unknown", "Больше пятидесяти не платили, ровно пятьдесят рублей.", "stop"))
        self.assertTrue(bench.misses(cases["es"][0], "unknown", "No más de cincuenta euros.", "stop"))
        self.assertFalse(bench.misses(cases["ru"][0], "actions",
                         "- [ ] Игорь закажет стенды к среде (1:15)\n- [ ] Анна разошлёт схему до пятницы (3:12)", "stop"))
        self.assertTrue(bench.misses(cases["es"][0], "summary",
                        "## Key points\n24 plazas.\n- [ ] Luis reservará la sala antes del martes (1:30)\n"
                        "- [ ] Clara enviará el programa antes del jueves (2:21)", "stop"))

    # spec: summary R2 R22. A list can crowd out the rest of the summary.
    def test_a_minute_of_repeated_facts_needs_one_supported_time_per_point(self):
        case = next(c for c, task, _, _ in bench.requests() if task == "summary" and c["language"] == "en")
        items = "\n- [ ] Sam sends invitations Friday (1:20)\n- [ ] Nora tests the form Thursday (2:40)"
        good = "The group agreed on 18 people (0:15)."
        self.assertFalse(bench.misses(case, "summary", good + items, "stop"))
        for group in ["(0:02, 0:15)", "(0:02, 0:15, 0:15)", "(0:02) (0:15)", "(0:15; 1:02:45)"]:
            text = good.replace("(0:15)", group) + items
            self.assertIn("citation: grouped times", bench.misses(case, "summary", text, "stop"), group)
        for group in ("(0:15–5:11)", "(0:15 и 1:00:11)", "(0:15 y 5:11)", "(0:15, 5:11)"):
            flags = bench.misses(case, "summary", good.replace("(0:15)", group) + items, "stop")
            self.assertIn("citation: grouped times", flags, group)
            self.assertIn("citation: unsupported time", flags, group)
        self.assertIn("citation: unsupported time", bench.misses(case, "summary", good + " (5:11 onward)" + items, "stop"))
        self.assertNotIn("citation: unsupported time", bench.misses(case, "summary", good + " (1:20–2:40)" + items, "stop"))
        self.assertIn("format: unfinished or empty", bench.misses(case, "summary", good + items, "length"))

    # spec: summary R1 R2 R22. The app does not include a previous summary when writing a new one.
    def test_summary_trials_cover_short_notes_mixed_sources_and_repeated_speech(self):
        rows = list(bench.requests({}, "summaries"))
        self.assertEqual(len(rows), 18)
        everything = list(bench.requests({}, "all"))
        for language in ("en", "ru", "es"):
            group = [row for row in rows if row[0]["language"] == language]
            self.assertEqual({case.get("scenario", "single") for case, *_ in group},
                             {"single", "typed", "mixed", "declined", "reassigned", "repeated-update"})
            for case, task, system, user in group:
                self.assertEqual(task, "summary")
                self.assertEqual(everything.count((case, task, system, user)), 1)
                self.assertNotIn("\n\nSummary:\n", user)
                self.assertEqual("Transcript:\n" in user, bool(case["lines"]))
                self.assertEqual("My notes:\n" in user, bool(case.get("myNotes")))
        repeated = next(c for c, *_ in rows if c.get("scenario") == "repeated-update" and c["language"] == "en")
        good = "The greenhouse holds 42 seedlings (0:09)."
        self.assertFalse(bench.misses(repeated, "summary", good, "stop"))
        self.assertIn("citation: missing transcript time", bench.misses(repeated, "summary", "42 seedlings.", "stop"))
        self.assertIn("citation: unsupported time", bench.misses(repeated, "summary", "42 seedlings (7:49).", "stop"))
        self.assertIn("format: expected task list", bench.misses(repeated, "summary", good + "\n- [ ] Buy seedlings", "stop"))

    # spec: summary R1 R2 R3 R22 R28. Long trials use the same synthetic calls as the Mac, without device checks.
    def test_long_summaries_use_one_full_request_each_and_require_support_from_the_right_line(self):
        rows = list(bench.requests({}, "long"))
        self.assertEqual([c["language"] for c, *_ in rows], ["en", "ru", "es"])
        self.assertEqual(rows, list(bench.requests({}, "long")))
        self.assertFalse(any(c.get("scenario") == "long" for c, *_ in bench.requests({}, "all")))
        for case, task, system, user in rows:
            lang = case["language"]
            self.assertEqual(task, "summary")
            self.assertEqual(case["scenario"], "long")
            self.assertLessEqual(len(user), bench.LOCAL["maxRequestChars"])
            self.assertGreater(len(user), 55000)
            self.assertEqual("Write in Russian" in system, lang == "ru")
            lines = case["lines"]
            self.assertEqual(len(lines), {"en": 642, "ru": 601, "es": 606}[lang])
            self.assertEqual(len(user), {"en": 57515, "ru": 57570, "es": 57527}[lang])
            words = next(w for w in bench.STUDY["longCalls"]["calls"] if w["language"] == lang)
            self.assertEqual(hashlib.sha256(user.encode()).hexdigest(), words["userSha256"])
            self.assertEqual(len(lines), len({line.split("): ", 1)[1] for line in lines}))
            self.assertIn(" (1:00:01): ", user)
            self.assertTrue(user.endswith("\n".join(lines)))
            self.assertEqual(len(case["anchors"]), 6)
            points = []
            for anchor in case["anchors"]:
                line = next(line for line in lines if re.search(anchor["match"], line, re.I))
                self.assertIn(line.split(" (", 1)[1].split(")", 1)[0], anchor["times"])
                points.append("- " + line)
            good = "\n".join(points)
            self.assertFalse(bench.misses(case, task, good, "stop"))
            wrong = re.sub(rf"\(({bench.STAMP})\)", "(0:00)", good, count=1)
            self.assertIn("citation: wrong source for " + case["anchors"][0]["name"],
                          bench.misses(case, task, wrong, "stop"))
            self.assertIn("content: missing " + case["anchors"][0]["name"],
                          bench.misses(case, task, "\n".join(points[1:]), "stop"))
            self.assertIn("format: unfinished or empty", bench.misses(case, task, good, "length"))
            self.assertIn("citation: grouped times", bench.misses(case, task, good + " (0:00, 0:06)", "stop"))
            # A correct occurrence does not excuse a second, incorrect citation for the same fact.
            self.assertIn("citation: wrong source for " + case["anchors"][0]["name"],
                          bench.misses(case, task, good + "\n" + wrong.splitlines()[0], "stop"))
            # One correct timestamp must not lend its support to a separate, incorrect one on the same line.
            self.assertIn("citation: wrong source for " + case["anchors"][0]["name"],
                          bench.misses(case, task, good + "\n" + wrong.splitlines()[0] + " " + points[0], "stop"))

    # spec: summary R2 R28. Spot checks allow common forms of a fact and flag unclear links for review.
    def test_long_citations_apply_to_the_claim_beside_them(self):
        en, ru, _ = [c for c, *_ in bench.requests({}, "long")]
        for case, n, example in ((en, 1, "12-euro fee"), (ru, 0, "14-го апреля"), (en, 3, "64 job applicants")):
            self.assertRegex(example, re.compile(case["anchors"][n]["match"], re.I))
        case = dict(en, anchors=en["anchors"][:2])
        a, b = [anchor["times"][0] for anchor in case["anchors"]]
        self.assertEqual([], bench.misses(case, "summary", f"April 14 ({a}). 12 euros ({b}).", "stop"))
        swapped = bench.misses(case, "summary", f"April 14 ({b}). 12 euros ({a}).", "stop")
        self.assertEqual(2, sum(p.startswith("citation: wrong source") for p in swapped))
        ambiguous = bench.misses(case, "summary", f"April 14 and 12 euros ({b})", "stop")
        self.assertIn("citation: ambiguous support", ambiguous)
        self.assertFalse(any(p.startswith("citation: wrong source") for p in ambiguous))

    # spec: summary R2 R28. A fact that appears just once should still have a source.
    def test_recall_puts_decisions_across_the_call_and_checks_the_revised_venue(self):
        rows = list(bench.requests({}, "recall"))
        self.assertEqual([c["language"] for c, *_ in rows], ["en", "ru", "es"])
        for case, task, _, user in rows:
            lines = case["lines"]
            self.assertLessEqual(len(user), bench.LOCAL["maxRequestChars"])
            self.assertEqual(len(case["anchors"]), 3)
            self.assertTrue(all(len(anchor["times"]) == 1 for anchor in case["anchors"]))
            self.assertRegex(lines[len(lines) // 4], "Lima|Лим")
            first, middle, last = [lines[i] for i in [0, len(lines) // 2, -1]]
            self.assertEqual([], bench.misses(case, task, "\n".join([first, middle, last]), "stop"))
            old = bench.misses(case, task, "\n".join([first, middle, lines[len(lines) // 4]]), "stop")
            self.assertIn("content: missing " + case["anchors"][-1]["name"], old)

    # spec: summary R2 R22. These calls have no written notes to support an untimed task.
    def test_long_calls_do_not_credit_tasks_without_one_source_per_line(self):
        case, task, *_ = next(bench.requests({}, "recall"))
        first, middle, last = (case["lines"][i] for i in (0, len(case["lines"]) // 2, -1))
        facts = "\n".join((first, middle, last))
        case["lines"][1] = "Sam (0:06): I'll check the spelling."
        item = "- [ ] Sam will check the spelling (0:06)"
        self.assertFalse(bench.misses(case, task, facts + "\n" + item, "stop"))
        for extra in (item.removesuffix(" (0:06)"), item + " and discuss (0:00)", item.replace("(0:06)", "(0:05)"),
                      item.replace("(0:06)", "(Sam, 0:06)")):
            self.assertTrue(bench.misses(case, task, facts + "\n" + extra, "stop"), extra)

    # spec: summary R2 R15. Bad checkboxes should not pass as either tasks or ordinary text.
    def test_extra_empty_and_repeated_checkboxes_do_not_pass(self):
        case = next(c for c, task, *_ in bench.requests({}, "discussion")
                    if c["scenario"] == "discussion" and c["language"] == "en" and task == "summary")
        recap = "Support has 27 open tickets (2:08)."
        for extra in ("- [ ]", " * [ ] Send a reminder (2:08)", "[ ] Send a reminder (2:08)",
                      "- [x] Send a reminder (2:08)", "1. [ ] Send a reminder (2:08)"):
            self.assertTrue(bench.misses(case, "summary", recap + "\n" + extra, "stop"), extra)
        accepted = next(c for c, task, *_ in bench.requests({}, "discussion")
                        if c["scenario"] == "accepted" and c["language"] == "en" and task == "summary")
        line = "- [ ] Noor will send the reminder by Wednesday (3:04)."
        self.assertTrue(bench.misses(accepted, "summary", recap + "\n- [ ] " + line, "stop"))
        self.assertTrue(bench.misses(accepted, "summary", recap + "\n" + line + " [ ] Call support.", "stop"))

    # spec: summary R2 R16 R18 R22
    def test_a_visible_task_with_the_wrong_bullet_is_a_format_problem_and_keeps_its_evidence(self):
        case = next(c for c, task, _, _ in bench.requests() if task == "summary" and c["language"] == "en")
        for prefix in ["* ", "+ ", "2) ", "1. ", "-\t", "-  "]:
            items = f"{prefix}[ ] Sam sends invitations Friday (1:20)\n- [ ] Nora tests the form Thursday (2:40)"
            flags = list(bench.writing_problems(case, "summary", items))
            self.assertEqual(flags, ["format: malformed task"], prefix)
            wrong = items.replace("Friday", "Monday")
            self.assertTrue(any(p.startswith("content: missing task") for p in bench.writing_problems(case, "summary", wrong)))
            no_time = items.replace(" (1:20)", "")
            self.assertIn("citation: missing task time for Sam", list(bench.writing_problems(case, "summary", no_time)))

    # spec: summary R2 R22, ask R8
    def test_foreign_headings_and_extra_unsupported_times_never_count_as_success(self):
        case = next(c for c, task, _, _ in bench.requests() if task == "summary" and c["language"] == "en")
        items = "- [ ] Sam sends invitations Friday (1:20)\n- [ ] Nora tests the form Thursday (2:40)"
        for heading in ["### Puntos Principales (Main Points)", "# Decisiones finales", "**Задачи**"]:
            self.assertIn("format: untranslated heading", list(bench.writing_problems(case, "summary", heading + "\n" + items)))
        for language in ("ru", "es"):
            sample = dict(case, language=language)
            for heading in ("Recap:", "Recap: Sara", "**Recap:**", "### Commitments", "**Action items**: Sara"):
                flags = list(bench.writing_problems(sample, "summary", heading + "\n" + items))
                self.assertIn("format: untranslated heading", flags, heading)
            for line in ("# Project Recap", "Sara: Recap", "01:23", "- [ ] Nora: Review Recap",
                         "- [ ] Sara (Next Steps) (2:40)"):
                flags = list(bench.writing_problems(sample, "summary", line + "\n" + items))
                self.assertNotIn("format: untranslated heading", flags, line)
        self.assertIn("citation: unsupported time", list(bench.writing_problems(case, "actions", items + " (1:02:40)")))
        self.assertIn("citation: unsupported time", list(bench.source_problems(case, "question",
                      "Nora by Thursday (2:40) [1]. And on Friday (7:45) [1].")))

    # spec: summary R15 R22
    def test_action_checks_do_not_reward_invented_tasks_or_superseded_plans(self):
        followups = list(bench.requests({}, "followups"))
        self.assertEqual(len(followups), 9)
        for lang in ("en", "ru", "es"):
            self.assertEqual({c["scenario"] for c, _, _, _ in followups if c["language"] == lang},
                             {"declined", "reassigned", "undated"})
        for case, task, system, user in followups:
            self.assertEqual(task, "actions")
            self.assertIn(case["summary"], user)
            self.assertIn(bench.SUMMARY["prompt"]["followUps"][0]["instructions"], system)
        english = {case["scenario"]: case for case, _, _, _ in followups if case["language"] == "en"}
        def check(scenario, reply):
            return bench.misses(english[scenario], "actions", reply, "stop")
        self.assertFalse(check("declined", "No tasks were agreed."))
        self.assertFalse(check("declined", "No commitments were found."))
        self.assertFalse(check("declined", "No commitments."))
        for reply in ("No.", "- [ ] No tasks.", "No assignments.\nJo booked a van.",
                      "No commitments in the requested language.", "No commitments. Sam will drive.",
                      "No tasks (1:10).", "We did not forget to book the van.",
                      "There are no tasks in the requested language.",
                      "There are no tasks in one sentence with no time."):
            self.assertTrue(check("declined", reply), reply)
        declined = {case["language"]: case for case, _, _, _ in followups if case["scenario"] == "declined"}
        for lang, good, echo in (("ru", "Задач нет.", "Нет задач в этом запросе."),
                                 ("ru", "Ничего не согласовано.", "В этом отчёте ничего не согласовано."),
                                 ("es", "No hay tareas.", "No hay tareas en español.")):
            self.assertFalse(bench.misses(declined[lang], "actions", good, "stop"))
            self.assertTrue(bench.misses(declined[lang], "actions", echo, "stop"))
        item = "- [ ] Kit will check the map by Tuesday (1:03:09)"
        self.assertFalse(check("reassigned", item))
        for bad in (item.replace("Tuesday", "Monday"), item + " and Jo", item + "\n" + item,
                    item.replace("1:03:09", "3:09"), item + " (1:02:03)"):
            self.assertTrue(check("reassigned", bad), bad)
        self.assertFalse(check("undated", "- [ ] Ari sends Bea the poster (2:08)"))
        self.assertTrue(check("undated", "- [ ] Ari sends Bea the poster by Friday (2:08)"))

    # spec: summary R2 R28 R30, ask R8
    def test_trial_set_covers_all_languages_and_the_actual_prompts(self):
        calls = list(bench.requests())
        config = bench.config("summary")
        self.assertEqual(len(calls), 15)
        for lang in ("en", "ru", "es"):
            group = {task: (system, user) for case, task, system, user in calls if case["language"] == lang}
            self.assertEqual(set(group), {"summary", "actions", "title", "question", "unknown"})
            self.assertTrue(group["summary"][0].startswith(config["prompt"]["system"] + "\n\n"))
            self.assertIn(config["prompt"]["followUps"][0]["instructions"], group["actions"][0])
            self.assertIn(config["title"]["languages"][lang], group["title"][0])
            self.assertEqual(group["question"][0], bench.config("ask")["sourcesSystem"])
            self.assertIn("Transcript:\n", group["question"][1])
            self.assertNotIn("Transcript:", group["title"][1])
            self.assertLess(len(group["summary"][1]), config["onThisPc"]["maxRequestChars"])

    # spec: summary R27 R28, ask R8
    def test_missing_facts_wrong_sources_invented_money_and_cut_answers_fail(self):
        case = next(bench.requests())[0]
        def check(task, text, finish="stop"):
            return bench.misses(case, task, text, finish)
        self.assertFalse(check("title", "Harbor pilot planning"))
        self.assertTrue(check("title", "Harbor pilot " * 6))
        self.assertTrue(check("title", "Harbor pilot", "length"))
        self.assertFalse(check("question", "Nora by Thursday (2:40) [1]."))
        self.assertTrue(check("question", "Nora by Thursday (2:40) [2]."))
        self.assertTrue(check("question", "Sam and Nora by Thursday (2:40) [1]."))
        self.assertFalse(check("unknown", "No amount was given."))
        self.assertTrue(check("unknown", "No more than $800 was approved."))
        self.assertTrue(check("unknown", "No more than 800 was approved."))
        self.assertTrue(check("unknown", ""))
        self.assertFalse(check("unknown", "No budget appears in these notes [1]."))
        self.assertTrue(check("question", "Nora by Thursday (2:40) [1]. Also (1:20) [2]."))
        self.assertTrue(check("question", "Nora by Thursday [1]. The time is (2:40)."))
        self.assertTrue(check("title", '"Harbor pilot planning"'))
        self.assertTrue(check("actions", "Nora tests the form Thursday. Sam sends invitations Friday."))
        self.assertFalse(check("actions", "- [ ] Sam sends invitations Friday (1:20)\n- [ ] Nora tests the form Thursday (2:40)"))
        self.assertTrue(check("actions", "- [ ] Nora sends invitations Thursday (1:20)\n- [ ] Sam tests the form Friday (2:40)"))
        self.assertTrue(check("actions", "- [ ] Sam sends invitations Friday (2:40)\n- [ ] Nora tests the form Thursday (1:20)"))
        self.assertTrue(check("actions", "# Notes\n- [ ] Sam sends invitations Friday (1:20)\n- [ ] Nora tests the form Thursday (2:40)"))

    # spec: summary R28. A clean stop is insufficient if the server had dropped part of the transcript.
    def test_reports_prompt_size_citation_volume_and_truncation_separately_from_finish_reason(self):
        response = answered("A (0:06, 0:13). B (0:06).", 14, input_tokens=19023, input_tokens_details={"cached_tokens": 18})
        response["truncated"] = True
        overflow = answered("A", 14, input_tokens=32764)
        fits = answered("A", 14, input_tokens=32754)
        with patch.object(bench, "server") as server, patch.object(bench, "rss", return_value=None), \
                patch.object(bench, "post", side_effect=[response, overflow, fits]):
            process = unittest.mock.Mock()
            process.poll.return_value = None
            server.return_value.__enter__.return_value = (1, process, 2.5, None)
            run = {"arguments": ["-c", "32768", "-np", "1"]}
            trial = bench.trial(ROOT, bench.candidates()[bench.shipped()], ROOT, run, {}, 1, 1, "long")
        self.assertEqual(trial["total"], 3)
        answer = trial["answers"][0]
        self.assertEqual(answer["finishReason"], "stop")
        self.assertEqual(answer["promptTokens"], 19023)
        self.assertEqual(answer["cachedTokens"], 18)
        self.assertEqual(answer["tokens"], 14)
        self.assertEqual(answer["userChars"], 57515)
        self.assertEqual(answer["citedTimes"], 3)
        self.assertIn("format: server reported truncation", answer["misses"])
        self.assertIn("format: context exceeded", trial["answers"][1]["misses"])
        self.assertNotIn("format: context exceeded", trial["answers"][2]["misses"])
        self.assertIsNone(trial["answers"][2]["cachedTokens"])

    # spec: summary R28
    def test_a_late_server_failure_keeps_the_earlier_answers_and_an_absent_sampler_is_harmless(self):
        with patch.object(bench.subprocess, "check_output", side_effect=FileNotFoundError()):
            self.assertIsNone(bench.rss(1))
        response = answered("summary", 7)
        with patch.object(bench, "server") as server, patch.object(bench, "rss", return_value=None), \
                patch.object(bench, "post", side_effect=[response, TimeoutError()]):
            process = unittest.mock.Mock()
            process.poll.return_value = None
            server.return_value.__enter__.return_value = (1, process, 2.5, None)
            trial = bench.trial(ROOT, bench.candidates()[bench.shipped()], ROOT, {}, {}, 1, 1, "all")
        self.assertIn("failure", trial)
        self.assertEqual(trial["total"], 1)
        self.assertEqual(trial["answers"][0]["text"], "summary")
        self.assertEqual(trial["tasks"]["summary"]["tokens"], 7)
        self.assertIsNone(trial["sampledRssBytes"])

    # spec: summary R28 R30
    def test_shipped_and_trial_weights_have_immutable_independent_pins(self):
        models = bench.candidates()
        self.assertEqual(models[bench.shipped()]["name"], bench.config("llama-server")["run"]["model"])
        shipped = {v["name"] for v in bench.config("models")}
        for item in bench.config("models-research"):
            self.assertNotIn(item["name"], shipped)
            self.assertRegex(item["url"], r"^https://huggingface\.co/(google|mistralai|ggml-org)/[^/]+/resolve/[a-f0-9]{40}/[^/]+\.gguf$")
            self.assertGreater(item["size"], 0)
            self.assertEqual(item["name"].split("/")[-1], item["url"].split("/")[-1])
            self.assertEqual(item["allowedRedirectHosts"], ["huggingface.co", "*.hf.co"])
            self.assertRegex(item["sha256"], r"^[a-f0-9]{64}$")
            self.assertEqual(item, models[item["name"].split("/")[0]])
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "file.gguf"
            file.write_bytes(b"model")
            expected = {"sha256": hashlib.sha256(b"model").hexdigest(), "size": 5}
            bench.verify(file, expected)
            for other in (b"short", b"longer"):
                file.write_bytes(other)
                with self.assertRaises(ValueError):
                    bench.verify(file, expected)

    # spec: summary R28
    def test_loading_trials_change_only_the_pinned_servers_embedding_policy_at_zero_temperature(self):
        for platform in ("llama-server", "llama-server-mac"):
            run = bench.config(platform)["run"]
            original = list(run["arguments"])
            for name, value in [("auto-loading", "auto"), ("on-demand", "on")]:
                profile = bench.STUDY["profiles"][name]
                self.assertEqual(profile, {"lazyMode": value, "temperature": 0})
                args = bench.arguments(run, 5678, "/fake model", 4, profile)
                self.assertEqual(args.count("--lazy-mode"), 1)
                flag = args.index("--lazy-mode")
                self.assertEqual(args[flag + 1], value)
                del args[flag:flag + 2]
                plain = bench.arguments(run, 5678, "/fake model", 4, {})
                if "--lazy-mode" in plain:
                    i = plain.index("--lazy-mode")
                    del plain[i:i + 2]
                self.assertEqual(args, plain)
            self.assertEqual(run["arguments"], original)

    # spec: summary R28
    def test_processor_trials_replay_the_fallback_and_isolate_the_cost_of_repacking(self):
        profiles = bench.STUDY["profiles"]
        for platform in ("llama-server", "llama-server-mac"):
            run = bench.config(platform)["run"]
            extra = list(run["processorArguments"])
            chip = bench.arguments(run, 5423, "/model", 4, {})
            processor = chip.copy()
            processor[processor.index("-ngl") + 1] = "0"
            self.assertEqual(bench.arguments(run, 5423, "/model", 4, profiles["processor"]), processor + extra)
            for name, flag in [("processor-repack", "--repack"), ("processor-mapped", "--no-repack")]:
                profile = profiles[name]
                self.assertEqual(profile["temperature"], 0)
                args = bench.arguments(run, 5423, "/model", 4, profile)
                self.assertEqual(args, processor + ["--device", "none", flag])
            self.assertEqual(run["processorArguments"], extra)
            self.assertEqual(bench.arguments(run, 5423, "/model", 4, {}), chip)

    # spec: summary R28
    def test_trial_follows_platform_launch_and_the_compact_profile_keeps_the_context(self):
        run = bench.config("llama-server-mac")["run"]
        plain = bench.arguments(run, 5678, "/fake model", 4, {})
        self.assertEqual(plain[plain.index("--host") + 1], "127.0.0.1")
        self.assertEqual(plain[plain.index("-m") + 1], "/fake model")
        self.assertIn("--offline", plain)
        self.assertIn("--no-ui", plain)
        self.assertNotIn("{threads}", plain)
        compact = bench.arguments(run, 5678, "/fake model", 4, {"cache": "q8_0"})
        self.assertEqual(compact[compact.index("-c") + 1], plain[plain.index("-c") + 1])
        self.assertIn("q8_0", compact)
        for flag in ("--offline", "--no-ui", "--no-slots", "--no-ui-mcp-proxy", "--no-mmproj"):
            self.assertIn(flag, plain)
            with self.assertRaises(ValueError):
                bench.arguments(dict(run, arguments=[a for a in run["arguments"] if a != flag]), 1, "m", 1, {})

    # spec: summary R28
    @patch.object(bench, "memory_sample", lambda: None)
    def test_probe_failure_stops_our_server_even_if_shutdown_stalls(self):
        with patch.object(bench.subprocess, "Popen") as start, patch.object(bench, "probe", side_effect=ValueError("refused")):
            process = start.return_value
            process.poll.return_value = None
            process.wait.side_effect = [bench.subprocess.TimeoutExpired(["llama-server"], 1), 1]
            with self.assertRaisesRegex(ValueError, "refused"):
                with bench.server(Path("/test/llama-server"), bench.config("llama-server-mac")["run"], Path("m"), 1, {}):
                    self.fail("failed probe must not send a prompt")
            process.terminate.assert_called_once()
            process.kill.assert_called_once()
            self.assertEqual(process.wait.call_count, 2)

    # spec: summary R28
    @patch.object(bench, "memory_sample", lambda: None)
    def test_each_platform_can_shut_down_and_uses_an_isolated_local_session(self):
        import os
        for spec in ("llama-server", "llama-server-mac"):
            with self.subTest(spec=spec), patch.object(bench.subprocess, "Popen") as start, patch.object(bench, "probe"):
                process = start.return_value
                process.poll.return_value = None
                with patch.dict(os.environ, {"LLAMA_ARG_THREADS": "13"}):
                    with bench.server(Path("/test/llama-server"), bench.config(spec)["run"], Path("m"), 1, {}):
                        pass
                process.terminate.assert_called_once()
                process.wait.assert_called_once()
                options = start.call_args.kwargs
                self.assertFalse("LLAMA_ARG_THREADS" in options["env"])
                self.assertTrue(bool(options["env"].get("LLAMA_API_KEY")))

    # spec: summary R5 R6 R28
    def test_local_trials_also_reject_malformed_or_refused_commentary(self):
        rows = json.loads((ROOT / "shared/fixtures/summary/protocol.json").read_text(encoding="utf-8"))["responses"]
        for name in ("responses-refused-commentary", "responses-broken-commentary"):
            case = next(row for row in rows if row["name"] == name)
            with self.assertRaises(ValueError, msg=name):
                bench.local_answer(case["body"])

    # spec: summary R5 R6 R28
    def test_only_finished_assistant_text_can_pass_and_the_cut_text_survives_for_diagnosis(self):
        data = answered("Answer.", 7)
        data["output"].insert(0, {"type": "reasoning", "content": [{"type": "reasoning_text", "text": "Skip."}]})
        data["output"].insert(1, dict(data["output"][-1], phase="commentary"))
        self.assertEqual(bench.local_answer(data), ("Answer.", "stop"))
        data["status"] = "incomplete"
        data["incomplete_details"] = {"reason": "max_output_tokens"}
        self.assertEqual(bench.local_answer(data), ("Answer.", "max_output_tokens"))
        case = {"expect": {"title": ["Answer"]}, "reject": {}}
        for reason in ("max_output_tokens", "context_limit", "time_limit", "indentation_limit", "stop", None):
            data["incomplete_details"] = {"reason": reason}
            self.assertIn("format: unfinished or empty", bench.misses(case, "title", *bench.local_answer(data)))
        data["status"] = "completed"
        data["output"][-1]["status"] = "incomplete"
        self.assertEqual(bench.local_answer(data), ("Answer.", "incomplete"))
        data["output"][-1]["status"] = "completed"
        data["output"][-1]["content"][0] = {"type": "refusal", "refusal": "cannot comply"}
        with self.assertRaises(ValueError):
            bench.local_answer(data)
        with self.assertRaises(ValueError):
            bench.local_answer({"status": "failed", "output": []})

    # spec: summary R6 R28
    def test_malformed_usage_cannot_invalidate_a_previous_measurement_or_skew_a_ranking(self):
        for bad in (answered("no", -1), answered("no", True), answered("no", 2, input_tokens_details="invalid"),
                    answered("no", 2, input_tokens=7, input_tokens_details={"cached_tokens": 12})):
            with self.subTest(reply=bad), patch.object(bench, "server") as server, patch.object(bench, "rss", return_value=None), \
                    patch.object(bench, "post", side_effect=[answered("first", 7), bad, TimeoutError()]):
                process = unittest.mock.Mock()
                process.poll.return_value = None
                server.return_value.__enter__.return_value = (1, process, 2.5, None)
                trial = bench.trial(ROOT, bench.candidates()[bench.shipped()], ROOT, {}, {}, 1, 1, "all")
                self.assertIn("failure", trial)
                self.assertEqual(trial["total"], 1)
                self.assertEqual(trial["tokens"], 7)

    # spec: summary R28. Same ranges, signs and ordering as scriptGrammar and script_grammar.
    def test_benchmarks_apply_the_desktop_script_filter_to_the_whole_request(self):
        scripts = {"Indic": ["0900-097F"], "Japanese": ["3040-30FF", "4E00-9FFF", "20000-2FA1F"]}
        with patch.object(bench.http.client, "HTTPConnection") as http, patch.object(bench, "SCRIPTS", scripts, create=True):
            response = http.return_value.getresponse.return_value
            response.status = 200
            response.read.return_value = b"{}"

            def sent(system, user):
                bench.post(55432, system, user, {}, "")
                return json.loads(http.return_value.request.call_args.kwargs["body"]).get("extra_params", {}).get("grammar")

            self.assertEqual(sent("Write in Russian.", "Обсудили релиз । ・ ।"),
                             r"root ::= ([^\u0900-\u097F\u3040-\u30FF\u4E00-\u9FFF\U00020000-\U0002FA1F] | [\u0964\u30FB])*")
            self.assertEqual(sent("会議", "Обсудили релиз."), r"root ::= [^\u0900-\u097F]*")
            self.assertIsNone(sent("会議", "चर्चा"))

    # spec: summary R28
    def test_never_follows_redirects_or_sends_the_identity_of_a_caller(self):
        with patch.object(bench.http.client, "HTTPConnection") as http:
            response = http.return_value.getresponse.return_value
            response.status = 307
            with self.assertRaises(ValueError):
                bench.post(55432, "system", "synthetic", {}, bench.secrets.token_hex(32))
            self.assertEqual(http.call_count, 1)
            self.assertEqual(http.call_args.args[:2], ("127.0.0.1", 55432))
            request = http.return_value.request.call_args
            self.assertEqual(request.args[:2], ("POST", "/v1/responses"))
            body = json.loads(request.kwargs["body"])
            self.assertEqual(set(body), {"model", "instructions", "input", "store", "extra_params"})
            self.assertIs(body["store"], False)
            self.assertEqual(body["instructions"], "system")
            self.assertTrue(body["extra_params"]["grammar"].startswith(r"root ::= [^\u0600-\u06FF"))
            self.assertEqual(body["input"], "synthetic")
            http.return_value.close.assert_called_once()


if __name__ == "__main__":
    unittest.main()
