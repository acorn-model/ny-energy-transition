# Hourly capacity factors of ACORN's six New York hydro units and of the hydro in New England and PJM, in files for
# each weather year, from two hydropower data sets, for the historical climate and for TGW's future experiments
# (data/hydro/README.md gives the sources and the files expected).
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/hydro/hydro.jl --data-root <data root> --liu-dir <folder> \
#       --godeeep-weekly <weekly Parquet or CSV file> --godeeep-plants <plant CSV> [--climate historical] \
#       [--godeeep-hist <file>] [--liu-scenarios <folder>] [--warming <CSV>] [--years 1982-2019] [--force]
#
# Inputs: the units in config/gen/hydro_config.csv of the least-cost run of study.toml's [runs] reference_policy
# (cp_rng/lc; every built run of every policy must have the same hydro units); Liu et al.'s (2025) hourly output of
# Niagara and St. Lawrence, RMN_<year>.csv and STL_<year>.csv in --liu-dir; GODEEEP-hydro v1.2.0's plant table and its
# weekly output by plant for the climate (hist_weekly.parquet for the historical climate, <scenario>_weekly.parquet for
# a future one). hydro.jl checks that the historical file's scenario is named "hist", as in version 1.2.0 only. For a
# future climate, study.toml's [hydro] future_large chooses how Niagara and St. Lawrence change, and with it the further
# inputs:
# - "godeeep": GODEEEP's historical weekly output as well (--godeeep-hist);
# - "liu": Liu et al.'s scenario runs (--liu-scenarios) and the warming of each TGW experiment (--warming, by default
#   data/hydro/tgw_great_lakes_warming.csv, which workflow/hydro/warming.jl writes).
#
# Writes to <data root>/time_series/<climate>/shared/:
# - hydro_<year>.csv: a datetime column (ACORN's 8,760 hours of a 2019 calendar, UTC; in a leap year the GODEEEP units
#   skip 29 February, and the Liu units take the file's 8,760 hours in order, as Liu et al.'s files leave out
#   29 February), then one column per unit, with 5 decimals;
# - hydro_periods_<year>.csv: the same datetime column, then, for the two Liu units, the quarter-month (1-48) of each
#   hour, for ACORN's hydro_energy_periods option. Liu et al.'s output is constant within each quarter-month, and ACORN
#   holds each unit to the quarter-month's energy, which it may produce in any of the period's hours;
# - hydro_regions_<year>.csv: the same datetime column, then ISONE, PJM_East and PJM_Rest, the capacity factor of each
#   neighboring region's hydro plants, for cf_neighbors.jl: GODEEEP's weekly mean output of the plants it assigns to
#   ISO-NE and PJM, summed over the region and divided by their nameplate capacity. PJM's plants go to PJM_East or
#   PJM_Rest by state and coordinates (pjm_region, in pjm.jl). For a future climate they come from the scenario's
#   weekly file, as the other GODEEEP units' do.
# The units' columns of hydro_<year>.csv:
# - hydro_00 (Robert Moses Niagara) and hydro_03 (Robert Moses - St. Lawrence): Liu et al.'s hourly output divided by
#   the unit's Pmax, shifted 5 hours from local standard time (hour ending) to UTC; the year's last 5 hours wrap to
#   its start. It is not capped at 1: Liu et al.'s St. Lawrence output exceeds the 838 MW of hydro_config.csv in some
#   quarter-months, and ACORN raises the unit's Pmax to its largest quarter-month mean;
# - the other units: GODEEEP's weekly mean output of the New York plant named in hydro_config.csv divided by its
#   nameplate capacity, at most 1, constant within each GODEEEP week. GODEEEP gives the year's last day (the last two in
#   a leap year) as a separate week; hydro.jl leaves it out and uses the output of the week before.
#
# A future climate's year y is TGW's historical weather of year h = 1980 + (y - <first year of its experiment>), with
# the experiment's warming (each TGW future experiment repeats 1980-2019). For it:
# - the GODEEEP units take GODEEEP's projection for the experiment's scenario (rcp45cooler, ...) in year y itself;
# - the two Liu units take year h's hourly output, with each quarter-month's output multiplied by a ratio that is
#   constant within the quarter-month (a delta method), so the output stays constant within each quarter-month. The
#   output is capped at the plant's highest output in Liu et al.'s files of 1980-2019. The ratio is one of:
#   - "godeeep": GODEEEP's energy at the plant in the quarter-month's calendar month of year y (the scenario's file),
#     divided by its energy in the same month of year h (the historical file), with each week's mean output spread
#     over the week's days. The ratio is monthly because GODEEEP's weekly output at Niagara is 0 MW in some weeks,
#     which makes weekly and quarter-month ratios zero or infinite;
#   - "liu": the ratio of Liu et al.'s scenario runs to their historical run for year h and the quarter-month. The
#     scenarios are those whose temperature change is within [hydro] liu_window of the experiment's warming; if none
#     is, as for a warming above Liu et al.'s warmest scenario, those within liu_window of the nearest scenario's,
#     and the series is marked as an extrapolation. shared/ takes the median ratio over the scenarios; hydro_low/ and
#     hydro_high/ take the ratios of the single scenario whose energy over 1980-2019 (both plants together) is the
#     lowest and the highest of them, and hold hydro_<year>.csv and hydro_periods_<year>.csv as shared/ does. Liu et
#     al.'s scenarios change precipitation as well as temperature, but their files give only the temperature change,
#     so the match is on temperature alone.
# Each folder's hydro_delta.csv gives, for each experiment, the method, its source (GODEEEP's scenario or Liu et al.'s
# scenario numbers) and the two plants' energy ratio, before the cap, over the years named in its ratio_years column.
#
# A year whose hydro_<year>.csv and hydro_regions_<year>.csv both exist is skipped, unless --force is given. hydro.jl
# stops if shared/ holds series written by the other method, unless --force is given.

