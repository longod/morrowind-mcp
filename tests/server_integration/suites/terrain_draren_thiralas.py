"""Fresh terrain0000 same-exterior-cell walk and explicit named house entry."""

from case_api import Scenario, Suite
from suites.initial_addamasartus import EntranceFixture, RunEntrance


FIXTURE = EntranceFixture(
    save_name="terrain0000", initial_cell="exterior:Seyda Neen:-2,-9",
    initial_position={"x": -12633.2, "y": -66858.3, "z": 142.991},
    door_cell="exterior:Seyda Neen:-2,-9", door_grid=(-2, -9),
    door_reference="ex_nord_door_01", door_position={"x": -11007.3, "y": -67859.5, "z": 426.604},
    destination_cell="Seyda Neen, Draren Thiralas' House", same_exterior_cell=True,
    preflight="observations_20261104_002119.json",
)


def VerifyTerrainEntrance(endpoint, timeout, invoke, evaluate, log):
    return RunEntrance(endpoint, timeout, invoke, log, "terrain", FIXTURE)


SUITE = Suite(id="terrain-draren-thiralas", save_name=FIXTURE.save_name,
              cases=(Scenario("terrain-same-cell-and-enter-draren-thiralas", VerifyTerrainEntrance),))
