# Study design

This page describes the choices that the workflow (`workflow/README.md`) makes for this study, most of them set in
`workflow/study.toml`.

## Ontario

Step 2 adjusts Ontario (IESO) in four ways, set in `study.toml`'s `[neighbors]`:

- **Demand growth.** Ontario's growth to GenX's demand is added to its load as a constant MW in each month rather than
  scaling it (`additive_growth`). Scaling gave Ontario peaks of 38.5-41.2 GW, against IESO's forecast of 30.8 GW for
  2040, and adding gives 34.7-36.1 GW. Step 7, which rewrites `monthly_factors.csv`, keeps the added growth.
- **Hydro, wind, solar and nuclear.** Ontario takes its 2040 capacities from the reference scenario in IESO's 2026
  Annual Planning Outlook in place of GenX's (`[neighbors.fleet.IESO]`; the table below). GenX takes these four as
  given: they are the same in every solution. GenX's 14.6 GW of hydro is above every published projection we found:
  IESO's three scenarios reach 10.3 to 11.5 GW by 2050. IESO publishes the scenario's capacities for 2050 but not for
  2040, so the 2040 values are estimates; `study.toml` explains each one.
- **Retired gas.** Ontario keeps the gas that GenX retired (`restore_retired`).
- **Added turbines.** Combustion turbines are added until Ontario's capacity credit, counted as IESO counts it, meets a
  requirement (`[neighbors.firm.IESO]`): the median annual peak of its modeled load, 35.1 GW, plus IESO's reserve
  margin for 2040, 14.4%, or 40.1 GW in all. That adds 4,122 MW in every run. The turbines burn gas, or hydrogen or
  renewable natural gas as a sensitivity.

| Ontario in 2040 (MW) | GenX | the study |
|---|---:|---:|
| hydro | 14,565 | 11,308 |
| onshore wind | 14,333 | 12,742 |
| solar | 6,129 | 19,026 |
| nuclear | 13,204 | 14,325 |

Ontario's storage, gas and biomass stay GenX's, apart from the restored gas and the added turbines. With the study's
hourly capacity factors, hydro, wind and solar give Ontario about as much energy with either fleet: 105 TWh a year with
this one and 104 TWh with GenX's, over 1982-2019 weather.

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

## Hydro-Québec's exports

Hydro-Québec's trades with New York, New England and Ontario follow fixed hourly schedules (`[hq]`;
[data/ties/README.md](../data/ties/README.md) gives the data, the fits and their errors).

- **Wet and dry years.** Exports on the older ties follow Québec's water. A rule fitted to 2007-2024 turns each year's
  inflow and stored energy into a release above or below normal, and New York takes 47% of the difference and New
  England 30%. A year of a warmed climate takes the water of the historical year whose weather it repeats. The schedules
  leave out any effect of warming on runoff, unless `runoff_change` adds the change in TGW's runoff.
- **Normal years.** In a year of normal water, zone D exports 4.7 TWh to Québec and New England's older lines import
  3.7 TWh. Both levels assume that the two contracts below displace other sales in the same shares.
- **Dry years.** Zone D's level goes no lower than -6.6 TWh a year, its lowest net flow over any 12 months since July
  2015. 16 of the 38 weather years take this level. As a sensitivity, we ran two policies' least-cost portfolios through
  two dry years with a level of -8.8 TWh, the most that zone D's limits let it export. New York's unserved load changed
  by 10 GWh or less, and its CO2 by 0.32 Mt or less.
- **Contracts.** CHPE delivers 10.4 TWh a year to New York City and the New England Clean Energy Connect 9.45 TWh to New
  England. Both lose energy on days colder than -15 °C in Montréal and neither is cut in dry years.
- **New England.** GenX has a line from Québec to New England, with 1,826 MW existing and 1,200 MW new in every
  portfolio, and the schedules hold ACORN's flows on both. The two ties end at Southington, the 345 kV bus with most of
  New England's modeled load.
- **Ontario.** The trade follows Québec's water, and Ontario takes 38% of the release above or below normal. In a year
  of normal water, Ontario exports 1.4 TWh to Québec. Unlike the levels of zone D and New England, this one isn't
  lowered for the two contracts: Ontario's full share would put a normal year close to its lowest flow since 2018. The
  schedule stays within the 1,930 MW of GenX's line and enters Ontario near Niagara, where it sends the least power
  through New York's zone D.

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
weather tables, the wind at hub height, the hour means of TGW's weather for PV, and the calibration terms.

