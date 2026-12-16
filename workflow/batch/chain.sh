#!/bin/bash
# Submit the series of one or more climates of study.toml as SLURM jobs, each of which starts only after the jobs
# whose files it reads have ended successfully (--dependency=afterok). For each climate:
# 1. extract_tgw_sites.sbatch, one task per weather year whose tgw_<year>.arrow is missing from the extraction
#    directory, and none if every year is there. The climates' extractions run one after another, with at most
#    EXTRACT_THROTTLE tasks at once (default 8), to limit simultaneous reads of TGW's files.
# 2. hydro.sbatch, the hydro series.
# 3. build_load.sbatch, New York's and the neighbors' load series. The climates' tasks run one after another, since
#    each rewrites the data root's load_config/.
# 4. cf.sbatch, the wind and solar series, after 1 and 2 (cf_neighbors.jl reads the hydro series), calibrated with
#    data/calibration/terms_tgw.csv and kc_mapping_tgw.csv (TERMS and KC_MAPPING give other files). The weather years
#    are split into groups, one task per group, with at most CF_TASKS tasks running at once over all the climates
#    (default 40) and a time limit that grows with the years in a group. Each task asks for CF_CPUS CPUs (default 4),
#    although it uses one: a scheduler that places jobs by CPUs alone, without counting their memory, would otherwise
#    put up to one task per core on a node. A node of 80 CPUs then holds 20 tasks.
# 5. ties.sbatch, the tie limits, after 2, 3 and 4 and the historical climate's load series, whose peak normalizes
#    every climate's limits.
# With EFS_DIR (load_scaling.jl's --efs-dir), the script also submits load_scaling.sbatch, which sets the load levels,
# and every climate's tie limits wait for that job. If the historical climate is among the climates,
# load_scaling.sbatch waits for its load series and its wind and solar series. The levels are set in the historical
# climate's 2012 weather, so the other climates only read them: without EFS_DIR, load_scaling.json must already be in
# the data root. When study.toml sets [load] neighbor_ev_efs, build_load.sbatch reads EFS's profiles as well, and
# EFS_DIR is then required. EFS_DIR goes only to the jobs that read it.
#
# Usage, from the repository root on the cluster, after build_runs.jl, with data/load/ filled by
# workflow/load/get_load_inputs.sh and the workflow's environment instantiated and precompiled once:
#   julia +1.12 --project=workflow -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'
#   GODEEEP=<GODEEEP directory> LIU=<Liu et al. directory> [TGW=<TGW directory>] [EFS_DIR=<EFS directory>] \
#       workflow/batch/chain.sh <data root> <extraction directory> <site table> [<site table> ...]
#   DRY_RUN=1 GODEEEP=... workflow/batch/chain.sh ...      check the inputs and print the sbatch commands only
# The site tables go to both the extraction and cf.sbatch. GODEEEP and LIU are hydro.sbatch's <GODEEEP folder> and
# <Liu et al. folder>, and LIU_SCENARIOS is the directory of Liu et al.'s scenario runs, which future climates need when
# study.toml sets [hydro] future_large = "liu". TGW is the TGW directory, needed only when the extraction lacks a year.
# CLIMATES lists the climates, separated by spaces or commas (default every climate of study.toml). FORCE_CLIMATES
# lists those whose wind and solar series and tie limits are written again (cf.sbatch's and ties.sbatch's FORCE=1),
# such as historical after a change in the calibration. With EFS_DIR and historical among them, the levels are set
# again as well, which updates the distributed PV output that load_scaling.csv reports. RUNS limits the wind and solar
# series to some runs (cf.sbatch's RUNS: runs named <policy>/<run> and policies, such as cp_rng/lc,cp_hh), and JULIA
# gives the Julia command (default julia, e.g. "julia +1.12" with juliaup).
#
# Each job's log is in logs/. The script prints each job's id and, at the end, the tie limit jobs' ids joined by
# colons, for a batch that waits for them (--dependency=afterok:<ids>).
set -euo pipefail

die() {
    echo "$*" >&2
    exit 1
}

