# ACORN run folders for the study's GenX solutions (study.toml's [policies] and [runs]): each policy's least-cost
# solution and each of its MGA iterations.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/runs/build_runs.jl --data-root <data root> --acorn <ACORN checkout> \
#       [--genx data/genx] [--runs cp_rng/lc,cp_hh/min29,hh_nonuc_jk] [--efs-dir <dir>] [--force]
# --runs takes runs (<policy>/<run>) and policies (all of a policy's runs).
#
# Inputs: under --genx, the GenX case of study.toml's [genx] and each policy's MGA table (and CPA table, when the
# policy sets cpa_table); ACORN's reference run and fuel prices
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
# Writes, for each run, <data root>/runs/<policy>/<run>/:
# - config/gen/ from GenXTools.build_run: the GenX solution's generators and storage at ACORN's buses, from its rows
#   of the policy's MGA table (MGA = Results for the least-cost run), with the nuclear units priced from the GenX case
#   ([genx]'s case) and the hydrogen units at the policy's hydrogen_fuel_price. New wind and solar are spread over
#   each pool's buses in proportion to the reference run's wind and solar, or placed at their candidate project areas
#   when the policy has a cpa_table. config/grid/, config/load/ and simulation.json start as the reference run's;
# - config/load/load_{baseline,resstock,comstock}_config.csv: ny-load-model's bus participation factors, from
#   load_config/;
# - simulation.json with study.toml's [options], fuel_price_file (fuel/<file>), neighbor_ev = true when [load]
#   neighbor_ev_efs is true, neighbor_renewables = "bus" when [neighbors] renewables is "bus" (ACORN then builds one
#   wind, one solar and one hydro unit per neighbor bus), hydrogen_fuel when the policy sets it (with "rng", ACORN
#   v0.5.0 or later reports the stack CO2 of the hydrogen units of New York and of the neighbors in co2_biogenic_t
#   rather than co2_t), and load_scaling from load_scaling.json. Before load_scaling.jl has written that file (it needs
#   the runs' distributed PV series), the reference run's load_scaling is removed, so that ACORN stops on a run whose
#   levels are not yet set;
# - config/neighbors/ from GenXTools.build_neighbors, for ACORN's neighbors = "nodes" option: the neighboring regions'
#   fleets from GenX's neighbor zones of the same solution, their load buses, and the monthly load factors.
#   PJM_East's and PJM_Rest's buses take the shares of bus_shares, and ISONE's and IESO's their tie-rating shares.
#   Their nuclear units are priced from the GenX case, and their hydrogen units take their heat rates from it and the
#   policy's hydrogen_fuel_price, priced as New York's are (heat rate times price); New York's hydrogen units all take
#   6.08 MMBtu/MWh.
#   [neighbors] thermal chooses one thermal unit per GenX technology and bus ("units") or one per fuel and unit type
#   at each bus ("type"), and [neighbors] storage one storage unit per technology and bus ("units") or one per bus
#   ("bus"). [neighbors] growth chooses New York's factors for every region ("ny"), New York's scaled by each
#   region's EFS growth ("efs"; IESO, outside EFS, keeps New York's), or factors that scale each region's load in
#   2012 weather to the GenX case's demand month by month ("genx"). The "ny" and "efs" factors depend on the load
#   levels: until load_scaling.jl has fitted them, the reference run's levels stand in. The "genx" factors do not
#   depend on them. Each time load_scaling.jl runs, it rewrites the runs' monthly_factors.csv, so run it again after
#   [neighbors] growth changes.
# It also copies the fuel price file to <data root>/fuel/ and writes each run's build log to
# <data root>/logs/<policy>/build_<run>.log.
# A run whose config/gen/capacity_check.csv exists is not built again. A run keeps its neighbor tables if its
# config/neighbors/loads.csv holds the bus shares that build_neighbors would write and its thermal_config.csv and
# storage_config.csv have the units that [neighbors] thermal and storage choose. --force deletes runs/<policy>/<run>/
# and builds it again, so a changed hydrogen_fuel_price or cpa_table needs --force. The load buses, the neighbors'
# hydrogen price and the options are set every time. Run folders of the layout before the policy level
# (runs/lc/, runs/min<i>/, runs/max<i>/) are left as they are, and the scripts no longer read them.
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
            help = "GenX folder (study.toml's GenX paths are relative to it)"
        "--runs"
            help = "runs (<policy>/<run>) or policies to build, e.g. cp_rng/lc,cp_hh (default: every run of the study)"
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

