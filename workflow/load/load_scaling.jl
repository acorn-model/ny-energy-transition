# ACORN's load_scaling: the levels of New York's load components (NYLoadModel.target_levels) that make New York's load,
# less the distributed PV output that ACORN subtracts from it, add up in one weather year to the GenX case's New York
# demand. GenX's demand is net of distributed PV (the GenX team, 14 December 2026), so the levels are fitted to the
# demand plus the PV output of the same weather year.
#
# Usage, from the repository root, after cf_runs.jl:
#   julia +1.12 --project=workflow workflow/load/load_scaling.jl --data-root <data root> --efs-dir <dir> \
#       [--genx data/genx] [--force]
#
# Inputs, for study.toml's [load.levels] (its climate and weather year):
# - the shared load_{baseline,resstock,comstock,ev}_<year>.csv (build_load.jl), at full adoption, since study.toml's
#   [load] resstock_level and comstock_level are 1;
# - the GenX case's system/Demand_data.csv (under --genx), the columns of target_columns;
# - the shared load_{baseline,resstock,comstock}_<year>.csv of [neighbors]'s climate and factor_years, for the
#   monthly load factors;
# - the least-cost run's config/gen/solar_dpv_config.csv (build_runs.jl) and solar_<year>.csv (cf_runs.jl). Every run
#   must have the same distributed PV, as in GenX, where it is existing capacity;
# - EFS's New York profiles for the scenario of [load.levels], <efs-dir>/efs_<electrification>_<technology>_ny.csv,
#   which NYLoadModel.download_efs downloads from NREL (about 315 MB zipped) when the folder lacks them.
#
# Writes, in the data root:
# - load_scaling.json: the levels;
# - load_scaling.csv: each component's level, energy (TWh) and peak (MW) in the weather year and the EFS increase it
#   stands for, the total, the target (GenX's demand plus the PV output), and the two parts of the target;
# - load_scaling in the simulation.json of every run built so far;
# - config/neighbors/monthly_factors.csv in every run that has config/neighbors/: the monthly load factors
#   (GenXTools.monthly_factors), which depend on the levels. build_runs.jl writes them first, with the reference run's
#   levels when load_scaling.json doesn't exist yet.
# An existing load_scaling.json is used as it is, and only the runs' load_scaling and monthly load factors are set,
# unless --force is given.

using CSV
using DataFrames
using GenXTools
using JSON
using NYLoadModel

include(joinpath(@__DIR__, "..", "study.jl"))

const COMPONENTS = ("baseline" => "base", "resstock" => "res", "comstock" => "com", "ev" => "ev")
const GENX_UTC_OFFSET = -5     # GenX's hours are EST (the GenX team, 14 December 2026); ACORN's are UTC

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="ACORN's load_scaling from the GenX case's New York demand"))
    @add_arg_table! s begin
        "--efs-dir"
            required = true
            help = "folder of EFS profiles (downloaded when absent)"
        "--genx"
            default = joinpath(REPO, "data", "genx")
            help = "GenX folder (study.toml's [genx] paths are relative to it)"
        "--force"
            action = :store_true
            help = "set the levels again"
    end
    return parse_args(args, s)
end

"""A run's distributed PV: bus and capacity (MW) of each unit, by unit name."""
function distributed_pv(root, run)
    path = joinpath(root, "runs", run, "config", "gen", "solar_dpv_config.csv")
    isfile(path) || error("no $path: run workflow/runs/build_runs.jl first")
    return sort!(CSV.read(path, DataFrame; select=["Name", "bus_id", "Pmax"]), :Name)
end

"""Stop unless every run built so far has the least-cost run's distributed PV."""
function check_same_pv(root, runs, reference)
    ref = distributed_pv(root, reference)
    for run in runs
        pv = distributed_pv(root, run)
        same = pv.Name == ref.Name && pv.bus_id == ref.bus_id && isapprox(pv.Pmax, ref.Pmax; atol=1e-6)
        same || error("$run's distributed PV differs from $reference's: one load_scaling no longer serves every run")
    end
    return ref
end

"""Hourly distributed PV output (MW, New York) in `year`, in GenX's hours."""
function pv_output(root, climate, run, year, pv)
    path = joinpath(series_dir(root, climate, "runs", run), "solar_$year.csv")
    isfile(path) || error("no $path: run workflow/weather/cf_runs.jl first")
    cf = CSV.read(path, DataFrame; select=pv.Name)
    utc = vec(Matrix{Float64}(cf[!, pv.Name]) * pv.Pmax)
    return circshift(utc, GENX_UTC_OFFSET)     # local[j] = utc[j - offset]; the year wraps at the ends
