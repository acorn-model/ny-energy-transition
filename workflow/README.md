# workflow

Scripts that fetch the GenX files, build ACORN runs from them and run them. Run each from the repository root; the
order and arguments are in the top-level `README.md` ("How to reproduce the experiment").

- `get_genx.sh` copies the Current Policy case, and each policy's MGA tables and least-cost results, from shared
  Google Drive folders into `data/genx/`.
- `load/get_load_inputs.sh` downloads the inputs of `load/build_load.jl` (ny-load-model's networks, PJM_East's share
  of PJM's load, and the zone temperatures of New York and its neighbors) into `data/load/`, from the release of
  ny-load-model that `study.toml`'s `[load] inputs_release` names.
- `build_run.sh` builds a run under `runs/<run>/` from a GenX solution with genx-downscale and from one TGW
  experiment's load series, which ny-load-model writes.
- `run_local.sh` runs one weather year of a run on this machine.
- `batch/` holds batch specifications for `sienna_ny/batch/manifest.py`, and `chain.sh`, which submits the series of
  one or more climates as SLURM jobs ("On a cluster" below).
- `weather/extract_tgw_sites.jl` (with `extract_tgw_sites.sbatch` for Hopper) extracts TGW's hourly weather at the
  grid cells nearest the wind and solar units of one or more site tables, such as a run's `config/gen/` files.
- `calibration/` holds the Julia scripts that write the EIA-860 site table, download the observed generation and fit
  the calibration of the wind and solar capacity factors (each header gives its arguments; `common.jl` holds the
  downloaders' shared helpers):
  - `eia860_sites.jl` writes the EIA-860 wind and solar generators of NYISO, ISO-NE and PJM as a site table.
  - `nyiso_fuel_mix.jl` downloads NYISO's real-time fuel mix and writes hourly statewide generation by fuel.
  - `eia930.jl` downloads EIA-930's six-month files and writes hourly wind and solar generation by balancing
    authority, marking the hours EIA imputed.
  - `eia923.jl` downloads EIA-923's annual archives and writes the monthly generation of the wind and PV plants in a
    site table, and whether each plant reports to EIA monthly or annually.
  - `uscrn.jl` downloads the hourly files of the USCRN ground stations in `data/calibration/uscrn_stations.csv`.
  - `calibrate.jl` fits the clear-sky index mapping of TGW's GHI to the USCRN stations' measurements, then the
    calibration terms of TGW's wind and solar capacity factors to the EIA-860 plants' EIA-923 generation. It writes the
    terms to `data/calibration/terms_tgw.csv`, the mapping to `data/calibration/kc_mapping_tgw.csv`, and the tables of
    its checks. `data/calibration/README.md` describes the method and the results, and
    `figures/calibration/plot_checks.jl` draws the checks.
    - `checks/` holds checks of the PV calibration that the workflow does not run (`data/calibration/README.md`'s
    sections on PV). `eia930_demand.jl` writes EIA-930's hourly demand, `pv_methods.jl` compares the hourly shape of
    three PV calibrations with EIA-930's solar, `ground_ghi.jl` compares TGW's GHI with USCRN and SURFRAD ground
    stations, and `kc_loso.jl` fits the clear-sky index mapping without one station site at a time and compares it
    with the left-out stations;
    `figures/calibration/plot_pv_methods.jl` draws `pv_methods.jl`'s figure.

## Building the study's runs and series in Julia

The Julia scripts build every run of the study and its series in a data root, a folder outside the repository.
`study.toml` describes the study: the GenX solutions that become runs, the climates and their weather years, how the
load is built and scaled, and the options of every run. The runs come from four policy cases (`[policies]`), each with
its own MGA table: Current Policy with RNG (`cp_rng`); Current Policy with a high hydrogen price (`cp_hh`); and two
cases at that hydrogen price, one with no new nuclear in zones J and K (`hh_nonuc_jk`) and one with capped nuclear and
no new hydrogen in zone J (`capnuc_noh2_j`). Each policy has 61 runs: its least-cost solution, `lc`, and MGA iterations
1-30 of the Min and Max searches, `min<i>` and `max<i>`. A run is named `<policy>/<run>`, such as `cp_hh/min7`, in the
data root and in the scripts' `--runs` option, which also takes a policy's name to mean all its runs. `study.jl`, which
every script includes, gives the data root's folders:

```
<data root>/runs/<run>/                          config/, simulation.json
<data root>/fuel/, load_config/, load_scaling.json
<data root>/time_series/<climate>/shared/        load_{baseline,resstock,comstock,ev}_<year>.csv, hydro_<year>.csv,
                                                 hydro_periods_<year>.csv and, for a future climate, hydro_delta.csv
<data root>/time_series/<climate>/runs/<run>/    wind_<year>.csv, solar_<year>.csv
<data root>/time_series/<climate>/ties/          tie_limits_<year>.csv, tie_schedule_<year>.csv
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
move to the first tag of ny-load-model that has it, and until then `load/build_load.jl` stops with an error. The
split of PJM into PJM_East and PJM_Rest likewise needs a NYLoadModel with `load_share` (`load/build_load.jl
--pjm-share`) and a GenXTools with `with_bus_shares` and `hydrogen_costs` (`runs/build_runs.jl`); with older versions
those scripts stop with an error, and `weather/cf_neighbors.jl` stops on runs whose `config/neighbors/` has units of
the region PJM (runs built with an older GenXTools). Install the environment with Julia 1.12:
```
julia +1.12 --project=workflow -e 'using Pkg; Pkg.instantiate()'
```

Each script's header gives its inputs, outputs and options. Paths that depend on the machine are arguments. The Julia
scripts other than `sites.jl` and `hydro/ieso.jl` skip outputs that exist, and `--force` writes them again; each header
says what is skipped. Before step 1, `get_genx.sh` fills `data/genx/` and `load/get_load_inputs.sh` fills
`data/load/`. Run the scripts in this order:

| Step | Script | Writes |
| --- | --- | --- |
| 1 | `load/build_load.jl` | New York's load series (ny-load-model: baseline, residential, commercial and EV), the bus participation factors and the neighbors' load (ISONE, PJM_East, PJM_Rest and IESO), from the networks and zone temperatures in `data/load/`; steps 2 and 7 need New York's historical load for every year of `study.toml`'s `[neighbors] factor_years` (1982-2019); `load/build_load.sbatch` runs it on a SLURM cluster |
| 2 | `runs/build_runs.jl` | `runs/<run>/`: `config/gen/` (GenXTools), `config/load/`, `config/neighbors/` and `simulation.json` with `study.toml`'s options, without `load_scaling` until step 7 (the monthly load factors use the reference run's levels until then), with PJM_East's and PJM_Rest's buses given the shares of `data/neighbors/pjm_bus_shares.csv` (written by `runs/pjm_bus_shares.jl`); runs whose `config/grid/bus_config.csv` has the zone PJM need `--force` |
| 3 | `weather/sites.jl` | one site table for TGW's extraction |
| 4 | `weather/extract_tgw_sites.sbatch` | TGW's hourly weather at the sites, for every experiment (on Hopper; a task per experiment and decade) |
| 5 | `hydro/hydro.jl`, then `hydro/ieso.jl` | the hydro series, for the historical climate and TGW's future experiments (`data/hydro/README.md` gives the sources and the method), and `hydro/hydro.sbatch` runs `hydro.jl` on a SLURM cluster; then the IESO hydro terms in `ieso/`, from IESO's reports, which `ieso.jl` downloads, and from `hydro.jl`'s historical Niagara and St. Lawrence series; run `ieso.jl` again whenever those series change |
| 6 | `weather/cf_runs.jl`, `weather/cf_neighbors.jl` | the runs' wind and solar series, and the neighbors' wind, solar and hydro series; `weather/cf.sbatch` runs both on a SLURM cluster |
| 7 | `load/load_scaling.jl` | `load_scaling.json` (levels at which New York's annual load in 2012 weather equals the GenX case's New York demand, both gross of distributed PV), `load_scaling` in every run's `simulation.json`, and the monthly load factors (`config/neighbors/monthly_factors.csv`): with `"genx"`, those at which each neighbor region's load in 2012 weather equals the GenX case's demand in each month, and with `"ny"` or `"efs"`, factors that depend on the levels; `load/load_scaling.sbatch` runs it on a SLURM cluster |
| 8 | `ties/build_ties.jl` | the tie limits, and those of the HTP/VFT sensitivity; `ties/ties.sbatch` runs it on a SLURM cluster |
| 9 | `ties/hq_schedule.jl` | the hourly schedules of Hydro-Québec's ties into zone D and through CHPE, at the levels of `study.toml`'s `[hq]`, from the fitted model in `data/ties/hq_schedule.toml` and TGW's temperature at Montréal-Trudeau airport (`data/ties/README.md` gives the data and the method); it needs only the extraction of step 4 |

Steps 2 and 7 need New York's load of `factor_years`, for the monthly load factors, only with `[neighbors]
growth = "ny"` or `"efs"`. With `"genx"` (the study's setting), the factors need the neighbors' load of 2012 instead,
and step 8 still needs New York's historical load for every year of `[ties] peak_years` (1982-2019).

Step 2 adjusts Ontario (IESO) in three ways, set in `study.toml`'s `[neighbors]` (decisions of 2026-12-17). First,
its growth to GenX's demand is added to its load as a constant MW in each month rather than scaling it
(`additive_growth`): scaling gave Ontario peaks of 38.5-41.2 GW, against IESO's forecast of 30.8 GW for 2040, and
adding gives 34.7-36.1 GW. Step 7, which rewrites `monthly_factors.csv`, keeps the added growth. Second, Ontario keeps
the gas GenX retired (`restore_retired`). Third, combustion turbines are added until its capacity credit, counted as
IESO counts it, meets IESO's requirement for 2040 (`[neighbors.firm.IESO]`): 2,380 MW in every run, burning gas, or
hydrogen or renewable natural gas as a sensitivity. ACORN reads the added load from v0.6.0 on, and step 2 stops if
`--acorn` holds an older version.

The policies share the Current Policy case's inputs (`[genx] case`): its demand, network, resources and fuel prices.
Every policy's nuclear units, in New York and in the neighbors, take their costs from these resources and fuel prices.
Step 2 sets each policy's hydrogen price (29.26 $/MMBtu for `cp_rng` and 80.00 for the others) as the fuel price of the
hydrogen units of New York and of the neighbors. ACORN counts the hydrogen as green, with no CO2. A policy with
`hydrogen_fuel = "rng"` in `study.toml` (none has it; it is a sensitivity) gets the key in each run's `simulation.json`,
and ACORN (v0.5.0 or later) then counts New York's hydrogen units as burning RNG and reports their stack CO2 as
biogenic, in `co2_biogenic_t` rather than `co2_t`. An older ACORN ignores the key. Step 2 places new wind and solar
without the CPA table: GenXTools spreads each GenX zone's new wind and solar over the zone's buses in proportion to the
wind or solar capacity at each bus in ACORN's reference run. A data root whose runs were built with the CPA table needs
steps 3, 4 and 6 again after step 2, because `cp_rng`'s wind and solar sit at other buses. With a `cpa_table` in
`study.toml`, step 2 places a policy's new wind and solar at their candidate project areas instead. Step 8 writes each
policy's tie limits, from its own least-cost flows, to `ties/<policy>/` and `ties_htp975/<policy>/`. `hydro.jl` (step
5), `cf_neighbors.jl` (step 6), `load_scaling.jl` (step 7) and the calibration need one run's units and read
`cp_rng/lc`, the least-cost run of `[runs] reference_policy`.

`batch/production.jl` writes a production batch specification: every run of every policy, each with its policy's tie
limits, with the neighbors as load and generators, in the climates given by `--climates`. A specification has one list
of weather years, so the historical climate needs one specification and the four future climates, which share their
years (2022-2059), another; the header gives the commands. The battery and experiment specifications below run
`cp_rng`'s runs.

The batch specifications `batch/battery_{0,a,b,nodes}.toml` run the study's runs from the data root with ACORN's
`batch/manifest.py`, and `batch/experiments.toml` runs the timing and memory experiments that come before the
production batch; each file's header gives the commands.

`weather/ieso_hydro.jl` holds `cf_neighbors.jl`'s IESO hydro series, from the IESO terms in the data root's `ieso/`.

`weather/tgw.jl` holds the helpers that `cf_runs.jl`, `cf_neighbors.jl` and `calibration/calibrate.jl` share: TGW's
weather tables, hub-height wind from the exponents in `data/weather/alpha_2007_2013.csv` (`data/weather/README.md`
gives their source), the hour means of TGW's weather for PV, and the calibration terms. Every PV series is computed
from hour means of TGW's instantaneous weather, with the sun's position taken at the middle of the hour. Without
calibration terms (`--terms`), the wind and PV series are RenewableCF's uncalibrated series. With
`data/calibration/terms_tgw.csv` (`TERMS` in `cf.sbatch`), each wind series takes its region's speed scale (0.6
epsilon + 0.2) and its own offset, found once over the 2012-2019 historical weather at its cell and held fixed for
every climate and weather year. The terms' PV losses were fitted with the clear-sky index mapping, so the terms need
it (`--kc-mapping data/calibration/kc_mapping_tgw.csv`, `KC_MAPPING` in `cf.sbatch`): each PV series takes GHI
corrected by the mapping, a year at a time, and its region's fitted DC losses. For the wind offsets, the extraction must hold the historical
experiment's 2012-2019 weather, whatever the climate. Series written with other terms, such as the earlier PV terms
(an irradiance scale, then epsilon), need `--force`: both scripts skip a year whose files exist.

From the repository root, these commands run steps 1 to 9, with `<...>` standing for paths on the machine
(`build_load.jl`'s header describes the load model's files; the extraction needs the workflow's environment
precompiled and `mkdir -p logs` first, as its header says):
```
workflow/load/get_load_inputs.sh
julia +1.12 --project=workflow workflow/load/build_load.jl --data-root <root>
julia +1.12 --project=workflow workflow/runs/build_runs.jl --data-root <root> --acorn <ACORN>
julia +1.12 --project=workflow workflow/weather/sites.jl --data-root <root> --acorn <ACORN> --out <sites.csv>
JULIA="julia +1.12" sbatch workflow/weather/extract_tgw_sites.sbatch <TGW> <extraction> <sites.csv>
julia +1.12 --project=workflow workflow/hydro/hydro.jl --data-root <root> --liu-dir <dir> \
    --godeeep-weekly <hist weekly file> --godeeep-plants <file>
julia +1.12 --project=workflow workflow/hydro/hydro.jl --data-root <root> --climate rcp45cooler_2020_2059 \
    --liu-dir <dir> --godeeep-weekly <rcp45cooler weekly file> --godeeep-hist <hist weekly file> \
    --godeeep-plants <file>
julia +1.12 --project=workflow workflow/hydro/ieso.jl --data-root <root> --downloads <IESO reports folder>
JULIA="julia +1.12" TERMS=data/calibration/terms_tgw.csv KC_MAPPING=data/calibration/kc_mapping_tgw.csv \
    sbatch workflow/weather/cf.sbatch <root> <extraction> <sites.csv>
julia +1.12 --project=workflow workflow/load/load_scaling.jl --data-root <root> --efs-dir <dir>
julia +1.12 --project=workflow workflow/ties/build_ties.jl --data-root <root>
julia +1.12 --project=workflow workflow/ties/hq_schedule.jl --data-root <root> --extraction <extraction>
```

## On a cluster

A new checkout on a cluster such as Hopper lacks four inputs of these steps, which it gets in this order:

1. The GenX files in `data/genx/`. `get_genx.sh` needs rclone with read access to the GenX team's Google Drive
   folders, which Hopper does not have, so copy the folder from a machine that has run `get_genx.sh`:
   ```
   rsync -a data/genx/ <cluster>:<repository>/data/genx/
   ```
   `data/genx/` holds the Current Policy case (`Current_Policy_p3/`) and a folder per policy (`<policy>/`) with its
   MGA tables and, for the HighHydrogen cases, its least-cost `results/`.
   `runs/build_runs.jl`, `weather/sites.jl`, `load/load_scaling.jl` and `ties/build_ties.jl` stop before any work
   when a GenX file they read is missing.
2. The load model's inputs in `data/load/`. `workflow/load/get_load_inputs.sh` downloads them from ny-load-model's
   release (about 435 MiB for the five experiments of `study.toml`'s climates) with curl, or with `gh` while the
   release is a draft, and checks each tarball's SHA-256 sum against `load/<release>.sha256`. It takes other
   experiments as arguments, or `all` for TGW's nine. `build_load.jl` reads `data/load/` by default and stops before
   building anything if an input of the years it builds is missing.
3. New York's historical load for every year of `[ties] peak_years` and `[neighbors] factor_years` (both
   1982-2019). `build_ties.jl` needs them in step 8. With `[neighbors] growth = "ny"` or `"efs"`, `build_runs.jl` and
   `load_scaling.jl` also average the monthly load factors over `factor_years`, so `build_load.jl` has to build these
   years before step 2 even when the runs use only a few weather years:
   ```
   julia +1.12 --project=workflow workflow/load/build_load.jl --data-root <root> --years 1982-2019
   ```
   `build_ties.jl`, and with `"ny"` or `"efs"` `build_runs.jl` and `load_scaling.jl`, stop at the start if a year's
   series are missing, and name the years to build.
4. EFS's New York profiles for `load_scaling.jl` (`--efs-dir`). `NYLoadModel.download_efs` downloads them from the
   data site of NLR (formerly NREL), data.nlr.gov, which returned HTTP status 503 on 15 December 2026. If the
   download fails, copy `efs_high_moderate_ny.csv` (the scenario of `[load.levels]`) into `--efs-dir` from a machine
   that has it.

Steps 6 to 8 and a batch can be submitted together as SLURM jobs that each wait for the one before it to end
successfully (`--dependency=afterok:<job id>`; for an array, such as `cf.sbatch`'s, it waits for every task).
`load/load_scaling.sbatch` runs `load_scaling.jl`, which reads `cp_rng/lc`'s solar series, and
`ties/ties.sbatch` runs `build_ties.jl`, which reads the levels. For the timing and memory experiments,
`batch/experiments.sbatch` then loads Gurobi's module, checks out ACORN's experiment-trace branch, precompiles its
environment, writes the manifest and submits the 72 jobs with ACORN's `batch/slurm/submit.sh`. Each header gives its
options. Overnight, after steps 1 to 5:
```
CF=$(JULIA="julia +1.12" TERMS=data/calibration/terms_tgw.csv KC_MAPPING=data/calibration/kc_mapping_tgw.csv \
    sbatch --parsable workflow/weather/cf.sbatch <root> <extraction> <sites.csv>)
LV=$(JULIA="julia +1.12" sbatch --parsable --dependency=afterok:$CF workflow/load/load_scaling.sbatch <root> <EFS dir>)
TIES=$(JULIA="julia +1.12" sbatch --parsable --dependency=afterok:$LV workflow/ties/ties.sbatch <root>)
JULIA="julia +1.12" sbatch --dependency=afterok:$TIES workflow/batch/experiments.sbatch <root> <ACORN checkout>
```
`FORCE=1` makes `cf.sbatch`, `load_scaling.sbatch` and `ties.sbatch` write their files again, which series written
with other calibration terms need. With `experiments.sbatch`, `ARRAY=0` submits only the first job, as a test, and
`DRY_RUN=1 bash workflow/batch/experiments.sbatch ...` stops before submitting and prints the command. Another batch
can wait for the ties in the same way: ACORN's `submit.sh` takes `--dependency=afterok:<job id>`, with the environment
variables that the batch specification's header gives.

`batch/chain.sh` submits the series of one or more climates in this way, from the extraction to the tie limits. For
each climate it submits the extraction of the weather years missing from the extraction directory (none if it has
them all), the hydro series (`hydro/hydro.sbatch`), the load series (`load/build_load.sbatch`), the wind and solar
series and the tie limits. With `EFS_DIR` it also submits `load/load_scaling.sbatch`, which sets the levels after the
historical climate's series. Its header gives the options. For example, for the five climates of `study.toml`, with
the historical climate's wind and solar series and tie limits written again after a change in the calibration:
```
DRY_RUN=1 JULIA="julia +1.12" FORCE_CLIMATES=historical GODEEEP=<GODEEEP-hydro v1.2.0 directory> \
    LIU=<Liu et al. directory> EFS_DIR=<EFS dir> \
    workflow/batch/chain.sh <root> <extraction> <site table> [<site table> ...]
```
`DRY_RUN=1` checks the inputs and prints the `sbatch` commands. Without it, the script submits them and prints the
ids of the tie limit jobs, which a batch can wait for. `chain.sh` does not run `hydro/ieso.jl`, which downloads
IESO's reports: run it first, once the historical climate's hydro series exist, because every climate's
`cf_neighbors.jl` reads its tables.

## Calibrating the wind and solar capacity factors

`data/calibration/terms_tgw.csv` and `data/calibration/kc_mapping_tgw.csv` hold the calibration terms and the
clear-sky index mapping that `calibration/calibrate.jl` fitted; refitting them is needed only if the method or the
data change. The calibration needs TGW's 2012-2019 historical weather at the EIA-860 sites, which an extraction of
`sites.jl`'s table includes, and `cp_rng/lc`'s `config/gen/` from step 2 (for the NYISO zones of the wind-shear
exponents). From the repository root, with `<...>` standing for paths on the machine and
each download in a folder of its own:
```
julia +1.12 --project=workflow workflow/calibration/eia860_sites.jl <EIA-860 2019 release, unzipped> \
    data/calibration/eia860_sites_2019.csv
julia +1.12 --project=workflow workflow/calibration/eia923.jl <EIA-923 folder> \
    data/calibration/eia860_sites_2019.csv <eia923.csv>
julia +1.12 --project=workflow workflow/calibration/eia930.jl <EIA-930 folder> <eia930.csv>
julia +1.12 --project=workflow workflow/calibration/nyiso_fuel_mix.jl <NYISO folder> <fuel_mix.csv>
julia +1.12 --project=workflow workflow/calibration/uscrn.jl <USCRN folder>
julia +1.12 --project=workflow workflow/calibration/calibrate.jl --data-root <root> --extraction <extraction> \
    --eia923 <eia923.csv> --nyiso <fuel_mix.csv> --eia930 <eia930.csv> --uscrn <USCRN folder>
julia +1.12 --project=figures/calibration -e 'using Pkg; Pkg.instantiate()'
julia +1.12 --project=figures/calibration figures/calibration/plot_checks.jl data/calibration/checks \
    data/calibration/terms_tgw.csv figures/calibration
```
