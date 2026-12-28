# The temperatures at which thermal units' summer and winter ratings hold in New York's zones and the neighbor regions:
# the table src/data/rating_temperatures.csv of GenXTools, for ACORN's option thermal_derating.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/ratings/rating_temperatures.jl <ERA5 zones> <EIA-930 folder> \
#       <IESO folder> <out CSV> [first year] [last year]
#
# EIA's net summer and winter capacities (seasonal_ratings.jl) are what a generator can supply at the time of the season's
# peak demand, so a rating's temperature is the mean, over the years, of the temperature in the hour of the season's
# peak. For capability periods before summer 2026, NYISO adjusted the capability tests of internal combustion units, gas
# turbines and combined cycles in a similar way: to the mean temperature at the last four summer or winter peaks of the
# unit's transmission district (Installed Capacity Manual, section 4.2). The years are 2021 to 2024 by default: the
# summers (June to September) of those years and the winters (December to February) that start in them.
# - The peak is each grid operator's own: NYISO's for New York's zones, ISO-NE's, PJM's for PJM_East and PJM_Rest, and
#   Ontario's.
# - <ERA5 zones> is the table of hourly zone temperatures that scripts/extract_era5.py of
#   https://github.com/acorn-model/temperature-correction writes. The temperature series of a run are corrected to the
#   same data. A region's temperature is the population-weighted mean of its zones', as in
#   workflow/load/temperature_series.jl. It is read at the start of the peak hour.
# - <EIA-930 folder> holds EIA930_BALANCE_<year>_Jan_Jun.csv and EIA930_BALANCE_<year>_Jul_Dec.csv for those years and
#   the first half of the next (https://www.eia.gov/electricity/gridmonitor/). The demand is "Demand (MW) (Adjusted)".
# - <IESO folder> holds PUB_Demand_<year>.csv for the same years (https://reports-public.ieso.ca/public/Demand/). The
#   demand is "Ontario Demand", and the hours end at the hour given, in Eastern Standard Time all year.

using Arrow
using CSV
using DataFrames
using Dates
using NYLoadModel
using Statistics

const OPERATOR = Dict("ISONE" => "ISNE", "IESO" => "IESO", "PJM_East" => "PJM", "PJM_Rest" => "PJM")

"""Hourly demand (MW) by the start of the hour in UTC, for each operator."""
function demand(eia_folder, ieso_folder, years)
    out = Dict(o => Dict{DateTime, Float64}() for o in ("NYIS", "ISNE", "PJM", "IESO"))
    halves = [(y, h) for y in years for h in ("Jan_Jun", "Jul_Dec")]
    push!(halves, (last(years) + 1, "Jan_Jun"))
    for (y, h) in halves
        t = CSV.read(joinpath(eia_folder, "EIA930_BALANCE_$(y)_$h.csv"), DataFrame; types=String,
                     select=["Balancing Authority", "UTC Time at End of Hour", "Demand (MW) (Adjusted)"])
        for r in eachrow(t)
            ba, stamp, mw = r[1], r[2], r[3]
            (ismissing(ba) || !haskey(out, ba) || ismissing(mw)) && continue
            out[ba][DateTime(stamp, dateformat"mm/dd/yyyy I:MM:SS p") - Hour(1)] = parse(Float64, replace(mw, "," => ""))
        end
    end
    for y in first(years):(last(years) + 1)
        path = joinpath(ieso_folder, "PUB_Demand_$y.csv")
        header = findfirst(startswith("Date,"), readlines(path))
        for r in eachrow(CSV.read(path, DataFrame; header))
            out["IESO"][DateTime(r.Date) + Hour(r.Hour - 1) + Hour(5)] = r["Ontario Demand"]
        end
    end
    return out
end

"""The hour of the highest demand in a season, whose hours must all but 1% be there."""
function peak(series, from, to)
    hours = from:Hour(1):(to - Hour(1))
    found = [h for h in hours if haskey(series, h)]
    length(found) >= 0.99 * length(hours) || error("the demand lacks hours between $from and $to")
    return found[argmax([series[h] for h in found])]
end

function main(era5, eia_folder, ieso_folder, out, first_year="2021", last_year="2024")
    years = parse(Int, first_year):parse(Int, last_year)
    zones = DataFrame(Arrow.Table(era5); copycols=true)
    zones.time = DateTime.(NYLoadModel.utc.(zones.time))
    temperature = zones[:, ["time"; string.('A':'K')]]
    for r in ("ISONE", "IESO", "PJM_East", "PJM_Rest")
        temperature = innerjoin(temperature, NYLoadModel.region_temperature_of(zones, r); on="time")
    end
    row = Dict(t => i for (i, t) in enumerate(temperature.time))
    load = demand(eia_folder, ieso_folder, years)
    # the seasons in Eastern Standard Time, in UTC
    summers = Dict(o => [peak(s, DateTime(y, 6) + Hour(5), DateTime(y, 10) + Hour(5)) for y in years] for (o, s) in load)
    winters = Dict(o => [peak(s, DateTime(y, 12) + Hour(5), DateTime(y + 1, 3) + Hour(5)) for y in years]
                   for (o, s) in load)
    for o in sort!(collect(keys(load))), (season, peaks) in (("summer", summers[o]), ("winter", winters[o]))
        println("$o $season peaks (hour beginning, UTC): ",
                join(["$(Dates.format(h, "yyyy-mm-dd HH:MM")) ($(round(Int, load[o][h])) MW)" for h in peaks], ", "))
    end
    at(region, peaks) = round(mean(temperature[row[h], region] for h in peaks); digits=1)
    regions = names(temperature, Not("time"))
    operator = [get(OPERATOR, r, "NYIS") for r in regions]
    table = DataFrame(region=regions, summer_c=[at(r, summers[o]) for (r, o) in zip(regions, operator)],
                      winter_c=[at(r, winters[o]) for (r, o) in zip(regions, operator)])
    CSV.write(out, table)
    show(stdout, table; allrows=true, summary=false)
    println()
end

length(ARGS) in (4, 6) || error("usage: rating_temperatures.jl <ERA5 zones> <EIA-930 folder> <IESO folder> <out CSV> " *
                                "[first year] [last year]")
main(ARGS...)
