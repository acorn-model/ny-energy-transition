#!/usr/bin/env bash
# Copy the least-cost GenX Current Policy case (results, settings, inputs) and the study's MGA tables from two shared
# Google Drive folders into data/genx/. genx-tools reads capacity.csv, flow.csv, power_balance.csv, Network.csv,
# Demand_data.csv and the CPA table. The case's resource tables (resources/: heat rates, costs and fuels for every
# zone's units, the neighbors' included), its hourly fuel prices by region (system/Fuels_data.csv) and its policy
# constraints (policies/: CO2 cap, capacity reserve margin, energy share requirement, minimum and maximum capacity
# requirements) are copied for the neighbor units and for checks against the policies; the other files are kept for
# analysis.
#
# Usage: workflow/get_genx.sh
#
# Needs rclone with a Google Drive remote that can read both folders (RCLONE_REMOTE, default gdrive-paperpile).
# Writes:
#   data/genx/Current_Policy_p3/{results,settings,system,resources,policies}/
#                                                             the least-cost Current Policy case (GenX 2040, Inputs_p3)
#   data/genx/MGA_p3/                                         the inputs_p3 MGA tables, including the CPA siting table
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REMOTE="${RCLONE_REMOTE:-gdrive-paperpile}"
CASE_FOLDER="${GENX_CASE_FOLDER:-1s8oWIKGNjx4bJA8rkNFXDJWt3jIrRaHI}"   # holds Current_Policy/Inputs/Inputs_p3
MGA_FOLDER="${GENX_MGA_FOLDER:-1U596Lena5qkqD3X1x9kSKl76RojWv00j}"     # holds inputs_p3/<combined MGA tables>
OUT="$ROOT/data/genx"

case_files=(
    results/capacity.csv results/charge.csv results/flow.csv results/network_expansion.csv results/nse.csv
    results/power.csv results/power_balance.csv results/storage.csv results/time_weights.csv
    settings/genx_settings.yml settings/multi_stage_settings.yml settings/time_domain_reduction_settings.yml
    system/Demand_data.csv system/Fuels_data.csv system/Network.csv
)
for f in "${case_files[@]}"; do
    rclone copyto --drive-root-folder-id "$CASE_FOLDER" "$REMOTE:Current_Policy/Inputs/Inputs_p3/$f" \
        "$OUT/Current_Policy_p3/$f"
done
for d in resources policies; do   # whole folders, resources/policy_assignments/ included
    rclone copy --drive-root-folder-id "$CASE_FOLDER" "$REMOTE:Current_Policy/Inputs/Inputs_p3/$d" \
        "$OUT/Current_Policy_p3/$d"
done

for f in CPA_downscaled_capacity_p3.csv combined_capacity_multIter_p3.csv combined_network_expansion_multIter_p3.csv \
         combined_nse_p3.csv combined_costs_p3.csv; do
    rclone copyto --drive-root-folder-id "$MGA_FOLDER" "$REMOTE:inputs_p3/$f" "$OUT/MGA_p3/$f"
done

echo "GenX case in $OUT/Current_Policy_p3, MGA tables in $OUT/MGA_p3"
