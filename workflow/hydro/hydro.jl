# Hourly capacity factors of ACORN's six New York hydro units, one file per weather year, from two hydropower data sets,
# for the historical climate and for TGW's future experiments (data/hydro/README.md gives the sources and the files
# expected).
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/hydro/hydro.jl --data-root <data root> --liu-dir <folder> \
#       --godeeep-weekly <weekly Parquet or CSV file> --godeeep-plants <plant CSV> [--climate historical] \
#       [--liu-scenarios <folder>] [--warming <CSV>] [--window 0.25] [--years 1982-2019] [--force]
#
# Inputs: the units in the least-cost run's config/gen/hydro_config.csv (every built run must have the same hydro
# units); Liu et al. (2025)'s hourly output of Niagara and St. Lawrence, RMN_<year>.csv and STL_<year>.csv in
# --liu-dir; GODEEEP's weekly output by plant and its plant table. For a future climate, also Liu et al.'s scenario
# runs (--liu-scenarios) and the warming of each TGW experiment (--warming, by default
# data/hydro/tgw_great_lakes_warming.csv, which workflow/hydro/warming.jl writes).
#
# Writes to <data root>/time_series/<climate>/shared/:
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
#
# A future climate's year y is TGW's historical weather of year 1980 + (y - <first year of its experiment>), with the
# experiment's warming (TGW's 2020-2059 experiments repeat 1980-2019). For it:
# - the two Liu units take that historical year's hourly output, with each quarter-month's output multiplied by the
#   ratio of Liu et al.'s scenario runs to their historical run for the same year and quarter-month (a delta method).
#   The scenarios are those whose temperature change is within --window of the experiment's warming; if none is, as
#   for a warming above Liu et al.'s warmest scenario, those within --window of the nearest scenario's, and the
#   series is marked as an extrapolation. shared/ takes the median ratio over the scenarios, in each year and
#   quarter-month; hydro_low/ and hydro_high/ take the ratios of the single scenario whose energy over 1980-2019 (both
#   plants together) is the lowest and the highest of them. Liu et al.'s scenarios change precipitation as well as
#   temperature, but their files give only the temperature change, so the match is on temperature alone;
# - the GODEEEP units take GODEEEP's projection for the experiment's scenario (rcp45cooler, ...) in year y itself,
#   so --godeeep-weekly must be that scenario's weekly file.
# hydro_low/ and hydro_high/ hold hydro_<year>.csv and hydro_periods_<year>.csv as shared/ does, and each of the three
# folders holds a hydro_delta.csv that lists the scenarios used for each experiment.
#
# Years whose file exists are skipped, unless --force is given.

using CSV
using DataFrames
using Dates
using Parquet2
using Printf
using Statistics

include(joinpath(@__DIR__, "..", "study.jl"))

"""Liu et al.'s file prefix of each of the two large plants."""
const LIU = Dict("Robert Moses Niagara" => "RMN", "Robert Moses - St. Lawrence" => "STL")
"""The column of each large plant in Liu et al.'s scenario files."""
const LIU_SCENARIO_COLUMN = Dict("Robert Moses Niagara" => "nypaNiagaraEnergy",
                                 "Robert Moses - St. Lawrence" => "nypaMosesSaundersEnergy")
