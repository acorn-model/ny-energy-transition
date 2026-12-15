# New York's hourly load for one climate's weather years, with ny-load-model's networks.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/load/build_load.jl --data-root <data root> \
#       --temperature-dir <folder of zonal_T2C_<experiment>.csv> --baseline-model <baseline.network.json> \
#       --resstock-model <ResStock .network.json> --comstock-model <ComStock .network.json> \
#       --acorn <ACORN checkout> [--climate historical] [--years 1982-2019] \
#       [--region-model-dir <folder of <region>.network.json> --region-temperature-dir <folder>] [--force]
#
# Inputs:
# - zonal_T2C_<experiment>.csv in --temperature-dir for each TGW experiment of the climate (study.toml's
#   [climates]): hourly 2 m temperature by NYISO zone, which acorn-julia averages from TGW;
# - the baseline, ResStock and ComStock networks (ny-load-model's README, "Getting Started", says how they are trained);
# - ACORN's EV series ([load] ev in study.toml, relative to --acorn);
# - for the neighbors' load (optional): <region>.network.json in --region-model-dir for each of [load]
#   neighbor_regions, and T2_zones_<experiment>.parquet in --region-temperature-dir (ny-load-model's
#   neighbor-temperature command writes it).
#
# Writes, in the data root:
# - time_series/<climate>/shared/load_{baseline,resstock,comstock}_<year>.csv (NYLoadModel.build; the ResStock and
#   ComStock series at full adoption) and load_summary.csv (each component's annual energy and peak by year, for the
#   years of the last call);
# - time_series/<climate>/shared/load_ev_<year>.csv: ACORN's EV series, the same for every year;
# - load_config/load_{baseline,resstock,comstock}_config.csv: the bus participation factors, which build_runs.jl copies
#   into each run (their informational columns total_zonal and load_MW average the years built in the call);
# - time_series/<climate>/neighbors/neighbor_load_<year>.csv and neighbor_load_summary.csv, with
#   --region-model-dir and --region-temperature-dir.
# Years whose files exist are skipped, unless --force is given.

using NYLoadModel

include(joinpath(@__DIR__, "..", "study.jl"))

const COMPONENTS = ("baseline", "resstock", "comstock")

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="New York's load series"))
    @add_arg_table! s begin
        "--temperature-dir"
            required = true
            help = "folder of zonal_T2C_<experiment>.csv"
        "--baseline-model"
            required = true
        "--resstock-model"
            required = true
        "--comstock-model"
            required = true
        "--acorn"
            required = true
            help = "ACORN checkout, for its EV series"
        "--climate"
            default = "historical"
        "--years"
            help = "weather years, e.g. 2012-2013 (default: the climate's)"
        "--region-model-dir"
            help = "folder of the neighbor regions' networks, <region>.network.json"
        "--region-temperature-dir"
            help = "folder of the neighbor zones' temperatures, T2_zones_<experiment>.parquet"
        "--force"
            action = :store_true
            help = "rewrite files that exist"
    end
    return parse_args(args, s)
end

"""The years of `years` grouped by the TGW experiment that covers them."""
function by_experiment(study, climate, years)
    groups = Dict{String, Vector{Int}}()
    for y in years
        push!(get!(groups, experiment(study, climate, y), Int[]), y)
    end
    return sort!(collect(groups); by=first)
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    years = climate_years(study, climate, a["years"])
    shared = series_dir(root, climate, "shared")
    models = (baseline=NYLoadModel.load_model(a["baseline-model"]),
              resstock=NYLoadModel.load_model(a["resstock-model"]),
              comstock=NYLoadModel.load_model(a["comstock-model"]))
    load = study["load"]

    todo = a["force"] ? years :
           [y for y in years if !all(isfile(joinpath(shared, "load_$(c)_$y.csv")) for c in COMPONENTS)]
    for (exp, ys) in by_experiment(study, climate, todo)
        println("$climate: building the load of $(length(ys)) years from $exp")
        NYLoadModel.build(joinpath(a["temperature-dir"], "zonal_T2C_$exp.csv"), ys, shared;
                          config_dir=joinpath(root, "load_config"), baseline=models.baseline,
                          sectors=Dict{String, NYLoadModel.SectorModel}("resstock" => models.resstock,
                                                                        "comstock" => models.comstock),
                          sector_levels=Dict{String, Any}("resstock" => NYLoadModel.statewide(load["resstock_level"]),
                                                          "comstock" => NYLoadModel.statewide(load["comstock_level"])))
    end
    isempty(todo) && println("$climate: the load series of every year exist")

    ev = joinpath(a["acorn"], load["ev"])
    for y in years
        out = joinpath(shared, "load_ev_$y.csv")
        (a["force"] || !isfile(out)) && cp(ev, out; force=true)
    end

    if a["region-model-dir"] !== nothing
        a["region-temperature-dir"] === nothing && error("--region-model-dir needs --region-temperature-dir")
        out = series_dir(root, climate, "neighbors")
        todo = a["force"] ? years : [y for y in years if !isfile(joinpath(out, "neighbor_load_$y.csv"))]
        nets = NYLoadModel.BaselineModel[NYLoadModel.load_model(joinpath(a["region-model-dir"], "$r.network.json"))
                                         for r in load["neighbor_regions"]]
        for (exp, ys) in by_experiment(study, climate, todo)
            temp = NYLoadModel.read_zone_temperatures(joinpath(a["region-temperature-dir"], "T2_zones_$exp.parquet"))
            NYLoadModel.write_region_series(nets, temp, ys, out)
        end
    end
end

main(ARGS)
