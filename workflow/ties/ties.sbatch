#!/bin/bash
# The tie limits of every policy (build_ties.jl) as one SLURM task, to run after load_scaling.sbatch: build_ties.jl
# normalizes New York's load by its peak at the levels that load_scaling.jl sets in the runs' simulation.json, and it
# reads each policy's least-cost run's solar series (cf.sbatch) and the hydro series (hydro.jl).
# Submit from the repository root, with the workflow's environment instantiated and load_scaling.sbatch submitted:
#   mkdir -p logs
#   sbatch --dependency=afterok:<load_scaling.sbatch job id> workflow/ties/ties.sbatch <data root>
#   CLIMATE=rcp45cooler_2020_2059 YEARS=2022-2059 sbatch ... workflow/ties/ties.sbatch <data root>
# CLIMATE selects the climate of study.toml (default historical) and YEARS its weather years (build_ties.jl's --years;
# default the climate's). FORCE=1 writes existing tie limit files again (--force), and JULIA gives the Julia command
# (default julia, e.g. "julia +1.12" with juliaup).
#
# Writes the files that build_ties.jl describes, in the data root's time_series/<climate>/ties/<policy>/ and
# ties_<name>/<policy>/.
#SBATCH --job-name=ties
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

USAGE="usage: sbatch workflow/ties/ties.sbatch <data root>"
ROOT="${1:?$USAGE}"
CLIMATE="${CLIMATE:-historical}"
YEARS_ARG=()
if [[ -n "${YEARS:-}" ]]; then
    YEARS_ARG=(--years "$YEARS")
fi
FORCE_ARG=()
if [[ "${FORCE:-0}" == 1 ]]; then
    FORCE_ARG=(--force)
fi

echo "$CLIMATE, years ${YEARS:-of the climate}"
${JULIA:-julia} --project=workflow workflow/ties/build_ties.jl --data-root "$ROOT" --climate "$CLIMATE" \
    ${YEARS_ARG[@]+"${YEARS_ARG[@]}"} ${FORCE_ARG[@]+"${FORCE_ARG[@]}"}
