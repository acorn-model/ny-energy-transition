# workflow

Scripts that fetch the GenX files, build ACORN runs from them and run them. Run each from the repository root; the
order and arguments are in the top-level `README.md` ("How to reproduce the experiment").

- `get_genx.sh` copies the GenX case and MGA tables from shared Google Drive folders into `data/genx/`.
- `build_run.sh` builds a run under `runs/<run>/` from a GenX solution with genx-downscale and from one TGW
  experiment's load series, which ny-load-model writes.
- `run_local.sh` runs one weather year of a run on this machine.
- `batch/` holds batch specifications for `sienna_ny/batch/manifest.py`.
- `weather/extract_tgw_sites.jl` (with `extract_tgw_sites.sbatch` for Hopper) extracts TGW's hourly weather at the
  grid cells nearest the wind and solar units of one or more site tables, such as a run's `config/gen/` files.
- `calibration/` holds the scripts that write the site table and the observed generation for calibrating the wind and
  solar capacity factors:
  - `eia860_sites.py` writes the EIA-860 wind and solar generators of NYISO, ISO-NE and PJM as a site table.
  - `nyiso_fuel_mix.py` downloads NYISO's real-time fuel mix and writes hourly statewide generation by fuel.
  - `eia930.py` downloads EIA-930's six-month files and writes hourly wind and solar generation by balancing
    authority, marking the hours EIA imputed.
  - `eia923.py` downloads EIA-923's annual archives and writes the monthly generation of the wind and PV plants in a
    site table, and whether each plant reports to EIA monthly or annually.

## Building the study's runs and series in Julia

The Julia scripts build every run of the study and its series in a data root, a folder outside the repository.
`study.toml` describes the study: the GenX solutions that become runs (the least-cost solution, `lc`, and MGA
iterations 1-30 of the Min and Max searches, `min<i>` and `max<i>`), the climates and their weather years, how the
load is built and scaled, and the options of every run. `study.jl`, which every script includes, gives the data root's
folders:

```
<data root>/runs/<run>/                          config/, simulation.json
<data root>/fuel/, load_config/, load_scaling.json
<data root>/time_series/<climate>/shared/        load_{baseline,resstock,comstock,ev}_<year>.csv, hydro_<year>.csv,
                                                 hydro_periods_<year>.csv and, for a future climate, hydro_delta.csv
<data root>/time_series/<climate>/runs/<run>/    wind_<year>.csv, solar_<year>.csv
<data root>/time_series/<climate>/ties/          tie_limits_<year>.csv
<data root>/time_series/<climate>/ties_htp975/   the same files, for the HTP/VFT sensitivity
<data root>/time_series/<climate>/neighbors/     neighbor_{load,wind,solar,hydro}_<year>.csv
<data root>/time_series/<climate>/hydro_low/     hydro_<year>.csv, hydro_periods_<year>.csv and hydro_delta.csv, for a
                                                 future climate's low-hydro sensitivity (future_large = "liu" only)
<data root>/time_series/<climate>/hydro_high/    the same, for its high-hydro sensitivity
```

The scripts share one Julia environment, `Project.toml` in this folder, with GenXTools (genx-tools, the Julia version
of genx-downscale), RenewableCF (wind and solar capacity factors from gridded weather) and NYLoadModel (ny-load-model's
Julia package) added from their GitHub repositories at tagged versions. `load/build_load.jl` needs NYLoadModel's EV
model (`NYLoadModel.EVModel`), which version 0.1.0, the one in `Project.toml`, does not have: the environment has to
move to the first tag of ny-load-model that has it, and until then `load/build_load.jl` stops with an error. Install
the environment with Julia 1.12:
```
julia +1.12 --project=workflow -e 'using Pkg; Pkg.instantiate()'
```

Each script's header gives its inputs, outputs and options. Paths that depend on the machine are arguments. The Julia
scripts other than `sites.jl` skip outputs that exist, and `--force` writes them again; each header says what is
skipped. Run them in this order:

