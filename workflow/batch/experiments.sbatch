#!/bin/bash
# Set up and submit the timing and memory experiments (experiments.toml) as one SLURM task, to run after the tie limits
# (ties.sbatch), whose files the jobs read with the rest of the production series. The task:
# 1. loads Gurobi's module (GUROBI_MODULE, default gurobi/13.0.0) for the jobs, which inherit this task's environment;
# 2. checks out ACORN's experiment-trace branch (ACORN_REF) in <ACORN checkout>, cloning ACORN_URL there first if it
#    is not a git checkout, and stops if the checkout has uncommitted changes to tracked files. The jobs run this
#    checkout without the batch image (CONTAINER_RUNTIME=none), since the image lacks the branch's overlap option and
#    step trace;
# 3. installs and precompiles ACORN's Julia environment, so that the jobs don't all precompile it at once;
# 4. puts uv's folder on PATH (UV, default uv on PATH or else ~/.local/bin/uv), since each job runs ACORN's
#    batch/job.py with `uv run --script`, and installs job.py's Python and packages once with `job.py --help`;
# 5. writes workflow/batch/experiments.csv with ACORN's batch/manifest.py, under uv's Python 3.12 (manifest.py needs
#    Python 3.11 or later);
# 6. submits the manifest with ACORN's batch/slurm/submit.sh and prints the array's job id.
# Submit from the repository root, after the production series of the experiments' years are built:
#   mkdir -p logs
#   SITE=<site> sbatch --dependency=afterok:<ties.sbatch job id> workflow/batch/experiments.sbatch <data root> \
#       <ACORN checkout>
#   SITE=<site> ARRAY=0 sbatch workflow/batch/experiments.sbatch <data root> <ACORN checkout>   a test job: row 0
#   SITE=<site> DRY_RUN=1 bash workflow/batch/experiments.sbatch <data root> <ACORN checkout>   steps 1-5, prints step 6
# SITE (required) names ACORN's site file, batch/sites/<site>.env.
# ARRAY gives submit.sh's --array (manifest rows; default all 72 jobs). MEM (default 16G), TIME (default 12:00:00) and
# THROTTLE (default 40) go to submit.sh with SITE. At 16 GB a 192 GB Xeon node
# holds 11 jobs, so THROTTLE=40 uses about four nodes. JULIA gives the Julia command (default julia, e.g. "julia +1.12"
# with juliaup), which the jobs also use unless JULIA_CMD is set.
#
# Writes workflow/batch/experiments.csv; the jobs write their results under the site's RESULTS_ROOT.
#SBATCH --job-name=experiments-setup
#SBATCH --partition=normal
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=16G
#SBATCH --time=02:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail

USAGE="usage: sbatch workflow/batch/experiments.sbatch <data root> <ACORN checkout>"
ROOT="${1:?$USAGE}"
ACORN="${2:?$USAGE}"
SITE="${SITE:?set SITE to the name of an ACORN site file, batch/sites/<site>.env}"
ACORN_URL="${ACORN_URL:-https://github.com/NY-Energy-Transition/ACORN.jl.git}"
ACORN_REF="${ACORN_REF:-experiment-trace}"
JULIA="${JULIA:-julia}"
export JULIA_CMD="${JULIA_CMD:-$JULIA}"      # job.py's Julia command
if [[ ! -f workflow/batch/experiments.toml ]]; then
    echo "run from the repository root" >&2
    exit 1
fi
ROOT="$(cd "$ROOT" && pwd)"

# 1. Gurobi. The module prepends its library folder to LD_LIBRARY_PATH, which Gurobi needs and the jobs inherit. The
# site's default modules also put gcc 9.3's libraries there, whose old libgfortran Julia's HDF5 library (under
# NCDatasets) cannot use ("GFORTRAN_10 not found"); Julia brings its own compiler libraries, so only the entries under
# /compiler/gcc/ are removed, and the rest are kept.
module load "${GUROBI_MODULE:-gurobi/13.0.0}"
kept=()
IFS=: read -r -a entries <<< "${LD_LIBRARY_PATH:-}"
for e in ${entries[@]+"${entries[@]}"}; do
    case "$e" in
        */compiler/gcc/*|"") ;;
        *) kept+=("$e") ;;
    esac
done
LD_LIBRARY_PATH="$(IFS=:; echo "${kept[*]:-}")"
export LD_LIBRARY_PATH
echo "LD_LIBRARY_PATH=$LD_LIBRARY_PATH"

# 2. ACORN's checkout, at origin/$ACORN_REF.
if [[ ! -e "$ACORN/.git" ]]; then
    git clone "$ACORN_URL" "$ACORN"
fi
ACORN="$(cd "$ACORN" && pwd)"
if ! git -C "$ACORN" diff --quiet HEAD --; then
    echo "$ACORN has uncommitted changes to tracked files; commit, stash or discard them first:" >&2
    git -C "$ACORN" status --short --untracked-files=no >&2
    exit 1
fi
git -C "$ACORN" fetch origin
git -C "$ACORN" checkout --quiet --detach "origin/$ACORN_REF"
echo "ACORN: $(git -C "$ACORN" log -1 --format='%h %ad %s' --date=short) (origin/$ACORN_REF)"

# 3. ACORN's Julia environment, installed and precompiled once.
$JULIA --project="$ACORN" -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'

# 4. uv on PATH for the jobs, and job.py's Python and packages (--help only parses the arguments).
UV="${UV:-uv}"
command -v "$UV" >/dev/null 2>&1 || UV="$HOME/.local/bin/uv"
if ! command -v "$UV" >/dev/null 2>&1; then
    echo "no uv: install it (curl -LsSf https://astral.sh/uv/install.sh | sh) or set UV" >&2
    exit 1
fi
UV="$(command -v "$UV")"
PATH="$(dirname "$UV"):$PATH"
export PATH
"$UV" run --script "$ACORN/batch/job.py" --help > /dev/null
echo "uv: $UV ($("$UV" --version))"

# 5. The manifest. --no-project keeps uv from building this repository's own Python environment.
"$UV" run --no-project --python 3.12 "$ACORN/batch/manifest.py" workflow/batch/experiments.toml --data-root "$ROOT"

# 6. Submit.
SUBMIT=(env DATA_ROOT="$ROOT" CODE_ROOT="$ACORN" CONTAINER_RUNTIME=none MEM="${MEM:-16G}" TIME="${TIME:-12:00:00}"
        THROTTLE="${THROTTLE:-40}" "$ACORN/batch/slurm/submit.sh" "$SITE" workflow/batch/experiments.csv
        ${ARRAY:+"--array=$ARRAY"})
if [[ "${DRY_RUN:-0}" == 1 ]]; then
    echo "DRY_RUN: would run"
    printf ' %q' "${SUBMIT[@]}"
    echo
    exit 0
fi
out="$("${SUBMIT[@]}")"
echo "$out"
echo "array job id: $(echo "$out" | sed -n 's/^job \([0-9]*\).*/\1/p' | head -n 1)"
