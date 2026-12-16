# New York's hourly load for one climate's weather years, with ny-load-model's networks, and the neighbors' load.
#
# Usage, from the repository root, after workflow/load/get_load_inputs.sh:
#   julia +1.12 --project=workflow workflow/load/build_load.jl --data-root <data root> [--climate historical] \
#       [--years 1982-2019] [--efs-dir <dir>] [--force]
# The inputs are read from data/load/, where get_load_inputs.sh puts ny-load-model's release of study.toml's [load]
# inputs_release. These arguments point at other copies: --temperature-dir <folder of zonal_T2C_<experiment>.csv>,
# --baseline-model, --resstock-model and --comstock-model <.network.json>, --region-model-dir <folder of
# <region>.network.json>, --region-temperature-dir <folder of T2_zones_<experiment>.parquet> and --pjm-share
# <pjm_share.json>.
#
# Inputs:
# - zonal_T2C_<experiment>.csv (default folder data/load/temperatures/) for each TGW experiment of the climate
#   (study.toml's [climates]): hourly 2 m temperature by NYISO zone, which acorn-julia averages from TGW;
# - the baseline, ResStock and ComStock networks (default data/load/ny_networks/baseline.network.json,
#   resstock_up01.network.json and comstock_up01_08.network.json; ny-load-model's README, "Getting Started", says how
#   they are trained);
# - the EV model's charging curves and zonal fleet, packaged with NYLoadModel (its src/data/ev_profiles.csv and
#   ev_fleet.csv); the fleet is scaled to [load] ev_vehicles in study.toml;
# - for the neighbors' load: <region>.network.json (default folder data/load/neighbor_networks/) for each of [load]
#   neighbor_regions; T2_zones_<experiment>.parquet (default folder data/load/neighbor_temperatures/; ny-load-model's
#   neighbor-temperature command writes it, with every zone of ny-load-model's neighbor_weights.csv, PJM_East's and
#   PJM_Rest's among them); and pjm_share.json, PJM_East's share of PJM's load (default
#   data/load/neighbor_networks/pjm_share.json; ny-load-model's pjm-share command writes it). The share splits the PJM
#   network's load into PJM_East and PJM_Rest, the regions of ACORN and GenXTools. It depends on temperature through a
#   cooling term, which reads both regions' temperatures from T2_zones_<experiment>.parquet;
# - with [load] neighbor_ev_efs, EFS's profiles of New York and of the neighbor regions' states (GenXTools.EFS_STATES)
#   for [neighbors]' EFS scenario, in --efs-dir (NYLoadModel.download_efs downloads them when absent).
# The script stops before building anything if an input of the years to build is missing.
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
#   IESO, in MW) and neighbor_load_summary.csv;
# - with [load] neighbor_ev_efs, time_series/<climate>/neighbors/neighbor_ev_<year>.csv, with the same columns: the
#   neighbors' EV load (NYLoadModel.neighbor_ev), EFS's increase in light-duty-vehicle load from 2018 to the scenario's
#   year, summed over each region's states and the same in every weather year; IESO, outside EFS, takes New York's
#   increase per unit of load, times IESO's mean load in the year. neighbor_ev_summary.csv gives each year's energy and
#   peak by region. ACORN adds it to the neighbors' load without the monthly factors (its neighbor_ev option).
# A year's New York files are skipped if they exist, its neighbors' load if neighbor_load_<year>.csv exists with these
# columns, and its EV load if neighbor_ev_<year>.csv exists and the neighbors' load was not written again; --force
# writes all of them again, as a changed EFS scenario needs.

using GenXTools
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
            default = joinpath(LOAD_INPUTS, "temperatures")
            help = "folder of zonal_T2C_<experiment>.csv"
        "--baseline-model"
            default = joinpath(LOAD_INPUTS, "ny_networks", "baseline.network.json")
        "--resstock-model"
            default = joinpath(LOAD_INPUTS, "ny_networks", "resstock_up01.network.json")
        "--comstock-model"
            default = joinpath(LOAD_INPUTS, "ny_networks", "comstock_up01_08.network.json")
        "--climate"
            default = "historical"
        "--years"
            help = "weather years, e.g. 2012-2013 (default: the climate's)"
        "--region-model-dir"
            default = joinpath(LOAD_INPUTS, "neighbor_networks")
            help = "folder of the neighbor regions' networks, <region>.network.json"
        "--region-temperature-dir"
            default = joinpath(LOAD_INPUTS, "neighbor_temperatures")
            help = "folder of the neighbor zones' temperatures, T2_zones_<experiment>.parquet"
        "--pjm-share"
            default = joinpath(LOAD_INPUTS, "neighbor_networks", "pjm_share.json")
            help = "PJM_East's share of PJM's load, pjm_share.json, which splits PJM into PJM_East and PJM_Rest"
        "--efs-dir"
            help = "folder of EFS's profiles, for [load] neighbor_ev_efs (downloaded when absent)"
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

