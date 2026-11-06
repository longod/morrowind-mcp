"""Independent fresh-save pathgrid baseline for the same fixed Addamasartus entrance."""

from case_api import Scenario, Suite
from suites.initial_addamasartus import RunEntrance


def VerifyPathgridEntrance(endpoint, timeout, invoke, evaluate, log):
    return RunEntrance(endpoint, timeout, invoke, log, "pathgrid")


SUITE = Suite(id="initial-addamasartus-pathgrid", save_name="initial0000",
              cases=(Scenario("pathgrid-cross-cell-and-enter-addamasartus", VerifyPathgridEntrance),))
