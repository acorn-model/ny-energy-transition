# ny-energy-transition

Experiments that run New York's capacity-expansion portfolios from GenX through
[ACORN](https://github.com/acorn-model/ACORN.jl), an hourly production-cost model of the New York grid, in
historical and future weather.

GenX chooses 2040 portfolios for New York by optimizing over 30 representative days. This repository builds an ACORN
run from each portfolio, with hourly load, wind, solar and hydro for every weather year of five climates (TGW's
historical simulation and four futures), and runs each portfolio through every year to report unserved energy,
curtailment, imports and emissions. The model and the tools that build its inputs are separate repositories,
pinned at tagged releases.

## Abstract

The paper is in preparation.

## Journal reference

In preparation.

## Code reference

No release of this repository yet.

## Data reference

### Input data

[docs/data_availability.md](docs/data_availability.md) lists every input, where it is or will be available, its
terms, and the actions left. The main inputs are:

- GenX: the New York study `NY_EnergyMasterPlan_v15`, period 3 (model year 2040): the Current Policy case, and the
  modeling-to-generate-alternatives (MGA) tables of four policy cases. They are in shared Google Drive folders and not
  yet archived; `workflow/get_genx.sh` copies them into `data/genx/`.
- Weather: Jones, A. D., Rastogi, D., Vahmani, P., Stansfield, A., Reed, K., Thurber, T., Ullrich, P., & Rice, J. S.
  (2022). IM3/HyperFACETS Thermodynamic Global Warming (TGW) Simulation Datasets [Data set]. Pacific Northwest
  National Laboratory. https://doi.org/10.57931/1885756
- Load: NYLoadModel.jl's networks and zone temperatures, from its release `inputs-2026-12-22`, which
  `workflow/load/get_load_inputs.sh` downloads. The networks were trained on ERA5's temperatures and the zone
  temperatures are TGW's, corrected to ERA5 with the scripts of temperature-correction. ERA5 in the study's zones is at
  https://doi.org/10.5281/zenodo.25615925. It comes from Copernicus Climate Change Service, ERA5 hourly data on single
  levels from 1940 to present, https://doi.org/10.24381/cds.adbb2d47.
- Hydro: Liu et al.'s Niagara and St. Lawrence series (https://doi.org/10.1016/j.energy.2025.137937) and GODEEEP-hydro
  (Bracken et al. 2025, https://doi.org/10.1038/s41597-025-05097-3); [data/hydro/README.md](data/hydro/README.md).
- Ties: [data/ties/README.md](data/ties/README.md) gives the data behind Hydro-Québec's schedules.
- Calibration of the wind and solar capacity factors: EIA-860, EIA-923, EIA-930, NYISO's fuel mix and NOAA's USCRN;
  [data/calibration/README.md](data/calibration/README.md).

### Output data

None archived yet.

## Contributing modeling software

| Model | Version | Repository Link | DOI |
| --- | --- | --- | --- |
| ACORN.jl | v1.5.0, the submodule `ACORN.jl/` | https://github.com/acorn-model/ACORN.jl | https://doi.org/10.5281/zenodo.25616535 |
| GenXTools | v0.11.0 | https://github.com/acorn-model/GenXTools.jl | https://doi.org/10.5281/zenodo.25616529 |
| NYLoadModel | v0.4.0 | https://github.com/acorn-model/NYLoadModel.jl | https://doi.org/10.5281/zenodo.25616531 |
| RenewableCF | v0.2.0 | https://github.com/acorn-model/RenewableCF.jl | https://doi.org/10.5281/zenodo.25616503 |
| temperature-correction | v1.0.0 | https://github.com/acorn-model/temperature-correction | https://doi.org/10.5281/zenodo.25616985 |
| GenX | unknown (its solutions are read here, not computed) | https://github.com/GenXProject/GenX.jl | -- |

`workflow/Project.toml` pins GenXTools, NYLoadModel and RenewableCF. The workflow doesn't run temperature-correction: the
temperatures it downloads are already corrected.

## Reproduce my experiment

The workflow needs Julia 1.12 through juliaup (the commands use `julia +1.12`), Python 3.11 or later for ACORN.jl's
`batch/manifest.py` and, for the series and the batch, a SLURM cluster. The production jobs use Gurobi 13.0.2, which
needs a license; HiGHS needs none.

1. Clone with the submodules and install the two Julia environments:
   ```
   git clone --recurse-submodules https://github.com/acorn-model/ny-energy-transition
   cd ny-energy-transition
   julia +1.12 --project=workflow -e 'using Pkg; Pkg.instantiate()'
   julia +1.12 --project=ACORN.jl -e 'using Pkg; Pkg.instantiate()'
   ```
2. Get the inputs: `RCLONE_REMOTE=<remote> workflow/get_genx.sh`, which needs [rclone](https://rclone.org) with read
   access to the GenX team's Google Drive folders, and `workflow/load/get_load_inputs.sh`. The other inputs (TGW,
   Liu et al.'s and GODEEEP-hydro's hydro series, IESO's reports and EFS's profiles) are arguments of the scripts in
   step 3; [docs/data_availability.md](docs/data_availability.md) says where each is available.
3. Build the runs and their series in a data root, with the nine steps of
   [workflow/README.md](workflow/README.md): load, runs, the TGW weather at the sites, hydro, wind and solar, load
   scaling, tie limits and Hydro-Québec's schedules. `workflow/batch/chain.sh` submits each climate's series as
   SLURM jobs. The data root, the other inputs, the batches and the results can all go in `work/`, which git ignores,
   so that the study lives in one folder.
4. Write the production batches and submit them with ACORN.jl's batch tools. `workflow/batch/production.sh` writes a
   specification and manifest for each policy and climate (2,318 jobs each: 61 runs in 38 weather years; 4,636 for
   `cp_hh`, whose runs are repeated with New York's gas plants on renewable natural gas) and a script that submits them,
   running each policy's climates one after another and the policies side by side:
   ```
   DATA_ROOT=<data root> CODE_ROOT=<repository>/ACORN.jl workflow/batch/production.sh <out dir> <site>
   bash <out dir>/submit_production.sh
   ```
   `<site>` is the name of a file in `ACORN.jl/batch/sites/`. `workflow/batch/production.jl`'s header lists the
   production options and gives the commands for a single specification.

[docs/study_design.md](docs/study_design.md) explains the choices the workflow makes for the study, such as Ontario's
load growth and added turbines, the policies' hydrogen prices and the calibration of the wind and PV series.

## Reproduce my figures

The paper's figures are not made yet. `analysis/` compares a run's load with GenX's demand (each script's docstring
gives its usage; `uv sync` installs their Python environment), and `figures/calibration/plot_checks.jl` draws the
calibration's checks.

`analysis/weather_events/` builds a catalog of the weather that could stress the system (cold snaps, heat waves, wind
and solar droughts and high net loads) and pairs each historical event with the same dates in the warmed climates. The
warmed climates replay one weather sequence, so the catalog does not measure how often weather patterns occur. Its
[README](analysis/weather_events/README.md) gives the definitions and the commands.

## Layout

| Path | Contents |
| --- | --- |
| `ACORN.jl/` | submodule: the model |
| `workflow/` | the Julia workflow that builds and runs the study ([workflow/README.md](workflow/README.md)) |
| `data/` | small inputs tracked in git, each folder with a README: calibration, hydro, ties, the neighbors' bus shares and wind-shear exponents |
| `docs/` | data availability and the study's design |
| `analysis/`, `figures/` | analysis and figure scripts |
| `runs/genx_lc/` | an earlier least-cost run, built with the Python predecessor of GenXTools |
