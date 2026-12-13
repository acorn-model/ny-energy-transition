# ny-energy-transition

Experiments that run New York capacity-expansion solutions from GenX through ACORN (A Climate-informed Operational
Reliability Network), the Anderson Research Group's hourly production-cost model of the New York grid, in its Sienna
implementation, `sienna_ny`.

GenX chooses a 2040 portfolio by optimizing over 30 representative days. genx-downscale places that portfolio on
ACORN's buses; its `docs/design.md` lists what changes on the way, such as the 171 MW of biomass it leaves out. ACORN
then dispatches the portfolio hour by hour over a full weather year, with the transmission network inside New York,
and reports unserved energy, curtailment, imports and emissions. Two inputs are stand-ins for now: the load is
`test_run`'s 1983 load rather than GenX's demand, and each new wind and solar unit takes the 1983 series of the
nearest `test_run` unit. Only the 1983 weather year has been built.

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

- `sienna_ny`, https://github.com/vsrikrish/sienna_ny, at 0d555a9;
- `ny-load-model`, https://github.com/vsrikrish/ny-load-model, at ec3f752, as a submodule of `sienna_ny`;
- `genx-downscale`, https://github.com/vsrikrish/genx-downscale, at 587c7cd.

## Data reference

### Input data

- The GenX New York study `NY_EnergyMasterPlan_v15`, period 3 (`p3`, model year 2040):
  - the least-cost solution of its Current Policy case (`Current_Policy/Inputs/Inputs_p3`: `results/`, `settings/`,
    `system/Demand_data.csv` and `system/Network.csv`);
  - the study's MGA (modeling to generate alternatives) tables, which combine its solutions, including
    `CPA_downscaled_capacity_p3.csv`, the capacity of new wind and solar in each candidate project area (CPA).

  Both are in shared Google Drive folders and are not yet archived. `workflow/get_genx.sh` copies them into
  `data/genx/` (not tracked); it needs read access to both folders.
- ACORN's own inputs (the `test_run` grid and fleet, the 1983 historical-weather series and weekly 2023 fuel prices)
  are in the `sienna_ny` submodule.
- `analysis/heating_compare.py` also reads NOAA ISD-Lite hourly observations for one airport per NYISO zone (the
  stations are listed in the script), for 2012 (the weather year of GenX's demand) and for the run's weather year.
  NOAA serves one file per station and year, at
  `https://noaa-isd-pds.s3.amazonaws.com/isd-lite/data/<year>/<station>-<year>.gz`; the script reads the files, under
  those names, from one local folder (its last argument). Massena, in zone D, has no 1983 file, so the script uses
  Watertown's.

### Output data

None archived yet.

## Dependencies

Python packages are installed by `uv sync` from `pyproject.toml` (Python 3.12 or later) and locked in `uv.lock`:

| Package | Version | Repository Link | DOI |
| --- | --- | --- | --- |
| genx-downscale | 0.1.0 | https://github.com/vsrikrish/genx-downscale | -- |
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
| sienna_ny (ACORN) | commit 0d555a9, on the fork's `derating-genx-ties` branch | https://github.com/vsrikrish/sienna_ny (fork of https://github.com/britols/sienna_ny) | -- |
| ny-load-model | commit ec3f752, a submodule of `sienna_ny` (not used by these runs yet) | https://github.com/vsrikrish/ny-load-model | -- |
| genx-downscale | commit 587c7cd (package version 0.1.0) | https://github.com/vsrikrish/genx-downscale | -- |
| GenX | unknown (its solutions are read here, not computed) | https://github.com/GenXProject/GenX.jl | -- |

The `derating-genx-ties` branch includes the fork's `standalone` branch (the model without GenX material) and adds the
load model `ny-load-model` as a submodule. These runs need a commit of the fork that contains 1358a84 (on
`standalone`) for the `"tie_limits": "hourly"` setting. They do not use `ny-load-model`'s series yet: their load is
`test_run`'s 1983 load.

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
| `data/genx/` | the GenX case and MGA tables, copied from shared Google Drive folders by `workflow/get_genx.sh` (not tracked) |
| `runs/genx_lc/` | the least-cost Current Policy portfolio: `config/` and `simulation.json` (tracked); `time_series/` and `output/` (not tracked) |
| `workflow/` | scripts that fetch the GenX files, build a run and run it; `workflow/batch/` holds batch specifications |
| `analysis/` | comparisons of a run's load with GenX's demand |
| `figures/` | scripts for paper figures (none yet) |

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
3. From the repository root, copy the GenX inputs with `workflow/get_genx.sh`, build the run with
   `workflow/build_run.sh`, then run it on this machine with `workflow/run_local.sh` or on a cluster from a batch
   specification (commands below):

| Script Name | Description | How to Run |
| --- | --- | --- |
| `workflow/get_genx.sh` | copies the GenX case and MGA tables into `data/genx/` with rclone (set `RCLONE_REMOTE` to your Google Drive remote) | `RCLONE_REMOTE=<remote> workflow/get_genx.sh` |
| `workflow/build_run.sh` | builds a run under `runs/<run>/` from a GenX solution with genx-downscale, starting from `sienna_ny`'s `test_run`: the run's configs, its series for one weather year with GenX tie limits, and the series for the HTP/VFT sensitivity (below); then sets the study's options in `simulation.json` | `workflow/build_run.sh data/genx/Current_Policy_p3 data/genx/MGA_p3/CPA_downscaled_capacity_p3.csv genx_lc 1983` |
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
`runs/<run>/time_series/` is not in git, and its load and hydro files are symbolic links into
`sienna_ny/time_series/historical/` on the machine that built it. Build it on the cluster with
`workflow/build_run.sh`, or copy it there with the links replaced by the files they point to (`rsync -L`). A container
image runs its own copy of the model, so it has to be built from the submodule's commit.

## Reproduce paper figures

There are no figures yet, and `figures/` holds no scripts. The analysis scripts are:

| Script Name | Description | How to Run |
| --- | --- | --- |
| `analysis/load_vs_genx.py` | a run's load against GenX's demand by GenX zone: annual energy, peaks, monthly peaks | `uv run python analysis/load_vs_genx.py runs/genx_lc runs/genx_lc/time_series 1983 data/genx/Current_Policy_p3` |
| `analysis/heating_compare.py` | daily load against heating and cooling degree-days, GenX and ACORN, by GenX zone | `uv run python analysis/heating_compare.py data/genx/Current_Policy_p3 runs/genx_lc runs/genx_lc/time_series 1983 <NOAA ISD-Lite dir>` |
