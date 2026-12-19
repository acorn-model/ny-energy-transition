# Study design

This page describes the choices that the workflow (`workflow/README.md`) makes for this study, most of them set in
`workflow/study.toml`.

## Ontario

Step 2 adjusts Ontario (IESO) in three ways, set in `study.toml`'s `[neighbors]`. First,
its growth to GenX's demand is added to its load as a constant MW in each month rather than scaling it
(`additive_growth`): scaling gave Ontario peaks of 38.5-41.2 GW, against IESO's forecast of 30.8 GW for 2040, and
adding gives 34.7-36.1 GW. Step 7, which rewrites `monthly_factors.csv`, keeps the added growth. Second, Ontario keeps
the gas GenX retired (`restore_retired`). Third, combustion turbines are added until its capacity credit, counted as
IESO counts it, meets IESO's requirement for 2040 (`[neighbors.firm.IESO]`): 2,380 MW in every run, burning gas, or
hydrogen or renewable natural gas as a sensitivity. ACORN reads the added load from v0.6.0 on, and step 2 stops if
`--acorn` holds an older version.

## The policies' inputs, hydrogen and new wind and solar

The policies share the Current Policy case's inputs (`[genx] case`): its demand, network, resources and fuel prices.
Every policy's nuclear units, in New York and in the neighbors, take their costs from these resources and fuel prices.
Each policy's hydrogen units burn the fuel of the firm zero-emission resources in one of the scenarios of the State
Energy Plan's pathways analysis (NYSERDA, 2025-2050 Net Zero Scenario Analysis, December 2026). `cp_rng` takes renewable
natural gas, the fuel of the Energy Transition scenarios: step 2 sets its hydrogen units' fuel price, in New York and in
the neighbors, to 29.26 $/MMBtu, the analysis's 2040 price of renewable natural gas (2024 dollars), and its
`hydrogen_fuel = "rng"` has ACORN count their stack CO2 as biogenic, in `co2_biogenic_t` rather than `co2_t`. The
HighHydrogen policies take hydrogen, the fuel of the Current Policies scenario: their hydrogen units burn it at 80.38
$/MMBtu (2024 dollars), the analysis's 2040 price for hydrogen made in the state from its typical mix of upstate wind
and solar, and ACORN counts it as green, with no CO2. The other gas plants, in New York and in the neighbors, burn
fossil gas, except that the production batches also run `cp_hh` with New York's gas plants on renewable natural gas at
29.26 $/MMBtu, to show how much their fuel changes the dispatch. Step 2 places new wind and solar without the CPA table:
GenXTools spreads each GenX zone's new wind and solar over the zone's buses in proportion to the wind or solar capacity
at each bus in ACORN's reference run. With a `cpa_table` in `study.toml`, step 2 places a policy's new wind and solar at
their candidate project areas instead.

## Fuel prices

Step 2 writes the runs' weekly fuel prices (`[fuel]`) from the GenX case's hourly prices. New York's gas prices are the
pathways analysis's 2040 prices with its monthly shape: the zones' yearly averages, 3.57 to 4.39 $/MMBtu, equal the flat
prices of ACORN's weekly fuel price file, and their January prices are 4.12 to 7.51. The modeled neighbors' gas and coal
units take the prices that GenX gives the resources of their regions (`[neighbors.fuel_columns]`). ISONE's and
PJM_East's gas take the New England and PJM East hub prices, with their monthly shapes; the rest are flat: 2.20 $/MMBtu
for PJM_East's coal, 4.72 and 2.10 for PJM_Rest's gas and coal, and 3.58 for IESO's gas. Without that table they would
take New York's prices.

## Wind and PV series

`weather/tgw.jl` holds the helpers that `cf_runs.jl`, `cf_neighbors.jl` and `calibration/calibrate.jl` share: TGW's
weather tables, hub-height wind from the exponents in `data/weather/alpha_2007_2013.csv` (`data/weather/README.md` gives
their source), the hour means of TGW's weather for PV, and the calibration terms. Every PV series is computed from hour
means of TGW's instantaneous weather, with the sun's position taken at the middle of the hour. Without calibration terms
(`--terms`), the wind and PV series are RenewableCF's uncalibrated series. With `data/calibration/terms_tgw.csv`
(`TERMS` in `cf.sbatch`), each wind series takes its region's speed scale (0.6 epsilon + 0.2) and its own offset, found
once over the 2012-2019 historical weather at its cell and held fixed for every climate and weather year. The terms' PV
losses were fitted with the clear-sky index mapping, so the terms need it (`--kc-mapping
data/calibration/kc_mapping_tgw.csv`, `KC_MAPPING` in `cf.sbatch`): each PV series takes GHI corrected by the mapping, a
year at a time, and its region's fitted DC losses. For the wind offsets, the extraction must hold the historical
experiment's 2012-2019 weather, whatever the climate. Series written with other terms, such as the earlier PV terms (an
irradiance scale, then epsilon), need `--force`: both scripts skip a year whose files exist.
