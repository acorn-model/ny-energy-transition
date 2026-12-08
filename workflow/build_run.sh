#!/usr/bin/env bash
# Build an ACORN run from a GenX solution with genx-downscale, starting from sienna_ny's test_run.
#
# Usage: workflow/build_run.sh <GenX case dir> <CPA table> <run> [year]
#   workflow/build_run.sh data/genx/Current_Policy_p3 data/genx/MGA_p3/CPA_downscaled_capacity_p3.csv genx_lc 1983
#
# Writes, for weather year <year> (default 1983):
#   runs/<run>/config/, simulation.json   generators, storage and settings (genx_downscale.build)
#   runs/<run>/time_series/               test_run's load and hydro series (links), and for each wind and solar
#                                         unit the series of the nearest test_run unit (genx_downscale.series);
#                                         tie_limits_<year>.csv, hourly import and export caps per Source from
#                                         GenX's flows (genx_downscale.ties)
#   runs/<run>/time_series/htp975/        the same series with the HTP/VFT ties capped at 975 MW (below)
# then sets this study's options in simulation.json (below).
# The model is the sienna_ny submodule, or the checkout in SIENNA_NY.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GENX="${1:?usage: workflow/build_run.sh <GenX case dir> <CPA table> <run> [year]}"
CPA="${2:?usage: workflow/build_run.sh <GenX case dir> <CPA table> <run> [year]}"
RUN="${3:?usage: workflow/build_run.sh <GenX case dir> <CPA table> <run> [year]}"
YEAR="${4:-1983}"
SIENNA="${SIENNA_NY:-$ROOT/sienna_ny}"
OUT="$ROOT/runs/$RUN"

cd "$ROOT"
uv run python -m genx_downscale.build --genx "$GENX" --cpa "$CPA" --run "$SIENNA/runs/test_run" --out "$OUT" \
    --fuel-prices "$SIENNA/time_series/fuelPriceWeekly_2023.csv"
uv run python -m genx_downscale.series --run "$OUT" --reference "$SIENNA/runs/test_run" \
    --timeseries "$SIENNA/time_series/historical" --year "$YEAR" --out-dir "$OUT/time_series"
uv run python -m genx_downscale.ties --genx "$GENX" --run "$OUT" --timeseries "$OUT/time_series" --year "$YEAR" \
    --norm-peak 31500 --out-dir "$OUT/time_series"

# Sensitivity. GenX has no line for the HTP and Linden VFT ties into New York City, so genx_downscale.ties caps their
# Source (Source_PJM_HTP_VFT_81) at 0 MW. The tie limits in time_series/htp975/ cap it at 975 MW in every hour instead
# (HTP 660 MW plus Linden VFT 315 MW). The folder also gets copies of the load, hydro, wind and solar series, so it
# works on its own as TIMESERIES_DIR.
uv run python -m genx_downscale.ties --genx "$GENX" --run "$OUT" --timeseries "$OUT/time_series" --year "$YEAR" \
    --norm-peak 31500 --fixed-cap Source_PJM_HTP_VFT_81=975 --out-dir "$OUT/time_series/htp975"
for f in "$OUT"/time_series/{load_*,hydro,wind,solar}_"$YEAR".csv; do
    cp -n "$f" "$OUT/time_series/htp975/" || true
done

# This study's options: hourly tie limits from GenX; hard internal interfaces with zonal shedding (the import
# corridors keep their slack, at interface_penalty 5000 $/MWh); every thermal unit, nuclear included, free to run
# anywhere from 0 MW to Pmax; no binary against a Source importing and exporting in the same hour; HiGHS with a 1e-4
# gap; and fuel prices read from the sienna_ny submodule (fuel_price_file is relative to this repository's root).
uv run python - "$OUT/simulation.json" "$YEAR" <<'EOF'
import json
import sys

path, year = sys.argv[1], int(sys.argv[2])
config = json.load(open(path))
config.update({
    "_comment": "GenX least-cost case (inputs_p3_base Iter 0), downscaled with genx-downscale; wind and solar "
                "series borrowed from test_run sites (genx_downscale.series) until weather-based series exist",
    "sim_years": year,
    "fuel_price_file": "sienna_ny/time_series/fuelPriceWeekly_2023.csv",
    "transmission_ratings": "static",
    "tie_limits": "hourly",
    "internal_interface_slack": False,
    "interface_penalty": 5000,
    "zonal_shedding": True,
    "thermal_formulation": "dispatch_no_min",
    "source_reservation": False,
    "solver": "highs",
    "mip_gap": 1e-4,
})
json.dump(config, open(path, "w"), indent=2)
print(f"set this study's options in {path}")
EOF
