# Hourly schedules of Hydro-Québec's two ties into New York for one climate's weather years: zone D's ties at
# Châteauguay and Cedars (ACORN's Source_HQ_D_48) and CHPE into zone J (Source_HQ_J_81). They come from the model in
# data/ties/hq_schedule.toml (fitted by fit_hq_schedule.py; data/ties/README.md gives the data and the method), the
# settings in study.toml's [hq] and Montréal's daily mean temperature.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/ties/hq_schedule.jl --data-root <data root> \
#       (--extraction <extraction> | --temperature <daily table>) [--params data/ties/hq_schedule.toml] \
#       [--climate historical] [--years 2012-2013] [--force]
#
# The temperature comes from one of:
# - --extraction: extract_tgw_sites.jl's out directory, with a folder per TGW experiment. The script reads the 2 m
#   temperature (T2) of the extracted cell nearest [hq] site (Montréal-Trudeau airport, which sites.jl adds to the
#   site table) in the experiments of the climate and of [hq] level_climate, and stops if no cell is within 10 km. An
#   extraction from a table without the site lacks its cell; extract_tgw_sites.jl can then extract it alone, from a
#   one-row site table (name, latitude, longitude) into an out directory of its own, which --extraction then names.
#   From each day's mean the script subtracts TGW's bias in that month: its mean minus the airport's observed one in the
#   historical climate (data/ties/montreal_bias.csv, by montreal_bias.py). Every climate takes the same bias.
# - --temperature: CSV tables with columns date and t2m_c, each day's mean temperature (deg C), such as one built from
#   the airport's observations. Their days serve the weather years and the level years alike, and no bias is
#   subtracted.
# Each hour takes the mean temperature of its local day. Montréal and New York both keep Eastern time, and the model's
# months, days and hours are in Eastern prevailing time (`eastern`), as NYISO's hours are.
#
# Zone D: clamp(L + s, lo_mw, hi_mw), where s is the shape of the [hq] zone_d level (its month, its hour of the day in
# its season and its day's temperature response). The level L is solved once, by bisection, so that the mean over the
# standard hours of [hq] level_years of level_climate equals the level's energy over 8,760 hours. It is then held for
# every weather year and climate, so each year's net import depends on its weather.
#
# CHPE: its diurnal shape times a factor, capped at cap_mw. With [hq] chpe = "contract", the factor makes each season's
# mean (winter is November-April, summer May-October, within each weather year) the Bid Quantity over 8,760 hours.
# With "floor", summer's mean is floor_share of the Bid Quantity over the summer's hours; winter starts at the
# contract's level and loses whole days, coldest first, until January-April and November-December each average
# floor_share of the Bid Quantity over the winter's hours. With "temperature", each day of the contract's level is
# multiplied by the share that Québec still delivers at the day's temperature ([chpe.cold] in the model: `cold_share`);
# the energy withheld is not made up on other days.
#
# Writes <data root>/time_series/<climate>/ties/tie_schedule_<year>.csv: datetime (the year's 8,760 standard hours on
# ACORN's 2019 calendar, UTC, as in tie_limits_<year>.csv), then Source_HQ_D_48 and Source_HQ_J_81 in MW, positive
# into New York. A year whose file exists is skipped, unless --force is given.

using CSV
using DataFrames
using Dates
using Printf
using TOML

include(joinpath(@__DIR__, "..", "study.jl"))
include(joinpath(@__DIR__, "..", "weather", "tgw.jl"))

const PARAMS = joinpath(REPO, "data", "ties", "hq_schedule.toml")
const BIAS = joinpath(REPO, "data", "ties", "montreal_bias.csv")
const COLUMNS = ("Source_HQ_D_48", "Source_HQ_J_81")
const SITE_KM = 10.0
const ACORN_HOURS = DateTime(2019, 1, 1):Hour(1):DateTime(2019, 12, 31, 23)

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="Hourly schedules of Hydro-Québec's ties into New York"))
    @add_arg_table! s begin
        "--extraction"
            help = "extract_tgw_sites.jl's out directory (a folder per TGW experiment)"
        "--temperature"
            action = :append_arg
            help = "CSV table of daily mean temperature (columns date and t2m_c), in place of --extraction " *
                   "(repeatable)"
        "--params"
            default = PARAMS
            help = "the fitted model"
        "--climate"
            default = "historical"
        "--years"
            help = "weather years (default: the climate's)"
        "--force"
            action = :store_true
            help = "rewrite files that exist"
    end
    return parse_args(args, s)
