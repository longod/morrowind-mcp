"""Fresh terrain0000 physical exterior crossing and explicit Addamasartus entry."""

from case_api import Scenario, Suite
from suites.initial_addamasartus import EntranceFixture, RunEntrance


FIXTURE = EntranceFixture(
    save_name="terrain0000", initial_cell="exterior:Seyda Neen:-2,-9",
    initial_position={"x": -12633.2, "y": -66858.3, "z": 142.991},
    door_cell="exterior:Bitter Coast Region:-1,-9", door_grid=(-1, -9),
    door_reference="ex_cave_door_01", door_position={"x": -6650.55, "y": -66865.6, "z": 390.869},
    destination_cell="Addamasartus", same_exterior_cell=False,
    preflight="observations_20261104_002119.json",
    require_static_obstacles=True,
)


def VerifyTerrainEntrance(endpoint, timeout, invoke, evaluate, log):
    return RunEntrance(endpoint, timeout, invoke, log, "terrain", FIXTURE)


SUITE = Suite(id="terrain-addamasartus", save_name=FIXTURE.save_name,
              cases=(Scenario("terrain-cross-cell-and-enter-addamasartus", VerifyTerrainEntrance),))
