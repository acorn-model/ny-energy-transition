# ACORN's load_scaling: the levels of New York's load components (NYLoadModel.target_levels) that make New York's load
# add up in one weather year to the GenX case's New York demand. Both are gross of distributed PV. In the GenX case the
# PV is a resource (PowerGenome's dg_as_resource is true), and its New York demand follows EFS's 2040 profile with no
# midday dip from the PV. ACORN subtracts each weather year's PV output from its load in every run, so the bulk system
# serves the gross load less the PV in both models. The PV output of the weather year is only reported here.
#
# Usage, from the repository root, after cf_runs.jl:
#   julia +1.12 --project=workflow workflow/load/load_scaling.jl --data-root <data root> --efs-dir <dir> \
#       [--genx data/genx] [--force]
#
# Inputs, for study.toml's [load.levels] (its climate and weather year):
# - the shared load_{baseline,resstock,comstock,ev}_<year>.csv (build_load.jl), at full adoption, since study.toml's
#   [load] resstock_level and comstock_level are 1;
# - the GenX case's system/Demand_data.csv (under --genx), the columns of target_columns;
# - with [neighbors] growth = "ny" or "efs", the shared load_{baseline,resstock,comstock}_<year>.csv of [neighbors]'s
#   climate and factor_years (1982-2019), for the monthly load factors (the script stops first if a year's series are
#   missing);
# - config/gen/solar_dpv_config.csv (build_runs.jl) and solar_<year>.csv (cf_runs.jl) of the least-cost run of
#   study.toml's [runs] reference_policy (cp_rng/lc), for the PV output that the table reports;
# - EFS's New York profiles for the scenario of [load.levels], <efs-dir>/efs_<electrification>_<technology>_ny.csv,
#   which NYLoadModel.download_efs downloads from the data site of NLR (formerly NREL), data.nlr.gov, when the folder
#   lacks them (about 315 MB zipped). When the site is down, a copy of the file that download_efs wrote on another
#   machine can be put in --efs-dir;
# - with [neighbors] growth = "genx" (the study's setting), the neighbors' load series of [load.levels]' weather year,
#   2012 (time_series/<climate>/neighbors/neighbor_load_<year>.csv, from build_load.jl); with growth = "efs", EFS's
#   profiles of New York and of the neighbor regions' states (GenXTools.EFS_STATES) for [neighbors]' scenario, in
#   --efs-dir as well.
#
# Writes, in the data root:
# - load_scaling.json: the levels;
# - load_scaling.csv: each component's level, energy (TWh) and peak (MW) in the weather year and the EFS increase it
#   stands for, the total, the target (GenX's demand), cp_rng/lc's distributed PV output and the total less
#   that output;
# - load_scaling in the simulation.json of every run built so far;
# - config/neighbors/monthly_factors.csv in every run that has config/neighbors/: the monthly load factors
#   (GenXTools.monthly_factors). With [neighbors] growth = "genx", they scale each region's load to the GenX case's
#   demand month by month. With "ny" (New York's factors for every region) or "efs" (each region's own), they depend
#   on the levels, and build_runs.jl writes them first with the reference run's levels when load_scaling.json doesn't
#   exist yet.
# An existing load_scaling.json is used as it is, and only the runs' load_scaling and monthly load factors are set,
# unless --force is given.

using CSV
using DataFrames
using GenXTools
using JSON
using NYLoadModel

include(joinpath(@__DIR__, "..", "study.jl"))

const COMPONENTS = ("baseline" => "base", "resstock" => "res", "comstock" => "com", "ev" => "ev")

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="ACORN's load_scaling from the GenX case's New York demand"))
    @add_arg_table! s begin
        "--efs-dir"
            required = true
            help = "folder of EFS profiles (downloaded when absent)"
        "--genx"
            default = joinpath(REPO, "data", "genx")
            help = "GenX folder (study.toml's GenX paths are relative to it)"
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

"""Hourly distributed PV output (MW, New York) in `year`, in the hours of ACORN's series (UTC), as ACORN subtracts it
from the load."""
function pv_output(root, climate, run, year, pv)
    path = joinpath(series_dir(root, climate, "runs", run), "solar_$year.csv")
    isfile(path) || error("no $path: run workflow/weather/cf_runs.jl first")
    cf = CSV.read(path, DataFrame; select=pv.Name)
    return vec(Matrix{Float64}(cf[!, pv.Name]) * pv.Pmax)
end

"""The levels and their table, from the GenX case's demand; the table also gives the PV output of the weather
year and the load less it."""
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
    dpv = pv_output(root, climate, reference, y, pv)     # on the load's hours, not GenX's
    length(dpv) == length(full["base"]) ||
        error("the PV series has $(length(dpv)) hours and the load series $(length(full["base"]))")
    efs = efs_files(lv["efs_electrification"], lv["efs_technology"], a["efs-dir"])
    growth = NYLoadModel.efs_growth(NYLoadModel.read_efs(efs), lv["efs_year"])
    r = NYLoadModel.target_levels(genx, full, growth)
    net = sum(r.levels[k] .* full[k] for k in NYLoadModel.LEVEL_KEYS) .- dpv
    for (part, x) in ("distributed_pv" => dpv, "total_less_pv" => net)
        push!(r.table, (part, missing, NYLoadModel.annual_twh(x), maximum(x), missing))
    end
    println("load_scaling: " * join(["$k $(round(r.levels[k]; digits=4))" for k in NYLoadModel.LEVEL_KEYS], ", ") *
            " (EFS $(lv["efs_electrification"])/$(lv["efs_technology"]) $(lv["efs_year"]) scaled by " *
            "$(round(r.scale; digits=4)); weather year $y; GenX's demand " *
            "$(round(NYLoadModel.annual_twh(genx); digits=1)) TWh; $(round(sum(pv.Pmax); digits=1)) MW of " *
            "distributed PV produce $(round(NYLoadModel.annual_twh(dpv); digits=1)) TWh, leaving " *
            "$(round(NYLoadModel.annual_twh(net); digits=1)) TWh for the bulk system)")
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
    reference = reference_lc(study)
    reference in runs || error("no run $reference in $root: run workflow/runs/build_runs.jl first")
    pv = distributed_pv(root, reference)
    nb = study["neighbors"]
    factor_years = parse_years(nb["factor_years"])
    growth = neighbor_growth(study, a["efs-dir"]; genx_dir=a["genx"], root)
    growth isa GenXTools.GenXGrowth ||
        check_ny_load(root, nb["climate"], factor_years, "the monthly load factors (study.toml's [neighbors] " *
                      "factor_years)")

    path = joinpath(root, "load_scaling.json")
    if a["force"] || !isfile(path)
        check_genx(study, a["genx"], ("case",))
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
    factors = GenXTools.monthly_factors(series_dir(root, nb["climate"], "shared"), scaling, factor_years; growth)
    with_neighbors = filter(r -> isdir(joinpath(root, "runs", r, "config", "neighbors")), runs)
    for run in with_neighbors
        GenXTools.write_table(joinpath(root, "runs", run, "config", "neighbors", "monthly_factors.csv"), factors)
    end
    println("set load_scaling in $(length(runs)) runs and monthly_factors.csv in $(length(with_neighbors))")
end

main(ARGS)
