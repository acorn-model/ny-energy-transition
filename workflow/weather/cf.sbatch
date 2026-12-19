#!/bin/bash
# Wind and solar capacity factors from TGW weather on the SLURM cluster that holds the extraction's output, one array
# task per group of years: each task runs cf_runs.jl for every run of the study and then, if site tables are given,
# cf_neighbors.jl for the neighboring regions.
# Submit from the repository root, after build_runs.jl, hydro.jl (cf_neighbors.jl reads its files) and the extraction
# (extract_tgw_sites.sbatch), with the workflow's environment instantiated:
#   julia +1.12 --project=workflow -e 'using Pkg; Pkg.instantiate()'
#   mkdir -p logs
#   sbatch workflow/weather/cf.sbatch <data root> <extraction out directory> [<site table> ...]
#   YEARS=2012-2019 sbatch --array=0 workflow/weather/cf.sbatch ...                those years in one task
#   CLIMATE=rcp45cooler_2020_2059 FIRST_YEAR=2022 LAST_YEAR=2059 sbatch workflow/weather/cf.sbatch ...
# The site tables are those given to the extraction, such as the one workflow/weather/sites.jl writes.
# Task i computes YEARS_PER_TASK years (default 4) from FIRST_YEAR + YEARS_PER_TASK * i (FIRST_YEAR defaults to 1982),
# up to LAST_YEAR (default 2019), so a future climate's years, 2022-2059, need FIRST_YEAR and LAST_YEAR as in the
# third example; YEARS replaces them. CLIMATE selects the climate of study.toml (default historical),
# RUNS some of its runs (cf_runs.jl's --runs; default all), NEIGHBOR_EXTRACTION another extraction for the neighbor
# sites, TERMS a table of calibration terms (--terms; default the study's, data/calibration/terms_tgw.csv, and TERMS=
# with nothing after it for uncalibrated series), KC_MAPPING the clear-sky index mapping of TGW's GHI (--kc-mapping,
# which TERMS needs; default data/calibration/kc_mapping_tgw.csv), and JULIA the Julia command (default julia, e.g.
# "julia +1.12" with juliaup).
# FORCE=1 writes existing series again (both scripts' --force), which series written with other calibration terms
# need. With TERMS that give a wind bias, such as data/calibration/terms_tgw.csv, each extraction must also hold the
# historical experiment's 2012-2019 weather, whatever the climate: each task finds the wind series' offsets over those
# years (cf_runs.jl's --calibration-years).
#
# Writes the files that cf_runs.jl and cf_neighbors.jl describe, in the data root.
#SBATCH --job-name=tgw-cf
#SBATCH --partition=normal
#SBATCH --array=0-9
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=16G
#SBATCH --time=02:00:00
#SBATCH --output=logs/%x_%A_%a.out
set -euo pipefail
# The cluster's gcc 9.3 module puts an old libgfortran on LD_LIBRARY_PATH, which Julia's HDF5 library (under NCDatasets)
# cannot use ("GFORTRAN_10 not found"). Julia brings its own compiler libraries and needs nothing from it.
unset LD_LIBRARY_PATH

USAGE="usage: sbatch workflow/weather/cf.sbatch <data root> <extraction out directory> [<site table>...]"
ROOT="${1:?$USAGE}"
EXT="${2:?$USAGE}"
shift 2

TASK="${SLURM_ARRAY_TASK_ID:-0}"
if [[ -z "${YEARS:-}" ]]; then
    N="${YEARS_PER_TASK:-4}"
    START=$(( ${FIRST_YEAR:-1982} + N * TASK ))
    END=$(( START + N - 1 ))
    LAST="${LAST_YEAR:-2019}"
    if (( START > LAST )); then
        echo "task $TASK: no years left"
        exit 0
    fi
    if (( END > LAST )); then
        END=$LAST
    fi
    YEARS="$START-$END"
fi
CLIMATE="${CLIMATE:-historical}"
# The study's calibration by default; TERMS set to nothing gives uncalibrated series, without the GHI mapping either
TERMS="${TERMS-data/calibration/terms_tgw.csv}"
if [[ -n "$TERMS" ]]; then
    KC_MAPPING="${KC_MAPPING-data/calibration/kc_mapping_tgw.csv}"
    for f in "$TERMS" "$KC_MAPPING"; do
        [[ -f "$f" ]] || { echo "cf.sbatch: no $f (submit from the repository root)" >&2; exit 1; }
    done
fi
TERMS_ARG=()
if [[ -n "${TERMS:-}" ]]; then
    TERMS_ARG=(--terms "$TERMS")
fi
if [[ -n "${KC_MAPPING:-}" ]]; then
    TERMS_ARG+=(--kc-mapping "$KC_MAPPING")
fi
FORCE_ARG=()
if [[ "${FORCE:-0}" == 1 ]]; then
    FORCE_ARG=(--force)
fi
RUNS_ARG=()
if [[ -n "${RUNS:-}" ]]; then
    RUNS_ARG=(--runs "$RUNS")
fi

echo "task $TASK: $CLIMATE, years $YEARS${FORCE:+, FORCE=$FORCE}"
${JULIA:-julia} --project=workflow workflow/weather/cf_runs.jl --data-root "$ROOT" --extraction "$EXT" \
    --climate "$CLIMATE" --years "$YEARS" ${RUNS_ARG[@]+"${RUNS_ARG[@]}"} ${TERMS_ARG[@]+"${TERMS_ARG[@]}"} \
    ${FORCE_ARG[@]+"${FORCE_ARG[@]}"}
if [[ $# -gt 0 ]]; then
    SITES=()
    for s in "$@"; do
        SITES+=(--sites "$s")
    done
    ${JULIA:-julia} --project=workflow workflow/weather/cf_neighbors.jl --data-root "$ROOT" \
        --extraction "${NEIGHBOR_EXTRACTION:-$EXT}" "${SITES[@]}" --climate "$CLIMATE" --years "$YEARS" \
        ${TERMS_ARG[@]+"${TERMS_ARG[@]}"} ${FORCE_ARG[@]+"${FORCE_ARG[@]}"}
fi
