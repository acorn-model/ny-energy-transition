# NYISO's real-time fuel mix, as hourly statewide generation by fuel category, for calibrating capacity factors.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/nyiso_fuel_mix.jl <zip folder> <out CSV> \
#       [--months 2016-01:2019-12]
#
# Downloads NYISO's monthly archives of the real-time fuel mix,
# http://mis.nyiso.com/public/csv/rtfuelmix/<YYYYMM>01rtfuelmix_csv.zip, into <zip folder>, skipping archives already
# there. Each archive holds one CSV per day with columns Time Stamp, Time Zone (EST or EDT), Fuel Category (Dual Fuel,
# Hydro, Natural Gas, Nuclear, Other Fossil Fuels, Other Renewables, Wind) and the generation, about every five
# minutes. The generation column is Gen MWh until October 2017 and Gen MW from November 2017; both are read as MW at
# the time stamp. Some days give the time stamps with seconds.
#
# Writes one row per hour and fuel category: time (UTC, the end of the hour, without a time zone, as in EIA-930), fuel,
# mw (the mean of the values whose time stamps fall in the hour: after its start, up to and including its end; to one
# decimal) and samples (how many values were averaged; 12 for a complete hour of five-minute values, and more where
# NYISO gives values between the five-minute marks, as in 2,069 of the wind hours of 2016-2019). Where a fuel has two
# values at one time stamp, the first is kept.

include(joinpath(@__DIR__, "common.jl"))

using ArgParse
using Statistics
using ZipArchives

const URL = "http://mis.nyiso.com/public/csv/rtfuelmix/{month}01rtfuelmix_csv.zip"
const UTC_OFFSET = Dict("EST" => Hour(5), "EDT" => Hour(4))

function arguments(args)
    s = ArgParseSettings(; description="NYISO's real-time fuel mix as hourly generation by fuel")
    @add_arg_table! s begin
        "zip_dir"
            required = true
            help = "folder for NYISO's monthly archives"
        "out"
            required = true
            help = "table to write"
        "--months"
            default = "2016-01:2019-12"
            help = "first:last month"
    end
    return parse_args(args, s)
end

function download(month, folder)
    stamp = Dates.format(month, dateformat"yyyymm")
    url = replace(URL, "{month}" => stamp)
    path = fetch_once(url, joinpath(folder, "$(stamp)01rtfuelmix_csv.zip"); timeout=120,
                      check=bytes -> length(bytes) >= 2 && bytes[1:2] == b"PK")
    path === nothing && error("$url is not a zip archive")
    return path
end

"""A time stamp, with seconds or without."""
local_time(s::AbstractString) = count(==(':'), s) == 2 ? DateTime(s, dateformat"mm/dd/yyyy HH:MM:SS") :
                                DateTime(s, dateformat"mm/dd/yyyy HH:MM")

"""Every daily CSV of one monthly archive: utc (the time stamp in UTC), fuel and mw."""
function read_archive(path)
    z = ZipReader(read(path))
    frames = DataFrame[]
    for name in sort(filter(n -> endswith(n, ".csv"), zip_names(z)))
        d = CSV.read(zip_readentry(z, name), DataFrame; types=String, stripwhitespace=true)
        value = findfirst(in(names(d)), ["Gen MW", "Gen MWh"])
        value === nothing && error("$(basename(path)) $name: no Gen MW or Gen MWh column in $(names(d))")
        zones = setdiff(unique(d[!, "Time Zone"]), keys(UTC_OFFSET))
        isempty(zones) || error("$(basename(path)) $name: unknown time zones $zones")
        push!(frames, DataFrame(utc=local_time.(d[!, "Time Stamp"]) .+ getindex.(Ref(UTC_OFFSET), d[!, "Time Zone"]),
                                fuel=d[!, "Fuel Category"],
                                mw=[ismissing(x) ? missing : something(tryparse(Float64, x), missing)
                                    for x in d[!, ["Gen MW", "Gen MWh"][value]]]))
    end
    return vcat(frames...)
end

"""Hour-ending means: a value at 00:05 to 01:00 UTC goes to the hour ending 01:00."""
function hourly(d)
    d = unique(d, [:utc, :fuel])
    d.time = ceil.(d.utc, Hour)
    return combine(groupby(d, [:time, :fuel]; sort=true),
                   :mw => (x -> all(ismissing, x) ? missing : mean(skipmissing(x))) => :mw,
                   :mw => (x -> count(!ismissing, x)) => :samples)
end

function main(args)
    a = arguments(args)
    mkpath(a["zip_dir"])
    out = hourly(vcat([read_archive(download(m, a["zip_dir"])) for m in parse_months(a["months"])]...))
    t = copy(out)
    t.time = Dates.format.(t.time, dateformat"yyyy-mm-dd HH:MM:SS")
    t.mw = f1.(t.mw)
    write_csv(a["out"], t)
    wind = out[out.fuel .== "Wind", :]
    println("wrote $(a["out"]): $(minimum(out.time)) to $(maximum(out.time)) UTC, fuels $(sort(unique(out.fuel)))")
    println("wind: $(nrow(wind)) hours, $(count(<(12), wind.samples)) with fewer than 12 values; mean " *
            "$(round(Int, mean(skipmissing(wind.mw)))) MW, by year:")
    by_year = combine(groupby(transform(wind, :time => ByRow(year) => :year), :year),
                      :mw => (x -> round(mean(skipmissing(x)))) => :mw)
    show(stdout, by_year; summary=false, eltypes=false)
    println()
end

main(ARGS)
