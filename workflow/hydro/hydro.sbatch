#!/bin/bash
# The hydro series of one climate (hydro.jl) as one SLURM task. cf.sbatch (cf_neighbors.jl) and ties.sbatch read them.
# Submit from the repository root, after build_runs.jl, with the workflow's environment instantiated:
#   mkdir -p logs
#   sbatch workflow/hydro/hydro.sbatch <data root> <GODEEEP folder> <Liu et al. folder>
#   CLIMATE=rcp45cooler_2020_2059 sbatch workflow/hydro/hydro.sbatch <data root> <GODEEEP folder> <Liu et al. folder>
# <GODEEEP folder> holds GODEEEP-hydro v1.2.0's godeeep_hydro_plants.csv, hist_weekly.parquet and, for a future
# climate, the weekly file of its TGW scenario, named after the climate without its years (rcp45cooler_weekly.parquet
# for rcp45cooler_2020_2059). <Liu et al. folder> holds RMN_<year>.csv and STL_<year>.csv (hydro.jl's --liu-dir).
# CLIMATE selects the climate of study.toml (default historical) and YEARS its weather years (hydro.jl's --years;
# default the climate's). With study.toml's [hydro] future_large = "liu", a future climate needs LIU_SCENARIOS, the
# folder of Liu et al.'s scenario runs (--liu-scenarios). FORCE=1 writes existing files again (--force), and JULIA
# gives the Julia command (default julia, e.g. "julia +1.12" with juliaup).
#
# Writes the files that hydro.jl describes, in the data root's time_series/<climate>/.
#SBATCH --job-name=hydro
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

USAGE="usage: sbatch workflow/hydro/hydro.sbatch <data root> <GODEEEP folder> <Liu et al. folder>"
ROOT="${1:?$USAGE}"
GODEEEP="${2:?$USAGE}"
LIU="${3:?$USAGE}"
CLIMATE="${CLIMATE:-historical}"
ARGS=(--climate "$CLIMATE" --liu-dir "$LIU" --godeeep-plants "$GODEEEP/godeeep_hydro_plants.csv")
if [[ "$CLIMATE" == historical ]]; then
    ARGS+=(--godeeep-weekly "$GODEEEP/hist_weekly.parquet")
else
    ARGS+=(--godeeep-weekly "$GODEEEP/${CLIMATE%_*_*}_weekly.parquet" --godeeep-hist "$GODEEEP/hist_weekly.parquet")
fi
if [[ -n "${LIU_SCENARIOS:-}" ]]; then
    ARGS+=(--liu-scenarios "$LIU_SCENARIOS")
fi
if [[ -n "${YEARS:-}" ]]; then
    ARGS+=(--years "$YEARS")
fi
if [[ "${FORCE:-0}" == 1 ]]; then
    ARGS+=(--force)
fi

echo "$CLIMATE, years ${YEARS:-of the climate}"
${JULIA:-julia} --project=workflow workflow/hydro/hydro.jl --data-root "$ROOT" "${ARGS[@]}"