using CSV
using DataFrames
using Dates
using Parquet2
using Printf
using Statistics

include(joinpath(@__DIR__, "..", "study.jl"))
include(joinpath(@__DIR__, "..", "pjm.jl"))

"""Liu et al.'s file prefix of each of the two large plants."""
const LIU = Dict("Robert Moses Niagara" => "RMN", "Robert Moses - St. Lawrence" => "STL")
"""The column of each large plant in Liu et al.'s scenario files."""
const LIU_SCENARIO_COLUMN = Dict("Robert Moses Niagara" => "nypaNiagaraEnergy",
                                 "Robert Moses - St. Lawrence" => "nypaMosesSaundersEnergy")
const HISTORICAL = "historical"
const SHORT_WEEK = 365                                  # day of the year on which GODEEEP's 53rd week starts
const GODEEEP_HIST = "hist"                             # version 1.2.0's name of its historical scenario
const METHODS = ("godeeep", "liu")                      # study.toml's [hydro] future_large
const TGW_FIRST_YEAR = 1980                             # the first year of TGW's historical experiment
const RANK_YEARS = 1980:2019                            # the years over which hydro_low and hydro_high are chosen
const NEIGHBOR_REGIONS = ["ISONE", "PJM_East", "PJM_Rest"]          # hydro_regions_<year>.csv's columns
const CAP_YEARS = 1980:2019                             # years of Liu et al.'s files: their highest output is the cap
const UTC_SHIFT = 5                                     # local hour ending 01:00 is 05:00-06:00 UTC
const LIU_VARIANTS = ("median" => "shared", "low" => "hydro_low", "high" => "hydro_high")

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
        "--godeeep-weekly"
            required = true
            help = "GODEEEP's weekly output by plant (for a future climate, its scenario's file)"
        "--godeeep-hist"
            help = "for a future climate with future_large = \"godeeep\": GODEEEP's historical weekly output"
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

