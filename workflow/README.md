# workflow

Scripts that fetch the GenX files, build ACORN runs from them and run them. Run each from the repository root; the
order and arguments are in the top-level `README.md` ("How to reproduce the experiment").

- `get_genx.sh` copies the GenX case and MGA tables from shared Google Drive folders into `data/genx/`.
- `build_run.sh` builds a run under `runs/<run>/` from a GenX solution with genx-downscale and from one TGW
  experiment's load series, which ny-load-model writes.
- `run_local.sh` runs one weather year of a run on this machine.
- `batch/` holds batch specifications for `sienna_ny/batch/manifest.py`.
