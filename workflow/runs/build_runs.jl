# ACORN run folders for the study's GenX solutions (study.toml's [runs]): the least-cost solution and each MGA
# iteration.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/runs/build_runs.jl --data-root <data root> --acorn <ACORN checkout> \
#       [--genx data/genx] [--runs lc,min29,max24] [--efs-dir <dir>] [--force]
#
# Inputs: the GenX case and MGA tables of study.toml's [genx], under --genx; ACORN's reference run and fuel prices
# ([acorn], relative to --acorn); from build_load.jl, the data root's load_config/ and, with [neighbors] growth = "ny"
# or "efs", New York's load series of every year of [neighbors]' factor_years (1982-2019), for the monthly load
# factors; [neighbors]' bus_shares (data/neighbors/pjm_bus_shares.csv, from pjm_bus_shares.jl); when load_scaling.jl
# has written it, load_scaling.json; with growth = "genx" (the study's setting), the neighbors' load series of
# [load.levels]' climate and weather year (time_series/historical/neighbors/neighbor_load_2012.csv, from
# build_load.jl); and with growth = "efs", EFS's profiles of New York and of the neighbor regions' states in --efs-dir
# (downloaded when absent). The script stops before building any run if the GenX files, load_config/, or the series
# that [neighbors] growth needs are missing: New York's of each factor year with "ny" or "efs", or the neighbors' of
# 2012 with "genx".
#
# Writes, for each run, <data root>/runs/<run>/:
# - config/gen/ from GenXTools.build_run: the GenX solution's generators and storage at ACORN's buses (the least-cost
#   run from the GenX case's results/, the others from their rows of the MGA table), with new wind and solar placed
#   at their candidate project areas, and the hydrogen units priced at [genx]'s hydrogen_fuel_price; config/grid/,
#   config/load/ and simulation.json start as the reference run's;
# - config/load/load_{baseline,resstock,comstock}_config.csv: ny-load-model's bus participation factors, from
#   load_config/;
# - simulation.json with study.toml's [options], fuel_price_file (fuel/<file>), neighbor_ev = true when [load]
#   neighbor_ev_efs is true, neighbor_renewables = "bus" when [neighbors] renewables is "bus" (ACORN then builds one
#   wind, one solar and one hydro unit per neighbor bus), and load_scaling from load_scaling.json. Before
#   load_scaling.jl has written that file (it needs the runs' distributed PV series), the reference run's load_scaling
#   is removed, so that ACORN stops on a run whose levels are not yet set;
# - config/neighbors/ from GenXTools.build_neighbors, for ACORN's neighbors = "nodes" option: the neighboring regions'
#   fleets from GenX's neighbor zones of the same solution, their load buses, and the monthly load factors.
#   PJM_East's and PJM_Rest's buses take the shares of bus_shares, and ISONE's and IESO's their tie-rating shares.
#   Their hydrogen units take their heat rates and hydrogen price from the GenX case ([genx]'s case), priced as New
#   York's are (heat rate times price); New York's hydrogen units all take 6.08 MMBtu/MWh.
#   [neighbors] thermal chooses one thermal unit per GenX technology and bus ("units") or one per fuel and unit type
#   at each bus ("type"), and [neighbors] storage one storage unit per technology and bus ("units") or one per bus
#   ("bus"). [neighbors] growth chooses New York's factors for every region ("ny"), New York's scaled by each
#   region's EFS growth ("efs"; IESO, outside EFS, keeps New York's), or factors that scale each region's load in
#   2012 weather to the GenX case's demand month by month ("genx"). The "ny" and "efs" factors depend on the load
#   levels: until load_scaling.jl has fitted them, the reference run's levels stand in. The "genx" factors do not
#   depend on them. Each time load_scaling.jl runs, it rewrites the runs' monthly_factors.csv, so run it again after
#   [neighbors] growth changes.
# It also copies the fuel price file to <data root>/fuel/ and writes each run's build log to <data root>/logs/.
# A run whose config/gen/capacity_check.csv exists is not built again. A run keeps its neighbor tables if its
# config/neighbors/loads.csv holds the bus shares that build_neighbors would write and its thermal_config.csv and
# storage_config.csv have the units that [neighbors] thermal and storage choose. --force deletes runs/<run>/ and
# builds it again, so a changed hydrogen_fuel_price needs --force. The load buses and the options are set every time.
# A run built before PJM was split into PJM_East and PJM_Rest, whose config/grid/bus_config.csv has the zone PJM, is
# an error: rebuild it with --force, from an ACORN checkout whose reference run has the two regions.