(( BASH_VERSINFO[0] >= 4 )) || die "chain.sh needs bash 4 or later"
USAGE="usage: workflow/batch/chain.sh <data root> <extraction directory> <site table> [<site table> ...]"
ROOT="${1:?$USAGE}"
EXT="${2:?$USAGE}"
shift 2
[[ $# -gt 0 ]] || die "$USAGE"
SITES=("$@")
STUDY=workflow/study.toml
[[ -f "$STUDY" ]] || die "run from the repository root"
DRY="${DRY_RUN:-0}"
TERMS="${TERMS:-data/calibration/terms_tgw.csv}"
KC_MAPPING="${KC_MAPPING:-data/calibration/kc_mapping_tgw.csv}"
EXTRACT_THROTTLE="${EXTRACT_THROTTLE:-8}"
CF_TASKS="${CF_TASKS:-40}"
CF_CPUS="${CF_CPUS:-4}"
[[ "$CF_TASKS" =~ ^[1-9][0-9]*$ && "$CF_CPUS" =~ ^[1-9][0-9]*$ ]] ||
    die "CF_TASKS and CF_CPUS must be positive integers"
# The jobs read these from the environment, which sbatch passes on; this script sets them for each job, and values
# left in the calling shell would reach every job.
unset CLIMATE YEARS FIRST_YEAR LAST_YEAR YEARS_PER_TASK EXPERIMENT FORCE NEIGHBOR_EXTRACTION

# The line of `key` in the table [name] of study.toml, and its first quoted value, as in `years = "2022-2059"`.
study_line() {
    awk -v t="[$1]" -v k="$2" '/^\[/ { inside = ($0 == t) } inside && $1 == k { print; exit }' "$STUDY"
}
study_value() {
    study_line "$1" "$2" | cut -d'"' -f2
}

# The years of "1982-2019" or "1983,2015-2019", one per line, sorted.
expand_years() {
    local parts part
    IFS=, read -r -a parts <<< "${1// /}"
    for part in "${parts[@]}"; do
        seq "${part%-*}" "${part#*-}"
    done | sort -n -u
}

# Sorted integers on standard input as SLURM's --array list: 0-3,7,9-10.
ranges() {
    awk 'NR == 1 { a = b = $1; next }
         $1 == b + 1 { b = $1; next }
         { printf "%s%s,", a, (a == b ? "" : "-" b); a = b = $1 }
         END { if (NR) printf "%s%s\n", a, (a == b ? "" : "-" b) }'
}

# --dependency=<kind>:<ids> for the ids that are not empty, each once, or nothing; kind is afterok unless KIND is set.
after() {
    local ids=() i
    for i in "$@"; do
        if [[ -n "$i" ]] && ! contains "$i" ${ids[@]+"${ids[@]}"}; then
            ids+=("$i")
        fi
    done
    if [[ ${#ids[@]} -gt 0 ]]; then
        (IFS=:; echo "--dependency=${KIND:-afterok}:${ids[*]}")
    fi
}

# submit <name> <command...>: print the command, run it (sbatch --parsable) and set JOB to the job id; with DRY_RUN=1,
# set JOB to <name> instead of running it.
submit() {
    local name="$1"
    shift
    local a line="$name:"
    for a in "$@"; do
        if [[ "$a" =~ ^[A-Za-z0-9_./:=%,+@-]+$ || "$a" =~ ^--dependency=after[a-z]*:[^\ ]+$ ]]; then
            line+=" $a"
        else
            line+=" $(printf '%q' "$a")"
        fi
    done
    echo "$line"
    if [[ "$DRY" == 1 ]]; then
        JOB="<$name>"
    else
        JOB="$("$@")"
        JOB="${JOB%%;*}"
        echo "  job $JOB"
    fi
}

contains() {
    local x="$1" y
    shift
    for y in "$@"; do
        [[ "$x" == "$y" ]] && return 0
    done
    return 1
}

# The climates, historical first: its load is the other climates' reference (the levels and the ties' peak).
read -r -a ALL <<< "$(grep -o '^\[climates\.[^]]*\]' "$STUDY" | sed 's/^\[climates\.//; s/\]$//' | tr '\n' ' ')"
asked="${CLIMATES:-${ALL[*]}}"
read -r -a ASKED <<< "${asked//,/ }"
forced="${FORCE_CLIMATES:-}"
read -r -a FORCED <<< "${forced//,/ }"
LIST=()
for c in historical ${ASKED[@]+"${ASKED[@]}"}; do
    if contains "$c" ${ASKED[@]+"${ASKED[@]}"} && ! contains "$c" ${LIST[@]+"${LIST[@]}"}; then
        LIST+=("$c")
    fi
done
[[ ${#LIST[@]} -gt 0 ]] || die "no climates"
for c in "${LIST[@]}" ${FORCED[@]+"${FORCED[@]}"}; do
    contains "$c" "${ALL[@]}" || die "no climate $c in $STUDY; it has ${ALL[*]}"
done

# Check the inputs before submitting anything. The tie limits read each policy's least-cost run.
LC="$(study_value runs least_cost)"
mapfile -t POLICIES < <(sed -n 's/^\[policies\.\([^]]*\)\]$/\1/p' "$STUDY")
[[ ${#POLICIES[@]} -gt 0 ]] || die "no [policies.<name>] in $STUDY"
for p in "${POLICIES[@]}"; do
    [[ -f "$ROOT/runs/$p/$LC/simulation.json" ]] ||
        die "no $ROOT/runs/$p/$LC: run workflow/runs/build_runs.jl first"
done
for s in "${SITES[@]}"; do
    [[ -f "$s" ]] || die "no site table $s"
done
for f in "$TERMS" "$KC_MAPPING"; do
    [[ -f "$f" ]] || die "no $f"
done
[[ -n "${GODEEEP:-}" && -n "${LIU:-}" ]] || die "GODEEEP and LIU must give hydro.sbatch's directories"
[[ -f "$GODEEEP/godeeep_hydro_plants.csv" && -f "$GODEEEP/hist_weekly.parquet" ]] ||
    die "$GODEEEP lacks GODEEEP-hydro v1.2.0's godeeep_hydro_plants.csv or hist_weekly.parquet"
[[ -d "$LIU" ]] || die "no directory $LIU"
if [[ -n "${EFS_DIR:-}" ]]; then
    [[ -d "$EFS_DIR" ]] || die "no directory $EFS_DIR"
elif [[ ! -f "$ROOT/load_scaling.json" ]]; then
    die "no $ROOT/load_scaling.json: give EFS_DIR, so that load_scaling.sbatch sets the levels"
fi
# With [load] neighbor_ev_efs, build_load.sbatch needs EFS_DIR too. sbatch passes this script's environment to every
# job, so EFS_DIR is not exported, and the load jobs get it explicitly.
LOAD_ENV=()
if [[ "$(study_line load neighbor_ev_efs | sed 's/^[^=]*=[[:space:]]*//; s/[[:space:]#].*//')" == true ]]; then
    [[ -n "${EFS_DIR:-}" ]] || die "study.toml's [load] neighbor_ev_efs needs EFS_DIR, the folder of EFS's profiles"
    LOAD_ENV=(EFS_DIR="$EFS_DIR")
fi
export -n EFS_DIR
HIST_EXP="$(study_value climates.historical experiments)"
CAL_MISSING=0          # whether the extraction lacks a year of the wind calibration (cf_runs.jl's 2012-2019)
for y in $(seq 2012 2019); do
    [[ -f "$EXT/$HIST_EXP/tgw_$y.arrow" ]] || CAL_MISSING=1
done
if [[ $CAL_MISSING == 1 ]] && ! contains historical "${LIST[@]}"; then
    die "$EXT/$HIST_EXP lacks a year of 2012-2019, which every climate's wind series need: add historical to CLIMATES"
fi

EXPS=() FIRSTS=() LASTS=() MISSING=()
for c in "${LIST[@]}"; do
    e="$(study_value "climates.$c" experiments)"
    [[ "$(study_line "climates.$c" experiments | tr -cd '"' | wc -c | tr -d ' ')" == 2 ]] ||
        die "climate $c must have one TGW experiment in $STUDY"
    mapfile -t ys < <(expand_years "$(study_value "climates.$c" years)")
    first="${ys[0]}"
    last="${ys[${#ys[@]} - 1]}"
    (( last - first + 1 == ${#ys[@]} )) || die "climate $c: cf.sbatch needs consecutive years"
    missing=""
    for y in "${ys[@]}"; do
        [[ -f "$EXT/$e/tgw_$y.arrow" ]] || missing+="$((y - first))"$'\n'
    done
    if [[ -n "$missing" ]]; then
        [[ -n "${TGW:-}" ]] || die "$EXT/$e lacks years of $c: give TGW, the TGW directory, to extract them"
        [[ -d "$TGW/$e/hourly" ]] || die "no directory $TGW/$e/hourly"
    fi
    if [[ $c != historical ]]; then
        [[ -f "$GODEEEP/${c%_*_*}_weekly.parquet" ]] || die "no $GODEEEP/${c%_*_*}_weekly.parquet for $c"
    fi
    for f in "data/load/temperatures/zonal_T2C_$e.csv" "data/load/neighbor_temperatures/T2_zones_$e.parquet"; do
        [[ -f "$f" ]] || die "no $f: run workflow/load/get_load_inputs.sh"
    done
    EXPS+=("$e") FIRSTS+=("$first") LASTS+=("$last") MISSING+=("$missing")
done
if [[ "$(study_value hydro future_large)" == liu && -z "${LIU_SCENARIOS:-}" ]]; then
    for c in "${LIST[@]}"; do
        [[ $c == historical ]] ||
            die "[hydro] future_large = \"liu\" needs LIU_SCENARIOS, the directory of Liu et al.'s scenario runs"
    done
fi

[[ "$DRY" == 1 ]] || mkdir -p logs
N=${#LIST[@]}
THROTTLE=$(( CF_TASKS / N > 0 ? CF_TASKS / N : 1 ))
EXTRACT=() HYDRO=() LOAD=() CF=() TIES=()
LAST_EXTRACT="" LAST_LOAD=""          # the climates' extractions and load builds run one after another
for i in "${!LIST[@]}"; do
    c="${LIST[i]}" e="${EXPS[i]}" first="${FIRSTS[i]}" last="${LASTS[i]}"
    force=0
    if contains "$c" ${FORCED[@]+"${FORCED[@]}"}; then
        force=1
    fi
    EXTRACT[i]=""
    if [[ -n "${MISSING[i]}" ]]; then
        array="$(printf '%s' "${MISSING[i]}" | ranges)%$EXTRACT_THROTTLE"
        # shellcheck disable=SC2046  # after prints one argument or none
        submit "extract.$c" env EXPERIMENT="$e" FIRST_YEAR="$first" sbatch --parsable \
            $(KIND=afterany after "$LAST_EXTRACT") --array="$array" workflow/weather/extract_tgw_sites.sbatch "$TGW" \
            "$EXT" "${SITES[@]}"
        EXTRACT[i]="$JOB"
        LAST_EXTRACT="$JOB"
    fi
    submit "hydro.$c" env CLIMATE="$c" sbatch --parsable workflow/hydro/hydro.sbatch "$ROOT" "$GODEEEP" "$LIU"
    HYDRO[i]="$JOB"
    # shellcheck disable=SC2046
    submit "load.$c" env CLIMATE="$c" ${LOAD_ENV[@]+"${LOAD_ENV[@]}"} sbatch --parsable \
        $(KIND=afterany after "$LAST_LOAD") workflow/load/build_load.sbatch "$ROOT"
    LOAD[i]="$JOB"
    LAST_LOAD="$JOB"
    # Each climate's year groups start together: as many as the climate's share of CF_TASKS, or fewer. A task's time
    # limit is 30 minutes plus 12 minutes a year, and at least cf.sbatch's 2 hours.
    per=$(( (last - first + THROTTLE) / THROTTLE ))
    tasks=$(( (last - first + per) / per ))
    minutes=$(( per * 12 + 30 > 120 ? per * 12 + 30 : 120 ))
    deps=("${EXTRACT[i]}" "${HYDRO[i]}")
    if [[ $CAL_MISSING == 1 ]]; then
        deps+=("${EXTRACT[0]}")             # historical's extraction, which holds the calibration years
    fi
    # shellcheck disable=SC2046  # after prints one argument or none
    submit "cf.$c" env CLIMATE="$c" FIRST_YEAR="$first" LAST_YEAR="$last" YEARS_PER_TASK="$per" TERMS="$TERMS" \
        KC_MAPPING="$KC_MAPPING" FORCE="$force" sbatch --parsable --array="0-$((tasks - 1))%$THROTTLE" \
        --cpus-per-task="$CF_CPUS" --time="$((minutes / 60)):$(printf '%02d' $((minutes % 60))):00" \
        $(after "${deps[@]}") workflow/weather/cf.sbatch "$ROOT" "$EXT" "${SITES[@]}"
    CF[i]="$JOB"
done

LEVELS=""
if [[ -n "${EFS_DIR:-}" ]]; then
    deps=()
    force=0
    if [[ ${LIST[0]} == historical ]]; then
        deps=("${LOAD[0]}" "${CF[0]}")
        if contains historical ${FORCED[@]+"${FORCED[@]}"}; then
            force=1
        fi
    fi
    # shellcheck disable=SC2046
    submit levels env FORCE="$force" sbatch --parsable $(after ${deps[@]+"${deps[@]}"}) \
        workflow/load/load_scaling.sbatch "$ROOT" "$EFS_DIR"
    LEVELS="$JOB"
fi

HIST_LOAD=""
if [[ ${LIST[0]} == historical ]]; then
    HIST_LOAD="${LOAD[0]}"              # the reference peak of every climate's tie limits
fi
for i in "${!LIST[@]}"; do
    c="${LIST[i]}"
    force=0
    if contains "$c" ${FORCED[@]+"${FORCED[@]}"}; then
        force=1
    fi
    # shellcheck disable=SC2046
    submit "ties.$c" env CLIMATE="$c" FORCE="$force" sbatch --parsable \
        $(after "${HYDRO[i]}" "${LOAD[i]}" "${CF[i]}" "$LEVELS" "$HIST_LOAD") workflow/ties/ties.sbatch "$ROOT"
    TIES[i]="$JOB"
done

echo "tie limit jobs: $(IFS=:; echo "${TIES[*]}")"
