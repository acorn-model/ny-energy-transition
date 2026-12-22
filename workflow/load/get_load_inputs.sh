#!/usr/bin/env bash
# Download the load model's inputs from a release of NYLoadModel.jl into data/load/: New York's networks, the neighbors'
# networks with PJM_East's share of PJM's load, and TGW's temperatures, corrected to ERA5, in New York's zones, the
# neighbors' zones and Montréal. build_load.jl reads them, and ties/hq_schedule.jl reads Montréal's. study.toml's [load]
# inputs_release names the release, and workflow/load/<release>.sha256 holds the SHA-256 sum of each of its tarballs.
#
# Usage, from the repository root:
#   workflow/load/get_load_inputs.sh [--force] [<experiment> ... | all]
#
# The experiments are by default those of study.toml's [climates]; `all` takes every experiment of the release. Each
# tarball is downloaded with curl from the release's public address or, when that fails (a draft release needs
# authentication), with `gh release download`; its SHA-256 sum is checked before it is unpacked. A tarball whose files
# are in data/load/ from the same release is skipped; --force downloads it again. STUDY selects another study file
# (default workflow/study.toml).
#
# Writes, in data/load/ (not tracked):
#   ny_networks/            baseline.network.json, resstock_up01.network.json and comstock_up01_08.network.json
#   neighbor_networks/      ISONE.network.json, PJM.network.json, IESO.network.json and pjm_share.json
#   temperatures/           zonal_T2C_<experiment>.csv
#   neighbor_temperatures/  T2_zones_<experiment>.parquet
#   montreal_temperatures/  montreal_T2C_<experiment>.csv
# each with the NOTICE.md of its tarballs (the sources of the files and their terms), and .release/<tarball>: the
# release and the files of each tarball unpacked.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STUDY="${STUDY:-$ROOT/workflow/study.toml}"
GITHUB_REPO="acorn-model/NYLoadModel.jl"
OUT="$ROOT/data/load"

force=0
experiments=()
for arg in "$@"; do
    case "$arg" in
        --force) force=1 ;;
        -h|--help) sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) echo "unknown option $arg" >&2; exit 1 ;;
        *) experiments+=("$arg") ;;
    esac
done

release="$(awk '/^\[/ { inside = ($0 == "[load]") }
                inside && /^inputs_release *=/ { split($0, q, "\""); print q[2]; exit }' "$STUDY")"
if [[ -z "$release" ]]; then
    echo "$STUDY has no inputs_release in [load]" >&2
    exit 1
fi
sums="$ROOT/workflow/load/$release.sha256"
if [[ ! -f "$sums" ]]; then
    echo "no $sums: add the SHA-256 sums of release $release's tarballs (sha256sum *.tar.gz)" >&2
    exit 1
fi

if [[ ${#experiments[@]} -eq 0 ]]; then
    read -r -a experiments <<< "$(awk '/^\[/ { inside = ($0 ~ /^\[climates\./) } inside && /^experiments *=/' \
        "$STUDY" | grep -o '"[^"]*"' | tr -d '"' | sort -u | tr '\n' ' ')"
elif [[ "${experiments[*]}" == "all" ]]; then
    read -r -a experiments <<< "$(grep -o 'ny_temperature_.*\.tar\.gz' "$sums" |
        sed 's/^ny_temperature_//; s/\.tar\.gz$//' | tr '\n' ' ')"
fi
if [[ ${#experiments[@]} -eq 0 ]]; then
    echo "no experiments: $STUDY's [climates] name none" >&2
    exit 1
fi

sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

# The release's tarball for $1 (a file in data/load/.download/), from the public address or with gh.
download() {
    local asset="$1" dest="$2"
    local url="https://github.com/$GITHUB_REPO/releases/download/$release/$asset"
    curl -fsSL --retry 3 -o "$dest" "$url" && return 0
    if command -v gh >/dev/null; then
        echo "  $url failed; trying gh release download"
        gh release download "$release" -R "$GITHUB_REPO" -p "$asset" -O "$dest" --clobber && return 0
    fi
    echo "could not download $asset of $GITHUB_REPO's release $release: the release may be a draft, which needs gh" \
        "with access to $GITHUB_REPO, or this machine may not reach github.com" >&2
    return 1
}

# Download the tarball $1, check it and unpack it into data/load/$2, unless its files are there from this release.
get() {
    local asset="$1" dir="$OUT/$2" marker="$OUT/.release/$1"
    local want
    want="$(awk -v a="$asset" '$2 == a || $2 == "*" a { print $1 }' "$sums")"
    if [[ -z "$want" ]]; then
        echo "release $release has no $asset ($sums lists none)" >&2
        return 1
    fi
    if [[ $force -eq 0 && -f "$marker" && "$(head -n 1 "$marker")" == "$release" ]]; then
        local present=1 f
        while read -r f; do
            [[ -e "$dir/$f" ]] || present=0
        done < <(tail -n +2 "$marker")
        if [[ $present -eq 1 ]]; then
            echo "$2/: $asset's files are there"
            return 0
        fi
    fi
    echo "$2/: downloading $asset"
    mkdir -p "$dir" "$OUT/.release" "$OUT/.download"
    local tmp="$OUT/.download/$asset"
    download "$asset" "$tmp"
    local got
    got="$(sha256 "$tmp")"
    if [[ "$got" != "$want" ]]; then
        rm -f "$tmp"
        echo "$asset: SHA-256 $got, but $sums gives $want" >&2
        return 1
    fi
    tar -xzf "$tmp" -C "$dir"
    { echo "$release"; tar -tzf "$tmp"; } > "$marker"
    rm -f "$tmp"
}

get ny_networks.tar.gz ny_networks
get neighbor_networks.tar.gz neighbor_networks
for e in "${experiments[@]}"; do
    get "ny_temperature_$e.tar.gz" temperatures
    get "neighbor_temperature_$e.tar.gz" neighbor_temperatures
    get "montreal_temperature_$e.tar.gz" montreal_temperatures
done
rmdir "$OUT/.download" 2>/dev/null || true
echo "release $release in $OUT, for ${experiments[*]}"
