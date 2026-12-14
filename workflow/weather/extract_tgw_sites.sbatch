#!/bin/bash
# Hourly TGW weather at the grid cells nearest the wind and solar sites of one or more site tables
# (extract_tgw_sites.py), one array task per TGW experiment and decade: task i reads experiment EXPERIMENTS[i / 4]
# and the decade i % 4 of its 40 years. With FIRST_YEAR set, task i reads one year instead, FIRST_YEAR + i, of the
# experiment EXPERIMENT (default historical_1980_2019); YEARS is then ignored.
# After `uv sync --extra tgw` in a clone with its submodules, submit from the repository root on Hopper:
#   mkdir -p logs
#   sbatch workflow/weather/extract_tgw_sites.sbatch <TGW directory> <out directory> <site table> [<site table> ...]
#   YEARS=1983,2016-2019 sbatch --array=0 workflow/weather/extract_tgw_sites.sbatch ...   historical, those years only
#   FIRST_YEAR=1982 sbatch --array=0-37%20 workflow/weather/extract_tgw_sites.sbatch ...  1982-2019, a year per task
# The site table is, for example, the one workflow/weather/sites.jl writes.
# YEARS replaces the task's decade (sbatch passes the submitting shell's environment to the job; --export would split
# YEARS at its commas). PYTHON selects another interpreter with numpy, pandas, pyarrow and netCDF4 (default
# .venv/bin/python), such as that of a ny-load-model clone set up by its prepare.sh.
#
# Writes <out directory>/<experiment>/cells.csv, variables.csv and tgw_<year>.arrow (see extract_tgw_sites.py).
# Each task runs on one core (two SLURM CPUs on Hopper); at most four decade tasks run at once (%4), to limit
# simultaneous reads of the shared TGW files. The FIRST_YEAR example above runs at most 20 one-year tasks at once.
#SBATCH --job-name=tgw-sites
#SBATCH --partition=normal
#SBATCH --array=0-35%4
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=8G
#SBATCH --time=08:00:00
#SBATCH --output=logs/%x_%A_%a.out
set -euo pipefail

USAGE="usage: sbatch workflow/weather/extract_tgw_sites.sbatch <TGW directory> <out directory> <site table>..."
TGW="${1:?$USAGE}"
OUT="${2:?$USAGE}"
shift 2
[[ $# -gt 0 ]] || { echo "$USAGE" >&2; exit 1; }

EXPERIMENTS=(
    historical_1980_2019
    rcp45cooler_2020_2059 rcp45cooler_2060_2099 rcp45hotter_2020_2059 rcp45hotter_2060_2099
    rcp85cooler_2020_2059 rcp85cooler_2060_2099 rcp85hotter_2020_2059 rcp85hotter_2060_2099
)
TASK="${SLURM_ARRAY_TASK_ID:-0}"
if [[ -n "${FIRST_YEAR:-}" ]]; then
    EXPERIMENT="${EXPERIMENT:-historical_1980_2019}"
    YEARS=$((FIRST_YEAR + TASK))
else
    EXPERIMENT="${EXPERIMENTS[TASK / 4]}"
    FIRST="${EXPERIMENT: -9:4}"                      # e.g. 1980 in historical_1980_2019
    START=$((FIRST + 10 * (TASK % 4)))
    YEARS="${YEARS:-$START-$((START + 9))}"
fi

echo "task $TASK: $EXPERIMENT, years $YEARS"
# Unbuffered, as in ACORN's batch/slurm/job.sbatch (extract_tgw_sites.py flushes its progress lines, one per 50 files)
export PYTHONUNBUFFERED=1
"${PYTHON:-.venv/bin/python}" workflow/weather/extract_tgw_sites.py "$TGW" "$EXPERIMENT" "$OUT" "$@" --years "$YEARS"