const HISTORICAL = "historical"
const TGW_FIRST_YEAR = 1980                             # the first year of TGW's historical experiment
const RANK_YEARS = 1980:2019                            # the years over which hydro_low and hydro_high are chosen
const UTC_SHIFT = 5                                     # local hour ending 01:00 is 05:00-06:00 UTC
const VARIANTS = ("median" => "shared", "low" => "hydro_low", "high" => "hydro_high")

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="Hydro capacity factors for ACORN's New York hydro units"))
    @add_arg_table! s begin
        "--climate"
            default = HISTORICAL
            help = "the climate (a key of study.toml's [climates])"
        "--liu-dir"
            required = true
            help = "folder of Liu et al.'s RMN_<year>.csv and STL_<year>.csv"
        "--liu-scenarios"
            help = "for a future climate: folder of Liu et al.'s nypaNiagaraEnergy.climate.change.csv, " *
                   "nypaMosesSaundersEnergy.climate.change.csv and temperature.changes.csv"
        "--warming"
            default = joinpath(REPO, "data", "hydro", "tgw_great_lakes_warming.csv")
            help = "for a future climate: each TGW experiment's warming (columns experiment, warming_c)"
        "--window"
            arg_type = Float64
            default = 0.25
            help = "for a future climate: the largest difference (degrees C) between a scenario's temperature " *
                   "change and the experiment's warming"
        "--godeeep-weekly"
            required = true
            help = "GODEEEP's weekly output by plant (for a future climate, its scenario's file)"
        "--godeeep-plants"
            required = true
            help = "GODEEEP's plant table"
        "--years"
            help = "weather years (default: the climate's)"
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

"""
GODEEEP's weekly table (columns datetime, eia_id, plant, p_avg and scenario) from a Parquet file (version 1.2.0) or a
CSV file (earlier versions), with `datetime` as a Date.
"""
function read_godeeep_weekly(path)
    cols = ["datetime", "eia_id", "plant", "p_avg", "scenario"]
    w = endswith(lowercase(path), ".parquet") ? select(DataFrame(Parquet2.Dataset(path); copycols=false), cols) :
        CSV.read(path, DataFrame; select=cols, types=Dict(:datetime => String, :plant => String, :scenario => String))
    w.datetime = [d isa AbstractString ? Date(first(d, 10)) : Date(d) for d in w.datetime]
    return w
end

"""GODEEEP's weekly capacity factor (week start, cf) of each New York plant, by plant name, and the file's scenarios."""
function godeeep_weeks(weekly_path, plants_path)
    plants = CSV.read(plants_path, DataFrame; types=Dict(:plant => String, :state => String))
    plants = plants[coalesce.(plants.state .== "NY", false), :]
    cap = Dict(zip(plants.eia_id, Float64.(plants.nameplate_capacity)))
    w = read_godeeep_weekly(weekly_path)
    scenarios = sort(unique(String.(w.scenario)))
    w = w[haskey.(Ref(cap), w.eia_id), :]
    w.start = w.datetime
    w.cf = clamp.(w.p_avg ./ [cap[i] for i in w.eia_id], 0, 1)
    weeks = Dict(String(g.plant[1]) => sort(g[:, [:start, :cf]], :start) for g in groupby(w, :plant))
    return weeks, scenarios
end

"""
Liu et al.'s runs of one plant, as a Dict from (year, quarter-month) to the quarter-month's energy in each run: the
historical run (scenario 0) first, then scenarios 1, 2, ... as the file numbers them.
"""
function liu_scenario_runs(dir, column)
    file = joinpath(dir, "$column.climate.change.csv")
    f = CSV.read(file, DataFrame)
    cols = [column; ["$column.$k" for k in 1:(ncol(f) - 4)]]
    all(c -> c in names(f), cols) || error("$file: expected the columns $column and $column.1, $column.2, ...")
    sort(unique(f.QM)) == 1:48 || error("$file: QM should run from 1 to 48 in each year")
    return Dict((Int(r.Year), Int(r.QM)) => Float64[r[c] for c in cols] for r in eachrow(f))
end

"""Liu et al.'s temperature change by scenario number (temperature.changes.csv)."""
function liu_warming(dir)
    t = CSV.read(joinpath(dir, "temperature.changes.csv"), DataFrame)
    return Dict(Int(r.scenario) => Float64(r.temperature_change_deg_C) for r in eachrow(t))
end

"""
The scenarios whose temperature change is within `window` of `warming`, sorted, and whether the match is an
extrapolation (no scenario within `window`, so the scenarios within `window` of the nearest one are taken).
"""
function matched_scenarios(dT::Dict{Int, Float64}, warming, window)
    near(t0) = sort([k for (k, t) in dT if abs(t - t0) <= window])
    ks = near(warming)
    isempty(ks) || return ks, false
    lo, hi = extrema(values(dT))
    lo <= warming <= hi && error("no Liu et al. scenario within $window C of $warming C; widen --window")
    return near(warming > hi ? hi : lo), true