**Wind at hub height.** The wind at hub height comes from TGW's 10 m wind by a power law. Its exponent is found each
hour from TGW's own wind at two heights: 10 m and the lowest model level, about 25 m above the ground (GridWeather's
`TwoHeightPowerLaw`). The exponent therefore follows the weather of each hour, over land and sea and in every climate.
It is kept between 0 and 0.6, and is 1/7 in hours when either wind is below 0.5 m/s. In simulations of Saudi Arabia,
Crippa et al. (2021, https://doi.org/10.1016/j.apenergy.2021.117378) find that an exponent that varies by hour lowers
the root-mean-square error of the wind speed by 23-33%, compared with simpler choices of the exponent.

The 25 m is the middle of TGW's lowest layer. The attributes of TGW's files give that layer's thickness: 50 m (`DZBOT`,
with `AUTO_LEVELS_OPT` = 2).

The runs' wind units have hubs at 100 m, as in Doering et al. (2023, https://doi.org/10.1093/ooenergy/oiad003). The
metered plants in the calibration keep the hub heights that EIA-860 gives.

**Offshore wind.** New York's offshore units take the TGW cell nearest their coordinates, in the New York Bight. The
neighbors' offshore units take one cell for each region, from `data/weather/offshore_sites.csv`;
`data/weather/README.md` gives the reasons for each place. Offshore wind has its own speed factor in the calibration,
the same in every region. It is fitted to two years (2017-2018) of one 30 MW plant, Block Island, the only offshore
plant that reported a full year of generation by 2019. PJM_East shares New York's cell, so their offshore output is the
same in every hour.

**PV.** Every PV series is computed from hour means of TGW's instantaneous weather, with the sun's position taken at the
middle of the hour, and is stamped at the start of its hour, as ACORN's load is.

**Timing of TGW's sunlight.** WRF, TGW's weather model, doesn't compute sunlight (GHI) at every time step. In most weeks
it did so every 12 minutes, for the sun's position at the middle of the 12 minutes that follow, and kept the value until
the next computation ([WRF 4.2.1's radiation
driver](https://github.com/wrf-model/WRF/blob/v4.2.1/phys/module_radiation_driver.F)). TGW's hourly values are the ones
in use at each hour, so they can be for the sun up to 6 minutes earlier or later.

In most weeks, WRF adjusted its time step as it ran (an adaptive time step). Each hour then falls at a different place
in the 12 minutes, and the differences average out. In a week with a fixed time step, every hour falls at the same
place, so all its sunlight is for the sun the same number of minutes earlier or later. We call this number the shift.

In the historical climate, the shift is -5 minutes (the sun 5 minutes earlier) from 2 July 1987 to 16 July 1999 and -1
minute from 19 February to 10 December 2002. Seven single weeks between 2003 and 2017 have shifts of -3 to +5 minutes.
The study's four future climates have shorter periods with a fixed time step, of up to 13 weeks, and shifts of -5 to +5
minutes.

A shift of 5 minutes moves the output of utility PV, whose panels follow the sun, by more than 5 minutes. GridWeather
estimates how much of the sunlight is direct by comparing it with the sunlight above the atmosphere at the sun's
position. Sunlight for an earlier sun looks too weak in the morning and too strong in the afternoon, so the panels get
too little direct sunlight in the morning and too much in the afternoon.

`weather/tgw.jl` (`sunlight_at_stamp`) corrects these weeks. It multiplies each value by the cosine of the sun's zenith
angle at the hour, divided by the cosine at the time WRF computed the sunlight for.

We tested the correction on utility PV at 14 of the extracted cells, with the highest output at each hour of the day in
each month as a clear day. The middle of this day is its output-weighted mean time. In the fixed-step months of 1987 and
1999, it was 20 minutes after solar noon before the correction and is 3 minutes after noon with it. In the other months
it is about 1 minute after noon, and in 2018, which has no week with a fixed time step, 2 minutes. Yearly output changes
by at most 0.2%, for utility and rooftop PV.

`weather/tgw_radiation.jl` finds each week's shift by matching the line between night and day in TGW's sunlight to the
sun's position, and writes `data/weather/tgw_radiation.csv`.

**Calibration.** With `data/calibration/terms_tgw.csv` (`--terms`; `TERMS` in `cf.sbatch`), the wind speed at hub height
is multiplied by a factor that is the same in every hour, climate and weather year. Each region's onshore wind has one
factor, and all offshore wind shares another. The terms' PV losses were fitted with the clear-sky index mapping, so the
terms need it (`--kc-mapping data/calibration/kc_mapping_tgw.csv`; `KC_MAPPING` in `cf.sbatch`). Each PV series takes
GHI corrected by the mapping, a year at a time, and its region's fitted DC losses. Without terms, the wind and PV series
are GridWeather's uncalibrated series. `data/calibration/README.md` gives the method and its checks.

`cf_runs.jl` and `cf_neighbors.jl` skip a year whose files exist; `--force` writes it again after a change in the terms
or the wind model.