"""The hydro units of the reference policy's least-cost run, after checking that every built run has the same ones."""
function hydro_units(root, study)
    reference = reference_lc(study)
    path = joinpath(root, "runs", reference, "config", "gen", "hydro_config.csv")
    isfile(path) || error("no $path: run workflow/runs/build_runs.jl first")
    units = CSV.read(path, DataFrame; types=Dict(:plant => String, :Name => String))
    key = select(units, :Name, :plant, :Pmax)
    for run in study_runs(study)
        path = joinpath(root, "runs", run, "config", "gen", "hydro_config.csv")
        isfile(path) || continue
        other = CSV.read(path, DataFrame; types=Dict(:plant => String, :Name => String))
        select(other, :Name, :plant, :Pmax) == key ||
            error("$run's hydro units differ from $reference's; the shared series assume one set")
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

"""
The output of each New York plant, by plant name, from GODEEEP's weekly table `w` (columns start, the week's first day;
mw, its mean output; and cf, mw over the nameplate capacity, from 0 to 1), and the table's scenarios. GODEEEP counts
weeks from 1 January, so the 53rd week of a year has only one or two days, in which most plants run at their maximum.
That week is left out, and its days take the output of the week before (week_index).
"""
function godeeep_weeks(w, plants_path)
    plants = CSV.read(plants_path, DataFrame; types=Dict(:plant => String, :state => String))
    plants = plants[coalesce.(plants.state .== "NY", false), :]
    cap = Dict(zip(plants.eia_id, Float64.(plants.nameplate_capacity)))
    scenarios = sort(unique(String.(w.scenario)))
    w = w[haskey.(Ref(cap), w.eia_id) .& (dayofyear.(w.datetime) .< SHORT_WEEK), :]
    w.start = w.datetime
    w.mw = Float64.(w.p_avg)
    w.cf = clamp.(w.mw ./ [cap[i] for i in w.eia_id], 0, 1)
    weeks = Dict(String(g.plant[1]) => sort(g[:, [:start, :mw, :cf]], :start) for g in groupby(w, :plant))
    return weeks, scenarios
end

"""
The weekly capacity factor of the hydro in each region of ISO-NE and PJM, by region, from GODEEEP's weekly table `w`
(columns start, the week's first day, and cf, the plants' summed mean output over their summed nameplate capacity, from
0 to 1). A region's plants are those of its balancing authority in GODEEEP's plant table. The 53rd week is left out, as
in godeeep_weeks.
"""
function region_weeks(w, plants_path)
    plants = CSV.read(plants_path, DataFrame; types=Dict(:plant => String, :state => String, :ba => String))
    plants = plants[in.(coalesce.(plants.ba, ""), Ref(("ISNE", "PJM"))), :]
    region = Dict(p.eia_id => p.ba == "ISNE" ? "ISONE" : pjm_region(p.state, p.lat, p.lon) for p in eachrow(plants))
    cap = Dict(zip(plants.eia_id, Float64.(plants.nameplate_capacity)))
    w = w[haskey.(Ref(cap), w.eia_id) .& (dayofyear.(w.datetime) .< SHORT_WEEK), :]
    rows = DataFrame(region=[region[i] for i in w.eia_id], start=w.datetime, cap=[cap[i] for i in w.eia_id])
    rows.mw = clamp.(Float64.(w.p_avg), 0, rows.cap)
    weeks = Dict{String, DataFrame}()
    for r in NEIGHBOR_REGIONS
        x = combine(groupby(rows[rows.region .== r, :], :start; sort=true), nrow => :n, :mw => sum => :mw,
                    :cap => sum => :cap)
        n = count(==(r), values(region))
        n > 0 && all(==(n), x.n) || error("GODEEEP's weekly file lacks some weeks of $r's $n plants")
        weeks[r] = DataFrame(start=x.start, cf=x.mw ./ x.cap)
    end
    return weeks
end

"""The index of each day's GODEEEP week in `x`, after checking that the weeks cover the days."""
function week_index(x, plant, days)
    k = searchsortedlast.(Ref(x.start), days)
    any(==(0), k) && error("$plant: GODEEEP starts after $(first(days))")
    last(x.start) < last(days) - Day(8) && error("$plant: GODEEEP ends before $(last(days) - Day(8))")
    return k
