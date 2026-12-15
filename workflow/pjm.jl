# GenX's two PJM zones, PJM_East and PJM_Rest, for plants placed by state and coordinates. cf_neighbors.jl uses it to
# group the EIA-860 sites of PJM's wind and solar, and pjm_bus_shares.jl to split PJM's generation between the zones.

"""
    pjm_region(state, latitude, longitude)

"PJM_East" or "PJM_Rest", the GenX case's zone of a plant in PJM, from its state (a two-letter code) and coordinates
(degrees), by the rule Vivek Srikrishnan approved on 2026-12-14. PJM_East covers the transmission zones of AECO, BGE,
DPL, JCPL, PECO, PEPCO, PSEG and RECO. The rule uses only a plant's state and coordinates, so its lines approximate
those zones' boundaries: New Jersey, Delaware and Washington, DC; Maryland east of 77.5 W (Potomac Edison's western
Maryland is in PJM_Rest); Pennsylvania east of 75.9 W and south of 40.6 N (PECO's area); and Virginia east of 76.1 W and
north of 37.05 N (the Eastern Shore; Virginia Beach, at 36.85 N, is in PJM_Rest). Every other PJM plant is in PJM_Rest.
"""
function pjm_region(state, latitude, longitude)
    east = state in ("NJ", "DE", "DC") ||
           (state == "MD" && longitude > -77.5) ||
           (state == "PA" && longitude > -75.9 && latitude < 40.6) ||
           (state == "VA" && longitude > -76.1 && latitude > 37.05)
    return east ? "PJM_East" : "PJM_Rest"
end
