# ny-energy-transition

Experiments that run New York capacity-expansion solutions from GenX through ACORN (A Climate-informed Operational
Reliability Network), the Anderson Research Group's hourly production-cost model of the New York grid, in its Sienna
implementation, [ACORN.jl](https://github.com/NY-Energy-Transition/ACORN.jl) (named sienna_ny until 2026-12-13; the
submodule folder is `sienna_ny/`).

GenX chooses a 2040 portfolio by optimizing over 30 representative days. genx-downscale places that portfolio on
ACORN's buses; its `docs/design.md` lists what changes on the way, such as the 171 MW of biomass it leaves out. ACORN
then dispatches the portfolio hour by hour over a full weather year, with the transmission network inside New York,
and reports unserved energy, curtailment, imports and emissions. The load comes from ny-load-model's networks,
driven by the 2 m temperature of the Thermodynamic Global Warming (TGW) simulations: the load without new
electrification, at its 2019 level, plus residential and commercial heat pumps, whose level `load_scaling` sets. The
study's Julia workflow (`workflow/README.md`) adds EV charging for each weather year, from ny-load-model's EV model.
Two inputs of `runs/genx_lc` are stand-ins for now: its EV load is `test_run`'s, and each new wind and solar unit takes
the 1983 series of the nearest `test_run` unit. The wind and solar series will come from TGW's hourly weather at each
unit's site, which `workflow/weather/extract_tgw_sites.sbatch` extracts on Hopper (the script's header gives the
commands) and `workflow/weather/cf_runs.jl` turns into capacity factors. Only the 1983 weather year has been built.

This repository holds the experiments: the runs built from GenX solutions, the batch specifications and the analysis.
The model and the downscaling code are separate repositories, included as submodules at fixed commits.

The paper is in preparation, and its title and author list are not yet set.

## Abstract

The paper is in preparation.

## Journal reference

In preparation.

## Code reference

