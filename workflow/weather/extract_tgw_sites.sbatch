#!/bin/bash
# Hourly TGW weather at the grid cells nearest the wind and solar sites of one or more site tables
# (extract_tgw_sites.jl), one array task per TGW experiment and decade: task i reads experiment EXPERIMENTS[i / 4]
# and the decade i % 4 of its 40 years, so tasks 0-3 are historical_1980_2019 and tasks 4-35 the eight future
# experiments in the order below. With FIRST_YEAR set, task i instead reads the year FIRST_YEAR + i of the experiment
# EXPERIMENT (default historical_1980_2019); YEARS is then ignored.
# Submit from the repository root, with the workflow's environment instantiated and precompiled once, so
# that the tasks do not compile it at the same time:
#   julia +1.12 --project=workflow -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'
#   mkdir -p logs
#   export JULIA="julia +1.12"
#   sbatch workflow/weather/extract_tgw_sites.sbatch <TGW directory> <out directory> <site table> [<site table> ...]
#   sbatch --array=4-35%4 workflow/weather/extract_tgw_sites.sbatch ...                   the future experiments only
#   YEARS=1983,2016-2019 sbatch --array=0 workflow/weather/extract_tgw_sites.sbatch ...   historical, those years only
#   FIRST_YEAR=1982 sbatch --array=0-37%20 workflow/weather/extract_tgw_sites.sbatch ...  1982-2019, a year per task
# The site table is, for example, the one workflow/weather/sites.jl writes, which holds the sites of New York, of the
# neighbors and of the calibration, so that each TGW file is read once for all of them.
# YEARS replaces the decade, and only the first task of each experiment (i % 4 = 0) extracts it; the others exit
# (sbatch passes the submitting shell's environment to the job; --export would split YEARS at its commas). JULIA is
# the Julia command (default julia, e.g. "julia +1.12" with juliaup).
#
# Writes <out directory>/<experiment>/cells.csv, variables.csv, attributes.csv and tgw_<year>.arrow (see
# extract_tgw_sites.jl). A task that stops (a time limit, a failed node) can be submitted again with the same array
# index: years already written are skipped, and the year it was reading resumes from the first file it had not
# finished.
# Each task runs on one core (two SLURM CPUs where each core counts as two); at most four decade tasks run at once
# (%4), to limit simultaneous reads of the shared TGW files. The FIRST_YEAR example above runs at most 20 one-year tasks
# at once.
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
# The cluster's gcc 9.3 module puts an old libgfortran on LD_LIBRARY_PATH, which Julia's HDF5 library (under NCDatasets)
# cannot use ("GFORTRAN_10 not found"). Julia brings its own compiler libraries and needs nothing from it.
unset LD_LIBRARY_PATH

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
    if [[ -n "${YEARS:-}" && $((TASK % 4)) -ne 0 ]]; then
        echo "task $TASK: YEARS=$YEARS is extracted by task $((TASK - TASK % 4)) of $EXPERIMENT"
        exit 0
    fi
    FIRST="${EXPERIMENT: -9:4}"                      # e.g. 1980 in historical_1980_2019
    START=$((FIRST + 10 * (TASK % 4)))
    YEARS="${YEARS:-$START-$((START + 9))}"
fi

echo "task $TASK: $EXPERIMENT, years $YEARS"
${JULIA:-julia} --project=workflow workflow/weather/extract_tgw_sites.jl "$TGW" "$EXPERIMENT" "$OUT" "$@" \
    --years "$YEARS"
