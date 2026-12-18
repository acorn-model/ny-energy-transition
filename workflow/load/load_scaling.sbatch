#!/bin/bash
# ACORN's load_scaling (load_scaling.jl) as one SLURM task, to run after the wind and solar series: load_scaling.jl
# reports the distributed PV output of cp_rng/lc (the least-cost run of study.toml's [runs] reference_policy) in
# [load.levels]' weather year, so it reads that run's solar_<year>.csv, which cf.sbatch writes.
# Submit from the repository root, after build_load.jl and build_runs.jl, with the workflow's environment
# instantiated and the cf.sbatch job submitted:
#   mkdir -p logs
#   sbatch --dependency=afterok:<cf.sbatch job id> workflow/load/load_scaling.sbatch <data root> <EFS directory>
# afterok on an array's job id waits for every task of the array to end successfully, and the task never starts if one
# of them fails. <EFS directory> is load_scaling.jl's --efs-dir: the EFS profiles are downloaded there from NLR's data
# site (data.nlr.gov) when it lacks them, or copied there from another machine when the site is down. FORCE=1 sets the
# levels again (--force), and JULIA gives the Julia command (default julia, e.g. "julia +1.12" with juliaup).
#
# Writes the files that load_scaling.jl describes: load_scaling.json and load_scaling.csv in the data root, and
# load_scaling and the monthly load factors in every run.
#SBATCH --job-name=load-scaling
#SBATCH --partition=normal
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=16G
#SBATCH --time=02:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail
# The cluster's gcc 9.3 module puts an old libgfortran on LD_LIBRARY_PATH, which Julia's HDF5 library (under NCDatasets)
# cannot use ("GFORTRAN_10 not found"). Julia brings its own compiler libraries and needs nothing from it.
unset LD_LIBRARY_PATH

USAGE="usage: sbatch workflow/load/load_scaling.sbatch <data root> <EFS directory>"
ROOT="${1:?$USAGE}"
EFS="${2:?$USAGE}"
FORCE_ARG=()
if [[ "${FORCE:-0}" == 1 ]]; then
    FORCE_ARG=(--force)
fi

${JULIA:-julia} --project=workflow workflow/load/load_scaling.jl --data-root "$ROOT" --efs-dir "$EFS" \
    ${FORCE_ARG[@]+"${FORCE_ARG[@]}"}
