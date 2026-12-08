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

## Journal reference

In preparation.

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

## Code reference

No release of this repository or of the submodules yet.

## Data reference

### Input data

- The GenX New York study `NY_EnergyMasterPlan_v15`, period 3 (`p3`, model year 2040):
  - the least-cost solution of its Current Policy case (`Current_Policy/Inputs/Inputs_p3`: `results/`, `settings/`,
    `system/Demand_data.csv` and `system/Network.csv`);
  - the study's MGA (modeling to generate alternatives) tables, which combine its solutions, including
    `CPA_downscaled_capacity_p3.csv`, the capacity of new wind and solar in each candidate project area (CPA).

  Both are in shared Google Drive folders and are not yet archived.
- ACORN's own inputs (the `test_run` grid and fleet, the 1983 historical-weather series and weekly 2023 fuel prices)
  are in the `sienna_ny` submodule.
- `analysis/heating_compare.py` also reads NOAA ISD-Lite hourly observations for one airport per NYISO zone (the
  stations are listed in the script).

### Output data

None archived yet.

## Dependencies

Python packages are installed by `uv sync` from `pyproject.toml` and locked in `uv.lock`:

| Package | Version | Repository Link | DOI |
| --- | --- | --- | --- |
| genx-downscale | 0.1.0 | https://github.com/vsrikrish/genx-downscale | -- |
| pandas | 3.1.2 | https://github.com/pandas-dev/pandas | -- |
| numpy | 2.5.5 | https://github.com/numpy/numpy | -- |
| matplotlib | 3.11.2 | https://github.com/matplotlib/matplotlib | -- |

The model runs on Julia 1.12 with its own environment (`sienna_ny/Project.toml` and `Manifest.toml`), whose main
packages are:

| Package | Version | Repository Link | DOI |
| --- | --- | --- | --- |
| PowerSimulations.jl | 0.33.5 | https://github.com/NREL-Sienna/PowerSimulations.jl | -- |
| PowerSystems.jl | 5.5.0 | https://github.com/NREL-Sienna/PowerSystems.jl | -- |
| HiGHS.jl | 1.22.2 | https://github.com/jump-dev/HiGHS.jl | -- |
| Gurobi.jl | 1.9.2 | https://github.com/jump-dev/Gurobi.jl | -- |

Gurobi needs a license and HiGHS does not. `runs/genx_lc/simulation.json` selects HiGHS; batch jobs use the site's
default solver (Gurobi on Hopper, the lab's SLURM cluster). `workflow/get_genx.sh` needs
[rclone](https://rclone.org) with a Google Drive remote.

## Contributing modeling software

| Model | Version | Repository Link | DOI |
| --- | --- | --- | --- |
| sienna_ny (ACORN) | submodule commit | https://github.com/vsrikrish/sienna_ny (fork of https://github.com/britols/sienna_ny) | -- |
| genx-downscale | submodule commit | https://github.com/vsrikrish/genx-downscale | -- |
| GenX | unknown (its solutions are read here, not computed) | https://github.com/GenXProject/GenX.jl | -- |

The `sienna_ny` submodule is pinned at 78d94b6 (branch `derating-genx-ties`), which does not yet accept the
`"tie_limits": "hourly"` setting these runs use. Until the submodule moves to the `standalone` branch, set
`SIENNA_NY` to a checkout of `standalone` when running `workflow/run_local.sh` or `workflow/build_run.sh`.

## How to reproduce the experiment

1. Clone with the submodules and install both environments:
   ```
   git clone --recurse-submodules <this repository>
   uv sync
   julia +1.12 --project=sienna_ny -e 'using Pkg; Pkg.instantiate()'
   ```
2. Run the scripts in `workflow/`, from the repository root:

| Script Name | Description | How to Run |
| --- | --- | --- |
| `workflow/get_genx.sh` | copies the GenX case and MGA tables into `data/genx/` (set `RCLONE_REMOTE` to your Google Drive remote) | `workflow/get_genx.sh` |
| `workflow/build_run.sh` | builds a run's configs, its series for one weather year with GenX tie limits, and the HTP/VFT sensitivity (below), and sets the study's options | `workflow/build_run.sh data/genx/Current_Policy_p3 data/genx/MGA_p3/CPA_downscaled_capacity_p3.csv genx_lc 1983` |
| `workflow/run_local.sh` | runs one weather year on this machine; output in `runs/<run>/output/` | `JULIA_CMD="julia +1.12" workflow/run_local.sh genx_lc 1983` |
| `workflow/batch/genx_lc_htp.toml` | the base run and the HTP/VFT sensitivity as a batch | commands below |
| `workflow/batch/solver_timing.toml` | HiGHS against Gurobi on the same full year of `runs/genx_lc`, to compare run times on Hopper | commands in the file's header |

Tie limits are hourly import and export caps for each Source, the model's unit for an interconnection with a
neighboring system. GenX has no line for the Hudson Transmission Project (HTP, 660 MW) and Linden variable frequency
transformer (VFT, 315 MW) ties between PJM and New York City, so the base run caps them at 0 MW; the sensitivity caps
them at their combined 975 MW. To run the sensitivity alone, set `TIMESERIES_DIR=runs/genx_lc/time_series/htp975`
and `OUTPUT_DIR=runs/genx_lc/output/htp975` before `workflow/run_local.sh`, so that its output is kept apart from the
base run's.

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

There are no figures yet. The analysis scripts are:

| Script Name | Description | How to Run |
| --- | --- | --- |
| `analysis/load_vs_genx.py` | a run's load against GenX's demand by GenX zone: annual energy, peaks, monthly peaks | `uv run python analysis/load_vs_genx.py runs/genx_lc runs/genx_lc/time_series 1983 data/genx/Current_Policy_p3` |
| `analysis/heating_compare.py` | daily load against heating and cooling degree-days, GenX and ACORN, by GenX zone | `uv run python analysis/heating_compare.py data/genx/Current_Policy_p3 runs/genx_lc runs/genx_lc/time_series 1983 <NOAA ISD-Lite dir>` |