end

sunday_from(d::Date) = tonext(x -> dayofweek(x) == Sunday, d; same=true)

"""
    eastern(t)

Eastern prevailing time (America/New_York) of the UTC time `t`, by the US rules for daylight time since 1976: from
2007, the second Sunday of March to the first Sunday of November; 1987-2006, the first Sunday of April to the last
Sunday of October; 1976-1986, the last Sunday of April to the last Sunday of October; changing at 02:00 local time.
"""
function eastern(t::DateTime)
    y = year(t)
    y >= 1976 || throw(ArgumentError("no daylight-time rule for $y"))
    on, off = y >= 2007 ? (sunday_from(Date(y, 3, 8)), sunday_from(Date(y, 11, 1))) :
              y >= 1987 ? (sunday_from(Date(y, 4, 1)), sunday_from(Date(y, 10, 25))) :
                          (sunday_from(Date(y, 4, 24)), sunday_from(Date(y, 10, 25)))
    daylight = DateTime(on) + Hour(7) <= t < DateTime(off) + Hour(6)
    return t - Hour(daylight ? 4 : 5)
end

"""Whether one of the climate's TGW experiments covers `year`."""
covers(study, climate, year) = any(climate_table(study, climate)["experiments"]) do e
    m = match(r"_(\d{4})_(\d{4})$", e)
    m !== nothing && parse(Int, m[1]) <= year <= parse(Int, m[2])
end

"""TGW's bias at the airport (deg C) by month, January to December."""
function monthly_bias(path)
    t = sort!(CSV.read(path, DataFrame), :month)
    t.month == 1:12 || error("$path needs one row for each month")
    return Float64.(t.bias_c)
end

"""
    tgw_temperatures(extraction, study, climate, years, site, bias)

Daily mean 2 m temperature (deg C) by Eastern day, Date => value, at the extracted cell nearest `site` (latitude,
longitude), less the month's `bias`, over the hours of `years` of the climate and of the year either side where its
experiments have them.
"""
function tgw_temperatures(extraction, study, climate, years, site, bias)
    sums = Dict{Date, Tuple{Float64, Int}}()
    cell_of = Dict{String, String}()
    for y in sort!(unique([years; years .- 1; years .+ 1]))
        covers(study, climate, y) || continue
        dir = joinpath(extraction, experiment(study, climate, y))
        file = joinpath(dir, "tgw_$y.arrow")
        if !isfile(file)
            y in years && error("no $file")
            continue
        end
        cell = get!(cell_of, dir) do
            c, km = nearest_cell(read_cells(dir), site...)
            km <= SITE_KM || error("the extraction in $dir has no cell within $SITE_KM km of study.toml's [hq] site " *
                                   "(the nearest, $c, is $(round(km; digits=1)) km away): extract TGW's weather at " *
                                   "the site, which sites.jl adds to the site table")
            c
        end
        w = weather_tables(file; cells=[cell])[cell]
        for (t, k) in zip(w.time, w.temperature)
            isfinite(k) || continue
            d = Date(eastern(t))
            s, n = get(sums, d, (0.0, 0))
            sums[d] = (s + k - 273.15, n + 1)
        end
    end
    return Dict(d => s / n - bias[month(d)] for (d, (s, n)) in sums)
end