end

"""GODEEEP's energy (MWh) at one plant in month m of year y, each week's mean output spread over the week's days."""
function godeeep_month_energy(x, plant, y, m)
    days = Date(y, m, 1):Day(1):lastdayofmonth(Date(y, m, 1))
    return 24 * sum(x.mw[week_index(x, plant, days)])
end

"""
GODEEEP's monthly energy at one plant in a future scenario (`fut`) and in its historical run (`hist`): a Dict from
(historical year h, month) to (energy in year h + offset of `fut`, energy in year h of `hist`).
"""
function godeeep_months(fut, hist, plant, hs, offset)
    e = Dict{Tuple{Int, Int}, Tuple{Float64, Float64}}()
    for h in hs, m in 1:12
        e0 = godeeep_month_energy(hist, plant, h, m)
        e0 > 0 || error("$plant: GODEEEP's historical energy in $h-$m is 0, so its change is undefined")
        e[(h, m)] = (godeeep_month_energy(fut, plant, h + offset, m), e0)
    end
    return e
end

"""Stop if shared/ holds series of `climate` written by another method, unless `force`."""
function check_method(root, climate, method, force)
    path = joinpath(series_dir(root, climate, "shared"), "hydro_delta.csv")
    isfile(path) || return
    old = CSV.read(path, DataFrame)
    previous = "method" in names(old) ? unique(String.(old.method)) : ["liu"]
    previous == [method] && return
    force || error("$(dirname(path)) holds series written with future_large = $(join(previous, ", ")); rerun with " *
                   "--force to rewrite them with $method")
    if method != "liu"
        for folder in ("hydro_low", "hydro_high")
            isdir(series_dir(root, climate, folder)) &&
                @warn "$(series_dir(root, climate, folder)) holds Liu et al. series, which $method does not rewrite"
        end
    end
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

"""The highest hourly output (MW) of a large plant in Liu et al.'s files of `years`: the cap in a future climate."""
highest_output(dir, plant, years) =
    maximum(y -> maximum(CSV.read(joinpath(dir, "$(LIU[plant])_$y.csv"), DataFrame).HydroPower), years)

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

"""Write capacity factors with 5 decimals: a datetime column, then one column per name."""
function write_cf(path, stamps, names_, cols)
    open(path, "w") do io
        println(io, join(["datetime"; names_], ","))
        for i in eachindex(stamps)
            print(io, stamps[i])
            for c in cols
                @printf(io, ",%.5f", c[i])
            end
            println(io)
        end
    end
end

