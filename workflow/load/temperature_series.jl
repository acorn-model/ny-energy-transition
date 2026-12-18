# Hourly temperatures for ACORN's thermal derating (its thermal_derating option): New York's zones and the four
# neighbor regions, for one climate's weather years.
#
# Usage, from the repository root, after workflow/load/get_load_inputs.sh:
#   julia +1.12 --project=workflow workflow/load/temperature_series.jl --data-root <data root> \
#       [--climate historical] [--years 1982-2019] [--force]
# build_load.sbatch runs it after build_load.jl. It reads the zone temperatures that build_load.jl reads, from
# data/load/ by default; --temperature-dir and --region-temperature-dir point at other copies:
# - zonal_T2C_<experiment>.csv (default folder data/load/temperatures/): hourly 2 m temperature (°C) by NYISO zone;
# - T2_zones_<experiment>.parquet (default folder data/load/neighbor_temperatures/): hourly 2 m temperature (°C) of the
#   neighbors' zones.
#
# Writes time_series/<climate>/shared/temperature_<year>.csv in the data root: a datetime column on ACORN's 2019
# calendar (the year's 8,760 standard UTC hours, as in the load series), then New York's zones A-K and ISONE, IESO,
# PJM_East and PJM_Rest, in °C. A region's temperature is the population-weighted mean of its zones'
# (NYLoadModel.region_temperature_of), the temperature its load network was trained on. A year's file is skipped if it
# exists; --force writes it again.

using CSV
using DataFrames
using NYLoadModel

include(joinpath(@__DIR__, "..", "study.jl"))

const REGIONS = ("ISONE", "IESO", "PJM_East", "PJM_Rest")

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="temperature series for ACORN's thermal derating"))
    @add_arg_table! s begin
        "--temperature-dir"
            default = joinpath(LOAD_INPUTS, "temperatures")
            help = "folder of zonal_T2C_<experiment>.csv"
        "--region-temperature-dir"
            default = joinpath(LOAD_INPUTS, "neighbor_temperatures")
            help = "folder of the neighbor zones' temperatures, T2_zones_<experiment>.parquet"
        "--climate"
            default = "historical"
        "--years"
            help = "weather years, e.g. 2012-2013 (default: the climate's)"
        "--force"
            action = :store_true
            help = "rewrite files that exist"
    end
    return parse_args(args, s)
end

"""New York's zone temperatures and the neighbor regions' in one table, by UTC hour."""
function temperatures(ny_path, region_path)
    out = NYLoadModel.read_zonal_temperature(ny_path)
    zones = NYLoadModel.read_zone_temperatures(region_path)
    for r in REGIONS
        out = innerjoin(out, NYLoadModel.region_temperature_of(zones, r); on="time")
    end
    return sort!(out, "time")
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    shared = series_dir(root, climate, "shared")
    path(y) = joinpath(shared, "temperature_$y.csv")
    years = climate_years(study, climate, a["years"])
    todo = a["force"] ? years : filter(y -> !isfile(path(y)), years)
    if isempty(todo)
        println("$climate: the temperature series of every year exist")
        return
    end
    groups = Dict{String, Vector{Int}}()
    for y in todo
        push!(get!(groups, experiment(study, climate, y), Int[]), y)
    end
    inputs = Dict(e => (joinpath(a["temperature-dir"], "zonal_T2C_$e.csv"),
                        joinpath(a["region-temperature-dir"], "T2_zones_$e.parquet")) for e in keys(groups))
    absent = sort!(filter(!isfile, [p for pair in values(inputs) for p in pair]))
    isempty(absent) ||
        error("no $(join(absent, ", ")): workflow/load/get_load_inputs.sh downloads the zone temperatures")
    mkpath(shared)
    for e in sort!(collect(keys(groups)))
        temp = temperatures(inputs[e]...)
        for y in groups[e]
            NYLoadModel.has_full_year(temp, y) ||
                error("the temperatures of $e lack hours of $y, or have NaN in them")
            hours = Set(NYLoadModel.standard_hours(y))
            CSV.write(path(y), NYLoadModel.to_sienna_index(temp[in.(temp.time, Ref(hours)), :]);
                      dateformat="yyyy-mm-dd HH:MM:SS")
        end
        println("$climate: the temperatures of $(years_string(groups[e])) from $e")
    end
end

main(ARGS)