"""Daily mean temperatures, Date => deg C, from CSV tables with columns date and t2m_c."""
function table_temperatures(paths)
    out = Dict{Date, Float64}()
    for p in paths
        t = CSV.read(p, DataFrame; select=[:date, :t2m_c], types=Dict(:date => Date, :t2m_c => Float64))
        for r in eachrow(t)
            ismissing(r.t2m_c) && continue
            haskey(out, r.date) && error("$(r.date) appears twice in $(join(paths, ", "))")
            out[r.date] = r.t2m_c
        end
    end
    return out
end

"""The annual energy (TWh) and the shape's name of study.toml's [hq] zone_d: a level of the model, or a number of
TWh, which takes the central level's shape."""
function zone_d_level(params, hq)
    levels = params["zone_d"]["levels"]
    z = hq["zone_d"]
    z isa Real && return Float64(z), levels["central"]["shape"]
    haskey(levels, z) && return Float64(levels[z]["twh"]), levels[z]["shape"]
    error("study.toml's [hq] zone_d is $z: give one of $(join(sort(collect(keys(levels))), ", ")) or a number of TWh")
end

season(m) = m in (12, 1, 2) ? 1 : m <= 5 ? 2 : m <= 8 ? 3 : 4

"""Each day's temperature for the local hours `loc`, stopping if a day is missing."""
function day_temperatures(loc, tday)
    absent = sort!(unique(filter(d -> !haskey(tday, d), Date.(loc))))
    isempty(absent) || error("no temperature for $(length(absent)) days from $(first(absent)) to $(last(absent))")
    return [tday[Date(t)] for t in loc]
end

"""Zone D's shape (MW, without the level) at the local hours `loc`, from the shape's terms `s` and daily
temperatures `tday`."""
function zone_d_shape(params, s, loc, tday)
    tmin = params["tmin_c"]
    cold = collect(zip(params["cold_hinges_c"], s["cold"]))
    warm = collect(zip(params["warm_hinges_c"], s["warm"]))
    diurnal = [s["diurnal_$n"] for n in params["seasons"]]
    response(T) = sum(b * max(h - max(T, tmin), 0) for (h, b) in cold) + sum(b * max(T - h, 0) for (h, b) in warm)
    return [s["month"][month(t)] + diurnal[season(month(t))][hour(t) + 1] + response(T)
            for (t, T) in zip(loc, day_temperatures(loc, tday))]
end

"""The level at which the mean of clamp(level + shape, lo, hi) is `target`, by bisection."""
function solve_level(shape, target, lo, hi)
    lo < target < hi || error("zone D's level of $(round(target; digits=1)) MW is outside its limits, $lo to $hi MW")
    a, b = lo - maximum(shape), hi - minimum(shape)
    while b - a > 1e-6
        m = (a + b) / 2
        sum(x -> clamp(m + x, lo, hi), shape) / length(shape) < target ? (a = m) : (b = m)
    end
    return (a + b) / 2
end

"""`k s` capped at `cap`, with `k` such that the mean is `target`, by bisection."""
function scaled_capped(s, target, cap)
    0 < target < cap && minimum(s) > 0 || error("CHPE's mean of $target MW cannot be met under its cap of $cap MW")
    a, b = 0.0, cap / minimum(s)
    while b - a > 1e-9 * b
        k = (a + b) / 2
        sum(x -> min(k * x, cap), s) / length(s) < target ? (a = k) : (b = k)
    end
    return min.((a + b) / 2 .* s, cap)
end

"""The share of CHPE's flow delivered on a day of mean temperature `T` (deg C): 1 from `start_c` up, `share_left` from
`end_c` down, and linear between them."""
cold_share(cold, T) =
    1 - (1 - cold["share_left"]) * clamp((cold["start_c"] - T) / (cold["start_c"] - cold["end_c"]), 0, 1)