end

"""The levels and their table, from the GenX case's demand plus the PV output of the weather year."""
function levels(a, study, root, reference, pv)
    load, lv = study["load"], study["load"]["levels"]
    (load["resstock_level"] == 1 && load["comstock_level"] == 1) ||
        error("the shared ResStock and ComStock series are not at full adoption (study.toml's [load])")
    climate, y = lv["climate"], lv["weather_year"]
    shared = series_dir(root, climate, "shared")
    full = Dict{String, Vector{Float64}}()
    for (name, key) in COMPONENTS
        path = joinpath(shared, "load_$(name)_$y.csv")
        isfile(path) || error("no $path: run workflow/load/build_load.jl for $climate $y first")
        t = CSV.read(path, DataFrame)
        full[key] = vec(sum(Matrix{Float64}(t[!, Not(1)]); dims=2))
    end
    demand = CSV.read(joinpath(a["genx"], study["genx"]["case"], "system", "Demand_data.csv"), DataFrame;
                      select=lv["target_columns"])
    genx = vec(sum(Matrix{Float64}(demand[!, lv["target_columns"]]); dims=2))
    dpv = pv_output(root, climate, reference, y, pv)
    length(genx) == length(dpv) || error("GenX's demand has $(length(genx)) hours and the PV series $(length(dpv))")
    efs = NYLoadModel.download_efs(lv["efs_electrification"], lv["efs_technology"], a["efs-dir"])
    growth = NYLoadModel.efs_growth(NYLoadModel.read_efs(efs), lv["efs_year"])
    r = NYLoadModel.target_levels(genx .+ dpv, full, growth)
    for (part, x) in ("genx_demand" => genx, "distributed_pv" => dpv)
        push!(r.table, (part, missing, NYLoadModel.annual_twh(x), maximum(x), missing))
    end
    println("load_scaling: " * join(["$k $(round(r.levels[k]; digits=4))" for k in NYLoadModel.LEVEL_KEYS], ", ") *
            " (EFS $(lv["efs_electrification"])/$(lv["efs_technology"]) $(lv["efs_year"]) scaled by " *
            "$(round(r.scale; digits=4)); weather year $y; GenX's demand " *
            "$(round(NYLoadModel.annual_twh(genx); digits=1)) TWh plus $(round(sum(pv.Pmax); digits=1)) MW of " *
            "distributed PV, $(round(NYLoadModel.annual_twh(dpv); digits=1)) TWh)")
    show(stdout, MIME("text/plain"), r.table; summary=false, eltypes=false)
    println()
    return r
end

"""Set load_scaling in a run's simulation.json, keeping the order of its keys."""
function set_scaling!(path, scaling)
    config = JSON.parsefile(path)
    haskey(config, "load_scaling") || (config["load_scaling"] = JSON.Object{String, Any}())
    for k in ("base", "res", "com", "ev")
        config["load_scaling"][k] = Float64(scaling[k])
    end
    write_pyjson(path, config)
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root = a["data-root"]
    runs = [r for r in study_runs(study) if isfile(joinpath(root, "runs", r, "simulation.json"))]
    reference = study["runs"]["least_cost"]
    reference in runs || error("no run $reference in $root: run workflow/runs/build_runs.jl first")
    pv = check_same_pv(root, runs, reference)

    path = joinpath(root, "load_scaling.json")
    if a["force"] || !isfile(path)
        r = levels(a, study, root, reference, pv)
        NYLoadModel.write_levels_json(path, r.levels)
        CSV.write(joinpath(root, "load_scaling.csv"), r.table)
    else
        println("using $path (--force sets the levels again)")
    end
    scaling = JSON.parsefile(path)
    for run in runs
        set_scaling!(joinpath(root, "runs", run, "simulation.json"), scaling)
    end
    nb = study["neighbors"]
    factors = GenXTools.monthly_factors(series_dir(root, nb["climate"], "shared"), scaling,
                                        parse_years(nb["factor_years"]))
    with_neighbors = filter(r -> isdir(joinpath(root, "runs", r, "config", "neighbors")), runs)
    for run in with_neighbors
        GenXTools.write_table(joinpath(root, "runs", run, "config", "neighbors", "monthly_factors.csv"), factors)
    end
    println("set load_scaling in $(length(runs)) runs and monthly_factors.csv in $(length(with_neighbors))")
end

main(ARGS)
