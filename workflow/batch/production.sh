#!/bin/bash
# Writes the production batch as one specification and manifest for each policy and climate of study.toml, and a
# script that submits them. For each policy and climate, production.jl writes production_<policy>_<climate>.toml in
# <out dir>, and ACORN's batch/manifest.py checks every job's options and inputs under the data root and expands the
# specification into production_<policy>_<climate>.csv beside it. The script, <out dir>/submit_production.sh, gives
# each manifest to ACORN's batch/slurm/submit.sh: a policy's climates run one after another, each starting when the one
# before it has ended (--dependency=afterany), so that at most THROTTLE jobs of each policy run at once, and the
# policies run side by side. Nothing is submitted until that script is run. The script finds the data root, the ACORN
# checkout, the results root and the manifests relative to its own folder, so it stores no absolute path.
#
# Usage, from the repository root, once every climate's series are built (workflow/batch/chain.sh):
#   DATA_ROOT=<data root> CODE_ROOT=<ACORN checkout> workflow/batch/production.sh <out dir> <site> [sbatch options]
#   bash <out dir>/submit_production.sh
# <site> names one of ACORN's batch/sites/<site>.env. The sbatch options, such as --exclude to choose the node type,
# go to every array. THROTTLE (default 70) caps each policy's running jobs. POLICIES and CLIMATES, separated by spaces
# or commas, choose some of study.toml's policies and climates (default all, in study.toml's order), and the climates
# run in the order given. RESULTS_ROOT, if set, goes to the jobs as well. JULIA (default julia, e.g. "julia +1.12" with
# juliaup) and PYTHON (default python3, 3.11 or later) give the commands; manifest.py runs JULIA too, with the ACORN
# checkout as its project, for its check. PARALLEL (default 1) sets how many policy and climate pairs are written at
# once. Each pair runs two Julia processes in turn, and the check, which loads ACORN, takes about 1 GB of memory, so
# give a job that writes many pairs at once a CPU and 2 GB of memory for each pair.
set -euo pipefail

die() {
    echo "$*" >&2
    exit 1
}

USAGE="usage: DATA_ROOT=<data root> CODE_ROOT=<ACORN checkout> workflow/batch/production.sh <out dir> <site>"
USAGE+=" [sbatch options]"
OUT="${1:?$USAGE}"
SITE="${2:?$USAGE}"
shift 2
EXTRA=("$@")
STUDY=workflow/study.toml
[[ -f "$STUDY" ]] || die "run from the repository root"
[[ -n "${DATA_ROOT:-}" && -n "${CODE_ROOT:-}" ]] || die "$USAGE"
[[ -f "$CODE_ROOT/batch/manifest.py" ]] || die "$CODE_ROOT is not an ACORN checkout: it has no batch/manifest.py"
[[ -f "$CODE_ROOT/batch/sites/$SITE.env" ]] || die "$CODE_ROOT/batch/sites/ has no $SITE.env"
JULIA="${JULIA:-julia}"
PYTHON="${PYTHON:-python3}"
THROTTLE="${THROTTLE:-70}"
PARALLEL="${PARALLEL:-1}"
[[ "$PARALLEL" =~ ^[1-9][0-9]*$ ]] || die "PARALLEL must be a positive whole number, not $PARALLEL"

