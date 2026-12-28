# Data and code availability

Everything needed to reproduce the study's results is to be public. The one exception is the step from GenX
solutions to ACORN runs, if the GenX group cannot deposit its files (see below). To reproduce a result is to rebuild
the runs and their series with the released code from the inputs listed below, deposited or cited, run ACORN, and
compare with the analysis dataset. Here a deposit is a data record with a DOI. This file lists each artifact, where it
is available, its license or terms of use, and the actions left.

## Reruns with another solver

The jobs use Gurobi 13.0.2, through `Gurobi_jll`, which needs a license. HiGHS needs none and can run every job.
Gurobi returns the same results from the same model and parameters only on the same computer with the same Gurobi
version. The model can also have several optimal solutions with the same cost: with `neighbors = "fixed_price"`, every
neighbor's import price is the same fixed $50/MWh, and storage has no charging cost in the model. So a rerun with
another solver, another solver version or on another computer can return a different hourly dispatch by unit.

Each step's objective is within the MIP gap (`mip_gap = 1e-4` in `study.toml`) of that step's optimum. Nothing bounds
the year's totals across solvers (generation by type, shedding by zone, imports and exports, CO2), and they have not
yet been compared. The analysis dataset is deposited for that reason, along with everything needed to rerun.

## Code

| Repository | Role | License | Release | DOI |
| --- | --- | --- | --- | --- |
| [ACORN.jl](https://github.com/acorn-model/ACORN.jl) | the production-cost model | BSD-3-Clause | v1.8.0 | [10.5281/zenodo.25728459](https://doi.org/10.5281/zenodo.25728459) |
| [GenXTools](https://github.com/acorn-model/GenXTools.jl) | turns GenX solutions into ACORN runs; writes tie limits and neighbor fleets | MIT | v0.12.0 | [10.5281/zenodo.25728008](https://doi.org/10.5281/zenodo.25728008) |
| [GridWeather.jl](https://github.com/acorn-model/GridWeather.jl) | wind and solar capacity factors and their calibration | MIT | v0.4.0 | [10.5281/zenodo.25723438](https://doi.org/10.5281/zenodo.25723438) |
| [NYLoadModel.jl](https://github.com/acorn-model/NYLoadModel.jl) | New York's and the neighbors' load from temperature | MIT | v0.4.2 | [10.5281/zenodo.25723885](https://doi.org/10.5281/zenodo.25723885) |
| [temperature-correction](https://github.com/acorn-model/temperature-correction) | corrects TGW's temperatures to ERA5, before the workflow starts | MIT | v1.0.0 | [10.5281/zenodo.25616985](https://doi.org/10.5281/zenodo.25616985) |
| [ny-energy-transition](https://github.com/acorn-model/ny-energy-transition) (this repository) | the study: workflow, study file, batch specifications, analysis | MIT | one release per paper | with each release |

Zenodo archives each GitHub release of these repositories and gives it a DOI.

The workflow's Julia environment is pinned by `workflow/Manifest.toml`, and ACORN.jl's by its own `Manifest.toml`.
Jobs on a cluster run in the batch image (`ghcr.io/acorn-model/sienna_ny-batch`) or, without it, in ACORN.jl's
`Manifest.toml`. Two steps are not yet done: building the image from the released ACORN.jl commit, and recording its
digest with each batch.

ACORN.jl is licensed under BSD-3-Clause, the license of Sienna and of nygrid2sienna. Its `THIRD_PARTY_NOTICES.md`
carries the notice for the code and data that came from nygrid2sienna (BSD-3-Clause, Alliance for Sustainable
Energy) and NYgrid.

## Inputs

| Input | Used for | Source | License or terms | Where it is available |
| --- | --- | --- | --- | --- |
| GenX case `Current_Policy_p3` and the MGA tables (capacity, CPA) | the runs, tie limits, the load target, the gas prices and the neighbors' coal prices | the GenX group; New York's gas prices and the New England and PJM East hub prices are those of the State Energy Plan's pathways analysis (NYSERDA, Technical Supplement, Annex 1, December 2026, "Fuel Price Projection") | unknown; ask the GenX group | a deposit by the GenX group, cited |
| TGW historical and 2020-2059 experiments | all weather | MSD-LIVE, [doi:10.57931/1885756](https://doi.org/10.57931/1885756) | to check | cited |
| TGW at the study's sites and zones: the extractions (`tgw_<year>.arrow`) and zonal temperatures | capacity factors, load | derived from TGW | as TGW's | one shared deposit for all papers |
| ERA5 temperatures in the study's 41 zones, 1979 to June 2026 | correcting TGW's temperatures and training the load networks | derived from ERA5, [doi:10.24381/cds.adbb2d47](https://doi.org/10.24381/cds.adbb2d47) | CC BY 4.0 | [doi:10.5281/zenodo.25615925](https://doi.org/10.5281/zenodo.25615925) |
| NYLoadModel.jl's trained networks | load | NYLoadModel.jl (not in its repository) | to set | the study's deposit |
| NYISO hourly zonal load | training New York's load networks | NYISO | to check | cited; download commands in NYLoadModel.jl |
| NREL ResStock and ComStock load profiles | training New York's load networks | NREL | to check | cited; download commands in NYLoadModel.jl |
| NREL Electrification Futures Study (High electrification, Moderate technology, 2040) | the load levels (`load_scaling`) | NREL | to check | cited; download commands in NYLoadModel.jl |
| ISO-NE and IESO hourly load; FERC Form 714 (PJM) | training the neighbors' load networks | ISO-NE, IESO, FERC | to check | cited; download commands in NYLoadModel.jl |
| IESO's hourly output and capability by generator (Generator Output and Capability reports), 2010-2025 | Ontario's hydro (the tables in `<data root>/ieso/`) | IESO | IESO's Terms of Use: a non-sublicensable license to use and reproduce them | downloaded by `workflow/hydro/ieso.jl` (URLs in `data/hydro/README.md`), which derives the tables wherever it runs; the tables are not distributed |
| IESO's yearly intertie schedule and flow reports, 2018-2026 | Ontario's trade with Québec (`data/ties/ontario_schedule.toml`) | IESO | IESO's Terms of Use, as above | the fitted parameters, in the study's repository; download commands in `data/ties/README.md` |
| Hourly Niagara and St. Lawrence output, Liu et al. (2025), [doi:10.1016/j.energy.2025.137937](https://doi.org/10.1016/j.energy.2025.137937) | hydro | the authors | to check | cited |
| GODEEEP-hydro weekly plant output, Bracken et al. (2025), [doi:10.1038/s41597-025-05097-3](https://doi.org/10.1038/s41597-025-05097-3) | hydro | Zenodo, [doi:10.5281/zenodo.13776944](https://doi.org/10.5281/zenodo.13776944) (all versions) | CC0 1.0 | cited, with the version used |
| EIA-860, EIA-923, EIA-930 | calibrating the capacity factors | EIA | public domain (U.S. government) | the processed tables the fit used, in the study's deposit |
| NYISO real-time fuel mix | calibration checks | NYISO | to check | the processed table, in the study's deposit |
| `test_run`'s network configuration (`config/grid/`) and nuclear units | the network | nygrid2sienna, from NYgrid, modified in sienna_ny | BSD-3-Clause; NYgrid MIT, by its README | ACORN.jl |
| Weekly fuel prices (`fuelPriceWeekly_2023.csv`) | the layout and oil prices of the runs' fuel prices | nygrid2sienna's `Data/fuelPriceWeekly_2019.csv`, with the natural gas and coal prices replaced by constants of unknown origin, which equal the GenX case's yearly means of New York's zone gas prices and its middle_atlantic coal price | BSD-3-Clause, except the constants (unknown) | ACORN.jl |
| EVI-Pro Lite's charging profiles | load: EV charging at each weather year's temperatures | NREL | to check | NYLoadModel.jl |
| How EV load is divided among a zone's buses (`load_ev_config.csv`) | load | sienna_ny; origin unknown | unknown | ACORN.jl |
| Neighbor units' heat rates, costs and storage durations | ACORN's `neighbors = "modeled"` option | placeholders in GenXTools | MIT | GenXTools |

The networks do not train on PJM's Data Miner: without PJM membership, its terms forbid redistributing data derived
from it.

The processed EIA tables are deposited, and not only the scripts that download them, because EIA revises EIA-923 and
EIA-930's files can change between downloads.

The TGW extractions for the historical climate are about 400 MB per weather year, uncompressed, for New York's sites
and the neighbors' sites together. The study uses 198 weather years (1982-2019 and four 2020-2059 experiments). The
deposit's size is to be measured once all of them are extracted.

## Files the workflow rebuilds

The workflow rebuilds these from the inputs above, so they are not deposited:
- the runs' configurations (`runs/<run>/`);
- the load, hydro, wind, solar, tie-limit and neighbor series (`time_series/`).

If the GenX group cannot deposit its files, the run configurations (10 MB for the 61 runs) and the tie limits (46 MB
for 1982-2019, with their day maps) are deposited instead. With them, ACORN's results can be reproduced, but not the
step from GenX solutions to ACORN runs.

## Outputs

- The analysis dataset, deposited with each paper: the hourly outputs by zone and interface behind every figure and
  table (unserved energy, flows on interfaces and ties, CO2). In a smoke test these came to about 2 MB per job
  (one run and weather year), compressed.
- Raw results (`results.nc` and the job's CSV files, about 52 MB per job): kept in private storage for the period the
  project's data management plan sets. They are not needed to reproduce a result.

## Open actions

1. Ask the GenX group to deposit the case and the MGA tables, and for their neighbor zones' `Generators_data`.
2. Check the terms of TGW (for redistributing a subset), Liu et al.'s data, NYISO's load and fuel mix, ISO-NE's and
   IESO's load, FERC Form 714, and NREL's ResStock, ComStock and EFS data.
3. Check the terms of EVI-Pro Lite's charging profiles, and find how `load_ev_config.csv` was made.
4. Build the batch image from the released ACORN.jl commit, and record its digest with each batch.
5. Decide the analysis dataset's contents, including the totals a rerun is compared on (generation by type, imports
   and exports), and write the workflow step that produces it.
6. Record the GODEEEP-hydro version used.
7. Choose a license for NYLoadModel.jl's trained networks.
8. Choose where raw results are kept, and for how long, from the project's data management plan.
   