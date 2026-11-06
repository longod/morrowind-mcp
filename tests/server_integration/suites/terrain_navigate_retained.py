"""Run the same fixed terrain corpus with saved inactive retention explicitly enabled."""

from case_api import Scenario, Suite
from suites.terrain_navigate import VerifyTerrainArrival, VerifyCancellationAndScope, VerifyInactiveCache


def VerifyCrossingAndRetention(endpoint, timeout, invoke, evaluate, log):
    """Attempt both fixed gates even when the first cannot find a route; never convert either into a skip."""
    failures = []
    results = {}
    for name, verify in (("cross-cell", VerifyCancellationAndScope), ("inactive-cache", VerifyInactiveCache)):
        try:
            results[name] = verify(endpoint, timeout, invoke, evaluate, log)
        except RuntimeError as error:
            failures.append(f"{name}: {error}")
            log(f"[TERRAIN ACCEPTANCE FAILURE] {name}: {error}")
    if failures:
        raise RuntimeError("; ".join(failures))
    return results

SUITE = Suite(
    id="terrain-navigate-retained",
    save_name="initial0000",
    cases=(
        Scenario("same-cell-terrain-arrival", VerifyTerrainArrival),
        Scenario("cross-cell-and-inactive-terrain-cache", VerifyCrossingAndRetention),
    ),
)
