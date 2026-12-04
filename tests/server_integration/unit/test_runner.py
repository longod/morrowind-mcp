"""Unit tests for reusable server-integration case and status behavior."""

from __future__ import annotations

import json
from copy import deepcopy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, mock_open, patch

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT.parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(TESTS))

from case_api import CaseDefinition, CaseDefinitionError, Run, Scenario, Suite, Wait
from mwmcp_test_support.inspector import InspectorResponse, InvokeTypedToolCalls
from mwmcp_test_support.lifecycle import LifecycleError, PrepareMorrowindInput, SetTestContext
from runner import CaseExecutionError, CopyMwseLog, ExecuteSuite, GenerateSummary, IntegrationError, ListSaveNames, ReadinessFailed, ReadinessTimeout, ScreenshotArtifacts, WaitForReady
from suite_loader import LoadCases, LoadSuites
from suites import initial_addamasartus, terrain_addamasartus, terrain_draren_thiralas, terrain_navigate, terrain_partial
import run as integration_run


class IntegrationRunnerTests(unittest.TestCase):
    """Validate static runner behavior without launching Morrowind or Inspector."""

    def test_lists_non_quicksave_stems(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Seyda Neen.ess").touch()
            (root / "Quicksave.ess").touch()
            (root / "Quiksave.ess").touch()
            self.assertEqual(ListSaveNames(root), ["Seyda Neen"])

    def test_wait_for_ready_requires_matching_run_id(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            status_path = Path(directory) / "status.json"
            status_path.write_text(json.dumps({"run_id": "old", "state": "ready"}), encoding="utf-8")
            with patch("runner.time.monotonic", side_effect=[0, 1]), patch("runner.time.sleep"):
                with self.assertRaisesRegex(IntegrationError, "Timed out"):
                    WaitForReady(status_path, "new", 1)

    def test_readiness_timeout_retains_matching_last_status(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            status_path = Path(directory) / "status.json"
            status = {"run_id": "run-1", "state": "loading"}
            status_path.write_text(json.dumps(status), encoding="utf-8")
            with patch("runner.time.monotonic", side_effect=[0, 0, 1]), patch("runner.time.sleep"):
                with self.assertRaises(ReadinessTimeout) as context:
                    WaitForReady(status_path, "run-1", 1)
            self.assertEqual(context.exception.last_status, status)

    def test_wait_for_ready_retries_transient_read_errors(self) -> None:
        with patch("runner.ReadStatus", side_effect=OSError("sharing violation")), patch("runner.time.monotonic", side_effect=[0, 1]), patch("runner.time.sleep"):
            with self.assertRaises(ReadinessTimeout):
                WaitForReady(Path("status.json"), "run-1", 1)

    def test_readiness_failure_retains_lua_status(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            status_path = Path(directory) / "status.json"
            status = {"run_id": "run-1", "state": "failed", "loaded_filename": "quiksave", "quickload": True}
            status_path.write_text(json.dumps(status), encoding="utf-8")
            with self.assertRaises(ReadinessFailed) as context:
                WaitForReady(status_path, "run-1", 1)
            self.assertEqual(context.exception.status, status)

    def test_wait_for_ready_accepts_matching_ready_status(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            status_path = Path(directory) / "status.json"
            status_path.write_text(json.dumps({"run_id": "run-1", "state": "ready"}), encoding="utf-8")
            self.assertEqual(WaitForReady(status_path, "run-1", 1)["state"], "ready")

    def test_execute_suite_reuses_parameterized_case_and_wait(self) -> None:
        definition = CaseDefinition("read", {"method": "resources/read", "uri": "${uri}"}, parameters=frozenset({"uri"}))
        suite = Suite("test", None, (Run("read", uri="first"), Wait(0), Run("read", uri="second")))
        calls: list[str] = []
        log: list[str] = []
        def Invoke(endpoint, operation, timeout):
            calls.append(operation["uri"])
            return InspectorResponse(["inspector"], 0, "{}", "", {"result": {}})
        records = ExecuteSuite("http://test", suite, {"read": definition}, 1, Invoke, lambda document, assertions: [], log.append)
        self.assertEqual(calls, ["first", "second"])
        self.assertEqual([record["status"] for record in records], ["passed", "passed", "passed"])

    def test_execute_suite_records_failed_case_and_skips_remaining_cases(self) -> None:
        definition = CaseDefinition("read", {"method": "resources/read", "uri": "${uri}"}, parameters=frozenset({"uri"}))
        suite = Suite("test", None, (Run("read", uri="first"), Wait(1), Run("read", uri="second")))
        log: list[str] = []
        response = InspectorResponse(["inspector"], 0, "{}", "", {"result": {}})

        with self.assertRaises(CaseExecutionError) as context:
            ExecuteSuite("http://test", suite, {"read": definition}, 1, lambda *args: response,
                         lambda document, assertions: ["expected failure"], log.append)

        self.assertEqual([record["status"] for record in context.exception.records], ["failed", "skipped", "skipped"])
        self.assertIn("[FAILED] read", "\n".join(log))
        self.assertIn("[SKIPPED] read", "\n".join(log))

    def test_execute_suite_records_inspector_timeout_and_skips_remaining(self) -> None:
        definition = CaseDefinition("read", {"method": "resources/read", "uri": "test"})
        suite = Suite("test", None, (Run("read"), Wait(1), Scenario("later", lambda *args: None)))
        log: list[str] = []
        def Timeout(*args):
            raise subprocess.TimeoutExpired("inspector", 16)
        with self.assertRaises(CaseExecutionError) as context:
            ExecuteSuite("http://test", suite, {"read": definition}, 1,
                         Timeout, lambda document, assertions: [], log.append,
                         on_failure=lambda kind, case_id: log.append(f"capture {kind} {case_id}"))
        self.assertEqual([record["status"] for record in context.exception.records], ["failed", "skipped", "skipped"])
        self.assertIn("[FAILED] read", "\n".join(log))
        self.assertIn("timed out", context.exception.records[0]["error"])
        self.assertLess(log.index("capture failure read"), log.index("[SKIPPED] later"))

    def test_execute_suite_runs_stateful_scenario(self) -> None:
        calls: list[str] = []
        def Execute(endpoint, timeout, invoke, evaluate, log):
            calls.append(endpoint)
            log("scenario invoked")
            return {"selected": "spell"}
        suite = Suite("test", None, (Scenario("select-spell", Execute),))
        records = ExecuteSuite("http://test", suite, {}, 1, lambda *args: None, lambda document, assertions: [], lambda message: None)
        self.assertEqual(calls, ["http://test"])
        self.assertEqual(records[0]["details"], {"selected": "spell"})
        self.assertEqual(records[0]["status"], "passed")

    def test_loader_rejects_unknown_case(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "cases").mkdir()
            (root / "suites").mkdir()
            (root / "cases" / "common.py").write_text("from case_api import CaseDefinition\nCASES = {'known': CaseDefinition('known', {'method': 'tools/list'})}\n", encoding="utf-8")
            (root / "suites" / "bad.py").write_text("from case_api import Run, Suite\nSUITE = Suite('bad', None, (Run('missing'),))\n", encoding="utf-8")
            with self.assertRaisesRegex(CaseDefinitionError, "unknown case"):
                LoadSuites(root, LoadCases(root))

    def test_generate_summary_uses_server_integration_type(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            summary_path = root / "tests" / "logs" / "server_integration" / "summary_20260825_123456.json"
            summary_path.parent.mkdir(parents=True)
            summary_path.write_text("{}", encoding="utf-8")
            completed = type("Completed", (), {"returncode": 0})()
            with patch("runner.subprocess.run", return_value=completed) as run:
                result = GenerateSummary(root, "20260825_123456")
        command = run.call_args.args[0]
        self.assertIn("server_integration", command)
        self.assertIn("20260825_123456", command)
        self.assertTrue(run.call_args.kwargs["capture_output"])
        self.assertTrue(result["available"])
        self.assertTrue(result["should_read"])
        self.assertEqual(result["path"], summary_path)

    def test_generate_summary_reports_missing_artifact(self) -> None:
        completed = type("Completed", (), {"returncode": 0})()
        with tempfile.TemporaryDirectory() as directory, patch("runner.subprocess.run", return_value=completed):
            result = GenerateSummary(Path(directory), "20260825_123456")
        self.assertFalse(result["available"])
        self.assertFalse(result["should_read"])
        self.assertEqual(result["warning"], "Test summary was not created.")

    def test_generate_summary_retains_generator_output(self) -> None:
        completed = type("Completed", (), {"returncode": 1, "stdout": "stdout", "stderr": "stderr"})()
        with tempfile.TemporaryDirectory() as directory, patch("runner.subprocess.run", return_value=completed):
            result = GenerateSummary(Path(directory), "20260825_123456")
        self.assertEqual(result["stdout"], "stdout")
        self.assertEqual(result["stderr"], "stderr")

    def test_copy_mwse_log_reports_saved(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source_dir = root / "morrowind"
            source_dir.mkdir()
            source = source_dir / "MWSE.log"
            source.write_text("log", encoding="utf-8")
            destination = root / "artifacts" / "mwse.log"
            result = CopyMwseLog({"Paths": {"morrowindInstallDir": str(source_dir)}}, destination)
            self.assertEqual(result, {"state": "saved", "path": str(destination)})
            self.assertEqual(destination.read_text(encoding="utf-8"), "log")

    def test_copy_mwse_log_reports_missing_source(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            destination = root / "artifacts" / "mwse.log"
            result = CopyMwseLog({"Paths": {"morrowindInstallDir": str(root / "morrowind")}}, destination)
        self.assertEqual(result["state"], "missing")
        self.assertEqual(result["path"], str(destination))
        self.assertFalse(destination.exists())

    def test_copy_mwse_log_reports_copy_failure(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source_dir = root / "morrowind"
            source_dir.mkdir()
            (source_dir / "MWSE.log").write_text("log", encoding="utf-8")
            destination = root / "artifacts" / "mwse.log"
            with patch("runner.shutil.copy2", side_effect=OSError("locked")):
                result = CopyMwseLog({"Paths": {"morrowindInstallDir": str(source_dir)}}, destination)
        self.assertEqual(result["state"], "copy_failed")
        self.assertEqual(result["path"], str(destination))
        self.assertEqual(result["error"], "locked")

    def test_main_menu_context_uses_explicit_switch(self) -> None:
        completed = type("Completed", (), {"returncode": 0, "stderr": ""})()
        with patch("mwmcp_test_support.lifecycle._InvokePowerShell", return_value=completed) as invoke:
            SetTestContext(Path("C:/repo"), "skip", True, "run-1", None)
        command = invoke.call_args.args[1]
        self.assertIn("-ServerIntegrationMainMenu", command)
        self.assertNotIn("-ServerIntegrationSaveName", command)

    def test_saved_game_context_escapes_save_name(self) -> None:
        completed = type("Completed", (), {"returncode": 0, "stderr": ""})()
        with patch("mwmcp_test_support.lifecycle._InvokePowerShell", return_value=completed) as invoke:
            SetTestContext(Path("C:/repo"), "skip", True, "run-1", "Nerevar's Test")
        command = invoke.call_args.args[1]
        self.assertIn("-ServerIntegrationSaveName 'Nerevar''s Test'", command)

    def test_prepare_morrowind_input_uses_shared_script(self) -> None:
        completed = type("Completed", (), {"returncode": 0, "stdout": "[WARN] foreground not verified", "stderr": ""})()
        with patch("mwmcp_test_support.lifecycle.subprocess.run", return_value=completed) as invoke:
            preparation = PrepareMorrowindInput(Path("C:/repo"))
        command = invoke.call_args.args[0]
        self.assertEqual(Path(command[-1]), Path("C:/repo/tests/prepare_morrowind_input.ps1"))
        self.assertNotIn("mouse_event", " ".join(command))
        self.assertEqual(preparation, {"state": "prepared", "exit_code": 0, "stdout": completed.stdout, "stderr": ""})

    def test_prepare_morrowind_input_rejects_script_failure(self) -> None:
        completed = type("Completed", (), {"returncode": 1, "stdout": "", "stderr": "input unavailable"})()
        with patch("mwmcp_test_support.lifecycle.subprocess.run", return_value=completed):
            with self.assertRaisesRegex(LifecycleError, "input unavailable"):
                PrepareMorrowindInput(Path("C:/repo"))

    def test_runner_prepares_input_once_after_readiness(self) -> None:
        events: list[str] = []
        configuration = {
            "Connection": {"host": "127.0.0.1", "port": 8765, "url": "http://127.0.0.1:8765"},
            "Paths": {"modDataDir": "C:/mod-data", "morrowindInstallDir": "C:/morrowind"},
        }
        suite = Suite("suite", None, ())

        def record(name: str):
            def callback(*args, **kwargs):
                events.append(name)

            return callback

        with (
            patch.object(sys, "argv", ["run.py", "--suite", "suite", "--no-stop"]),
            patch("run.GetConfiguration", return_value=configuration),
            patch("run.LoadCases", return_value={}),
            patch("run.LoadSuites", return_value={"suite": suite}),
            patch("run.WriteJson"),
            patch("run.SetTestContext", side_effect=record("context")),
            patch("run.StartServer", side_effect=record("start")),
            patch("run.WaitForServer", side_effect=record("server-ready")),
            patch("run.WaitForReady", side_effect=record("game-ready")),
            patch("run.PrepareMorrowindInput", side_effect=record("prepare")) as prepare_input,
            patch("run.ExecuteSuite", side_effect=record("execute")),
            patch("run.ScreenshotArtifacts"),
            patch("run.GenerateSummary", return_value={"available": False, "warning": "not needed"}),
            patch("run.RemoveTestContext", side_effect=record("remove")),
            patch("pathlib.Path.open", mock_open()),
        ):
            result = integration_run.Main()

        self.assertEqual(result, 0)
        prepare_input.assert_called_once()
        self.assertLess(events.index("game-ready"), events.index("prepare"))
        self.assertLess(events.index("prepare"), events.index("execute"))

    def test_runner_skips_input_preparation_when_requested(self) -> None:
        configuration = {
            "Connection": {"host": "127.0.0.1", "port": 8765, "url": "http://127.0.0.1:8765"},
            "Paths": {"modDataDir": "C:/mod-data", "morrowindInstallDir": "C:/morrowind"},
        }
        suite = Suite("suite", None, ())
        with (
            patch.object(sys, "argv", ["run.py", "--suite", "suite", "--no-stop", "--no-foreground"]),
            patch("run.GetConfiguration", return_value=configuration),
            patch("run.LoadCases", return_value={}),
            patch("run.LoadSuites", return_value={"suite": suite}),
            patch("run.WriteJson"),
            patch("run.SetTestContext"),
            patch("run.StartServer"),
            patch("run.WaitForServer"),
            patch("run.WaitForReady"),
            patch("run.PrepareMorrowindInput") as prepare_input,
            patch("run.ExecuteSuite"),
            patch("run.ScreenshotArtifacts"),
            patch("run.GenerateSummary", return_value={"available": False, "warning": "not needed"}),
            patch("run.RemoveTestContext"),
            patch("pathlib.Path.open", mock_open()),
        ):
            result = integration_run.Main()

        self.assertEqual(result, 0)
        prepare_input.assert_not_called()

    def test_runner_reports_suite_loading_errors_without_traceback(self) -> None:
        with patch.object(sys, "argv", ["run.py"]), patch("run.LoadCases", side_effect=CaseDefinitionError("invalid suite")), patch("builtins.print") as print:
            self.assertEqual(integration_run.Main(), 2)
        self.assertTrue(any("[ERROR] invalid suite" in str(call) for call in print.call_args_list))

    def test_parser_enables_foreground_activation_by_default(self) -> None:
        with patch.object(sys, "argv", ["run.py"]):
            self.assertFalse(integration_run.CreateArgumentParser().parse_args().no_foreground)

    def test_parser_accepts_no_foreground(self) -> None:
        with patch.object(sys, "argv", ["run.py", "--no-foreground"]):
            self.assertTrue(integration_run.CreateArgumentParser().parse_args().no_foreground)

    def test_screenshot_capture_uses_ui_and_validated_resource_filename(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            configuration = {"Connection": {"url": "http://test"}, "Paths": {"modDataDir": directory}}
            invoke = Mock()
            screenshots = ScreenshotArtifacts(configuration, Path(directory) / "logs", "timestamp", "run-id", 1, invoke)
            screenshots.connected = True
            for kind, extension in (("failure", ".png"), ("final", ".jpg")):
                ordinal = len(screenshots.records) + 1
                name = f"screenshot_timestamp_{kind}_{ordinal}_run-id{extension}"
                invoke.return_value = InspectorResponse([], 0, "", "", {
                    "result": {"content": [{"type": "resource_link", "name": name}]}})
                screenshots.Capture(kind, "case/unsafe:id" if kind == "failure" else None)
                self.assertEqual(screenshots.records[-1]["state"], "requested")
                self.assertEqual(Path(screenshots.records[-1]["source"]).name, name)
                self.assertEqual(invoke.call_args.args[1]["arguments"], {
                    "capture_with_ui": True, "file_name": name[:-4]})
            self.assertNotEqual(screenshots.records[0]["requested_name"], screenshots.records[1]["requested_name"])

    def test_screenshot_capture_errors_are_evidence_only(self) -> None:
        errors = [RuntimeError("Inspector failed"), subprocess.TimeoutExpired("inspector", 16), OSError("unavailable")]
        with tempfile.TemporaryDirectory() as directory:
            configuration = {"Connection": {"url": "http://test"}, "Paths": {"modDataDir": directory}}
            for error in errors:
                with self.subTest(error=error):
                    screenshots = ScreenshotArtifacts(configuration, Path(directory), "timestamp", "run-id", 1, Mock(side_effect=error))
                    screenshots.connected = True
                    screenshots.Capture("final")
                    screenshots.WaitForFiles()
                    screenshots.Copy()
                    self.assertEqual(screenshots.records[0]["state"], "capture_failed")
                    self.assertIn(type(error).__name__, screenshots.records[0]["error"])
            for result in ({"isError": True}, {"content": []}, {"content": [{"type": "resource_link", "name": "../escape.jpg"}]}):
                with self.subTest(result=result):
                    invoke = Mock(return_value=InspectorResponse([], 0, "", "", {"result": result}))
                    screenshots = ScreenshotArtifacts(configuration, Path(directory), "timestamp", "run-id", 1, invoke)
                    screenshots.connected = True
                    screenshots.Capture("final")
                    self.assertEqual(screenshots.records[0]["state"], "capture_failed")

    def test_screenshot_waits_for_nonempty_stable_file_then_copies_without_deleting(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            screenshots = ScreenshotArtifacts({"Connection": {"url": "http://test"}, "Paths": {"modDataDir": directory}},
                                              root / "logs", "timestamp", "run-id", 1, None)
            source, destination = root / "source.jpg", root / "logs" / "screenshot_timestamp_final_1.jpg"
            record = {"state": "requested", "source": str(source), "path": str(destination), "error": None}
            screenshots.records.append(record)
            def WriteImage(seconds):
                source.write_bytes(b"image")
            with patch("runner.time.monotonic", return_value=0), patch("runner.time.sleep", side_effect=WriteImage) as sleep:
                screenshots.WaitForFiles()
            self.assertEqual(sleep.call_count, 2)
            self.assertEqual(record["state"], "ready")
            screenshots.Copy()
            self.assertEqual(record["state"], "saved")
            self.assertEqual(destination.read_bytes(), b"image")
            self.assertTrue(source.is_file())

    def test_screenshot_missing_or_copy_failed_is_retained(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            screenshots = ScreenshotArtifacts({"Connection": {"url": "http://test"}, "Paths": {"modDataDir": directory}},
                                              root / "logs", "timestamp", "run-id", 1, None)
            record = {"state": "requested", "source": str(root / "empty.jpg"), "path": str(root / "copy.jpg"), "error": None}
            Path(record["source"]).touch()
            screenshots.records.append(record)
            with patch("runner.time.monotonic", side_effect=[0, 5]), patch("runner.time.sleep") as sleep:
                screenshots.WaitForFiles()
            self.assertEqual(record["state"], "missing")
            sleep.assert_not_called()
            record["state"] = "ready"
            with patch("runner.shutil.copy2", side_effect=OSError("locked")):
                screenshots.Copy()
            self.assertEqual(record["state"], "copy_failed")

    def test_runner_captures_before_shutdown_and_copies_afterwards(self) -> None:
        configuration = {"Connection": {"host": "test", "port": 1, "url": "http://test"},
                         "Paths": {"modDataDir": "C:/mod-data", "morrowindInstallDir": "C:/morrowind"}}
        for failure_stage in (None, "case", "readiness", "prepare", "connection"):
            with self.subTest(failure_stage=failure_stage):
                events = []
                artifacts = Mock(records=[], connected=False)
                artifacts.Capture.side_effect = lambda kind, case_id=None: events.append(("capture", kind, artifacts.connected))
                artifacts.WaitForFiles.side_effect = lambda: events.append(("wait",))
                artifacts.Copy.side_effect = lambda: events.append(("copy",))
                def Execute(*args, on_failure):
                    if failure_stage == "case":
                        on_failure("failure", "case")
                        raise CaseExecutionError("case failed", [{"id": "case", "status": "failed"}])
                    return []
                with (
                    patch.object(sys, "argv", ["run.py", "--suite", "suite"]),
                    patch("run.GetConfiguration", return_value=configuration),
                    patch("run.LoadCases", return_value={}),
                    patch("run.LoadSuites", return_value={"suite": Suite("suite", None, ())}),
                    patch("run.WriteJson") as write,
                    patch("run.SetTestContext"), patch("run.StartServer"),
                    patch("run.WaitForServer", side_effect=LifecycleError("connection") if failure_stage == "connection" else None),
                    patch("run.WaitForReady", side_effect=ReadinessTimeout("readiness", None) if failure_stage == "readiness" else None),
                    patch("run.PrepareMorrowindInput", side_effect=LifecycleError("prepare") if failure_stage == "prepare" else None,
                          return_value={"state": "prepared", "stdout": "foreground confirmed"}),
                    patch("run.ExecuteSuite", side_effect=Execute),
                    patch("run.ScreenshotArtifacts", return_value=artifacts),
                    patch("run.StopServer", side_effect=lambda *args: events.append(("stop",))),
                    patch("run.CopyMwseLog", side_effect=lambda *args: events.append(("mwse",)) or {"state": "saved"}),
                    patch("run.GenerateSummary", return_value={"available": False, "warning": "not needed"}),
                    patch("run.RemoveTestContext"), patch("pathlib.Path.open", mock_open()),
                ):
                    exit_code = integration_run.Main()
                self.assertEqual(exit_code, 0 if failure_stage is None else 1)
                captures = [event[1] for event in events if event[0] == "capture"]
                self.assertEqual(captures, ["final"] if failure_stage is None else ["failure", "final"])
                self.assertLess(events.index(("wait",)), events.index(("stop",)))
                self.assertLess(events.index(("stop",)), events.index(("copy",)))
                self.assertLess(events.index(("mwse",)), events.index(("copy",)))
                result = write.call_args_list[-1].args[1]
                self.assertEqual(result["state"], "passed" if failure_stage is None else "failed")
                if failure_stage is None:
                    self.assertEqual(result["input_preparation"]["stdout"], "foreground confirmed")
                if failure_stage == "connection":
                    self.assertTrue(all(not event[2] for event in events if event[0] == "capture"))

    def test_runner_screenshot_errors_preserve_verdict_cleanup_and_no_stop(self) -> None:
        for mode in ("error", "timeout", "missing", "unavailable"):
            for no_stop in (False, True):
                with self.subTest(mode=mode, no_stop=no_stop), tempfile.TemporaryDirectory() as directory:
                    configuration = {"Connection": {"host": "test", "port": 1, "url": "http://test"},
                                     "Paths": {"modDataDir": directory, "morrowindInstallDir": directory}}
                    def Invoke(endpoint, operation, timeout):
                        if mode == "timeout":
                            raise subprocess.TimeoutExpired("inspector", timeout)
                        if mode == "error":
                            raise RuntimeError("capture failed")
                        name = operation["arguments"]["file_name"] + ".jpg"
                        return InspectorResponse([], 0, "", "", {"result": {"content": [{"type": "resource_link", "name": name}]}})
                    with (
                        patch.object(sys, "argv", ["run.py", "--suite", "suite", "--no-foreground"] + (["--no-stop"] if no_stop else [])),
                        patch("run.GetConfiguration", return_value=configuration),
                        patch("run.LoadCases", return_value={}),
                        patch("run.LoadSuites", return_value={"suite": Suite("suite", None, ())}),
                        patch("run.WriteJson") as write,
                        patch("run.SetTestContext"), patch("run.StartServer"),
                        patch("run.WaitForServer", side_effect=LifecycleError("unavailable") if mode == "unavailable" else None),
                        patch("run.WaitForReady"), patch("run.ExecuteSuite", return_value=[]),
                        patch("run.InvokeInspector", side_effect=Invoke),
                        patch("runner.time.monotonic", side_effect=[0, 5]),
                        patch("run.StopServer") as stop,
                        patch("run.CopyMwseLog", return_value={"state": "saved"}) as copy,
                        patch("run.GenerateSummary", return_value={"available": False, "warning": "not needed"}),
                        patch("run.RemoveTestContext") as cleanup, patch("pathlib.Path.open", mock_open()),
                    ):
                        exit_code = integration_run.Main()
                    result = write.call_args_list[-1].args[1]
                    expected = {"error": "capture_failed", "timeout": "capture_failed", "missing": "missing",
                                "unavailable": "server_unavailable"}[mode]
                    self.assertTrue(all(image["state"] == expected for image in result["screenshots"]))
                    self.assertEqual(exit_code, 1 if mode == "unavailable" else 0)
                    self.assertEqual(result["state"], "failed" if mode == "unavailable" else "passed")
                    self.assertEqual(stop.call_count, 0 if no_stop else 1)
                    self.assertEqual(copy.call_count, 0 if no_stop else 1)
                    cleanup.assert_called_once()
                    if mode != "unavailable":
                        self.assertEqual(result["input_preparation"]["state"], "skipped")


class TerrainScenarioTests(unittest.TestCase):
    """Check fixed-cell cache prerequisites without moving the player or starting the game."""

    def test_inactive_cache_visits_and_waits_each_fixed_cell_in_order(self) -> None:
        events = []
        final_status = {"active_cell_ids": ["exterior:same:-2,-7"],
                        "ready_cell_ids": [terrain_navigate.EXPECTED_CELL, "exterior:same:-2,-7"],
                        "resident_ready_count": 2, "active_ready_count": 1}
        responses = [{"retain_inactive_grids": True}, final_status, {"destination_walkable": True}]

        def WaitForGrid(endpoint, timeout, invoke, log, grid):
            events.append(("wait", grid))
            return {"grid": grid}

        def Walk(endpoint, timeout, invoke, log, destination, grid):
            events.append(("walk", grid, destination))
            return {"grid": grid}

        with (
            patch.object(terrain_navigate, "CallTool", side_effect=[{"result": {"structuredContent": value}} for value in responses]),
            patch.object(terrain_navigate, "WaitForActiveTerrain", side_effect=WaitForGrid),
            patch.object(terrain_navigate, "WalkFixedTerrain", side_effect=Walk),
        ):
            result = terrain_navigate.VerifyInactiveCache("http://test", 1, None, None, lambda message: None)
        self.assertEqual(events, [
            ("wait", (-2, -8)), ("walk", (-2, -8), terrain_navigate.CROSS_CELL_DESTINATION),
            ("wait", (-2, -7)), ("walk", (-2, -7), terrain_navigate.INACTIVE_CACHE_DESTINATION),
        ])
        self.assertEqual(result["grid_status"], final_status)
        self.assertEqual(result["adjacent_crossing"], {"grid": (-2, -8)})

    def test_inactive_cache_reports_failed_adjacent_crossing_without_attempting_far_cell(self) -> None:
        with (
            patch.object(terrain_navigate, "CallTool", return_value={"result": {"structuredContent": {"retain_inactive_grids": True}}}),
            patch.object(terrain_navigate, "WaitForActiveTerrain") as wait,
            patch.object(terrain_navigate, "WalkFixedTerrain", side_effect=RuntimeError("no_path")) as walk,
        ):
            with self.assertRaisesRegex(RuntimeError, "Inactive-cache prerequisite.*no_path"):
                terrain_navigate.VerifyInactiveCache("http://test", 1, None, None, lambda message: None)
        self.assertEqual(wait.call_count, 1)
        self.assertEqual(walk.call_count, 1)
        self.assertEqual(walk.call_args.args[-2:], (terrain_navigate.CROSS_CELL_DESTINATION, (-2, -8)))

    def test_wait_for_fixed_grid_requires_both_active_and_ready(self) -> None:
        cell_id = "exterior:fixed:-2,-7"
        statuses = [{"ready_cell_ids": [cell_id]}, {"active_cell_ids": [cell_id]},
                    {"active_cell_ids": [cell_id], "ready_cell_ids": [cell_id]}]
        with (
            patch.object(terrain_navigate, "CallTool", side_effect=[{"result": {"structuredContent": value}} for value in statuses]),
            patch.object(terrain_navigate.time, "monotonic", return_value=0),
            patch.object(terrain_navigate.time, "sleep") as sleep,
        ):
            status = terrain_navigate.WaitForActiveTerrain("http://test", 1, None, lambda message: None, (-2, -7))
        self.assertEqual(status, statuses[-1])
        self.assertEqual(sleep.call_count, 2)


class AddamasartusScenarioTests(unittest.TestCase):
    def Player(self):
        return {"cell": {"id": "Seyda Neen", "isInterior": False, "gridX": -2, "gridY": -9},
                "position": dict(initial_addamasartus.INITIAL_POSITION)}

    def Door(self):
        return {"id": initial_addamasartus.DOOR_REFERENCE,
                "cell": {"id": "Bitter Coast Region", "isInterior": False, "gridX": -1, "gridY": -9},
                "position": dict(initial_addamasartus.DOOR_POSITION),
                "destination": {"cell": {"id": "Addamasartus", "isInterior": True},
                                "marker": "tes3baseObject:DoorMarker"}}

    def test_selects_only_exact_named_exterior_destination(self):
        other = self.Door()
        other["destination"] = {"cell": {"id": "Addamasartus Annex", "isInterior": True}}
        door = self.Door()
        door["destination"]["cell"]["id"] = "addamasartus"
        selected = initial_addamasartus.SelectEntrance([other, door], self.Player())
        self.assertEqual(selected["source_cell_id"], initial_addamasartus.DOOR_CELL)
        self.assertEqual(selected["target_marker"], "tes3baseObject:DoorMarker")

    def test_rejects_missing_or_ambiguous_named_doors(self):
        for doors in ([], [self.Door(), self.Door()]):
            with self.subTest(doors=doors), self.assertRaisesRegex(RuntimeError, "exactly one"):
                initial_addamasartus.SelectEntrance(doors, self.Player())

    def test_rejects_initial_identity_and_position_mismatches(self):
        for field in ("cell", "position"):
            player = self.Player()
            if field == "cell":
                player[field]["gridX"] = -1
            else:
                player[field]["x"] += 9
            with self.subTest(field=field), self.assertRaisesRegex(RuntimeError, "fixture changed"):
                initial_addamasartus.SelectEntrance([self.Door()], player)

    def test_parameterized_start_keeps_initial0000_default_unchanged(self):
        fixture = initial_addamasartus.EntranceFixture(
            "terrain0000", initial_addamasartus.INITIAL_CELL,
            {"x": -12633.2, "y": -66858.3, "z": 142.991},
            initial_addamasartus.DOOR_CELL, initial_addamasartus.DOOR_GRID,
            initial_addamasartus.DOOR_REFERENCE, initial_addamasartus.DOOR_POSITION,
            "Addamasartus", False, "observations_20261104_002119.json",
        )
        player = {**self.Player(), "position": dict(fixture.initial_position)}
        initial_addamasartus.RequireInitial(self.Player())
        initial_addamasartus.RequireInitial(player, fixture)
        with self.assertRaisesRegex(RuntimeError, "initial0000 fixture changed"):
            initial_addamasartus.RequireInitial(player)
        with self.assertRaisesRegex(RuntimeError, "terrain0000 fixture changed"):
            initial_addamasartus.RequireInitial(self.Player(), fixture)

    def test_rejects_same_grid_and_changed_door_fixture(self):
        for grid in (-2, 0):
            door = self.Door()
            door["cell"]["gridX"] = grid
            with self.subTest(grid=grid), self.assertRaises(RuntimeError):
                initial_addamasartus.SelectEntrance([door], self.Player())

    def test_arrival_requires_actual_player_crossing_not_seam_statistics(self):
        initial = self.Player()
        final = {"cell": self.Door()["cell"], "position": self.Door()["position"]}
        target = initial_addamasartus.SelectEntrance([self.Door()], initial)
        completed = {"status": "completed", "active": False, "seam_edges": 100}
        initial_addamasartus.RequireArrival([initial, final], completed, target)
        distant = {"cell": final["cell"], "position": {**final["position"], "x": final["position"]["x"] + 49}}
        for samples, state in (([initial], completed),
                               ([initial, final], {"status": "failed", "active": False, "reason": "no_path"}),
                               ([initial, distant], completed),
                               ([initial, final], {"status": "completed", "active": True})):
            with self.subTest(state=state), self.assertRaisesRegex(RuntimeError, "physical exterior crossing"):
                initial_addamasartus.RequireArrival(samples, state, target)

    def test_navigation_id_and_source_must_remain_stable(self):
        initial_addamasartus.RequireNavigation({"navigation_id": "one", "route_source": "terrain"}, "one", "terrain")
        for state in ({"navigation_id": "two", "route_source": "terrain"}, {"navigation_id": "one", "route_source": "pathgrid"}):
            with self.subTest(state=state), self.assertRaisesRegex(RuntimeError, "identity/source"):
                initial_addamasartus.RequireNavigation(state, "one", "terrain")

    def test_arrival_region_uses_engine_range_and_preserves_fixed_target(self):
        initial = self.Player()
        door = self.Door()
        target = initial_addamasartus.SelectEntrance([door], initial)
        final = {"cell": door["cell"], "position": {**door["position"], "x": door["position"]["x"] + 100}}
        state = {"status": "completed", "active": False, "arrival_radius": 192}
        initial_addamasartus.RequireArrival([initial, final], state, target, arrival_radius=192)
        with self.assertRaises(RuntimeError):
            initial_addamasartus.RequireArrival([initial, final], state, target)
        far = {**final, "position": {**final["position"], "x": door["position"]["x"] + 193}}
        with self.assertRaises(RuntimeError):
            initial_addamasartus.RequireArrival([initial, far], state, target, arrival_radius=192)
        self.assertEqual(initial_addamasartus.ActivationArrivalRadius({"structuredContent": {"activation_distance": 192}}), 192)
        for value in (None, True, 0, -1, float("nan"), float("inf"), 8193, "192"):
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                initial_addamasartus.ActivationArrivalRadius({"structuredContent": {"activation_distance": value}})
        self.assertNotIn("arrival_radius", initial_addamasartus.PositionArguments("pathgrid", target["position"], 192))

    def test_planning_requires_no_movement_and_a_stationary_player(self):
        player = self.Player()
        anchor = player["position"]
        planning = {"status": "planning", "movement_started": False}
        initial_addamasartus.RequirePlanningStationary(planning, player, anchor)
        with self.assertRaisesRegex(RuntimeError, "before obstacle verification"):
            initial_addamasartus.RequirePlanningStationary({**planning, "movement_started": True}, player, anchor)
        moved = {**player, "position": {**anchor, "x": anchor["x"] + 9}}
        with self.assertRaisesRegex(RuntimeError, "before obstacle verification"):
            initial_addamasartus.RequirePlanningStationary(planning, moved, anchor)

    def test_obstacle_acceptance_requires_detection_replanning_and_nonmoving_planning(self):
        planning = {"status": "planning", "movement_started": False}
        verified = {"obstacles": {"blocked_edges": 4, "searches": 2}}
        initial_addamasartus.RequireObstacleEvidence([planning, verified])
        for states in ([verified], [planning], [planning, {"obstacles": {"blocked_edges": 0, "searches": 2}}],
                       [planning, {"obstacles": {"blocked_edges": 4, "searches": 1}}]):
            with self.subTest(states=states), self.assertRaises(RuntimeError):
                initial_addamasartus.RequireObstacleEvidence(states)
        supported = {"obstacles": {"blocked_edges": 4, "searches": 1, "route_planner": "layered",
                                   "support_static_nodes": 2, "validated_connections": 3}}
        initial_addamasartus.RequireObstacleEvidence([planning, supported])
        for field in ("support_static_nodes", "validated_connections"):
            invalid = {"obstacles": {**supported["obstacles"], field: 0}}
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                initial_addamasartus.RequireObstacleEvidence([planning, invalid])
        retired = {"obstacles": {**supported["obstacles"], "route_planner": "support"}}
        with self.assertRaises(RuntimeError):
            initial_addamasartus.RequireObstacleEvidence([planning, retired])

    def test_timing_labels_do_not_confuse_client_latency_with_server_search(self):
        samples = [{"client_call_latency_ms": 3000, "server_last_search": {"elapsed_milliseconds": 20}},
                   {"client_call_latency_ms": 5000, "server_last_search": {"elapsed_milliseconds": 30}}]
        timing = initial_addamasartus.SummarizeTimings(samples, "terrain")
        self.assertEqual(timing["client_call_latency_ms"]["median"], 4000)
        self.assertEqual(timing["server_last_search_elapsed_ms"]["median"], 25)
        self.assertIn("NOT pure server", timing["client_timing_meaning"])
        timing = initial_addamasartus.SummarizeTimings(samples, "pathgrid")
        self.assertIsNone(timing["server_last_search_elapsed_ms"])
        self.assertIn("unavailable", timing["server_timing_meaning"])

    def ActivationResponses(self, failed=False):
        return [{"structuredContent": {"target_id": initial_addamasartus.DOOR_REFERENCE}},
                {"structuredContent": {"playerTarget": self.Door()}},
                {"isError": failed}]

    def test_activation_success_requires_the_named_interior_and_records_one_submission(self):
        evidence = {}
        target = initial_addamasartus.SelectEntrance([self.Door()], self.Player())
        interior = {"cell": {"id": "Addamasartus", "isInterior": True}}
        with (patch.object(initial_addamasartus, "Content", side_effect=self.ActivationResponses()) as call,
              patch.object(initial_addamasartus, "Player", return_value=interior)):
            initial_addamasartus.ActivateEntrance("test", 1, None, lambda message: None, target, evidence)
        self.assertTrue(evidence["activation_submitted"])
        self.assertTrue(evidence["door_transition_verified"])
        self.assertEqual(evidence["after_activation"], interior)
        self.assertGreaterEqual(evidence["activation_duration_seconds"], 0)
        self.assertEqual(sum(call.args[4] == "mw-player-action" for call in call.call_args_list), 1)

    def test_activation_rejects_a_different_interior_without_retry(self):
        evidence = {}
        target = initial_addamasartus.SelectEntrance([self.Door()], self.Player())
        interior = {"cell": {"id": "Other Cave", "isInterior": True}}
        with (patch.object(initial_addamasartus, "Content", side_effect=self.ActivationResponses()) as call,
              patch.object(initial_addamasartus, "Player", return_value=interior)):
            with self.assertRaisesRegex(RuntimeError, "different interior"):
                initial_addamasartus.ActivateEntrance("test", 1, None, lambda message: None, target, evidence)
        self.assertNotIn("door_transition_verified", evidence)
        self.assertEqual(evidence["after_activation"], interior)
        self.assertGreaterEqual(evidence["activation_duration_seconds"], 0)
        self.assertEqual(sum(call.args[4] == "mw-player-action" for call in call.call_args_list), 1)

    def test_failed_activation_is_not_retried_or_recorded_as_entry(self):
        evidence = {}
        target = initial_addamasartus.SelectEntrance([self.Door()], self.Player())
        with patch.object(initial_addamasartus, "Content", side_effect=self.ActivationResponses(True)) as call:
            with self.assertRaisesRegex(RuntimeError, "activation failed"):
                initial_addamasartus.ActivateEntrance("test", 1, None, lambda message: None, target, evidence)
        self.assertEqual(sum(call.args[4] == "mw-player-action" for call in call.call_args_list), 1)
        self.assertNotIn("door_transition_verified", evidence)

    def test_activation_timeout_retains_exterior_and_never_activates_twice(self):
        evidence = {}
        target = initial_addamasartus.SelectEntrance([self.Door()], self.Player())
        with (patch.object(initial_addamasartus, "Content", side_effect=self.ActivationResponses()) as call,
              patch.object(initial_addamasartus, "Player", return_value=self.Player()),
              patch.object(initial_addamasartus.time, "monotonic", side_effect=[0, 0, 31])):
            with self.assertRaisesRegex(RuntimeError, "timed out"):
                initial_addamasartus.ActivateEntrance("test", 1, None, lambda message: None, target, evidence)
        self.assertEqual(sum(call.args[4] == "mw-player-action" for call in call.call_args_list), 1)
        self.assertFalse(evidence["after_activation"]["cell"]["isInterior"])

    def test_wrong_target_prevents_activation(self):
        target = initial_addamasartus.SelectEntrance([self.Door()], self.Player())
        responses = self.ActivationResponses()
        responses[1]["structuredContent"]["playerTarget"]["destination"]["cell"]["id"] = "Other Cave"
        with patch.object(initial_addamasartus, "Content", side_effect=responses) as call:
            with self.assertRaisesRegex(RuntimeError, "not the fixed"):
                initial_addamasartus.ActivateEntrance("test", 1, None, lambda message: None, target, {})
        self.assertEqual(call.call_count, 2)

    def test_final_sample_only_crossing_is_recorded_before_activation(self):
        initial = self.Player()
        final = {"cell": self.Door()["cell"], "position": self.Door()["position"]}
        completed = {"navigation_id": "one", "route_source": "terrain", "status": "completed", "active": False}
        responses = [{"structuredContent": {"activators": [self.Door()]}}]
        responses += [{"structuredContent": {"route_source": "terrain", "destination_walkable": True}}] * 3
        responses += [{"structuredContent": {"navigation_id": "one", "route_source": "terrain"}}]
        grid = {"ready_cell_ids": [initial_addamasartus.INITIAL_CELL, initial_addamasartus.DOOR_CELL],
                "pending_count": 0, "queued_count": 0}
        with (patch.object(initial_addamasartus, "Content", side_effect=responses),
              patch.object(initial_addamasartus, "Player", side_effect=[initial, initial, initial, final]),
              patch.object(initial_addamasartus, "GridStatus", return_value=grid),
              patch.object(initial_addamasartus, "Navigation", side_effect=[completed, {"active": False}]),
              patch.object(initial_addamasartus, "ActivateEntrance") as activate):
            evidence = initial_addamasartus.RunEntrance("test", 1, None, lambda message: None, "terrain")
        self.assertEqual(len(evidence["cell_transitions"]), 1)
        self.assertEqual(evidence["cell_transitions"][0]["from"], initial_addamasartus.INITIAL_CELL)
        self.assertEqual(evidence["cell_transitions"][0]["to"], initial_addamasartus.DOOR_CELL)
        self.assertEqual(evidence["cell_transitions"][0]["position"], final["position"])
        activate.assert_called_once()

    def test_inspector_timeout_keeps_evidence_and_fails(self):
        logs = []
        with (patch.object(initial_addamasartus, "Content", side_effect=subprocess.TimeoutExpired("Inspector", 30)),
              patch.object(initial_addamasartus, "Player", return_value=self.Player()),
              patch.object(initial_addamasartus, "Navigation", return_value={"active": False})):
            with self.assertRaisesRegex(RuntimeError, "TimeoutExpired"):
                initial_addamasartus.RunEntrance("test", 1, None, logs.append, "terrain")
        evidence = json.loads(logs[-1].removeprefix("[ADDAMASARTUS EVIDENCE] "))
        self.assertEqual(evidence["initial_player"], self.Player())
        self.assertFalse(evidence["activation_submitted"])

    def test_walking_timeout_cancels_and_preserves_failure_if_cleanup_fails(self):
        active = {"navigation_id": "one", "route_source": "terrain", "status": "navigating", "active": True}
        grid = {"ready_cell_ids": [initial_addamasartus.INITIAL_CELL, initial_addamasartus.DOOR_CELL],
                "pending_count": 0, "queued_count": 0}
        for after_cancel in ({"active": False}, {"active": True}, subprocess.TimeoutExpired("Inspector", 30)):
            responses = [{"structuredContent": {"activators": [self.Door()]}}]
            responses += [{"structuredContent": {"route_source": "terrain", "destination_walkable": True}}] * 3
            responses += [{"structuredContent": active}, {"cancelled": True}]
            logs = []
            with (self.subTest(after_cancel=after_cancel),
                  patch.object(initial_addamasartus, "Content", side_effect=responses) as call,
                  patch.object(initial_addamasartus, "Player", return_value=self.Player()),
                  patch.object(initial_addamasartus, "GridStatus", return_value=grid),
                  patch.object(initial_addamasartus, "Navigation", side_effect=[active, active, after_cancel]),
                  patch.object(initial_addamasartus.time, "monotonic", side_effect=[0, 0, 181])):
                with self.assertRaisesRegex(RuntimeError, "^RuntimeError: Fixed terrain walking timed out"):
                    initial_addamasartus.RunEntrance("test", 1, None, logs.append, "terrain")
            cancel_calls = [call for call in call.call_args_list if call.args[4] == "mw-route-navigate"
                            and call.args[5].get("action") == "cancel_navigation"]
            self.assertEqual(len(cancel_calls), 1)
            evidence = json.loads(logs[-1].removeprefix("[ADDAMASARTUS EVIDENCE] "))
            self.assertEqual(evidence["cleanup_cancel"], {"cancelled": True})
            self.assertEqual("cleanup_error" in evidence, after_cancel != {"active": False})
            self.assertFalse(evidence["activation_submitted"])

    def test_no_path_retains_fixed_target_and_diagnostics_without_navigation_or_activation(self):
        door = self.Door()
        grid = {"ready_cell_ids": [initial_addamasartus.INITIAL_CELL, initial_addamasartus.DOOR_CELL],
                "pending_count": 0, "queued_count": 0, "last_search": {"expansions": 99, "elapsed_milliseconds": 20}}
        calls = []

        def Content(endpoint, timeout, invoke, log, tool, arguments, allow_error=False):
            calls.append(tool)
            if tool == "mw-reference-fetch":
                return {"structuredContent": {"activators": [door]}}
            return {"structuredContent": {"route_source": "terrain", "destination_walkable": False, "search_complete": True}}

        logs = []
        with (patch.object(initial_addamasartus, "Content", side_effect=Content),
              patch.object(initial_addamasartus, "Player", return_value=self.Player()),
              patch.object(initial_addamasartus, "GridStatus", return_value=grid),
              patch.object(initial_addamasartus, "Navigation", return_value={"active": False})):
            with self.assertRaisesRegex(RuntimeError, "no alternate target/provider"):
                initial_addamasartus.RunEntrance("test", 1, None, logs.append, "terrain")
        self.assertNotIn("mw-route-navigate", calls)
        self.assertNotIn("mw-player-action", calls)
        evidence = json.loads(logs[-1].removeprefix("[ADDAMASARTUS EVIDENCE] "))
        self.assertEqual(evidence["target"]["source_cell_id"], initial_addamasartus.DOOR_CELL)
        self.assertEqual(len(evidence["planning"]), 3)
        self.assertEqual(evidence["planning"][0]["server_last_search"]["expansions"], 99)
        self.assertFalse(evidence["activation_submitted"])


class TerrainEntranceScenarioTests(unittest.TestCase):
    fixtures = (terrain_draren_thiralas.FIXTURE, terrain_addamasartus.FIXTURE)

    def Player(self, fixture):
        return {"cell": {"id": "Seyda Neen", "isInterior": False, "gridX": -2, "gridY": -9},
                "position": dict(fixture.initial_position)}

    def Door(self, fixture):
        return {"id": fixture.door_reference,
                "cell": {"id": "Seyda Neen" if fixture.same_exterior_cell else "Bitter Coast Region",
                         "isInterior": False, "gridX": fixture.door_grid[0], "gridY": fixture.door_grid[1]},
                "position": dict(fixture.door_position),
                "destination": {"cell": {"id": fixture.destination_cell, "isInterior": True},
                                "marker": "tes3baseObject:DoorMarker"}}

    def test_new_suites_use_independent_terrain0000_and_fixed_terrain_provider(self):
        for module in (terrain_draren_thiralas, terrain_addamasartus):
            with self.subTest(suite=module.SUITE.id), patch.object(module, "RunEntrance") as run:
                self.assertEqual(module.SUITE.save_name, "terrain0000")
                module.VerifyTerrainEntrance("test", 30, None, None, print)
                run.assert_called_once_with("test", 30, None, print, "terrain", module.FIXTURE)
        self.assertEqual(terrain_draren_thiralas.FIXTURE.destination_cell, "Seyda Neen, Draren Thiralas' House")
        self.assertEqual(initial_addamasartus.INITIAL_FIXTURE.save_name, "initial0000")

    def test_both_fixed_entrances_accept_string_or_object_markers(self):
        for fixture in self.fixtures:
            for marker in ("tes3baseObject:DoorMarker", {"id": "DoorMarker", "position": {"x": 1, "y": 2, "z": 3}}):
                with self.subTest(destination=fixture.destination_cell, marker=marker):
                    door = self.Door(fixture)
                    door["destination"]["marker"] = marker
                    target = initial_addamasartus.SelectEntrance([door], self.Player(fixture), fixture)
                    self.assertEqual(target["reference_id"], fixture.door_reference)
                    self.assertEqual(target["destination_cell"], fixture.destination_cell)
                    self.assertEqual(target["target_marker"], marker)

    def test_both_entrances_reject_missing_ambiguous_or_different_destination(self):
        for fixture in self.fixtures:
            wrong = self.Door(fixture)
            wrong["destination"]["cell"]["id"] += " Annex"
            for doors in ([], [wrong], [self.Door(fixture), self.Door(fixture)]):
                with self.subTest(destination=fixture.destination_cell, doors=doors), self.assertRaisesRegex(RuntimeError, "exactly one"):
                    initial_addamasartus.SelectEntrance(doors, self.Player(fixture), fixture)

    def test_both_entrances_reject_changed_id_cell_or_xyz(self):
        for fixture in self.fixtures:
            for field in ("id", "cell", "x", "y", "z"):
                door = self.Door(fixture)
                if field == "id":
                    door["id"] = "other_door"
                elif field == "cell":
                    door["cell"]["gridX"] += 1
                else:
                    door["position"][field] += 2
                with self.subTest(destination=fixture.destination_cell, field=field), self.assertRaises(RuntimeError):
                    initial_addamasartus.SelectEntrance([door], self.Player(fixture), fixture)

    def test_both_entrances_reject_changed_start(self):
        for fixture in self.fixtures:
            for field in ("cell", "x", "z", "isInterior"):
                player = self.Player(fixture)
                if field == "cell":
                    player["cell"]["gridX"] += 1
                elif field == "isInterior":
                    player["cell"]["isInterior"] = True
                else:
                    player["position"][field] += 9
                with self.subTest(destination=fixture.destination_cell, field=field), self.assertRaisesRegex(RuntimeError, "terrain0000 fixture changed"):
                    initial_addamasartus.SelectEntrance([self.Door(fixture)], player, fixture)

    def test_same_cell_policy_accepts_no_crossing_and_rejects_outdoor_detour(self):
        fixture = terrain_draren_thiralas.FIXTURE
        initial = self.Player(fixture)
        door = self.Door(fixture)
        final = {"cell": door["cell"], "position": door["position"]}
        target = initial_addamasartus.SelectEntrance([door], initial, fixture)
        state = {"status": "completed", "active": False}
        initial_addamasartus.RequireArrival([initial, final], state, target, fixture)
        detour = deepcopy(initial)
        detour["cell"]["gridX"] = -1
        with self.assertRaisesRegex(RuntimeError, "same-cell arrival"):
            initial_addamasartus.RequireArrival([initial, detour, final], state, target, fixture)
        evidence = {"player_samples": [], "cell_transitions": []}
        initial_addamasartus.RecordPlayerSample(evidence, initial, 0, fixture)
        with self.assertRaisesRegex(RuntimeError, "permitted exterior"):
            initial_addamasartus.RecordPlayerSample(evidence, detour, 0, fixture)
        self.assertEqual(evidence["player_samples"][-1], detour)
        self.assertEqual(len(evidence["cell_transitions"]), 1)

    def test_cross_cell_policy_requires_physical_outdoor_samples_not_interior_or_seams(self):
        fixture = terrain_addamasartus.FIXTURE
        initial = self.Player(fixture)
        door = self.Door(fixture)
        final = {"cell": door["cell"], "position": door["position"]}
        interior = {"cell": door["destination"]["cell"], "position": door["position"]}
        target = initial_addamasartus.SelectEntrance([door], initial, fixture)
        state = {"status": "completed", "active": False, "seam_edges": 100}
        initial_addamasartus.RequireArrival([initial, final], state, target, fixture)
        for samples in ([initial], [final], [initial, interior], [initial, interior, final]):
            with self.subTest(samples=samples), self.assertRaisesRegex(RuntimeError, "physical exterior crossing"):
                initial_addamasartus.RequireArrival(samples, state, target, fixture)

    def test_both_activation_targets_require_exact_id_cell_destination_and_xyz(self):
        for fixture in self.fixtures:
            target = initial_addamasartus.SelectEntrance([self.Door(fixture)], self.Player(fixture), fixture)
            initial_addamasartus.RequireTarget(self.Door(fixture), target)
            for field in ("id", "cell", "destination", "x", "y", "z"):
                observed = self.Door(fixture)
                if field == "id":
                    observed["id"] += "_other"
                elif field == "cell":
                    observed["cell"]["gridX"] += 1
                elif field == "destination":
                    observed["destination"]["cell"]["id"] += " Annex"
                else:
                    observed["position"][field] += 2
                with self.subTest(destination=fixture.destination_cell, field=field), self.assertRaisesRegex(RuntimeError, "not the fixed"):
                    initial_addamasartus.RequireTarget(observed, target)

    def test_both_scenarios_plan_three_times_walk_and_explicitly_activate_once(self):
        for fixture in self.fixtures:
            initial = self.Player(fixture)
            door = self.Door(fixture)
            final = {"cell": door["cell"], "position": door["position"]}
            interior = {"cell": door["destination"]["cell"], "position": {"x": 0, "y": 0, "z": 0}}
            completed = {"navigation_id": "one", "route_source": "terrain", "status": "completed", "active": False,
                         "obstacles": {"blocked_edges": 4, "searches": 2}}
            responses = [{"structuredContent": {"activators": [door]}}]
            if fixture.require_static_obstacles:
                responses += [{"structuredContent": {"activation_distance": 192}}]
            responses += [{"structuredContent": {"route_source": "terrain", "destination_walkable": True}}] * 3
            responses += [{"structuredContent": {"navigation_id": "one", "route_source": "terrain", "status": "planning",
                                                 "movement_started": False, "arrival_radius": 192 if fixture.require_static_obstacles else 48}},
                          {"structuredContent": {"target_id": fixture.door_reference}},
                          {"structuredContent": {"playerTarget": door}}, {"isError": False}]
            grid = {"ready_cell_ids": [fixture.initial_cell, fixture.door_cell], "pending_count": 0, "queued_count": 0,
                    "last_search": {"elapsed_milliseconds": 2, "expansions": 3}}
            with (self.subTest(destination=fixture.destination_cell),
                  patch.object(initial_addamasartus, "Content", side_effect=responses) as call,
                  patch.object(initial_addamasartus, "Player", side_effect=[initial, initial, final, final, interior]),
                  patch.object(initial_addamasartus, "GridStatus", return_value=grid),
                  patch.object(initial_addamasartus, "Navigation", side_effect=[completed, {"active": False}])):
                evidence = initial_addamasartus.RunEntrance("test", 1, None, print, "terrain", fixture)
            self.assertTrue(evidence["door_transition_verified"])
            self.assertEqual(evidence["fixture"], "terrain0000")
            self.assertEqual(evidence["exterior_policy"], "same-cell" if fixture.same_exterior_cell else "cross-cell")
            self.assertEqual(len(evidence["cell_transitions"]), 0 if fixture.same_exterior_cell else 1)
            self.assertEqual(len(evidence["planning"]), 3)
            self.assertEqual(evidence["planning_timings"]["server_last_search_elapsed_ms"]["median"], 2)
            self.assertEqual(evidence["cleanup_navigation"], {"active": False})
            self.assertEqual(sum(call.args[4] == "mw-player-action" for call in call.call_args_list), 1)

    def test_replanning_anchor_is_sampled_after_the_planning_transition(self):
        for fixture in self.fixtures:
            initial = self.Player(fixture)
            door = self.Door(fixture)
            final = {"cell": door["cell"], "position": door["position"]}
            interior = {"cell": door["destination"]["cell"], "position": {"x": 0, "y": 0, "z": 0}}

            def Moved(offset):
                return {**initial, "position": {**initial["position"], "x": initial["position"]["x"] + offset}}
            active = {"navigation_id": "one", "route_source": "terrain", "active": True}
            moving = {**active, "status": "moving", "movement_started": True}
            planning = {**active, "status": "planning", "movement_started": False}
            completed = {"navigation_id": "one", "route_source": "terrain", "status": "completed", "active": False,
                         "obstacles": {"blocked_edges": 4, "searches": 2}}
            responses = [{"structuredContent": {"activators": [door]}}]
            if fixture.require_static_obstacles:
                responses += [{"structuredContent": {"activation_distance": 192}}]
            responses += [{"structuredContent": {"route_source": "terrain", "destination_walkable": True}}] * 3
            responses += [{"structuredContent": {"navigation_id": "one", "route_source": "terrain", "status": "planning",
                                                 "movement_started": False, "arrival_radius": 192 if fixture.require_static_obstacles else 48}},
                          {"structuredContent": {"target_id": fixture.door_reference}},
                          {"structuredContent": {"playerTarget": door}}, {"isError": False}]
            grid = {"ready_cell_ids": [fixture.initial_cell, fixture.door_cell], "pending_count": 0, "queued_count": 0,
                    "last_search": {"elapsed_milliseconds": 2, "expansions": 3}}
            players = [initial, initial, Moved(100), Moved(200), Moved(300), Moved(300), final, final, interior]
            with (self.subTest(destination=fixture.destination_cell),
                  patch.object(initial_addamasartus, "Content", side_effect=responses),
                  patch.object(initial_addamasartus, "Player", side_effect=players),
                  patch.object(initial_addamasartus, "GridStatus", return_value=grid),
                  patch.object(initial_addamasartus, "Navigation",
                               side_effect=[moving, planning, planning, completed, {"active": False}])):
                evidence = initial_addamasartus.RunEntrance("test", 1, None, print, "terrain", fixture)
            self.assertTrue(evidence["door_transition_verified"])
            self.assertIn(Moved(300), evidence["player_samples"])

    def test_partial_route_acceptance_requires_an_incomplete_verified_stop_outside_the_region(self):
        door = terrain_partial.FIXTURE.door_position
        route = {"kind": "partial", "waypoints": [{"x": 0, "y": 0, "z": 0}], "verification_scope": ["land_line"],
                 "remaining_line_distance": 300.0, "frontier": {"reason": "search_limit"},
                 "stop_position": {**door, "x": door["x"] - 300}}
        state = {"search_complete": False, "route": route}
        self.assertEqual(terrain_partial.RequirePartialRoute(state), route)
        invalid = (
            {**state, "route": {**route, "kind": "complete"}},
            {**state, "route": {**route, "waypoints": []}},
            {**state, "route": {**route, "verification_scope": []}},
            {**state, "route": {**route, "frontier": {}}},
            {**state, "search_complete": True},
            {**state, "route": {**route, "stop_position": dict(door)}},
        )
        for candidate in invalid:
            with self.subTest(state=candidate), self.assertRaises(RuntimeError):
                terrain_partial.RequirePartialRoute(candidate)

    def test_both_named_activations_reject_wrong_interior_id_even_with_matching_name(self):
        for fixture in self.fixtures:
            door = self.Door(fixture)
            target = initial_addamasartus.SelectEntrance([door], self.Player(fixture), fixture)
            responses = [{"structuredContent": {"target_id": fixture.door_reference}},
                         {"structuredContent": {"playerTarget": door}}, {"isError": False}]
            interior = {"cell": {"id": "Other Interior", "name": fixture.destination_cell, "isInterior": True}}
            evidence = {}
            with (self.subTest(destination=fixture.destination_cell),
                  patch.object(initial_addamasartus, "Content", side_effect=responses) as call,
                  patch.object(initial_addamasartus, "Player", return_value=interior)):
                with self.assertRaisesRegex(RuntimeError, "different interior"):
                    initial_addamasartus.ActivateEntrance("test", 1, None, print, target, evidence)
            self.assertEqual(evidence["after_activation"], interior)
            self.assertNotIn("door_transition_verified", evidence)
            self.assertEqual(sum(call.args[4] == "mw-player-action" for call in call.call_args_list), 1)


class TypedToolValidationTests(unittest.TestCase):
    def test_numeric_strings_are_json_strings_and_not_interpolated_into_commands(self):
        operations = [{"tool_name": "mw-route-fetch", "arguments": {"arrival_radius": "48"}}]
        with patch("mwmcp_test_support.inspector.subprocess.run") as execute:
            execute.return_value.returncode = 0
            execute.return_value.stdout = '[{"isError":true}]'
            result = InvokeTypedToolCalls(Path("root"), "http://test", operations, 10)
        self.assertTrue(result[0]["isError"])
        payload = json.loads(execute.call_args.kwargs["input"])
        self.assertIsInstance(payload["operations"][0]["arguments"]["arrival_radius"], str)
        self.assertNotIn("arrival_radius", execute.call_args.args[0][-1])


if __name__ == "__main__":
    unittest.main()
