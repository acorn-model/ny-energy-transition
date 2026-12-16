#!/usr/bin/env bash
# Copy the GenX files of the study from two shared Google Drive folders into data/genx/: the least-cost Current Policy
# case (its results, settings and inputs) and, for each policy of study.toml's [policies], its MGA tables and its
# least-cost results. genx-tools reads the capacity tables, the case's Network.csv and Demand_data.csv, and each
# policy's least-cost flow.csv and power_balance.csv. Three more inputs of the case are copied for the neighbor units
# and for checks against the policies: resources/ (heat rates, costs and fuels of every zone's units, the neighbors'
# included), system/Fuels_data.csv (hourly fuel prices by region) and policies/ (the CO2 cap, the capacity reserve
# margin, the energy share requirement, and the minimum and maximum capacity requirements). The other files are kept
# for analysis.
#
# Usage: workflow/get_genx.sh [<GenX folder>]
#
# Needs rclone with a Google Drive remote that can read both folders (RCLONE_REMOTE, default gdrive-paperpile). STUDY
# gives another study file (default workflow/study.toml). Each policy's drive_folder is a folder under the MGA folder:
# its tables are at the folder's top level or in its MGA_Combined_Results/, and the results of its least-cost solution,
# when it has them, are in its results/. Writes, in <GenX folder> (default data/genx/):
#   Current_Policy_p3/{results,settings,system,resources,policies}/
#                                 the least-cost Current Policy case (GenX 2040, Inputs_p3), whose inputs every policy
#                                 shares
#   <policy>/                     the policy's MGA tables, with the CPA siting table where the folder has one
#   <policy>/results/             the results of the policy's least-cost solution, where the folder has them
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REMOTE="${RCLONE_REMOTE:-gdrive-paperpile}"
STUDY="${STUDY:-$ROOT/workflow/study.toml}"
CASE_FOLDER="${GENX_CASE_FOLDER:-1s8oWIKGNjx4bJA8rkNFXDJWt3jIrRaHI}"   # holds Current_Policy/Inputs/Inputs_p3
MGA_FOLDER="${GENX_MGA_FOLDER:-1U596Lena5qkqD3X1x9kSKl76RojWv00j}"     # holds each policy's drive_folder
OUT="${1:-$ROOT/data/genx}"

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

# The policies of study.toml, and a key's quoted value in a policy's table
policies() {
    awk '/^\[policies\.[A-Za-z0-9_]+\]/ { name = $1; gsub(/^\[policies\.|\]$/, "", name); print name }' "$STUDY"
}
policy_value() {
    awk -v t="[policies.$1]" -v k="$2" \
        '/^\[/ { inside = ($1 == t) } inside && $1 == k { split($0, q, "\""); print q[2]; exit }' "$STUDY"
}

tables=(combined_capacity_multIter_p3.csv combined_network_expansion_multIter_p3.csv combined_nse_p3.csv
        combined_costs_p3.csv CPA_downscaled_capacity_p3.csv)
results=(capacity.csv charge.csv flow.csv network_expansion.csv nse.csv power.csv power_balance.csv storage.csv
         time_weights.csv Fuel_cost_plant.csv FuelConsumption_plant_MMBTU.csv)
names=$(policies)
[[ -n "$names" ]] || { echo "no [policies.<name>] tables in $STUDY" >&2; exit 1; }
for p in $names; do
    folder="$(policy_value "$p" drive_folder)"
    [[ -n "$folder" ]] || { echo "$STUDY: [policies.$p] has no drive_folder" >&2; exit 1; }
    listing="$(rclone lsf -R --max-depth 2 --files-only --drive-root-folder-id "$MGA_FOLDER" "$REMOTE:$folder")"
    sub=""
    if grep -qx "MGA_Combined_Results/combined_capacity_multIter_p3.csv" <<< "$listing"; then
        sub="MGA_Combined_Results/"
    fi
    for f in "${tables[@]}"; do
        if grep -qx "$sub$f" <<< "$listing"; then
            rclone copyto --drive-root-folder-id "$MGA_FOLDER" "$REMOTE:$folder/$sub$f" "$OUT/$p/$f"
        fi
    done
    for f in "${results[@]}"; do
        if grep -qx "results/$f" <<< "$listing"; then
            rclone copyto --drive-root-folder-id "$MGA_FOLDER" "$REMOTE:$folder/results/$f" "$OUT/$p/results/$f"
        fi
    done
    [[ -f "$OUT/$p/combined_capacity_multIter_p3.csv" ]] ||
        { echo "no combined_capacity_multIter_p3.csv in $folder or $folder/MGA_Combined_Results on Drive" >&2; exit 1; }
    echo "$p: $(ls "$OUT/$p" | grep -c csv) tables$( [[ -d "$OUT/$p/results" ]] && echo ", results/") from $folder"
done

echo "GenX case in $OUT/Current_Policy_p3, each policy's tables in $OUT/<policy>"