function write_year(out, y, stamps, names_, cols, periods)
    mkpath(out)
    write_cf(joinpath(out, "hydro_$y.csv"), stamps, names_, cols)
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
    weekly = read_godeeep_weekly(a["godeeep-weekly"])
    weeks, found = godeeep_weeks(weekly, a["godeeep-plants"])
    regions = region_weeks(weekly, a["godeeep-plants"])
    calendar = DateTime(2019, 1, 1):Hour(1):DateTime(2019, 12, 31, 23)
    stamps = Dates.format.(calendar, dateformat"yyyy-mm-dd HH:MM:SS")

    method = future ? get(get(study, "hydro", Dict()), "future_large", "") : HISTORICAL
    future && !(method in METHODS) &&
        error("study.toml: [hydro] future_large must be one of $(join(METHODS, ", ")), not \"$method\"")
    hist_check(path, f) = f == [GODEEEP_HIST] ||
        error("$path: its scenario is $(join(f, ", ")), not \"$GODEEEP_HIST\"; the historical series need GODEEEP " *
              "v1.2.0's hist_weekly.parquet, the version of the future scenarios")
    future || hist_check(a["godeeep-weekly"], found)

    # For a future climate: each experiment's delta for Niagara and St. Lawrence, by output folder.
    folders = method == "liu" ? last.(LIU_VARIANTS) : ("shared",)
    deltas = Dict{Tuple{String, String, String}, Function}()       # (experiment, plant, folder) => delta
    applied = Dict(p => zeros(3) for p in keys(LIU))     # energy: shared/'s series, before the cap, historical years
    highest = Dict{String, Float64}()                               # plant => the cap, MW
    if future
        experiments = climate_table(study, climate)["experiments"]
        for e in experiments
            scenario_name(e) in found ||
                error("$(a["godeeep-weekly"]) has no rows of GODEEEP scenario $(scenario_name(e)) (it has " *
                      "$(join(found, ", ")))")
        end
        check_method(root, climate, method, a["force"])
        for p in keys(LIU)
            highest[p] = highest_output(a["liu-dir"], p, CAP_YEARS)
        end
        wdict = Dict{String, Float64}()
        if isfile(a["warming"])
            warming = CSV.read(a["warming"], DataFrame; types=Dict(:experiment => String))
            wdict = Dict(zip(warming.experiment, Float64.(warming.warming_c)))
        end
        provenance = DataFrame(experiment=String[], method=String[], folder=String[], source=String[],
                               warming_c=Union{Missing, Float64}[], extrapolation=Bool[], ratio_years=String[],
                               niagara_ratio=Float64[], st_lawrence_ratio=Float64[])
        ratio_of(rs) = (round(rs["Robert Moses Niagara"]; digits=4), round(rs["Robert Moses - St. Lawrence"]; digits=4))
        if method == "godeeep"
            a["godeeep-hist"] === nothing && error("future_large = \"godeeep\" needs --godeeep-hist")
            hist, hfound = godeeep_weeks(read_godeeep_weekly(a["godeeep-hist"]), a["godeeep-plants"])
            hist_check(a["godeeep-hist"], hfound)
            climate_all = climate_years(study, climate, nothing)
            for e in experiments
                offset = first_year(e) - TGW_FIRST_YEAR
                ys = filter(y -> experiment(study, climate, y) == e, climate_all)
                hs = sort(union(ys, filter(y -> experiment(study, climate, y) == e, years)) .- offset)
                rs = Dict{String, Float64}()
                for p in keys(LIU)
                    haskey(weeks, p) && haskey(hist, p) || error("GODEEEP has no New York plant named $p")
                    en = godeeep_months(weeks[p], hist[p], p, hs, offset)
                    deltas[(e, p, "shared")] = (h, q) -> (v = en[(h, (q - 1) ÷ 4 + 1)]; v[1] / v[2])
                    rs[p] = sum(en[(y - offset, m)][1] for y in ys, m in 1:12) /
                            sum(en[(y - offset, m)][2] for y in ys, m in 1:12)
                end
                span = "$(first(ys) - offset)-$(last(ys) - offset)"
                push!(provenance, (e, method, "shared", scenario_name(e), get(wdict, e, missing), false, span,
                                   ratio_of(rs)...))
                println("hydro: $e, GODEEEP $(scenario_name(e)); energy ratio of years $(first(ys))-$(last(ys)) to " *
                        "$span: Niagara $(provenance.niagara_ratio[end]), St. Lawrence " *
                        "$(provenance.st_lawrence_ratio[end])")
            end
        else
            a["liu-scenarios"] === nothing && error("future_large = \"liu\" needs --liu-scenarios")
            window = Float64(study["hydro"]["liu_window"])
            dT = liu_warming(a["liu-scenarios"])
            runs = Dict(p => liu_scenario_runs(a["liu-scenarios"], LIU_SCENARIO_COLUMN[p]) for p in keys(LIU))
            for e in experiments
                haskey(wdict, e) || error("$(a["warming"]) gives no warming for $e")
                ks, extrap = matched_scenarios(dT, wdict[e], window)
                ratio = scenario_energy_ratio(runs, ks, RANK_YEARS)
                low, high = ks[argmin(ratio)], ks[argmax(ratio)]
                extrap && @warn "$e: warming $(wdict[e]) C is outside Liu et al.'s scenarios " *
                                "($(join(round.(extrema(values(dT)); digits=2), " to ")) C); using the scenarios " *
                                "within $window C of the nearest, an extrapolation"
                for ((variant, folder), how) in zip(LIU_VARIANTS, (:median, low, high))
                    rs = Dict{String, Float64}()
                    for p in keys(LIU)
                        d = delta(runs[p], ks, how)
                        deltas[(e, p, folder)] = d
                        rs[p] = sum(runs[p][(y, q)][1] * d(y, q) for y in RANK_YEARS, q in 1:48) /
                                sum(runs[p][(y, q)][1] for y in RANK_YEARS, q in 1:48)
                    end
                    push!(provenance, (e, method, folder, join(how isa Integer ? [how] : ks, " "), wdict[e], extrap,
                                       "$(first(RANK_YEARS))-$(last(RANK_YEARS))", ratio_of(rs)...))
                end
                n, pv = nrow(provenance), provenance
                println("hydro: $e, warming $(wdict[e]) C, $(length(ks)) scenarios" *
                        "$(extrap ? " (extrapolation)" : ""); energy ratio over $(pv.ratio_years[n]): " *
                        join(["$v Niagara $(pv.niagara_ratio[i]), St. Lawrence " *
                              "$(pv.st_lawrence_ratio[i])" for (i, v) in zip(n-2:n, first.(LIU_VARIANTS))], "; "))
            end
        end
        for folder in folders
            out = series_dir(root, climate, folder)
            mkpath(out)
            CSV.write(joinpath(out, "hydro_delta.csv"), provenance[provenance.folder .== folder, :])
        end
    end

    region_means = DataFrame([:year => Int[]; [Symbol(r) => Float64[] for r in NEIGHBOR_REGIONS]])
    means = DataFrame(year=Int[])
    for name in units.Name
        means[!, name] = Float64[]
    end
    for y in years
        shared = series_dir(root, climate, "shared")
        region_path = joinpath(shared, "hydro_regions_$y.csv")
        !a["force"] && isfile(joinpath(shared, "hydro_$y.csv")) && isfile(region_path) && continue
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
                small[u.plant] = x.cf[week_index(x, u.plant, days)]
            end
        end
        for folder in folders
            cols = Vector{Vector{Float64}}()
            periods = Pair{String, Vector{Int}}[]
            for u in eachrow(units)
                if haskey(LIU, u.plant)
                    mw, q = large[u.plant]
                    if future
                        d = deltas[(e, u.plant, folder)]
                        # the last row (1 January of the next year) is in the year's quarter-month 48
                        scaled = mw .* [d(h, qi) for qi in q]
                        capped = min.(scaled, highest[u.plant])
                        folder == "shared" && (applied[u.plant] .+= sum.((capped, scaled, mw)))
                        mw = capped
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
        cf = [x.cf[week_index(x, r, days)] for (r, x) in ((r, regions[r]) for r in NEIGHBOR_REGIONS)]
        write_cf(region_path, stamps, NEIGHBOR_REGIONS, cf)
        push!(region_means, [y; mean.(cf)])
    end
    if nrow(means) == 0
        println("hydro: every year's file exists")
    else
        println("hydro: wrote $(nrow(means)) years of $climate to $(series_dir(root, climate)) " *
                "($(join(string.(folders, "/"), ", "))); mean capacity factor by unit over them (shared/): " *
                join(["$n $(round(mean(means[!, n]); digits=3))" for n in units.Name], ", ") * "; by region " *
                join(["$r $(round(mean(region_means[!, r]); digits=3))" for r in NEIGHBOR_REGIONS], ", "))
        future && println("hydro: energy of shared/'s series over these years relative to the historical years': " *
                          join(["$p $(round(v[1] / v[3]; digits=4)) ($(round(v[2] / v[3]; digits=4)) before the cap " *
                                "at $(round(Int, highest[p])) MW)" for (p, v) in sort(collect(applied))], ", "))
    end
end

main(ARGS)