using CSV
using DataFrames
using GenXTools
using JSON
using NYLoadModel

include(joinpath(@__DIR__, "..", "study.jl"))

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="ACORN run folders for the study's GenX solutions"))
    @add_arg_table! s begin
        "--acorn"
            required = true
            help = "ACORN checkout, for the reference run and the fuel prices"
        "--genx"
            default = joinpath(REPO, "data", "genx")
            help = "GenX folder (study.toml's [genx] paths are relative to it)"
        "--runs"
            help = "runs to build, e.g. lc,min29,max24 (default: every run of the study)"
        "--efs-dir"
            help = "folder of EFS's profiles, for [neighbors] growth = \"efs\" (downloaded when absent)"
        "--force"
            action = :store_true
            help = "build every run again"
    end
    return parse_args(args, s)
end

"""Whether a run's config/neighbors/ holds the bus shares (loads.csv) and the kind of thermal units
(thermal_config.csv: one per technology and bus for "units", one per fuel and unit type at each bus for "type") and
storage units (storage_config.csv: one per technology and bus for "units", one per bus for "bus") that build_neighbors
would write now."""
function current_neighbors(out, bus_shares, thermal, storage)
    path = joinpath(out, "config", "neighbors", "loads.csv")
    isfile(path) || return false
    have = CSV.read(path, DataFrame; types=Dict(:region => String))
    want = GenXTools.with_bus_shares(GenXTools.neighbor_shares(joinpath(out, "config", "grid")), bus_shares)
    (have.region == want.region && have.bus_id == want.bus_id && isapprox(have.share, want.share)) || return false
    path = joinpath(out, "config", "neighbors", "thermal_config.csv")
    isfile(path) || return false
    units = CSV.read(path, DataFrame)
    by_type = all(r -> r.Name == GenXTools.type_unit_name(r.region, r.FuelType, r.UnitType, r.bus_id), eachrow(units))
    nrow(units) == 0 || by_type == (thermal == "type") || return false
    path = joinpath(out, "config", "neighbors", "storage_config.csv")
    isfile(path) || return false
    units = CSV.read(path, DataFrame)
    by_bus = all(r -> r.Name == GenXTools.storage_unit_name(r.region, r.bus_id), eachrow(units))
    return nrow(units) == 0 || by_bus == (storage == "bus")
end