No release of this repository (https://github.com/vsrikrish/ny-energy-transition) or of the submodules yet. The
submodules are pinned at these commits:

- `sienna_ny` (ACORN.jl), https://github.com/NY-Energy-Transition/ACORN.jl, at f7f6428;
- `ny-load-model`, https://github.com/NY-Energy-Transition/ny-load-model, at cbd71e5, as a submodule of `sienna_ny`;
- `genx-downscale`, https://github.com/NY-Energy-Transition/genx-downscale, at 587c7cd.

## Data reference

`docs/data_availability.md` lists what is needed to reproduce the results, where each part is or will be
available, its license or terms of use, and the actions left.

### Input data

- The GenX New York study `NY_EnergyMasterPlan_v15`, period 3 (`p3`, model year 2040):
  - the least-cost solution of its Current Policy case (`Current_Policy/Inputs/Inputs_p3`: `results/`, `settings/`,
    `resources/`, `policies/` and `system/`'s `Demand_data.csv`, `Fuels_data.csv` and `Network.csv`);
  - the MGA (modeling to generate alternatives) tables of four policy cases, each holding a case's least-cost solution
    and its MGA solutions. The cases are Current Policy with RNG (`inputs_p3`), whose least-cost solution is the Current
    Policy case above, and three cases at a hydrogen price of 80 $/MMBtu (`inputs_p3_HighHydrogen_CurrentPolicy`,
    `inputs_p3_HighHydrogen_NoNewBuild_zone_J_K_Nuclear` and `inputs_p3_HighHydrogen_CapNuc_NoNewHydrogenBuild_zone_J`),
    whose `results/` hold their least-cost solutions. The tables of Current Policy with RNG include
    `CPA_downscaled_capacity_p3.csv`, the capacity of new wind and solar in each candidate project area (CPA). The
    study's Julia workflow places new wind and solar without the CPA table (`workflow/README.md`); `runs/genx_lc` keeps
    the CPA siting.

  The resource tables give every zone's units, the neighbors' included, with their heat rates, costs and fuels.
  `Fuels_data.csv` gives hourly fuel prices by region, and `policies/` holds the CO2 cap, the capacity reserve margin,
  the energy share requirement and the minimum and maximum capacity requirements.

  Both are in shared Google Drive folders and are not yet archived. `workflow/get_genx.sh` copies them into
  `data/genx/` (not tracked); it needs read access to both folders.
- ACORN's own inputs (the `test_run` grid and fleet, the 1983 historical-weather series and weekly 2023 fuel prices)
  are in the `sienna_ny` submodule. `runs/genx_lc` takes the EV load and the hydro series from them.
- The load series come from ny-load-model's networks, trained on NYISO's hourly zonal load for 2002-2019 and on
  NREL's ResStock and ComStock load profiles for New York (ny-load-model's README lists the sources), with zonal
  temperatures that acorn-julia averages from TGW's 2 m temperature (`zonal_T2C_<experiment>.csv`, one file per TGW
  experiment, in the lab's copy of acorn-julia on Hopper). The TGW simulations are Jones et al. (2022),
  https://doi.org/10.57931/1885756. None of the networks or series are archived: ny-load-model's
  `scripts/hopper/train_tgw.sbatch` and `build_tgw.sbatch` make the networks and the baseline and building series,
  and `workflow/load/build_load.jl` makes the Julia workflow's EV series with ny-load-model's EV model, which
  evaluates NREL's EVI-Pro Lite charging profiles at the zones' temperatures.
- The neighbors' load (ACORN's `neighbors: "nodes"`) comes from ny-load-model's networks of ISO-NE, PJM and IESO, at
  TGW's temperatures of each region's zones. PJM's load is split between the GenX case's PJM_East and PJM_Rest by
  PJM_East's share, which ny-load-model fits to EIA-930's hourly load by PJM transmission zone (EIA-930's
  subregions; https://www.eia.gov/electricity/gridmonitor/). ny-load-model's release `data-2026-12-14` holds the
  networks, the share and the series; `workflow/load/build_load.jl` writes the series with `--pjm-share`.
- ny-load-model's release `inputs-2026-12-15` holds the inputs of `workflow/load/build_load.jl`: New York's and the
  neighbors' networks, PJM_East's share, and the zone temperatures of New York, which acorn-julia averaged from TGW,
  and of the neighbors, for TGW's nine experiments. `workflow/load/get_load_inputs.sh` downloads them into
  `data/load/` (not tracked).
- `data/neighbors/pjm_bus_shares.csv` gives each of ACORN's PJM buses its share of PJM_East's or PJM_Rest's load and
  capacity, in proportion to the net generation of PJM's plants in 2019, from EIA-923
  (https://www.eia.gov/electricity/data/eia923/) and EIA-860's plant locations
  (https://www.eia.gov/electricity/data/eia860/); `data/neighbors/README.md` gives the method.
- `analysis/heating_compare.py` also reads NOAA ISD-Lite hourly observations for one airport per NYISO zone (the
  stations are listed in the script), for 2012 (the weather year of GenX's demand) and for the run's weather year.
  NOAA serves one file per station and year, at
  `https://noaa-isd-pds.s3.amazonaws.com/isd-lite/data/<year>/<station>-<year>.gz`; the script reads the files, under
  those names, from one local folder (its last argument). Massena, in zone D, has no 1983 file, so the script uses
  Watertown's.
- The calibration of the wind and solar capacity factors (`data/calibration/README.md`) uses five public sources:
  - EIA-860 for 2019 (https://www.eia.gov/electricity/data/eia860/), the location, capacity, operating dates, hub
    height and tracking of each wind and solar generator. `workflow/calibration/eia860_sites.jl` writes
    `data/calibration/eia860_sites_2019.csv` (tracked) from it: the 1,460 generators of NYISO, ISO-NE and PJM that
    were operable in 2019 or retired from 2015 on.
  - EIA-923 for 2012-2019 (https://www.eia.gov/electricity/data/eia923/), each plant's monthly net generation.
    `workflow/calibration/eia923.jl` downloads the annual archives and writes the monthly generation of the wind and PV
    plants in the site table.
  - EIA-930 (https://www.eia.gov/electricity/gridmonitor/), hourly generation by fuel and balancing authority from
    July 2018. `workflow/calibration/eia930.jl` downloads the six-month files and writes the hourly wind and solar
    generation of NYISO, ISO-NE and PJM, marking the hours EIA imputed.
  - NYISO's real-time fuel mix (http://mis.nyiso.com/public/P-63list.htm), statewide generation by fuel about every
    five minutes. `workflow/calibration/nyiso_fuel_mix.jl` downloads the monthly archives and writes hourly means.
  - NOAA's U.S. Climate Reference Network (USCRN; https://www.ncei.noaa.gov/pub/data/uscrn/products/hourly02/), hourly
    mean GHI at ground stations. `workflow/calibration/uscrn.jl` downloads the yearly files of the stations in
    `data/calibration/uscrn_stations.csv`.

  None of the downloads are archived. The calibration terms (`data/calibration/terms_tgw.csv`), the clear-sky index
  mapping of TGW's GHI (`data/calibration/kc_mapping_tgw.csv`) and the tables of the calibration's checks are
  tracked.

### Output data

None archived yet.

## Dependencies

Python packages are installed by `uv sync` from `pyproject.toml` (Python 3.12 or later) and locked in `uv.lock`:

| Package | Version | Repository Link | DOI |
| --- | --- | --- | --- |
| genx-downscale | 0.1.0 | https://github.com/NY-Energy-Transition/genx-downscale | -- |
| pandas | 3.1.2 | https://github.com/pandas-dev/pandas | https://doi.org/10.5281/zenodo.24692789 |
| numpy | 2.5.5 | https://github.com/numpy/numpy | -- |
| matplotlib | 3.11.2 | https://github.com/matplotlib/matplotlib | -- |

The model runs on Julia 1.12 with its own environment (`sienna_ny/Project.toml` and `Manifest.toml`, resolved with
Julia 1.12.6), whose main packages are:

| Package | Version | Repository Link | DOI |
| --- | --- | --- | --- |
| PowerSimulations.jl | 0.33.5 | https://github.com/Sienna-Platform/PowerSimulations.jl | -- |
| PowerSystems.jl | 5.5.0 | https://github.com/Sienna-Platform/PowerSystems.jl | -- |
| HiGHS.jl | 1.22.2 | https://github.com/jump-dev/HiGHS.jl | -- |
| Gurobi.jl | 1.9.2 | https://github.com/jump-dev/Gurobi.jl | -- |

Gurobi needs a license and HiGHS does not. `runs/genx_lc/simulation.json` selects HiGHS; the batch specification
`workflow/batch/genx_lc_htp.toml` uses the site's default solver (Gurobi on Hopper, the lab's SLURM cluster).
`workflow/get_genx.sh` needs [rclone](https://rclone.org) with a Google Drive remote.

## Contributing modeling software

| Model | Version | Repository Link | DOI |
| --- | --- | --- | --- |
| ACORN.jl | commit f7f6428, on the fork's `bump-load-model` branch (from `derating-genx-ties`) | https://github.com/NY-Energy-Transition/ACORN.jl (fork of https://github.com/britols/sienna_ny) | -- |
| ny-load-model | commit cbd71e5, a submodule of `sienna_ny`; writes the runs' load series | https://github.com/NY-Energy-Transition/ny-load-model | -- |
| genx-downscale | commit 587c7cd (package version 0.1.0) | https://github.com/NY-Energy-Transition/genx-downscale | -- |
| GenX | unknown (its solutions are read here, not computed) | https://github.com/GenXProject/GenX.jl | -- |

The `derating-genx-ties` branch includes the fork's `standalone` branch (the model without GenX material) and adds the
load model `ny-load-model` as a submodule. These runs need a commit of the fork that contains 1358a84 (on
`standalone`) for the `"tie_limits": "hourly"` setting. Their baseline, residential and commercial load series come
from `ny-load-model` (below); their EV load is `test_run`'s.

### Model configurations

sienna_ny reads no GenX output. With every option in `simulation.json` at its default, as in its own `runs/test_run`,
it models each neighboring system as one or more Sources (the model's unit for an interconnection with a neighboring
system) at fixed prices, with fixed tie limits. The table compares that run with the configuration this repository
builds from a GenX solution in sienna_ny's input formats:

| Configuration | Built by | Neighboring systems | Tie limits | Wind and solar series |
| --- | --- | --- | --- | --- |
| sienna_ny's `runs/test_run` | shipped with sienna_ny | Sources at fixed prices | fixed | shipped with sienna_ny (1983) |
| this experiment (`runs/genx_lc`) | `workflow/build_run.sh` with genx-downscale | Sources at fixed prices | hourly, from GenX's flows | the nearest `test_run` unit's series (genx-downscale's `series`) |

Two additions are planned. A script in this repository will compute the wind and solar series from TGW's hourly
weather at each site's grid cell, with a new Julia package for capacity factors (not yet published). The neighboring systems will be represented by their own load and generators (`neighbors: "nodes"`,
proposed in [sienna_ny PR #21](https://github.com/vsrikrish/sienna_ny/pull/21), `docs/neighbors.md`). This
repository will write their fleets from GenX's neighbor zones, with a new genx-downscale module. sienna_ny's
`neighbors` option defaults to `"sources"`, the representation in both rows of the table.

## Layout

| Path | Contents |
| --- | --- |
| `sienna_ny/` | submodule: the ACORN model |
| `genx-downscale/` | submodule: turns a GenX solution into ACORN's generator, storage and tie-limit inputs |
| `data/genx/` | the Current Policy case, and in `data/genx/<policy>/` each policy's MGA tables and, for the HighHydrogen cases, its least-cost results, copied from shared Google Drive folders by `workflow/get_genx.sh` (not tracked) |
| `data/calibration/` | the EIA-860 wind and solar generators, the calibration terms of the wind and solar capacity factors and the tables of their checks |
| `runs/genx_lc/` | the least-cost Current Policy portfolio: `config/` and `simulation.json` (tracked); `time_series/` and `output/` (not tracked) |
| `workflow/` | scripts that fetch the GenX files, build a run and run it; `workflow/batch/` holds batch specifications, `workflow/weather/` and `workflow/calibration/` the scripts for the wind and solar series |
| `analysis/` | comparisons of a run's load with GenX's demand |
| `figures/` | scripts for figures; `figures/calibration/` holds the calibration checks' figures and `plot_checks.jl`, which draws them |

## How to reproduce the experiment

1. Clone with the submodules and install both environments:
   ```
   git clone --recurse-submodules https://github.com/vsrikrish/ny-energy-transition
   cd ny-energy-transition
   uv sync
   julia +1.12 --project=sienna_ny -e 'using Pkg; Pkg.instantiate()'
   ```
2. Set up an rclone remote for Google Drive with read access to the two folders that hold the GenX inputs
   ([Input data](#input-data)).
3. Train ny-load-model's networks on TGW's historical temperatures and write the load series of every TGW
   experiment, on Hopper, from `sienna_ny/ny-load-model` (or another checkout of ny-load-model at the same commit;
   ny-load-model's README, "Getting Started", describes each script):
   ```
   bash scripts/hopper/prepare.sh <historical zonal temperature CSV>
   sbatch scripts/hopper/train_tgw.sbatch <historical zonal temperature CSV>
   sbatch scripts/hopper/build_tgw.sbatch <folder of zonal temperature CSVs>
   ```
   The series are written to `models/tgw/series/<experiment>/`, with the bus participation files in
   `models/tgw/series/config/`. Copy the historical experiment's folder and `config/` together if the runs are built
   on another machine.
4. From the repository root, copy the GenX inputs with `workflow/get_genx.sh`, build the run with
   `workflow/build_run.sh`, then run it on this machine with `workflow/run_local.sh` or on a cluster from a batch
   specification (commands below):

| Script Name | Description | How to Run |
| --- | --- | --- |
| `workflow/get_genx.sh` | copies the Current Policy case into `data/genx/Current_Policy_p3/`, and each policy of `workflow/study.toml` into `data/genx/<policy>/`, with rclone (set `RCLONE_REMOTE` to your Google Drive remote) | `RCLONE_REMOTE=<remote> workflow/get_genx.sh` |
| `workflow/build_run.sh` | builds a run under `runs/<run>/` from a GenX solution with genx-downscale, starting from `sienna_ny`'s `test_run`: the run's configs, its series for one weather year with ny-load-model's load and GenX tie limits, and the series for the HTP/VFT sensitivity (below); then sets the study's options in `simulation.json` | `workflow/build_run.sh data/genx/Current_Policy_p3 data/genx/cp_rng/CPA_downscaled_capacity_p3.csv genx_lc <load series>/historical_1980_2019 1983` |
| `workflow/run_local.sh` | runs one weather year on this machine with Julia 1.12 and the model's environment; output in `runs/<run>/output/` (`JULIA_CMD` selects the Julia command) | `JULIA_CMD="julia +1.12" workflow/run_local.sh genx_lc 1983` |
| `workflow/batch/genx_lc_htp.toml` | batch specification: the base run and the HTP/VFT sensitivity, for weather year 1983 | commands below |
| `workflow/batch/solver_timing.toml` | batch specification: HiGHS against Gurobi on the same full year of `runs/genx_lc`, to compare run times on Hopper | commands in the file's header |

`build_run.sh` and `run_local.sh` use the `sienna_ny` submodule, or another checkout of the model if `SIENNA_NY` is
set.

Tie limits are hourly import and export caps for each Source, the model's unit for an interconnection with a
neighboring system. GenX has no line for the Hudson Transmission Project (HTP, 660 MW) and Linden variable frequency
transformer (VFT, 315 MW) ties between PJM and New York City, so the base run caps them at 0 MW; the sensitivity caps
them at their combined 975 MW. To run the sensitivity alone, set `TIMESERIES_DIR=runs/genx_lc/time_series/htp975`
and `OUTPUT_DIR=runs/genx_lc/output/htp975` before `workflow/run_local.sh`, so that its output is kept apart from the
base run's.

`build_run.sh` sets this study's options in `simulation.json`; `sienna_ny/README.md` describes each:

- `"tie_limits": "hourly"`: hourly tie limits from GenX;
- `"transmission_ratings": "static"`: interface limits and line ratings that are the same in every hour;
- `"internal_interface_slack": false` and `"zonal_shedding": true`: hard limits on the internal interfaces, with
  zonal shedding; the import corridors keep their slack, at a penalty of 5000 $/MWh (`"interface_penalty"`);
- `"thermal_formulation": "dispatch_no_min"`: every thermal unit, nuclear included, can run anywhere from 0 MW to
  Pmax;
- `"source_reservation": false`: no binary variable that prevents a Source from importing and exporting in the same
  hour;
- `"solver": "highs"` with `"mip_gap": 1e-4`, a relative MIP gap;
- `"fuel_price_file"`: the weekly 2023 fuel prices in the `sienna_ny` submodule.

On a cluster, the model's batch tools (`sienna_ny/batch/README.md`) read the runs from this repository:
```
uv run python sienna_ny/batch/manifest.py workflow/batch/genx_lc_htp.toml   # writes workflow/batch/genx_lc_htp.csv
export DATA_ROOT=$PWD                     # runs/ and the series folders
export CODE_ROOT=$PWD/sienna_ny           # the model, on a site that runs jobs without the container
sienna_ny/batch/slurm/submit.sh hopper workflow/batch/genx_lc_htp.csv
```
`runs/<run>/time_series/` is not in git. Its baseline, residential and commercial load files are symbolic links
into the load series folder, and its EV load and hydro files into `sienna_ny/time_series/historical/`, on the machine
that built it. Build it on the cluster with
`workflow/build_run.sh`, or copy it there with the links replaced by the files they point to (`rsync -L`). A container
image runs its own copy of the model, so it has to be built from the submodule's commit.

## Reproduce paper figures

There are no figures yet, and `figures/` holds no scripts. The analysis scripts are:

| Script Name | Description | How to Run |
| --- | --- | --- |
| `analysis/load_vs_genx.py` | a run's load against GenX's demand by GenX zone: annual energy, peaks, monthly peaks | `uv run python analysis/load_vs_genx.py runs/genx_lc runs/genx_lc/time_series 1983 data/genx/Current_Policy_p3` |
| `analysis/heating_compare.py` | daily load against heating and cooling degree-days, GenX and ACORN, by GenX zone | `uv run python analysis/heating_compare.py data/genx/Current_Policy_p3 runs/genx_lc runs/genx_lc/time_series 1983 <NOAA ISD-Lite dir>` |
