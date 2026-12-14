# workflow

Scripts that fetch the GenX files, build ACORN runs from them and run them. Run each from the repository root; the
order and arguments are in the top-level `README.md` ("How to reproduce the experiment").

- `get_genx.sh` copies the GenX case and MGA tables from shared Google Drive folders into `data/genx/`.
- `build_run.sh` builds a run under `runs/<run>/` from a GenX solution with genx-downscale and from one TGW
  experiment's load series, which ny-load-model writes.
- `run_local.sh` runs one weather year of a run on this machine.
- `batch/` holds batch specifications for `sienna_ny/batch/manifest.py`.
- `weather/extract_tgw_sites.py` (with `extract_tgw_sites.sbatch` for Hopper) extracts TGW's hourly weather at the
  grid cells nearest the wind and solar units of one or more site tables, such as a run's `config/gen/` files.
- `calibration/` holds the scripts that write the site table and the observed generation for calibrating the wind and
  solar capacity factors:
  - `eia860_sites.py` writes the EIA-860 wind and solar generators of NYISO, ISO-NE and PJM as a site table.
  - `nyiso_fuel_mix.py` downloads NYISO's real-time fuel mix and writes hourly statewide generation by fuel.
  - `eia930.py` downloads EIA-930's six-month files and writes hourly wind and solar generation by balancing
    authority, marking the hours EIA imputed.
  - `eia923.py` downloads EIA-923's annual archives and writes the monthly generation of the wind and PV plants in a
    site table, and whether each plant reports to EIA monthly or annually.