"""CHPE's flow (MW) at the local hours `loc`, under the contract's level, its floor or the contract's level scaled by
temperature (the script's header)."""
function chpe_series(c, loc, tday, mode)
    bq, cap, share = Float64(c["bid_quantity_mwh"]), Float64(c["cap_mw"]), Float64(c["floor_share"])
    shape = [Float64(c["diurnal"][hour(t) + 1]) for t in loc]
    winter = [month(t) in c["winter_months"] for t in loc]
    x = zeros(length(loc))
    for w in (true, false)
        rows = findall(==(w), winter)
        target = mode == "floor" && !w ? share * bq / length(rows) : bq / 8760
        x[rows] = scaled_capped(shape[rows], target, cap)
    end
    mode == "contract" && return x
    mode == "temperature" && return x .* cold_share.(Ref(c["cold"]), day_temperatures(loc, tday))
    rows_w = findall(winter)
    floor_w = share * bq / length(rows_w)
    period = [month(t) >= 11 ? year(t) : year(t) - 1 for t in loc]     # the winter capability period
    days = Date.(loc)
    for p in unique(period[rows_w])
        rows = filter(i -> period[i] == p, rows_w)
        target, e = floor_w * length(rows), sum(x[rows])
        for d in sort(unique(days[rows]); by=d -> tday[d])
            e <= target && break
            r = filter(i -> days[i] == d, rows)
            e -= sum(x[r])
            x[r] .= 0
        end
    end
    return x
end

function write_schedule(path, columns)
    mkpath(dirname(path))
    tmp = path * ".tmp"
    open(tmp, "w") do io
        println(io, join(["datetime"; collect(COLUMNS)], ","))
        for (i, t) in enumerate(ACORN_HOURS)
            print(io, Dates.format(t, dateformat"yyyy-mm-dd HH:MM:SS"))
            for c in columns
                v = round(c[i]; digits=2)
                @printf(io, ",%.2f", v == 0 ? 0.0 : v)
            end
            println(io)
        end
    end
    mv(tmp, path; force=true)
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    years = climate_years(study, climate, a["years"])
    out(y) = joinpath(series_dir(root, climate, "ties"), "tie_schedule_$y.csv")
    todo = a["force"] ? years : filter(y -> !isfile(out(y)), years)
    isempty(todo) && return println("$climate: every tie schedule file exists for $(years_string(years))")
    (a["extraction"] === nothing) == isempty(a["temperature"]) && error("give --extraction or --temperature")

    hq = study["hq"]
    params = TOML.parsefile(a["params"])
    twh, shape_name = zone_d_level(params, hq)
    shape = params["zone_d"]["shapes"][shape_name]
    mode = hq["chpe"]
    mode in ("contract", "floor", "temperature") ||
        error("study.toml's [hq] chpe is $mode: give contract, floor or temperature")
    level_climate, level_years = hq["level_climate"], parse_years(hq["level_years"])
    if a["extraction"] === nothing
        tday_level = tday = table_temperatures(a["temperature"])
    else
        site, bias = Tuple(Float64.(hq["site"])), monthly_bias(BIAS)
        tgw(c, years) = tgw_temperatures(a["extraction"], study, c, years, site, bias)
        tday_level = tgw(level_climate, level_years)
        tday = climate == level_climate ? merge(tday_level, tgw(climate, setdiff(todo, level_years))) :
               tgw(climate, todo)
    end

    lo, hi = Float64(params["lo_mw"]), Float64(params["hi_mw"])
    s = reduce(vcat, zone_d_shape(params, shape, eastern.(standard_hours(y)), tday_level) for y in level_years)
    level = solve_level(s, twh * 1e6 / 8760, lo, hi)
    @printf("zone D: [hq] zone_d = %s, %.2f TWh a year with shape %s; level %.1f MW, solved over %s %s\n",
            repr(hq["zone_d"]), twh, shape_name, level, level_climate, years_string(level_years))
    println("CHPE: $mode")
    for y in todo
        loc = eastern.(standard_hours(y))
        zone_d = clamp.(level .+ zone_d_shape(params, shape, loc, tday), lo, hi)
        chpe = chpe_series(params["chpe"], loc, tday, mode)
        write_schedule(out(y), (zone_d, chpe))
        @printf("%d: zone D %.2f TWh, CHPE %.2f TWh\n", y, sum(zone_d) / 1e6, sum(chpe) / 1e6)
        flush(stdout)
    end
end

main(ARGS)
