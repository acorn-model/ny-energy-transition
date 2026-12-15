# data/neighbors

`pjm_bus_shares.csv` gives each of ACORN's external PJM buses its share of its region's load and capacity, for ACORN's
`"neighbors": "nodes"` option. `workflow/runs/build_runs.jl` passes it to GenXTools' `build_neighbors` (study.toml's
`[neighbors]` `bus_shares`), which uses it in place of the shares by tie rating for PJM_East and PJM_Rest. ISONE's
and IESO's buses keep their shares by tie rating.

| Region | Bus | Share | Plants | Net generation, 2019 (TWh) |
| --- | --- | --- | --- | --- |
| PJM_East | 124 (Branchburg) | 0.742 | 270 | 109.6 |
| PJM_East | 125 (Linden) | 0.258 | 215 | 38.1 |
| PJM_Rest | 132 (Juniata) | 0.248 | 307 | 164.7 |
| PJM_Rest | 134 (Homer City) | 0.670 | 475 | 443.9 |
| PJM_Rest | 138 (East Towanda) | 0.082 | 46 | 54.1 |

The columns are region, bus_id, share, plants and net_generation_mwh (rounded to the MWh); GenXTools reads the first
three. `bus_config.csv` names buses 125 and 138 LINDON and E TOMANO. By tie rating, with the ties of ACORN's
`test_run`, the shares would be 0.668 and 0.332 for buses 124 and 125, and 0.323 and 0.677 for 134 and 138; Juniata,
which has no tie to New York, would have none.

## Method

Vivek Srikrishnan decided on 2026-12-14 that PJM's buses take shares in proportion to generation rather than to their
ties' ratings. `workflow/runs/pjm_bus_shares.jl` wrote the table:

1. A plant's generation is its net generation in 2019 summed over its rows of EIA-923's sheet Page 1 Generation and
   Fuel Data whose balancing authority code is PJM, over every fuel and prime mover. A negative sum counts as 0 (38
   plants, -1.56 TWh in all). EIA's State-Fuel Level Increment rows are left out.
2. Each of the 1,313 plants goes to PJM_East or PJM_Rest by `pjm_region` (`workflow/pjm.jl`), from its state and
   coordinates in EIA-860's 2019 plant workbook. The rule approximates the transmission zones that make up GenX's
   PJM_East zone with state lines and lines of latitude and longitude.
3. Each plant then goes to the nearest bus of its region, by great-circle distance to the bus's coordinates in
   `bus_config.csv` of ACORN's `test_run` (NY-Energy-Transition/ACORN.jl#43, in which the buses have the zones
   PJM_East and PJM_Rest). A bus's share is its plants' generation over its region's.

To write it again:

```
julia +1.12 --project=workflow workflow/runs/pjm_bus_shares.jl <EIA-860 2019 folder> <EIA-923 zip folder> \
    <ACORN.jl>/runs/test_run/config/grid/bus_config.csv data/neighbors/pjm_bus_shares.csv
```

## Sources

Source: U.S. Energy Information Administration, Form EIA-923 and Form EIA-860, accessed 2026-12-13 and 2026-12-14.
The data are in the public domain.

| File | From | SHA-256 |
| --- | --- | --- |
| `f923_2019.zip` (EIA-923, 2019 final data), as `workflow/calibration/eia923.jl` downloads it | https://www.eia.gov/electricity/data/eia923/ | `c2fd692e7994dda8e7b04645c3cac4881c471003d417d8419da20ba015be7cce` |
| `eia8602019.zip` (EIA-860, 2019; the script reads it unzipped) | https://www.eia.gov/electricity/data/eia860/ | `6fe0d37858359c50772fbcb1a6cfca0a3fbf442423ddf4e0d33df929caa1ea7b` |

EIA revises its files, so a later download can differ.
