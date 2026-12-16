# One site table for TGW's extraction (extract_tgw_sites.jl): every candidate project area, the wind and solar units of
# the built runs and of ACORN's reference run, the EIA-860 wind and solar generators of NYISO, ISO-NE and PJM, a
# 0.5-degree grid around southern Ontario (42.0-45.5 N, 83.0-74.5 W, which also takes in New York west of 74.5 W), and
# Montréal-Trudeau airport (study.toml's [hq] site), whose temperature drives Hydro-Québec's tie schedules. One
# extraction at these sites serves cf_runs.jl, cf_neighbors.jl, the calibration and ties/hq_schedule.jl.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/weather/sites.jl --data-root <data root> --acorn <ACORN checkout> \
#       --out <sites.csv> [--genx data/genx] [--eia860 data/calibration/eia860_sites_2019.csv]
#
# Inputs: the CPA table of each policy of study.toml that has one (cpa_table, under --genx; none in the study, so the
# table has no cpa sites; the script stops first if one is missing); config/gen/wind_config.csv, solar_upv_config.csv
# and solar_dpv_config.csv of every built run of the study in <data root>/runs (build_runs.jl) and of the reference
# run ([acorn]); the EIA-860 site table (eia860_sites.jl).
#
# Writes --out with columns Name (s00000, s00001, ...: the name the extraction's cells.csv gives each site), latitude,
# longitude, name (cpa_<i>, numbering the CPA table's distinct coordinates from 0; the unit's Name; the generator's
# Name in the EIA-860 table; ontario_grid_<i>; or montreal_trudeau) and source (cpa, ny_site, eia860_NYIS,
# eia860_ISNE, eia860_PJM, ontario_grid or hq_temperature), in that order of sources. A site at the same coordinates as
# an earlier one (to 3 decimals) is left out, so a plant whose generators share its coordinates appears once, with its
# first generator's name.

using CSV
using DataFrames

include(joinpath(@__DIR__, "..", "study.jl"))

const GEN_FILES = ("wind_config.csv", "solar_upv_config.csv", "solar_dpv_config.csv")
const ONTARIO_LATITUDES = 42.0:0.5:45.5
const ONTARIO_LONGITUDES = -83.0:0.5:-74.5

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="One site table for TGW's extraction"))
    @add_arg_table! s begin
        "--acorn"
            required = true
            help = "ACORN checkout, for the reference run's units"
        "--out"
            required = true
            help = "site table to write"
        "--genx"
            default = joinpath(REPO, "data", "genx")
            help = "GenX folder (study.toml's GenX paths are relative to it)"
        "--eia860"
            default = joinpath(REPO, "data", "calibration", "eia860_sites_2019.csv")
            help = "EIA-860 site table"
    end
    return parse_args(args, s)
end

part(lat, lon, name, source) = DataFrame(latitude=Float64.(lat), longitude=Float64.(lon), name=String.(name),
                                         source=String.(source))

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    check_genx(study, a["genx"], ("cpa_table",))
    parts = DataFrame[]

    cpa_tables = unique(filter(!isnothing, [cpa_table(study, p, a["genx"]) for p in policy_names(study)]))
    if !isempty(cpa_tables)
        cpa = unique(vcat([CSV.read(t, DataFrame; select=[:latitude, :longitude]) for t in cpa_tables]...))
        push!(parts, part(cpa.latitude, cpa.longitude, ["cpa_$(i - 1)" for i in 1:nrow(cpa)], fill("cpa", nrow(cpa))))
    end

    runs_dir = joinpath(a["data-root"], "runs")
    gen_dirs = [joinpath(runs_dir, r, "config", "gen") for r in study_runs(study)
                if isdir(joinpath(runs_dir, r, "config", "gen"))]
    push!(gen_dirs, joinpath(a["acorn"], study["acorn"]["reference_run"], "config", "gen"))
    for g in gen_dirs, f in GEN_FILES
        t = CSV.read(joinpath(g, f), DataFrame; select=[:Name, :latitude, :longitude], types=Dict(:Name => String))
        push!(parts, part(t.latitude, t.longitude, t.Name, fill("ny_site", nrow(t))))
    end

    eia = CSV.read(a["eia860"], DataFrame; select=[:Name, :ba, :latitude, :longitude],
                   types=Dict(:Name => String, :ba => String))
    for ba in ("NYIS", "ISNE", "PJM")
        e = eia[eia.ba .== ba, :]
        push!(parts, part(e.latitude, e.longitude, e.Name, fill("eia860_$ba", nrow(e))))
    end

    grid = [(lat, lon) for lat in ONTARIO_LATITUDES for lon in ONTARIO_LONGITUDES]
    push!(parts, part(first.(grid), last.(grid), ["ontario_grid_$(i - 1)" for i in eachindex(grid)],
                      fill("ontario_grid", length(grid))))
    lat, lon = study["hq"]["site"]
    push!(parts, part([lat], [lon], ["montreal_trudeau"], ["hq_temperature"]))

    t = vcat(parts...)
    key = [(round(x; digits=3), round(y; digits=3)) for (x, y) in zip(t.latitude, t.longitude)]
    t = t[unique(i -> key[i], eachindex(key)), :]
    insertcols!(t, 1, :Name => ["s$(lpad(i - 1, 5, '0'))" for i in 1:nrow(t)])
    mkpath(dirname(abspath(a["out"])))
    CSV.write(a["out"], t)
    counts = combine(groupby(t, :source; sort=false), nrow => :n)
    println("$(nrow(t)) sites in $(a["out"]): " * join(["$(r.source) $(r.n)" for r in eachrow(counts)], ", "))
end

main(ARGS)
