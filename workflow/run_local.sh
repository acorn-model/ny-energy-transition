#!/usr/bin/env bash
# Run ACORN on one of this repository's runs for one weather year, on this machine.
#
# Usage: workflow/run_local.sh <run> <year>
#   workflow/run_local.sh genx_lc 1983
#
# Reads runs/<run>/simulation.json and runs/<run>/config/, and the series in TIMESERIES_DIR (default
# runs/<run>/time_series); writes to OUTPUT_DIR (default runs/<run>/output). The model is the ACORN.jl submodule, or
# the checkout in ACORN. fuel_price_file in simulation.json is read relative to this repository's root.
# The model requires CLIMATE_SCENARIO but does not use it; the weather year's series come from TIMESERIES_DIR.
# Needs Julia 1.12 (the model's Manifest was resolved with 1.12.6) with the model's environment instantiated:
#   julia +1.12 --project=ACORN.jl -e 'using Pkg; Pkg.instantiate()'
# JULIA_CMD selects the Julia command (default "julia"), e.g. JULIA_CMD="julia +1.12" with juliaup.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN="${1:?usage: workflow/run_local.sh <run> <year>}"
YEAR="${2:?usage: workflow/run_local.sh <run> <year>}"
ACORN="${ACORN:-$ROOT/ACORN.jl}"

export PROJECT_DIR="$ROOT"
export JULIA_PROJECT="$ACORN"
export RUN_NAME="$RUN"
export CLIMATE_SCENARIO="${CLIMATE_SCENARIO:-historical}"
export RUN_DIR="$ROOT/runs/$RUN"
export TIMESERIES_DIR="${TIMESERIES_DIR:-$RUN_DIR/time_series}"
export OUTPUT_DIR="${OUTPUT_DIR:-$RUN_DIR/output}"

${JULIA_CMD:-julia} "$ACORN/src/FULL_SIMULATION.jl" "$RUN_DIR/simulation.json" "$YEAR"