"""Set COST_1 of the hydrogen units in a run's config/neighbors/thermal_config.csv to their heat rate times `price`
(\$/MMBtu), the policy's hydrogen price. GenXTools.build_neighbors prices them at the GenX case's hydrogen price, and
the policies differ from the case in that price. The other columns are written back as they were read."""
function price_neighbor_hydrogen!(out, price)
    path = joinpath(out, "config", "neighbors", "thermal_config.csv")
    units = CSV.read(path, DataFrame; types=String, missingstring=nothing)
    h2 = units.FuelType .== "Hydrogen"
    any(h2) || return 0
    cost = Any[c for c in units.COST_1]
    for i in findall(h2)
        cost[i] = parse(Float64, units.heat_rate[i]) * price
    end
    units.COST_1 = cost
    GenXTools.write_table(path, units)
    return count(h2)
end

"""Set this study's options, neighbor_ev (removed when false), neighbor_renewables (removed when "units"),
hydrogen_fuel (removed when `nothing`) and load_scaling (removed when `scaling` is `nothing`) in a run's
simulation.json, keeping the order of its keys."""
function set_options!(path, options, order, fuel, scaling, neighbor_ev::Bool, renewables, hydrogen_fuel)
    config = JSON.parsefile(path)
    config["_comment"] = options["_comment"]
    config["fuel_price_file"] = "fuel/$fuel"
    for k in order
        k == "_comment" || (config[k] = options[k])
    end
    neighbor_ev ? (config["neighbor_ev"] = true) : delete!(config, "neighbor_ev")
    renewables == "bus" ? (config["neighbor_renewables"] = "bus") : delete!(config, "neighbor_renewables")
    hydrogen_fuel === nothing ? delete!(config, "hydrogen_fuel") : (config["hydrogen_fuel"] = hydrogen_fuel)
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
    isdefined(GenXTools, :nuclear_costs) ||
        error("GenXTools $(pkgversion(GenXTools)) cannot price nuclear units from the GenX case: update the workflow " *
              "environment")
    runs = select_runs(study, a["runs"])
    policies = unique(first.(split_run.(runs)))
    check_genx(study, a["genx"]; policies)
    runs_dir = joinpath(root, "runs")
    old = isdir(runs_dir) ? filter(r -> occursin(r"^(lc|min\d+|max\d+)$", r), readdir(runs_dir)) : String[]
    isempty(old) || println("runs/ also holds $(join(old, ", ")), from before the policy level: the scripts read " *
                            "runs/<policy>/<run>/ only")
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
    genx_case = joinpath(a["genx"], study["genx"]["case"])

    for run in runs
        sol = solution(study, run, a["genx"])
        policy, name = split_run(run)
        cpa = cpa_table(study, policy, a["genx"])
        hydrogen_price = Float64(policy_table(study, policy)["hydrogen_fuel_price"])
        hydrogen_fuel = get(policy_table(study, policy), "hydrogen_fuel", nothing)
        hydrogen_fuel in (nothing, "hydrogen", "rng") ||
            error("policy $policy: hydrogen_fuel must be \"hydrogen\" or \"rng\", not $(repr(hydrogen_fuel))")
        out = joinpath(root, "runs", run)
        log = joinpath(root, "logs", policy, "build_$name.log")
        mkpath(dirname(log))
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
                                        hydrogen_fuel_price=hydrogen_price, genx_case)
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
                         renewables, hydrogen_fuel)
            open(log, "a") do io
                redirect_stdout(io) do
                    GenXTools.build_neighbors(sol.path, out; mga=sol.mga, iteration=sol.iteration,
                                              case_id=sol.case_id, load_dir, years=factor_years, bus_shares,
                                              genx_case, growth, thermal, storage)
                end
            end
        end
        price_neighbor_hydrogen!(out, hydrogen_price)
        set_options!(sim, study["options"], order, fuel, scaling, neighbor_ev, renewables, hydrogen_fuel)
        println("$run: $(built && !a["force"] ? "kept" : "built") config/gen; " *
                "$(neighbors && !a["force"] ? "kept" : "wrote") config/neighbors; set the options (log $log)")
    end
end

main(ARGS)