| Step | Script | Writes |
| --- | --- | --- |
| 1 | `load/build_load.jl` | New York's load series (ny-load-model: baseline, residential, commercial and EV), the bus participation factors and, with `--region-model-dir` and `--region-temperature-dir`, the neighbors' load |
| 2 | `runs/build_runs.jl` | `runs/<run>/`: `config/gen/` (GenXTools), `config/load/`, `config/neighbors/` and `simulation.json` with `study.toml`'s options, without `load_scaling` until step 7 (the monthly load factors use the reference run's levels until then) |
| 3 | `weather/sites.jl` | one site table for TGW's extraction |
| 4 | `weather/extract_tgw_sites.sbatch` | TGW's hourly weather at the sites, for every experiment (on Hopper; a task per experiment and decade) |
| 5 | `hydro/hydro.jl` | the hydro series, for the historical climate and TGW's future experiments (`data/hydro/README.md` gives the sources and the method) |
| 6 | `weather/cf_runs.jl`, `weather/cf_neighbors.jl` | the runs' wind and solar series, and the neighbors' wind, solar and hydro series; `weather/cf.sbatch` runs both on a SLURM cluster |
| 7 | `load/load_scaling.jl` | `load_scaling.json`, `load_scaling` in every run's `simulation.json` and the neighbors' monthly load factors (`config/neighbors/monthly_factors.csv`): levels at which New York's annual load in 2012 weather, less the distributed PV output, equals the GenX case's New York demand, which is net of distributed PV |
| 8 | `ties/build_ties.jl` | the tie limits, and those of the HTP/VFT sensitivity |

The batch specifications `batch/battery_{0,a,b,nodes}.toml` run the study's runs from the data root with ACORN's
`batch/manifest.py`; each file's header gives the commands.

`weather/tgw.jl` holds the helpers that `cf_runs.jl` and `cf_neighbors.jl` share: TGW's weather tables, hub-height
wind from the exponents in `data/weather/alpha_2007_2013.csv` (`data/weather/README.md` gives their source) and
calibration terms. Without calibration terms (`--terms`), the wind speeds and irradiance go into RenewableCF's models
unadjusted.

From the repository root, these commands run steps 1 to 8, with `<...>` standing for paths on the machine
(`build_load.jl`'s header describes the load model's files; the extraction needs the workflow's environment
precompiled and `mkdir -p logs` first, as its header says):
```
julia +1.12 --project=workflow workflow/load/build_load.jl --data-root <root> --temperature-dir <dir> \
    --baseline-model <file> --resstock-model <file> --comstock-model <file> \
    --region-model-dir <dir> --region-temperature-dir <dir>
julia +1.12 --project=workflow workflow/runs/build_runs.jl --data-root <root> --acorn <ACORN>
julia +1.12 --project=workflow workflow/weather/sites.jl --data-root <root> --acorn <ACORN> --out <sites.csv>
JULIA="julia +1.12" sbatch workflow/weather/extract_tgw_sites.sbatch <TGW> <extraction> <sites.csv>
julia +1.12 --project=workflow workflow/hydro/hydro.jl --data-root <root> --liu-dir <dir> \
    --godeeep-weekly <hist weekly file> --godeeep-plants <file>
julia +1.12 --project=workflow workflow/hydro/hydro.jl --data-root <root> --climate rcp45cooler_2020_2059 \
    --liu-dir <dir> --godeeep-weekly <rcp45cooler weekly file> --godeeep-hist <hist weekly file> \
    --godeeep-plants <file>
JULIA="julia +1.12" sbatch workflow/weather/cf.sbatch <root> <extraction> <sites.csv>
julia +1.12 --project=workflow workflow/load/load_scaling.jl --data-root <root> --efs-dir <dir>
julia +1.12 --project=workflow workflow/ties/build_ties.jl --data-root <root>
```