"""The input files that building New York's load for `ny_years` and the neighbors' for `nb_years` reads and that
don't exist."""
function absent_inputs(a, study, climate, ny_years, nb_years, regions)
    files = String[]
    if !isempty(ny_years)
        append!(files, [a["baseline-model"], a["resstock-model"], a["comstock-model"]])
        append!(files, [joinpath(a["temperature-dir"], "zonal_T2C_$exp.csv")
                        for (exp, _) in by_experiment(study, climate, ny_years)])
    end
    if !isempty(nb_years)
        append!(files, [joinpath(a["region-model-dir"], "$r.network.json") for r in regions])
        "PJM" in regions && push!(files, a["pjm-share"])
        append!(files, [joinpath(a["region-temperature-dir"], "T2_zones_$exp.parquet")
                        for (exp, _) in by_experiment(study, climate, nb_years)])
    end
    return filter(!isfile, files)
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    years = climate_years(study, climate, a["years"])
    load = study["load"]
    regions = load["neighbor_regions"]
    shared = series_dir(root, climate, "shared")
    todo = a["force"] ? years :
           [y for y in years if !all(isfile(joinpath(shared, "load_$(c)_$y.csv")) for c in COMPONENTS)]
    # ACORN and GenXTools split PJM into PJM_East and PJM_Rest
    columns = reduce(vcat, [r == "PJM" ? ["PJM_East", "PJM_Rest"] : [r] for r in regions])
    out = series_dir(root, climate, "neighbors")
    current(y) = (p = joinpath(out, "neighbor_load_$y.csv");
                  isfile(p) && split(readline(p), ",")[2:end] == columns)
    nb_todo = a["force"] ? years : filter(!current, years)
    neighbor_ev = get(load, "neighbor_ev_efs", false)
    ev_absent = [y for y in years if !isfile(joinpath(out, "neighbor_ev_$y.csv"))]
    ev_todo = !neighbor_ev ? Int[] : a["force"] ? years : sort!(union(nb_todo, ev_absent))
    !isempty(ev_todo) && a["efs-dir"] === nothing &&
        error("[load] neighbor_ev_efs needs --efs-dir, the folder of EFS's profiles (downloaded when absent)")
    absent = absent_inputs(a, study, climate, todo, nb_todo, regions)
    isempty(absent) ||
        error("no $(join(absent, ", ")). workflow/load/get_load_inputs.sh downloads the networks and the zone " *
              "temperatures into data/load/ from ny-load-model's release (study.toml's [load] inputs_release); give " *
              "it the experiment if it is not one of study.toml's [climates]. --temperature-dir, --baseline-model, " *
              "--resstock-model, --comstock-model, --region-model-dir, --region-temperature-dir and --pjm-share " *
              "point at other copies")
    "PJM" in regions && !isempty(nb_todo) && !isdefined(NYLoadModel, :load_share) &&
        error("this NYLoadModel cannot split PJM (NYLoadModel.load_share): workflow/Project.toml must point at a " *
              "version of ny-load-model that can")

    if !isempty(todo)
        models = (baseline=NYLoadModel.load_model(a["baseline-model"]),
                  resstock=NYLoadModel.load_model(a["resstock-model"]),
                  comstock=NYLoadModel.load_model(a["comstock-model"]))
        fleet = NYLoadModel.scale_fleet(NYLoadModel.ev_fleet(), load["ev_vehicles"])
        ev = NYLoadModel.EVModel(NYLoadModel.ev_curves(), fleet)     # the defaults: trailing 24-hour mean, linear
    end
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

    share = "PJM" in regions && !isempty(nb_todo) ? NYLoadModel.load_share(a["pjm-share"]) : nothing
    nets = NYLoadModel.BaselineModel[NYLoadModel.load_model(joinpath(a["region-model-dir"], "$r.network.json"))
                                     for r in regions if !isempty(nb_todo)]
    for (exp, ys) in by_experiment(study, climate, nb_todo)
        temp = NYLoadModel.read_zone_temperatures(joinpath(a["region-temperature-dir"], "T2_zones_$exp.parquet"))
        NYLoadModel.write_region_series(nets, temp, ys, out; share)
    end
    isempty(nb_todo) && println("$climate: the neighbors' load series of every year exist")

    if !isempty(ev_todo)
        efs = neighbor_efs(study)
        ev = NYLoadModel.neighbor_ev(neighbor_efs_files(study, a["efs-dir"]), GenXTools.EFS_STATES, efs.year;
                                     pinned=setdiff(columns, first.(GenXTools.EFS_STATES)))
        NYLoadModel.write_neighbor_ev(ev, out, ev_todo, out)
        println("$climate: the neighbors' EV load from EFS $(efs.electrification)/$(efs.technology) $(efs.year) " *
                "for $(years_string(ev_todo))")
    end
end

main(ARGS)
