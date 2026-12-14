# Hourly capacity factors of ACORN's six New York hydro units, one file per weather year, from two historical hydropower
# data sets (data/hydro/README.md gives the sources and the files expected).
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/hydro/hydro.jl --data-root <data root> --liu-dir <folder> \
#       --godeeep-weekly <weekly output CSV, or .csv.gz> --godeeep-plants <plant CSV> [--years 1982-2019] [--force]
#
# Inputs: the units in the least-cost run's config/gen/hydro_config.csv (every built run must have the same hydro
# units); Liu et al. (2025)'s hourly output of Niagara and St. Lawrence, RMN_<year>.csv and STL_<year>.csv in
# --liu-dir; GODEEEP's weekly output by plant and its plant table.
#
# Writes to <data root>/time_series/historical/shared/:
# - hydro_<year>.csv: a datetime column (ACORN's 8,760 hours of a 2019 calendar, UTC; in a leap year the GODEEEP units
#   skip 29 February, and the Liu units take the file's 8,760 hours in order, as Liu et al.'s files leave out
#   29 February), then one column per unit, with 5 decimals;
# - hydro_periods_<year>.csv: the same datetime column, then, for the two Liu units, the quarter-month (1-48) of each
#   hour, for ACORN's hydro_energy_periods option. Liu et al.'s output is constant within each quarter-month, and ACORN
#   holds each unit to the quarter-month's energy, which it may produce in any of the period's hours.
# The units' columns of hydro_<year>.csv:
# - hydro_00 (Robert Moses Niagara) and hydro_03 (Robert Moses - St. Lawrence): Liu et al.'s hourly output divided by
#   the unit's Pmax, shifted 5 hours from local standard time (hour ending) to UTC; the year's last 5 hours wrap to
#   its start. It is not capped at 1: Liu et al.'s St. Lawrence output exceeds the 838 MW of hydro_config.csv in some
#   quarter-months, and ACORN raises the unit's Pmax to its largest quarter-month mean;
# - the other units: GODEEEP's weekly mean output of the New York plant named in hydro_config.csv divided by its
#   nameplate capacity, at most 1, constant within each GODEEEP week.
# Years whose file exists are skipped, unless --force is given. Both sources are historical, so the series are for
# the historical climate only.

using CSV
using DataFrames
using Dates
using Printf
using Statistics

include(joinpath(@__DIR__, "..", "study.jl"))

"""Liu et al.'s file prefix for the two large plants."""
const LIU = Dict("Robert Moses Niagara" => "RMN", "Robert Moses - St. Lawrence" => "STL")
const CLIMATE = "historical"
const UTC_SHIFT = 5                                     # local hour ending 01:00 is 05:00-06:00 UTC

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="Hydro capacity factors for ACORN's New York hydro units"))
    @add_arg_table! s begin
        "--liu-dir"
            required = true
            help = "folder of Liu et al.'s RMN_<year>.csv and STL_<year>.csv"
        "--godeeep-weekly"
            required = true
            help = "GODEEEP's weekly output by plant"
        "--godeeep-plants"
            required = true
            help = "GODEEEP's plant table"
        "--years"
            help = "weather years (default: the historical climate's)"
        "--force"
            action = :store_true
            help = "rewrite files that exist"
    end
    return parse_args(args, s)
end

"""The hydro units of the least-cost run, after checking that every built run has the same ones."""
function hydro_units(root, study)
    lc = joinpath(root, "runs", study["runs"]["least_cost"], "config", "gen", "hydro_config.csv")
    units = CSV.read(lc, DataFrame; types=Dict(:plant => String, :Name => String))
    key = select(units, :Name, :plant, :Pmax)
    for run in filter(r -> isdir(joinpath(root, "runs", r)), readdir(joinpath(root, "runs")))
        path = joinpath(root, "runs", run, "config", "gen", "hydro_config.csv")
        isfile(path) || continue
        other = CSV.read(path, DataFrame; types=Dict(:plant => String, :Name => String))
        select(other, :Name, :plant, :Pmax) == key ||
            error("$run's hydro units differ from $(study["runs"]["least_cost"])'s; the shared series assume one set")
    end
    return units
end

