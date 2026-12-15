# New York's hourly load for one climate's weather years, with ny-load-model's networks.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/load/build_load.jl --data-root <data root> \
#       --temperature-dir <folder of zonal_T2C_<experiment>.csv> --baseline-model <baseline.network.json> \
#       --resstock-model <ResStock .network.json> --comstock-model <ComStock .network.json> \
#       [--climate historical] [--years 1982-2019] \
#       [--region-model-dir <folder of <region>.network.json> --region-temperature-dir <folder> \
#        --pjm-share <pjm_share.json>] [--force]
#
# Inputs:
# - zonal_T2C_<experiment>.csv in --temperature-dir for each TGW experiment of the climate (study.toml's
#   [climates]): hourly 2 m temperature by NYISO zone, which acorn-julia averages from TGW;
# - the baseline, ResStock and ComStock networks (ny-load-model's README, "Getting Started", says how they are trained);
# - the EV model's charging curves and zonal fleet, packaged with NYLoadModel (its src/data/ev_profiles.csv and
#   ev_fleet.csv); the fleet is scaled to [load] ev_vehicles in study.toml;
# - for the neighbors' load (optional): <region>.network.json in --region-model-dir for each of [load]
#   neighbor_regions; T2_zones_<experiment>.parquet in --region-temperature-dir (ny-load-model's neighbor-temperature
#   command writes it, with every zone of ny-load-model's neighbor_weights.csv, PJM_East's and PJM_Rest's among them);
#   and --pjm-share: pjm_share.json, PJM_East's share of PJM's load. ny-load-model's pjm-share command writes it, and
#   its release data-2026-12-14 holds it in neighbor_networks. The share splits the PJM network's load into PJM_East
#   and PJM_Rest, the regions of ACORN and GenXTools. It depends on temperature through a cooling term, which reads
#   both regions' temperatures from T2_zones_<experiment>.parquet.
#
# Writes, in the data root:
# - time_series/<climate>/shared/load_{baseline,resstock,comstock,ev}_<year>.csv (NYLoadModel.build; the ResStock and
#   ComStock series at full adoption, the EV series for [load] ev_vehicles, from each year's temperature with
#   NYLoadModel's default EV settings) and load_summary.csv (each component's annual energy and peak by year, for the
#   years of the last call);
# - load_config/load_{baseline,resstock,comstock}_config.csv: the bus participation factors, which build_runs.jl copies
#   into each run (their informational columns total_zonal and load_MW average the years built in the call). EV load
#   keeps the reference run's bus participation factors (config/load/load_ev_config.csv);
# - time_series/<climate>/neighbors/neighbor_load_<year>.csv (a datetime column, then ISONE, PJM_East, PJM_Rest and
#   IESO, in MW) and neighbor_load_summary.csv, with --region-model-dir, --region-temperature-dir and --pjm-share.
# A year's New York files are skipped if they exist, and its neighbors' load if neighbor_load_<year>.csv exists with
# these columns; --force writes both again.

using NYLoadModel

include(joinpath(@__DIR__, "..", "study.jl"))

const COMPONENTS = ("baseline", "resstock", "comstock", "ev")

isdefined(NYLoadModel, :EVModel) ||
    error("this NYLoadModel has no EV model (NYLoadModel.EVModel): workflow/Project.toml must point at a version of " *
          "ny-load-model that has it")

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
        "--climate"
            default = "historical"
        "--years"
            help = "weather years, e.g. 2012-2013 (default: the climate's)"
        "--region-model-dir"
            help = "folder of the neighbor regions' networks, <region>.network.json"
        "--region-temperature-dir"
            help = "folder of the neighbor zones' temperatures, T2_zones_<experiment>.parquet"
        "--pjm-share"
            help = "PJM_East's share of PJM's load, pjm_share.json, which splits PJM into PJM_East and PJM_Rest"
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
    fleet = NYLoadModel.scale_fleet(NYLoadModel.ev_fleet(), load["ev_vehicles"])
    ev = NYLoadModel.EVModel(NYLoadModel.ev_curves(), fleet)     # the defaults: trailing 24-hour mean, linear

    todo = a["force"] ? years :
           [y for y in years if !all(isfile(joinpath(shared, "load_$(c)_$y.csv")) for c in COMPONENTS)]
    for (exp, ys) in by_experiment(study, climate, todo)
        println("$climate: building the load of $(length(ys)) years from $exp")
        NYLoadModel.build(joinpath(a["temperature-dir"], "zonal_T2C_$exp.csv"), ys, shared;
                          config_dir=joinpath(root, "load_config"), baseline=models.baseline,
                          sectors=Dict{String, NYLoadModel.SectorModel}("resstock" => models.resstock,
                                                                        "comstock" => models.comstock),
                          sector_levels=Dict{String, Any}("resstock" => NYLoadModel.statewide(load["resstock_level"]),
                                                          "comstock" => NYLoadModel.statewide(load["comstock_level"])),
                          ev)
    end
    isempty(todo) && println("$climate: the load series of every year exist")

    if a["region-model-dir"] !== nothing
        a["region-temperature-dir"] === nothing && error("--region-model-dir needs --region-temperature-dir")
        regions = load["neighbor_regions"]
        "PJM" in regions && a["pjm-share"] === nothing &&
            error("ACORN splits PJM into PJM_East and PJM_Rest: --pjm-share must give PJM_East's share of PJM's load")
        share = nothing
        if a["pjm-share"] !== nothing
            "PJM" in regions ||
                error("--pjm-share splits the PJM network's load, but [load] neighbor_regions has no PJM")
            isdefined(NYLoadModel, :load_share) ||
                error("this NYLoadModel cannot split PJM (NYLoadModel.load_share): workflow/Project.toml must " *
                      "point at a version of ny-load-model that can")
            share = NYLoadModel.load_share(a["pjm-share"])
        end
        columns = share === nothing ? regions :
                  reduce(vcat, [r == "PJM" ? ["PJM_East", "PJM_Rest"] : [r] for r in regions])
        out = series_dir(root, climate, "neighbors")
        current(y) = (p = joinpath(out, "neighbor_load_$y.csv");
                      isfile(p) && split(readline(p), ",")[2:end] == columns)
        todo = a["force"] ? years : filter(!current, years)
        nets = NYLoadModel.BaselineModel[NYLoadModel.load_model(joinpath(a["region-model-dir"], "$r.network.json"))
                                         for r in regions]
        for (exp, ys) in by_experiment(study, climate, todo)
            temp = NYLoadModel.read_zone_temperatures(joinpath(a["region-temperature-dir"], "T2_zones_$exp.parquet"))
            NYLoadModel.write_region_series(nets, temp, ys, out; share)
        end
    end
end

main(ARGS)
