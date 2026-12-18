#!/bin/bash
# New York's and the neighbors' load series of one climate (build_load.jl), and the temperatures of ACORN's thermal
# derating (temperature_series.jl), as one SLURM task.
# Submit from the repository root, with the workflow's environment instantiated and data/load/ filled by
# workflow/load/get_load_inputs.sh (on the login node, since compute nodes may not reach GitHub):
#   mkdir -p logs
#   sbatch workflow/load/build_load.sbatch <data root>
#   CLIMATE=rcp45cooler_2020_2059 sbatch --dependency=afterany:<job id> workflow/load/build_load.sbatch <data root>
# CLIMATE selects the climate of study.toml (default historical) and YEARS its weather years (build_load.jl's
# --years; default the climate's). FORCE=1 writes existing files again (--force), and JULIA gives the Julia command
# (default julia, e.g. "julia +1.12" with juliaup). EFS_DIR gives build_load.jl's --efs-dir, the folder of EFS's
# profiles, which study.toml's [load] neighbor_ev_efs needs. Each task also rewrites the data root's load_config/, so
# tasks of several climates should not run at once: --dependency=afterany:<job id>, as in the second example, starts
# a task only after the one before it has ended.
#
# Writes the files that build_load.jl and temperature_series.jl describe, in the data root.
#SBATCH --job-name=build-load
#SBATCH --partition=normal
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=8G
#SBATCH --time=01:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail
# The cluster's gcc 9.3 module puts an old libgfortran on LD_LIBRARY_PATH, which some of the workflow's Julia libraries
# cannot use (HDF5, under NCDatasets: "GFORTRAN_10 not found"). Julia brings its own compiler libraries and needs
# nothing from it.
unset LD_LIBRARY_PATH

USAGE="usage: sbatch workflow/load/build_load.sbatch <data root>"
ROOT="${1:?$USAGE}"
CLIMATE="${CLIMATE:-historical}"
ARGS=(--climate "$CLIMATE")
if [[ -n "${YEARS:-}" ]]; then
    ARGS+=(--years "$YEARS")
fi
if [[ "${FORCE:-0}" == 1 ]]; then
    ARGS+=(--force)
fi
if [[ -n "${EFS_DIR:-}" ]]; then
    ARGS+=(--efs-dir "$EFS_DIR")
fi

echo "$CLIMATE, years ${YEARS:-of the climate}"
${JULIA:-julia} --project=workflow workflow/load/build_load.jl --data-root "$ROOT" "${ARGS[@]}"
# The temperatures of ACORN's thermal derating, from the same zone temperatures (temperature_series.jl)
TARGS=(--climate "$CLIMATE")
if [[ -n "${YEARS:-}" ]]; then
    TARGS+=(--years "$YEARS")
fi
if [[ "${FORCE:-0}" == 1 ]]; then
    TARGS+=(--force)
fi
${JULIA:-julia} --project=workflow workflow/load/temperature_series.jl --data-root "$ROOT" "${TARGS[@]}"