end

"""The ratio of each scenario's energy to the historical run's over `years`, both plants together."""
function scenario_energy_ratio(runs, ks, years)
    num, den = zeros(length(ks)), 0.0
    for r in values(runs), y in years, q in 1:48
        v = r[(y, q)]
        num .+= v[ks .+ 1]
        den += v[1]
    end
    return num ./ den
end

"""
For one plant, a function (historical year, quarter-month) -> multiplier, for the median over `ks` or a single
scenario.
"""
function delta(run, ks, how)
    return function (y, q)
        v = run[(y, q)]
        how isa Integer && return v[how + 1] / v[1]
        return median(v[ks .+ 1] ./ v[1])
    end
end

"""The first year of a TGW experiment, from the _<first>_<last> ending of its name."""
first_year(experiment) = parse(Int, match(r"_(\d{4})_\d{4}$", experiment)[1])

"""The TGW scenario of an experiment (rcp45cooler_2020_2059 -> rcp45cooler)."""
scenario_name(experiment) = replace(experiment, r"_\d{4}_\d{4}$" => "")

function write_year(out, y, stamps, names_, cols, periods)
    mkpath(out)
    open(joinpath(out, "hydro_$y.csv"), "w") do io
        println(io, join(["datetime"; names_], ","))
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
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    future = climate != HISTORICAL
    years = climate_years(study, climate, a["years"])
    units = hydro_units(root, study)
    weeks, found = godeeep_weeks(a["godeeep-weekly"], a["godeeep-plants"])
    calendar = DateTime(2019, 1, 1):Hour(1):DateTime(2019, 12, 31, 23)
    stamps = Dates.format.(calendar, dateformat"yyyy-mm-dd HH:MM:SS")

    # For a future climate: Liu et al.'s scenario runs, each experiment's scenarios and the three variants' deltas.
    variants = future ? VARIANTS : ("historical" => "shared",)
    deltas = Dict{Tuple{String, String, String}, Function}()       # (experiment, plant, variant) => delta
    if future
        a["liu-scenarios"] === nothing && error("a future climate needs --liu-scenarios")
        dT = liu_warming(a["liu-scenarios"])
        warming = CSV.read(a["warming"], DataFrame; types=Dict(:experiment => String))
        wdict = Dict(zip(warming.experiment, Float64.(warming.warming_c)))
        runs = Dict(p => liu_scenario_runs(a["liu-scenarios"], LIU_SCENARIO_COLUMN[p]) for p in keys(LIU))
        experiments = climate_table(study, climate)["experiments"]
        for e in experiments
            scenario_name(e) in found ||
                error("$(a["godeeep-weekly"]) has no rows of GODEEEP scenario $(scenario_name(e)) (it has " *
                      "$(join(found, ", ")))")
        end
        provenance = DataFrame(experiment=String[], warming_c=Float64[], variant=String[], extrapolation=Bool[],
                               scenarios=String[], niagara_ratio=Float64[], st_lawrence_ratio=Float64[])
        for e in experiments
            haskey(wdict, e) || error("$(a["warming"]) gives no warming for $e")
            ks, extrap = matched_scenarios(dT, wdict[e], a["window"])
            ratio = scenario_energy_ratio(runs, ks, RANK_YEARS)
            low, high = ks[argmin(ratio)], ks[argmax(ratio)]
            extrap && @warn "$e: warming $(wdict[e]) C is outside Liu et al.'s scenarios " *
                            "($(join(round.(extrema(values(dT)); digits=2), " to ")) C); using the scenarios " *
                            "within $(a["window"]) C of the nearest, an extrapolation"
            for (variant, how) in ("median" => :median, "low" => low, "high" => high)
                rs = Dict{String, Float64}()
                for p in keys(LIU)
                    d = delta(runs[p], ks, how)
                    deltas[(e, p, variant)] = d
                    rs[p] = sum(runs[p][(y, q)][1] * d(y, q) for y in RANK_YEARS, q in 1:48) /
                            sum(runs[p][(y, q)][1] for y in RANK_YEARS, q in 1:48)
                end
                push!(provenance, (e, wdict[e], variant, extrap, join(how isa Integer ? [how] : ks, " "),
                                   round(rs["Robert Moses Niagara"]; digits=4),
                                   round(rs["Robert Moses - St. Lawrence"]; digits=4)))
            end
            println("hydro: $e, warming $(wdict[e]) C, $(length(ks)) scenarios$(extrap ? " (extrapolation)" : ""); " *
                    "energy ratio over $(first(RANK_YEARS))-$(last(RANK_YEARS)): " *
                    join(["$(v) Niagara $(provenance.niagara_ratio[i]), St. Lawrence $(provenance.st_lawrence_ratio[i])"
                          for (i, v) in zip(nrow(provenance)-2:nrow(provenance), ("median", "low", "high"))], "; "))
        end
        for (variant, folder) in VARIANTS
            out = series_dir(root, climate, folder)
            mkpath(out)
            CSV.write(joinpath(out, "hydro_delta.csv"), provenance[provenance.variant .== variant, :])
        end
    end

    means = DataFrame(year=Int[])
    for name in units.Name
        means[!, name] = Float64[]
    end
    for y in years
        main_path = joinpath(series_dir(root, climate, "shared"), "hydro_$y.csv")
        !a["force"] && isfile(main_path) && continue
        e = future ? experiment(study, climate, y) : ""
        h = future ? TGW_FIRST_YEAR + (y - first_year(e)) : y      # the historical weather year
        days = [Date(y, month(t), day(t)) for t in calendar]
        small = Dict{String, Vector{Float64}}()
        large = Dict{String, Tuple{Vector{Float64}, Vector{Int}}}()  # plant => (hourly MW, quarter-month), local
        for u in eachrow(units)
            if haskey(LIU, u.plant)
                file = "$(LIU[u.plant])_$h.csv"
                f = CSV.read(joinpath(a["liu-dir"], file), DataFrame)
                nrow(f) == 8760 || error("$file has $(nrow(f)) hours, not 8760")
                large[u.plant] = (Float64.(f.HydroPower), liu_periods(f, file))
            else
                haskey(weeks, u.plant) || error("GODEEEP has no New York plant named $(u.plant)")
                x = weeks[u.plant]
                k = searchsortedlast.(Ref(x.start), days)
                any(==(0), k) && error("$(u.plant): GODEEEP starts after $y-01-01")
                last(x.start) < last(days) - Day(7) && error("$(u.plant): GODEEEP ends before $y-12-24")
                small[u.plant] = x.cf[k]
            end
        end
        for (variant, folder) in variants
            cols = Vector{Vector{Float64}}()
            periods = Pair{String, Vector{Int}}[]
            for u in eachrow(units)
                if haskey(LIU, u.plant)
                    mw, q = large[u.plant]
                    if future
                        d = deltas[(e, u.plant, variant)]
                        # the last row (1 January of the next year) is in the year's quarter-month 48
                        mw = mw .* [d(h, qi) for qi in q]
                    end
                    push!(cols, circshift(mw, UTC_SHIFT) ./ u.Pmax)
                    push!(periods, u.Name => circshift(q, UTC_SHIFT))
                else
                    push!(cols, small[u.plant])
                end
            end
            write_year(series_dir(root, climate, folder), y, stamps, units.Name, cols, periods)
            folder == "shared" && push!(means, [y; mean.(cols)])
        end
    end
    if nrow(means) == 0
        println("hydro: every year's file exists")
    else
        println("hydro: wrote $(nrow(means)) years of $climate to $(series_dir(root, climate))" *
                "$(future ? " (shared/, hydro_low/, hydro_high/)" : ""); mean capacity factor by unit over them " *
                "(shared/): " * join(["$n $(round(mean(means[!, n]); digits=3))" for n in units.Name], ", "))
    end
end

main(ARGS)
