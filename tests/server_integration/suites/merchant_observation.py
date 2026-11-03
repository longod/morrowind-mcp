"""Reuse the bounded reference observations in the supplementary merchant0000 indoor save."""

from case_api import Run, Scenario, Suite
from cases.reference_observation import ObserveNpcBounds, VerifyNearbyNpcAim, VerifyReferenceDiscovery


SUITE = Suite(
    id="merchant-observation",
    save_name="merchant0000",
    cases=(
        Run("player-fetch"),
        Scenario("reference-discovery-contract", VerifyReferenceDiscovery),
        Scenario("npc-bounds-snapshots", ObserveNpcBounds),
        Scenario("nearby-npc-aim-point", VerifyNearbyNpcAim),
    ),
)