# The names of study.toml's [<table>.<name>] tables, in the file's order
names() {
    sed -n -E "s/^\[$1\.([A-Za-z0-9_]+)\][[:space:]]*(#.*)?$/\1/p" "$STUDY"
}
# The names chosen by $2 (separated by spaces or commas), each checked against study.toml, or all of them
choose() {
    local all chosen n
    all=" $(names "$1" | tr '\n' ' ') "
    chosen="${2//,/ }"
    [[ -n "${chosen// /}" ]] || chosen="$all"
    for n in $chosen; do
        [[ "$all" == *" $n "* ]] || die "study.toml has no $1.$n; it has" $all
        echo "$n"
    done
}
POLICY_LIST=($(choose policies "${POLICIES:-}"))
CLIMATE_LIST=($(choose climates "${CLIMATES:-}"))

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
SCRIPT="$OUT/submit_production.sh"
# The script below cds into the results root, so it must exist
[[ -z "${RESULTS_ROOT:-}" || "$RESULTS_ROOT" == *://* ]] || mkdir -p "$RESULTS_ROOT"

# The line of the script below that sets root $1 to $2: a folder relative to the script's folder, or a URL unchanged
root() {
    if [[ "$2" == *://* ]]; then
        printf '%s=%q\n' "$1" "$2"
    else
        local rel
        rel=$($PYTHON -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$2" "$OUT")
        printf '%s=$(cd "$HERE"/%q && pwd)\n' "$1" "$rel"
    fi
}
# Writes the specification and manifest of policy $1 in climate $2. Its output is printed once it has ended, so that
# pairs written at once don't mix their lines.
write_pair() {
    local spec="$OUT/production_$1_$2.toml" log status=0
    log="$(mktemp)"
    { $JULIA --project=workflow workflow/batch/production.jl --runs "$1" --climates "$2" "$spec" &&
        JULIA_CMD="$JULIA" $PYTHON "$CODE_ROOT/batch/manifest.py" "$spec" --data-root "$DATA_ROOT"; } > "$log" 2>&1 ||
        status=$?
    cat "$log"
    rm -f "$log"
    (( status == 0 )) || echo "production.sh: $1 in $2 failed (above)" >&2
    return "$status"
}
export -f write_pair
export JULIA PYTHON CODE_ROOT DATA_ROOT OUT
for p in "${POLICY_LIST[@]}"; do
    for c in "${CLIMATE_LIST[@]}"; do
        echo "$p" "$c"
    done
done | xargs -n 2 -P "$PARALLEL" bash -c 'write_pair "$@"' _ || die "not every manifest was written (above)"
jobs=0
for p in "${POLICY_LIST[@]}"; do
    for c in "${CLIMATE_LIST[@]}"; do
        jobs=$(( jobs + $(wc -l < "$OUT/production_${p}_${c}.csv") - 1 ))
    done
done

{
    echo "#!/bin/bash"
    echo "# Written by workflow/batch/production.sh on $(date '+%Y-%m-%d %H:%M'): submits the production manifests"
    echo "# beside this script, $jobs jobs. Each policy's climates run in the order below, each after the one before it"
    echo "# has ended; the policies run side by side, at most $THROTTLE jobs of each at once."
    echo "set -euo pipefail"
    echo 'HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"'
    root DATA_ROOT "$DATA_ROOT"
    root CODE_ROOT "$CODE_ROOT"
    printf 'export DATA_ROOT CODE_ROOT THROTTLE=%q\n' "$THROTTLE"
    [[ -z "${RESULTS_ROOT:-}" ]] || { root RESULTS_ROOT "$RESULTS_ROOT"; echo "export RESULTS_ROOT"; }
    printf 'SITE=%q\n' "$SITE"
    printf 'EXTRA=('
    printf ' %q' ${EXTRA[@]+"${EXTRA[@]}"}
    printf ' )\n'
    cat <<'EOF'
# Submits manifest $1, after job $2 if given, prints what submit.sh prints, and sets last to its last array's job id
submit() {
    local out
    out=$("$CODE_ROOT/batch/slurm/submit.sh" "$SITE" "$1" ${2:+--dependency=afterany:$2} ${EXTRA[@]+"${EXTRA[@]}"})
    echo "$out"
    last=$(awk '/^job /{id = $2} END {sub(":", "", id); print id}' <<< "$out")
    [[ -n "$last" ]] || { echo "submit.sh gave no job id for $1" >&2; exit 1; }
}
EOF
    for p in "${POLICY_LIST[@]}"; do
        printf '\n# %s\nlast=""\n' "$p"
        for c in "${CLIMATE_LIST[@]}"; do
            printf 'submit "$HERE"/%q "$last"\n' "production_${p}_${c}.csv"
        done
    done
} > "$SCRIPT"
chmod +x "$SCRIPT"
echo "wrote ${#POLICY_LIST[@]} x ${#CLIMATE_LIST[@]} manifests, $jobs jobs, in $OUT; read, then run: bash $SCRIPT"