"""
The quarter-month (1-48) of a day of Liu et al.'s files: days 1-8, 9-15, 16-23 and 24 to the month's end, and in
February 1-7, 8-14, 15-21 and 22-28. The files stamp the hour ending at midnight with the next day's date, and its
output is the next day's quarter-month's.
"""
quarter_month(m, d) = 4 * (m - 1) + 1 + count(b -> d > b, m == 2 ? (7, 14, 21) : (8, 15, 23))

"""
The quarter-month of each row of a Liu et al. file, after checking that the output is constant within each. The last
row, stamped 1 January of the next year (with the next year's output), is counted in the year's last quarter-month.
"""
function liu_periods(f, file)
    q = quarter_month.(Int.(f.mm), Int.(f.dd))
    q[end] = 48
    for p in 1:48
        v = unique(f.HydroPower[1:end-1][q[1:end-1] .== p])
        length(v) == 1 || error("$file: quarter-month $p has $(length(v)) values, not 1")
    end
    return q
end

"""GODEEEP's weekly capacity factor (week start, cf) of each New York plant, by plant name."""
function godeeep_weeks(weekly_path, plants_path)
    plants = CSV.read(plants_path, DataFrame; types=Dict(:plant => String, :state => String))
    plants = plants[coalesce.(plants.state .== "NY", false), :]
    cap = Dict(zip(plants.eia_id, Float64.(plants.nameplate_capacity)))
    w = CSV.read(weekly_path, DataFrame; types=Dict(:datetime => String, :plant => String))
    w = w[haskey.(Ref(cap), w.eia_id), :]
    w.start = Date.(first.(w.datetime, 10))
    w.cf = clamp.(w.p_avg ./ [cap[i] for i in w.eia_id], 0, 1)
    return Dict(String(g.plant[1]) => sort(g[:, [:start, :cf]], :start) for g in groupby(w, :plant))
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root = a["data-root"]
    years = climate_years(study, CLIMATE, a["years"])
    out = series_dir(root, CLIMATE, "shared")
    mkpath(out)
    units = hydro_units(root, study)
    weeks = godeeep_weeks(a["godeeep-weekly"], a["godeeep-plants"])
    calendar = DateTime(2019, 1, 1):Hour(1):DateTime(2019, 12, 31, 23)
    stamps = Dates.format.(calendar, dateformat"yyyy-mm-dd HH:MM:SS")
    means = DataFrame(year=Int[])
    for name in units.Name
        means[!, name] = Float64[]
    end
    for y in years
        path = joinpath(out, "hydro_$y.csv")
        !a["force"] && isfile(path) && continue
        days = [Date(y, month(t), day(t)) for t in calendar]
        cols = Vector{Vector{Float64}}()
        periods = Pair{String, Vector{Int}}[]
        for u in eachrow(units)
            if haskey(LIU, u.plant)
                file = "$(LIU[u.plant])_$y.csv"
                f = CSV.read(joinpath(a["liu-dir"], file), DataFrame)
                nrow(f) == 8760 || error("$file has $(nrow(f)) hours, not 8760")
                push!(cols, circshift(Float64.(f.HydroPower), UTC_SHIFT) ./ u.Pmax)
                push!(periods, u.Name => circshift(liu_periods(f, file), UTC_SHIFT))
            else
                haskey(weeks, u.plant) || error("GODEEEP has no New York plant named $(u.plant)")
                x = weeks[u.plant]
                k = searchsortedlast.(Ref(x.start), days)
                any(==(0), k) && error("$(u.plant): GODEEEP starts after $y-01-01")
                push!(cols, x.cf[k])
            end
        end
        open(path, "w") do io
            println(io, join(["datetime"; units.Name], ","))
            for i in eachindex(stamps)
                print(io, stamps[i])
                for c in cols
                    @printf(io, ",%.5f", c[i])
                end
                println(io)
            end
        end
        open(joinpath(out, "hydro_periods_$y.csv"), "w") do io
            println(io, join(["datetime"; first.(periods)], ","))
            for i in eachindex(stamps)
                println(io, join([stamps[i]; [p[i] for p in last.(periods)]], ","))
            end
        end
        push!(means, [y; mean.(cols)])
    end
    if nrow(means) == 0
        println("hydro: every year's file exists")
    else
        println("hydro: wrote $(nrow(means)) years to $out; mean capacity factor by unit over them: " *
                join(["$n $(round(mean(means[!, n]); digits=3))" for n in units.Name], ", "))
    end
end

main(ARGS)