"""Set this study's options, neighbor_ev (removed when false), neighbor_renewables (removed when "units") and
load_scaling (removed when `scaling` is `nothing`) in a run's simulation.json, keeping the order of its keys."""
function set_options!(path, options, order, fuel, scaling, neighbor_ev::Bool, renewables)
    config = JSON.parsefile(path)
    config["_comment"] = options["_comment"]
    config["fuel_price_file"] = "fuel/$fuel"
    for k in order
        k == "_comment" || (config[k] = options[k])
    end
    neighbor_ev ? (config["neighbor_ev"] = true) : delete!(config, "neighbor_ev")
    renewables == "bus" ? (config["neighbor_renewables"] = "bus") : delete!(config, "neighbor_renewables")
    if scaling === nothing
        delete!(config, "load_scaling")
    else
        haskey(config, "load_scaling") || (config["load_scaling"] = JSON.Object{String, Any}())
        for k in ("base", "res", "com", "ev")
            config["load_scaling"][k] = Float64(scaling[k])
        end
    end
    write_pyjson(path, config)
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root = a["data-root"]
    isdefined(GenXTools, :build_neighbors) ||
        error("GenXTools $(pkgversion(GenXTools)) has no build_neighbors: update the workflow environment")
    "PJM_East" in values(GenXTools.NEIGHBOR_ZONES) ||
        error("GenXTools $(pkgversion(GenXTools)) sums PJM_East and PJM_Rest as PJM: update the workflow environment")
    all(f -> isdefined(GenXTools, f), (:with_bus_shares, :hydrogen_costs)) ||
        error("GenXTools $(pkgversion(GenXTools)) lacks the bus shares and hydrogen costs of " *
              "NY-Energy-Transition/genx-tools#22: update the workflow environment")
    isdefined(GenXTools, :type_unit_name) ||
        error("GenXTools $(pkgversion(GenXTools)) cannot merge the neighbors' thermal units by fuel and unit type: " *
              "update the workflow environment")
    isdefined(GenXTools, :merge_storage) ||
        error("GenXTools $(pkgversion(GenXTools)) cannot merge the neighbors' storage by bus: update the workflow " *
              "environment")
    check_genx(study, a["genx"])
    nb = study["neighbors"]
    thermal = get(nb, "thermal", "units")
    thermal in ("units", "type") ||
        error("study.toml's [neighbors] thermal is \"units\" or \"type\", not $(repr(thermal))")
    storage, renewables = get(nb, "storage", "units"), get(nb, "renewables", "units")
    storage in ("units", "bus") ||
        error("study.toml's [neighbors] storage is \"units\" or \"bus\", not $(repr(storage))")
    renewables in ("units", "bus") ||
        error("study.toml's [neighbors] renewables is \"units\" or \"bus\", not $(repr(renewables))")
    factor_years = parse_years(nb["factor_years"])
    growth = neighbor_growth(study, a["efs-dir"]; genx_dir=a["genx"], root)
    growth isa GenXTools.GenXGrowth ||
        check_ny_load(root, nb["climate"], factor_years, "the monthly load factors (study.toml's [neighbors] " *
                      "factor_years)")
    for c in ("baseline", "resstock", "comstock")
        path = joinpath(root, "load_config", "load_$(c)_config.csv")
        isfile(path) || error("no $path: run workflow/load/build_load.jl first")
    end
    neighbor_ev = neighbor_ev_efs(study)
    scaling_path = joinpath(root, "load_scaling.json")
    scaling = isfile(scaling_path) ? JSON.parsefile(scaling_path) : nothing
    scaling === nothing && println("no $scaling_path yet: the runs get load_scaling from workflow/load/load_scaling.jl")
    reference = joinpath(a["acorn"], study["acorn"]["reference_run"])
    reference_scaling = JSON.parsefile(joinpath(reference, "simulation.json"))["load_scaling"]
    fuel_src = joinpath(a["acorn"], study["acorn"]["fuel_prices"])
    fuel = basename(fuel_src)
    mkpath(joinpath(root, "fuel"))
    isfile(joinpath(root, "fuel", fuel)) || cp(fuel_src, joinpath(root, "fuel", fuel))
    order = table_keys(a["study"], "options")
    load_dir = series_dir(root, nb["climate"], "shared")
    bus_shares = joinpath(REPO, nb["bus_shares"])
    mga_table = joinpath(a["genx"], study["genx"]["mga_table"])
    genx_case = joinpath(a["genx"], study["genx"]["case"])
    cpa = joinpath(a["genx"], study["genx"]["cpa_table"])
    hydrogen_price = Float64(study["genx"]["hydrogen_fuel_price"])
    mkpath(joinpath(root, "logs"))

    for run in select_runs(study, a["runs"])
        sol = solution(study, run, a["genx"])
        out = joinpath(root, "runs", run)
        log = joinpath(root, "logs", "build_$run.log")
        built = isfile(joinpath(out, "config", "gen", "capacity_check.csv"))
        if built && !a["force"]
            zones = CSV.read(joinpath(out, "config", "grid", "bus_config.csv"), DataFrame; select=[:zone]).zone
            "PJM" in string.(zones) && error("$run was built before PJM was split (zone PJM in " *
                                             "config/grid/bus_config.csv): rebuild it with --force")
        end
        if a["force"] || !built
            a["force"] && rm(out; recursive=true, force=true)
            open(log, "w") do io
                redirect_stdout(io) do
                    GenXTools.build_run(sol.path, reference, out; cpa_path=cpa, case_id=sol.case_id,
                                        iteration=sol.iteration, mga=sol.mga, fuel_prices=fuel_src,
                                        hydrogen_fuel_price=hydrogen_price)
                end
            end
        end
        for c in ("baseline", "resstock", "comstock")
            cp(joinpath(root, "load_config", "load_$(c)_config.csv"),
               joinpath(out, "config", "load", "load_$(c)_config.csv"); force=true)
        end
        sim = joinpath(out, "simulation.json")
        neighbors = current_neighbors(out, bus_shares, thermal, storage)
        if a["force"] || !neighbors
            # build_neighbors reads the levels for monthly_factors.csv from simulation.json
            set_options!(sim, study["options"], order, fuel, something(scaling, reference_scaling), neighbor_ev,
                         renewables)
            open(log, "a") do io
                redirect_stdout(io) do
                    GenXTools.build_neighbors(mga_table, out; mga=sol.mga, iteration=sol.iteration, load_dir,
                                              years=factor_years, bus_shares, genx_case, growth, thermal, storage)
                end
            end
        end
        set_options!(sim, study["options"], order, fuel, scaling, neighbor_ev, renewables)
        println("$run: $(built && !a["force"] ? "kept" : "built") config/gen; " *
                "$(neighbors && !a["force"] ? "kept" : "wrote") config/neighbors; set the options (log $log)")
    end
end

main(ARGS)
