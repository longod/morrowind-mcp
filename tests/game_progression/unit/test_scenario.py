"""Unit tests for the game progression scenario contract."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from scenario import EvaluateAssertions, ResolveTerminationPolicy, ScenarioValidationError, ValidateScenario
from diagnostics import IsToolPublished, SuggestDiagnosticProbes
from inspector import FormatToolArgument, InspectorError, InspectorResponse
from run import (
    DEFAULT_SCENARIO_PATH,
    Main,
    ParseArguments,
    RecordDiagnosticProbes,
    RecordMemoryDebugDump,
    RecordWaitResponse,
    WaitForMainMenu,
    WaitUntil,
    WaitUntilTimeout,
)


SCENARIO_FIXTURE_PATH = Path(__file__).resolve().parent / "fixtures" / "scenario.json"


def NewScenario() -> dict:
    """Load an isolated copy of the smallest replayable scenario fixture."""
    return json.loads(SCENARIO_FIXTURE_PATH.read_text(encoding="utf-8"))


class ScenarioTests(unittest.TestCase):
    """Verify static validation without launching Morrowind."""

    def test_uses_fixture_as_default_scenario(self) -> None:
        with patch.object(sys, "argv", ["run.py"]):
            arguments = ParseArguments()

        self.assertEqual(arguments.scenario, DEFAULT_SCENARIO_PATH)
        self.assertFalse(arguments.no_foreground)

    def test_accepts_no_foreground_option(self) -> None:
        with patch.object(sys, "argv", ["run.py", "--no-foreground"]):
            arguments = ParseArguments()

        self.assertTrue(arguments.no_foreground)

    def test_accepts_minimal_new_game_scenario(self) -> None:
        ValidateScenario(NewScenario())

    def test_rejects_non_new_game_bootstrap(self) -> None:
        scenario = NewScenario()
        scenario["bootstrap"]["start_mode"] = "load_game"

        with self.assertRaisesRegex(ScenarioValidationError, "start_mode"):
            ValidateScenario(scenario)

    def test_command_line_policy_overrides_scenario_policy(self) -> None:
        scenario = NewScenario()
        scenario["termination_policy"] = {"max_stalled_cycles": 2}

        policy = ResolveTerminationPolicy(scenario, {"max_stalled_cycles": 4})

        self.assertEqual(policy["max_stalled_cycles"], 4)
        self.assertEqual(policy["max_elapsed_seconds"], 1800)

    def test_rejects_duplicate_step_ids(self) -> None:
        scenario = NewScenario()
        scenario["steps"].append(dict(scenario["steps"][0]))

        with self.assertRaisesRegex(ScenarioValidationError, "duplicates"):
            ValidateScenario(scenario)

    def test_rejects_duplicate_milestone_ids(self) -> None:
        scenario = NewScenario()
        scenario["milestones"].insert(1, dict(scenario["milestones"][0]))

        with self.assertRaisesRegex(ScenarioValidationError, r"milestones\[1\].id duplicates"):
            ValidateScenario(scenario)

    def test_rejects_milestone_without_evidence(self) -> None:
        scenario = NewScenario()
        del scenario["milestones"][0]["evidence"]

        with self.assertRaisesRegex(ScenarioValidationError, r"milestones\[0\].evidence"):
            ValidateScenario(scenario)

    def test_evaluates_json_pointer_assertions(self) -> None:
        document = {"result": {"tools": [{"name": "mw-menu-fetch"}]}}

        failures = EvaluateAssertions(document, [
            {"pointer": "/result/tools/0/name", "operator": "equals", "value": "mw-menu-fetch"},
            {"pointer": "/result/tools", "operator": "exists"},
        ])

        self.assertEqual(failures, [])

    def test_contains_assertion_finds_nested_ui_text(self) -> None:
        document = {"result": {"structuredContent": {"menu": {"children": [{"text": "You're on your own now. Good luck."}]}}}}

        failures = EvaluateAssertions(document, [
            {
                "pointer": "/result/structuredContent/menu",
                "operator": "contains",
                "value": "You're on your own now. Good luck.",
            },
        ])

        self.assertEqual(failures, [])

    def test_formats_inspector_tool_arguments_without_string_quotes(self) -> None:
        self.assertEqual(FormatToolArgument("mouseClick"), "mouseClick")
        self.assertEqual(FormatToolArgument(True), "true")
        self.assertEqual(FormatToolArgument({"menu": "new"}), '{"menu":"new"}')
        self.assertEqual(FormatToolArgument(["actors"]), '["actors"]')

    def test_accepts_agent_assessment_and_screenshot_reference(self) -> None:
        scenario = NewScenario()
        scenario["steps"][0]["assessment"] = {
            "situation": "The main menu is visible.",
            "evidence": "menu-fetch exposed a NEW GAME candidate.",
            "candidate_actions": ["Select the observed NEW GAME candidate."],
            "decision": "Record the candidate before selecting it.",
        }
        scenario["steps"][0]["screenshots"] = [{
            "purpose": "main-menu-before-new-game",
            "uri": "morrowind://screenshot/main-menu.jpg",
        }]

        ValidateScenario(scenario)

    def test_accepts_expected_terminal_tool_error(self) -> None:
        scenario = NewScenario()
        scenario["steps"][-1]["expected_error"] = {
            "message_contains": "menu_path points to a missing child",
        }

        ValidateScenario(scenario)

    def test_rejects_expected_error_without_message(self) -> None:
        scenario = NewScenario()
        scenario["steps"][0]["expected_error"] = {}

        with self.assertRaisesRegex(ScenarioValidationError, "message_contains"):
            ValidateScenario(scenario)

    def test_rejects_expected_error_before_final_step(self) -> None:
        scenario = NewScenario()
        scenario["steps"][0]["expected_error"] = {"message_contains": "expected"}
        scenario["steps"].append({"id": "next", "intent": "Continue replay.", "operation": {"method": "tools/list"}})

        with self.assertRaisesRegex(ScenarioValidationError, "final step"):
            ValidateScenario(scenario)

    def test_rejects_multiple_expected_errors(self) -> None:
        scenario = NewScenario()
        scenario["steps"][0]["expected_error"] = {"message_contains": "first"}
        scenario["steps"].append({
            "id": "terminal",
            "intent": "Record another terminal error.",
            "operation": {"method": "tools/list"},
            "expected_error": {"message_contains": "second"},
        })

        with self.assertRaisesRegex(ScenarioValidationError, "at most one"):
            ValidateScenario(scenario)


class LifecycleTests(unittest.TestCase):
    """Verify replay prepares Morrowind input before executing operations."""

    def _RunReplay(self, *, no_foreground: bool = False, menu_error: Exception | None = None):
        events: list[str] = []
        configuration = {
            "Connection": {"host": "127.0.0.1", "port": 8765, "url": "http://127.0.0.1:8765"},
            "Paths": {"morrowindInstallDir": "C:/missing-morrowind"},
        }
        scenario = {
            "steps": [
                {
                    "id": "list-tools",
                    "intent": "List tools.",
                    "operation": {"method": "tools/list"},
                }
            ]
        }
        response = InspectorResponse(
            arguments=[],
            exit_code=0,
            stdout="",
            stderr="",
            document={"result": {"tools": []}},
        )

        def record(name: str):
            def callback(*args, **kwargs):
                events.append(name)

            return callback

        def prepare(*args, **kwargs) -> None:
            events.append("prepare")

        def invoke(*args, **kwargs) -> InspectorResponse:
            events.append("invoke")
            return response

        with (
            patch.object(sys, "argv", ["run.py"] + (["--no-foreground"] if no_foreground else [])),
            patch("run.LoadScenario", return_value=scenario),
            patch("run.GetConfiguration", return_value=configuration),
            patch("run.SetTestContext", side_effect=record("context")),
            patch("run.StartServer", side_effect=record("start")),
            patch("run.WaitForServer", side_effect=record("wait")),
            patch("run.WaitForMainMenu", side_effect=menu_error or record("menu")) as wait_menu,
            patch("run.PrepareMorrowindInput", side_effect=prepare) as prepare_input,
            patch("run.InvokeInspector", side_effect=invoke),
            patch("run.WriteJson"),
            patch("run.StopServer", side_effect=record("stop")),
            patch("run.RemoveTestContext", side_effect=record("remove")),
            patch("run.Path.mkdir"),
        ):
            result = Main()

        return result, events, prepare_input, wait_menu

    def test_prepares_input_after_main_menu_ready(self) -> None:
        result, events, prepare_input, wait_menu = self._RunReplay()
        self.assertEqual(result, 0)
        prepare_input.assert_called_once()
        wait_menu.assert_called_once_with("http://127.0.0.1:8765")
        self.assertLess(events.index("wait"), events.index("menu"))
        self.assertLess(events.index("menu"), events.index("prepare"))
        self.assertLess(events.index("prepare"), events.index("invoke"))

    def test_no_foreground_still_waits_for_main_menu(self) -> None:
        result, events, prepare_input, wait_menu = self._RunReplay(no_foreground=True)
        self.assertEqual(result, 0)
        wait_menu.assert_called_once()
        prepare_input.assert_not_called()
        self.assertLess(events.index("menu"), events.index("invoke"))

    def test_menu_timeout_does_not_prepare_input_or_execute_steps(self) -> None:
        result, events, prepare_input, _ = self._RunReplay(menu_error=WaitUntilTimeout("menu timeout", {}))
        self.assertEqual(result, 1)
        prepare_input.assert_not_called()
        self.assertNotIn("invoke", events)
        self.assertIn("stop", events)
        self.assertIn("remove", events)


class MainMenuReadinessTests(unittest.TestCase):
    """Wait for live menu actions rather than TCP or tool publication alone."""

    def test_retries_errors_and_missing_controls_until_new_game_is_actionable(self) -> None:
        documents = [
            {"result": {"isError": True}},
            {"result": {"structuredContent": {"actions": [
                {"menu_name": "MenuOptions", "name": "MenuOptions_New_container", "actions": []},
            ]}}},
            {"result": {"structuredContent": {"actions": [
                {"menu_name": "MenuOptions", "name": "MenuOptions_New_container", "actions": ["mouseClick"]},
            ]}}},
        ]
        responses = [InspectorResponse(arguments=[], exit_code=0, stdout="", stderr="", document=document)
                     for document in documents]
        with patch("run.InvokeInspector", side_effect=responses) as invoke, patch("run.time.sleep") as sleep:
            result = WaitForMainMenu("http://localhost", 10)
        self.assertEqual(result, documents[-1])
        self.assertEqual(invoke.call_count, 3)
        self.assertEqual(sleep.call_count, 2)
        self.assertEqual(invoke.call_args.args[1]["tool_name"], "mw-menu-fetch")

    def test_timeout_retains_last_menu_observation(self) -> None:
        document = {"result": {"structuredContent": {"actions": []}}}
        response = InspectorResponse(arguments=[], exit_code=0, stdout="", stderr="", document=document)
        with (patch("run.InvokeInspector", return_value=response), patch("run.time.sleep"),
              patch("run.time.monotonic", side_effect=[0, 0, 2])):
            with self.assertRaises(WaitUntilTimeout) as raised:
                WaitForMainMenu("http://localhost", 1)
        self.assertEqual(raised.exception.document, document)


class InspectorResponseTests(unittest.TestCase):
    """Guard CLI adapter behavior that lets expected tool errors replay."""

    def _MakeResponse(self, exit_code: int, document: dict, stderr: str = "") -> InspectorResponse:
        return InspectorResponse(arguments=[], exit_code=exit_code, stdout="", stderr=stderr, document=document)

    def test_returns_tool_result_when_inspector_exit_code_is_nonzero(self) -> None:
        # Inspector CLI exits with 5 whenever a tool returns isError: true.
        tool_result = {"isError": True, "content": [{"type": "text", "text": "menu_path points to a missing child."}]}
        response = self._MakeResponse(5, {"result": tool_result})

        self.assertEqual(response.result, tool_result)

    def test_raises_with_exit_detail_when_no_result_and_exit_code_nonzero(self) -> None:
        response = self._MakeResponse(3221226505, {}, stderr="fatal: access violation")

        with self.assertRaisesRegex(InspectorError, "3221226505.*access violation"):
            _ = response.result

    def test_raises_with_error_message_when_json_rpc_error_present(self) -> None:
        response = self._MakeResponse(0, {"error": {"message": "method not found"}})

        with self.assertRaisesRegex(InspectorError, "method not found"):
            _ = response.result

    def test_includes_inspector_output_when_json_is_invalid(self) -> None:
        with patch("mwmcp_test_support.inspector.subprocess.run") as run:
            run.return_value = type("Completed", (), {"stdout": "not json", "stderr": "prompt failed", "returncode": 1})()
            with self.assertRaisesRegex(InspectorError, "prompt failed"):
                from inspector import InvokeInspector
                InvokeInspector("http://localhost", {"method": "prompts/get", "prompt_name": "mw-role"}, 1)


class WaitUntilTests(unittest.TestCase):
    """Verify readiness failures retain their most useful diagnostic evidence."""

    def test_timeout_retains_final_observation(self) -> None:
        document = {"result": {"structuredContent": {"menu": {"name": "MenuName"}}}}
        response = InspectorResponse(arguments=[], exit_code=0, stdout="", stderr="", document=document)
        wait_until = {
            "operation": {"method": "tools/list"},
            "assertions": [{"pointer": "/result/structuredContent/menu/name", "operator": "equals", "value": "MenuMessage"}],
            "timeout_seconds": 1,
            "interval_seconds": 1,
        }

        with patch("run.InvokeInspector", return_value=response), patch("run.time.monotonic", side_effect=[0, 0, 1]), patch("run.time.sleep"):
            with self.assertRaises(WaitUntilTimeout) as context:
                WaitUntil("http://localhost", wait_until)

        self.assertEqual(context.exception.document, document)

    def test_records_final_observation_on_timeout(self) -> None:
        document = {"result": {"structuredContent": {"menu": {"name": "MenuName"}}}}
        entry: dict = {}
        timeout = WaitUntilTimeout("wait_until timed out", document)

        with patch("run.WaitUntil", side_effect=timeout):
            with self.assertRaises(WaitUntilTimeout):
                RecordWaitResponse(entry, "http://localhost", {"operation": {"method": "tools/list"}})

        self.assertEqual(entry["wait_response"], document)


class DiagnosticProbeTests(unittest.TestCase):
    """Keep terminal diagnostics related to the triggering state-changing tool."""

    def test_menu_action_selects_menu_and_player_probes(self) -> None:
        probes = SuggestDiagnosticProbes({"method": "tools/call", "tool_name": "mw-menu-action"})

        self.assertEqual([probe["tool_name"] for probe in probes], ["mw-menu-fetch", "mw-player-fetch"])

    def test_route_navigate_selects_route_diagnostics(self) -> None:
        probes = SuggestDiagnosticProbes({"method": "tools/call", "tool_name": "mw-route-navigate"})

        self.assertEqual(
            [probe["tool_name"] for probe in probes],
            ["mw-player-fetch", "mw-world-fetch", "mw-reference-fetch"],
        )

    def test_read_only_operation_does_not_select_diagnostic_probes(self) -> None:
        self.assertEqual(SuggestDiagnosticProbes({"method": "tools/call", "tool_name": "mw-menu-fetch"}), [])

    def test_records_probe_error_without_replacing_terminal_outcome(self) -> None:
        run: dict = {}
        operation = {"method": "tools/call", "tool_name": "mw-menu-action"}

        with patch("run.InvokeInspector", side_effect=InspectorError("server stopped")):
            RecordDiagnosticProbes(run, "http://localhost", operation, 10)

        self.assertEqual(len(run["diagnostic_probes"]), 2)
        self.assertEqual(run["diagnostic_probes"][0]["error"], "server stopped")

    def test_detects_published_memory_debug_tool(self) -> None:
        document = {"result": {"tools": [{"name": "mw-debug-action"}]}}

        self.assertTrue(IsToolPublished(document, "mw-debug-action"))
        self.assertFalse(IsToolPublished(document, "mw-player-action"))

    def test_records_unavailable_memory_debug_dump(self) -> None:
        run: dict = {}
        configuration = {"Paths": {"modDataDir": "C:/overwrite/MWSE/mods/morrowind-mcp"}}
        catalog = type("Response", (), {"document": {"result": {"tools": []}}})()

        with patch("run.InvokeInspector", return_value=catalog) as invoke:
            RecordMemoryDebugDump(run, "http://localhost", configuration, 10)

        self.assertEqual(invoke.call_count, 1)
        self.assertEqual(run["memory_debug_dump"]["status"], "unavailable")
        self.assertTrue(run["memory_debug_dump"]["dump_directory"].endswith("memory-dump"))


if __name__ == "__main__":
    unittest.main()
