# Hourly schedules of Hydro-Québec's trades with New York and New England for one climate's weather years: zone D's ties
# at Châteauguay and Cedars (ACORN's Source_HQ_D_48), CHPE into zone J (Source_HQ_J_81), New England's lines in service
# before 2026 (Phase II and Highgate, Source_HQ_NE_<bus>) and the New England Clean Energy Connect (NECEC,
# Source_HQ_NECEC_<bus>). They come from the models in data/ties/ (hq_schedule.toml, new_england_schedule.toml and
# hq_water.toml; data/ties/README.md gives the data and the methods), study.toml's [hq] and Montréal's daily mean
# temperature. Québec's trade with Ontario (Source_HQ_ON_<bus>, ontario_schedule.toml) follows in the same way.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/ties/hq_schedule.jl --data-root <data root> \
#       [--temperature-dir <folder> | --temperature <daily table>] [--params data/ties] \
#       [--climate historical] [--years 2012-2013] [--force]
#
# The temperature comes from one of:
# - --temperature-dir (default data/load/montreal_temperatures/, where get_load_inputs.sh puts it): a folder with
#   montreal_T2C_<experiment>.csv for each TGW experiment of the climate and of [hq] level_climate: TGW's hourly 2 m
#   temperature at Montréal-Trudeau airport, corrected to ERA5, with columns time (UTC) and montreal_trudeau (deg C).
# - --temperature: CSV tables with columns date and t2m_c, each day's mean temperature (deg C), such as one built from
#   the airport's observations. Their days serve the weather years and the level years alike.
# Each hour takes the mean temperature of its local day. Montréal keeps Eastern time, as New York and New England do,
# and the models' months, days and hours are in Eastern prevailing time (`eastern`).
#
# Zone D and New England's older lines: clamp(L + s, lo, hi), where s is the market's shape (its month, its hour of the
# day in its season and its day's temperature response). The level L is solved by bisection so that the mean over the
# standard hours of [hq] level_years of level_climate equals an annual energy over 8,760 hours. With [hq] zone_d or
# new_england = "water", each weather year has its own energy: the market's level at normal water plus its share of the
# year's release anomaly, which the rule of hq_water.toml gives from Québec's inflow since 1943 (`release_anomaly`). A
# historical weather year takes its own water, and a year of a warmed climate the water of the historical year whose
# weather it repeats (`water_deviation`). With [hq] runoff_change = "tgw", that water also has the change in TGW's runoff
# over Hydro-Québec's basins between the two years, in energy. Zone D's energy goes no lower than [hq] zone_d_lowest_twh, so that its flow
# still varies from hour to hour in the driest years. An energy beyond the limits puts every hour at the limit. With a
# constant level, L is the same for every weather year and climate. In both cases a year's net flow also depends on its
# weather.
# Ontario's flow has the same form, with [hq] ontario and the level and share of ontario_schedule.toml.
#
# CHPE: its diurnal shape times a factor, capped at cap_mw. With [hq] chpe = "contract", the factor makes each season's
# mean (winter is November-April, summer May-October, within each weather year) the Bid Quantity over 8,760 hours.
# With "floor", summer's mean is floor_share of the Bid Quantity over the summer's hours; winter starts at the
# contract's level and loses whole days, coldest first, until January-April and November-December each average
# floor_share of the Bid Quantity over the winter's hours. With "temperature", each day of the contract's level is
# multiplied by the share that Québec still delivers at the day's temperature ([chpe.cold] in the model: `cold_share`);
# the energy withheld is not made up on other days.
#
# NECEC: its contract's energy, the same in every hour, with CHPE's cuts on cold days when [hq] necec = "temperature".
#
# Writes <data root>/time_series/<climate>/ties/tie_schedule_<year>.csv: datetime (the year's 8,760 standard hours on
# ACORN's 2019 calendar, UTC, as in tie_limits_<year>.csv), then each Source's column in MW, positive out of Québec.
# With [hq] new_england or ontario = "none", the file has no columns for that region. A year whose file exists is
# skipped, unless --force is given; a file with other columns than the settings call for is an error without --force.

using CSV
using DataFrames
using Dates
using Printf
using TOML

include(joinpath(@__DIR__, "..", "study.jl"))
include(joinpath(@__DIR__, "..", "weather", "tgw.jl"))
include(joinpath(@__DIR__, "hq_water.jl"))

const PARAMS = joinpath(REPO, "data", "ties")
const HISTORICAL = "historical_1980_2019"
const FIRST_WEATHER_YEAR = 1980        # TGW's experiments of 40 years repeat the weather from this year on
const TEMPERATURES = joinpath(REPO, "data", "load", "montreal_temperatures")
const ACORN_HOURS = DateTime(2019, 1, 1):Hour(1):DateTime(2019, 12, 31, 23)

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="Hourly schedules of Hydro-Québec's trades with New York " *
                                                      "and New England"))
    @add_arg_table! s begin
        "--temperature-dir"
            default = TEMPERATURES
            help = "folder of montreal_T2C_<experiment>.csv, Montréal's hourly temperature"
        "--temperature"
            action = :append_arg
            help = "CSV table of daily mean temperature (columns date and t2m_c), in place of --temperature-dir " *
                   "(repeatable)"
        "--params"
            default = PARAMS
            help = "folder of hq_schedule.toml, new_england_schedule.toml, ontario_schedule.toml, hq_water.toml " *
                   "and quebec_water.csv"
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

"""
    hourly_temperatures(dir, study, climate, years)

Montréal's daily mean temperature (deg C) by Eastern day, Date => value, from `dir`'s hourly files, over the hours of
`years` of the climate and of the year either side where its experiments have them.
"""
function hourly_temperatures(dir, study, climate, years)
    sums = Dict{Date, Tuple{Float64, Int}}()
    wanted = filter(y -> covers(study, climate, y), sort!(unique([years; years .- 1; years .+ 1])))
    for e in unique(experiment(study, climate, y) for y in wanted)
        file = joinpath(dir, "montreal_T2C_$e.csv")
        isfile(file) || error("no $file: workflow/load/get_load_inputs.sh downloads it")
        t = CSV.read(file, DataFrame; types=Dict(:time => DateTime, :montreal_trudeau => Float64),
                     dateformat="yyyy-mm-dd HH:MM:SS")
        ys = Set(y for y in wanted if experiment(study, climate, y) == e)
        hours = Dict{Int, Int}()
        for (time, c) in zip(t.time, t.montreal_trudeau)
            year(time) in ys || continue
            hours[year(time)] = get(hours, year(time), 0) + 1
            d = Date(eastern(time))
            s, n = get(sums, d, (0.0, 0))
            sums[d] = (s + c, n + 1)
        end
        # an experiment's first year can lack its first hour
        short = [y for y in ys if y in years && get(hours, y, 0) < 24 * daysinyear(y) - 1]
        isempty(short) || error("$file does not cover all of $(join(sort(short), ", "))")
    end
    return Dict(d => s / n for (d, (s, n)) in sums)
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

"""The annual energy (TWh) and the shape's name of study.toml's [hq] zone_d: "water", a level of the model, or a
number of TWh. The energy is `nothing` with "water", which takes the central level's shape, as a number does."""
function zone_d_level(params, hq)
    levels = params["zone_d"]["levels"]
    z = hq["zone_d"]
    z == "water" && return nothing, levels["central"]["shape"]
    z isa Real && return Float64(z), levels["central"]["shape"]
    haskey(levels, z) && return Float64(levels[z]["twh"]), levels[z]["shape"]
    error("study.toml's [hq] zone_d is $z: give water, one of $(join(sort(collect(keys(levels))), ", ")) or a " *
          "number of TWh")
end

"""The annual energy (TWh) in study.toml's [hq] `key` ("new_england", for its older lines, or "ontario"): `nothing`
with "water", or a number."""
function region_level(hq, key)
    z = hq[key]
    z == "water" && return nothing
    z isa Real && return Float64(z)
    error("study.toml's [hq] $key is $z: give water, none or a number of TWh")
end

"""
    years_after(study, climate, y)

The years between the weather year `y` and the historical year whose weather it repeats: TGW's warmed experiments repeat
the weather of 1980-2019, so it is 40 for an experiment of 2020-2059 and 0 for the historical one.
"""
function years_after(study, climate, y)
    e = experiment(study, climate, y)
    m = match(r"_(\d{4})_\d{4}$", e)
    m === nothing && error("experiment $e doesn't end in its first and last years")
    return parse(Int, m[1]) - FIRST_WEATHER_YEAR
end

"""TGW's runoff over Hydro-Québec's basins and its energy, for `water_deviation`: `mm` by experiment and year, and
`twh_per_mm` of inflow."""
struct Runoff
    mm::Dict{Tuple{String, Int}, Float64}
    twh_per_mm::Float64
end

"""
    water_deviation(record, runoff, experiment, y, after)

The deviation of Québec's inflow from its mean (TWh) in year `y` of a TGW `experiment`: that of the historical year
`after` years earlier in `record` (quebec_water.csv). With a `runoff` (`nothing` leaves it out), it adds the energy of
the change in TGW's runoff between the two years, from the experiment's first year on.
"""
function water_deviation(record, runoff, experiment, y, after)
    base = record[y - after]
    (runoff === nothing || after == 0 || y - after < FIRST_WEATHER_YEAR) && return base
    mm(e, t) = get(runoff.mm, (e, t)) do
        error("quebec_runoff.csv has no year $t of $e: run extract_runoff.jl and tgw_runoff.py for it, or set " *
              "study.toml's [hq] runoff_change to none")
    end
    return base + runoff.twh_per_mm * (mm(experiment, y) - mm(HISTORICAL, y - after))
end

"""The energy that Hydro-Québec releases beyond a normal year's (TWh) in the weather year `y` of `climate`: the release
rule `rule` (hq_water.toml), simulated from the first year of `record`, with `runoff`'s change (`water_deviation`)."""
function release_anomaly(record, runoff, rule, study, climate, y)
    after = years_after(study, climate, y)
    haskey(record, y - after) || error("quebec_water.csv has no year $(y - after)")
    years = (minimum(keys(record)) + after):y
    e = experiment(study, climate, y)
    release, _ = simulate_release([water_deviation(record, runoff, e, t, after) for t in years], rule["inflow"],
                                  rule["storage"])
    return last(release)
end

season(m) = m in (12, 1, 2) ? 1 : m <= 5 ? 2 : m <= 8 ? 3 : 4

"""Each day's temperature for the local hours `loc`, stopping if a day is missing."""
function day_temperatures(loc, tday)
    absent = sort!(unique(filter(d -> !haskey(tday, d), Date.(loc))))
    isempty(absent) || error("no temperature for $(length(absent)) days from $(first(absent)) to $(last(absent))")
    return [tday[Date(t)] for t in loc]
end

"""A market's shape (MW, without the level) at the local hours `loc`, from the shape's terms `s`, the model's hinges
and seasons `params`, and daily temperatures `tday`."""
function flow_shape(params, s, loc, tday)
    tmin = params["tmin_c"]
    cold = collect(zip(params["cold_hinges_c"], s["cold"]))
    warm = collect(zip(params["warm_hinges_c"], s["warm"]))
    diurnal = [s["diurnal_$n"] for n in params["seasons"]]
    response(T) = sum(b * max(h - max(T, tmin), 0) for (h, b) in cold) + sum(b * max(T - h, 0) for (h, b) in warm)
    return [s["month"][month(t)] + diurnal[season(month(t))][hour(t) + 1] + response(T)
            for (t, T) in zip(loc, day_temperatures(loc, tday))]
end

"""The level at which the mean of clamp(level + shape, lo, hi) is `target`, by bisection. A target at or beyond a
limit gives an infinite level, which puts every hour at that limit in any weather."""
function solve_level(shape, target, lo, hi)
    target <= lo && return -Inf
    target >= hi && return Inf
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

"""NECEC's flow (MW) at the local hours `loc`: its contract's energy over 8,760 hours, less CHPE's cuts on cold days
(`cold`) with `mode` "temperature"."""
function necec_series(energy_twh, cold, loc, tday, mode)
    mw = energy_twh * 1e6 / 8760
    mode == "contract" && return fill(mw, length(loc))
    return mw .* cold_share.(Ref(cold), day_temperatures(loc, tday))
end

"""Write `columns` (name => MW in each hour of ACORN_HOURS) to `path`."""
function write_schedule(path, columns)
    mkpath(dirname(path))
    tmp = path * ".tmp"
    open(tmp, "w") do io
        println(io, join(["datetime"; first.(columns)], ","))
        for (i, t) in enumerate(ACORN_HOURS)
            print(io, Dates.format(t, dateformat"yyyy-mm-dd HH:MM:SS"))
            for (_, c) in columns
                v = round(c[i]; digits=2)
                @printf(io, ",%.2f", v == 0 ? 0.0 : v)
            end
            println(io)
        end
    end
    mv(tmp, path; force=true)
end

"""The Sources that the schedules hold with study.toml's [hq], in the order of their columns."""
function schedule_sources(hq)
    sources = ["Source_HQ_D_48", "Source_HQ_J_81"]
    hq["new_england"] == "none" ||
        append!(sources, ["Source_$(name)_$(hq["new_england_bus"])" for name in ("HQ_NE", "HQ_NECEC")])
    hq["ontario"] == "none" || push!(sources, "Source_HQ_ON_$(hq["ontario_bus"])")
    return sources
end

"""A market whose level this script solves: the name of its level at normal water (from hq_water.toml's [levels] or
ontario_schedule.toml's [level]), the model of its shape and its shape's terms, its limits (MW), its constant annual
energy (TWh), or `nothing` when it follows the water, and the lowest annual energy (TWh) that the water can give it."""
struct Market
    name::String
    model::Dict{String, Any}
    shape::Dict{String, Any}
    lo::Float64
    hi::Float64
    twh::Union{Nothing, Float64}
    lowest::Float64
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    years = climate_years(study, climate, a["years"])
    hq = study["hq"]
    sources = schedule_sources(hq)
    out(y) = joinpath(series_dir(root, climate, "ties"), "tie_schedule_$y.csv")
    header = join(["datetime"; sources], ",")
    other = a["force"] ? Int[] : filter(y -> isfile(out(y)) && readline(out(y)) != header, years)
    isempty(other) || error("$climate's tie schedules of $(years_string(other)) don't have the columns $header, " *
                            "which study.toml's [hq] calls for: write them again with --force")
    todo = a["force"] ? years : filter(y -> !isfile(out(y)), years)
    isempty(todo) && return println("$climate: every tie schedule file exists for $(years_string(years))")

    model(name) = TOML.parsefile(joinpath(a["params"], name))
    params, water = model("hq_schedule.toml"), model("hq_water.toml")
    record = read_water(joinpath(a["params"], "quebec_water.csv"))
    hq["runoff_change"] in ("none", "tgw") ||
        error("study.toml's [hq] runoff_change is $(hq["runoff_change"]): give none or tgw")
    runoff = hq["runoff_change"] == "none" ? nothing :
             Runoff(read_runoff(joinpath(a["params"], "quebec_runoff.csv")), water["runoff"]["twh_per_mm"])
    mode, necec = hq["chpe"], hq["necec"]
    mode in ("contract", "floor", "temperature") ||
        error("study.toml's [hq] chpe is $mode: give contract, floor or temperature")
    necec in ("contract", "temperature") || error("study.toml's [hq] necec is $necec: give contract or temperature")
    level_climate, level_years = hq["level_climate"], parse_years(hq["level_years"])
    if isempty(a["temperature"])
        temperatures(c, years) = hourly_temperatures(a["temperature-dir"], study, c, years)
        tday_level = temperatures(level_climate, level_years)
        tday = climate == level_climate ? merge(tday_level, temperatures(climate, setdiff(todo, level_years))) :
               temperatures(climate, todo)
    else
        tday_level = tday = table_temperatures(a["temperature"])
    end
    level_hours = reduce(vcat, eastern.(standard_hours(y)) for y in level_years)

    # the flow of market `m`, as a function of the weather year and its local hours
    function market_flow(m)
        level_shape = flow_shape(m.model, m.shape, level_hours, tday_level)
        level(twh) = solve_level(level_shape, twh * 1e6 / 8760, m.lo, m.hi)
        fixed = m.twh === nothing ? nothing : level(m.twh)
        l = water["levels"][m.name]
        println("$(m.name): ", m.twh === nothing ? "$(l["normal_twh"]) TWh a year at normal water, plus " *
                "$(l["share"]) of the year's release anomaly" : "$(m.twh) TWh a year")
        return function (y, loc)
            anomaly = release_anomaly(record, runoff, water["rule"], study, climate, y)
            L = fixed === nothing ? level(max(m.lowest, l["normal_twh"] + l["share"] * anomaly)) : fixed
            return clamp.(L .+ flow_shape(m.model, m.shape, loc, tday), m.lo, m.hi)
        end
    end
    println("levels solved over $level_climate $(years_string(level_years))")
    # each Source's flow (MW, positive out of Québec) as a function of the weather year and its local hours, in the
    # order of `sources`
    twh, shape = zone_d_level(params, hq)
    flows = Function[market_flow(Market("new_york", params, params["zone_d"]["shapes"][shape], params["lo_mw"],
                                        params["hi_mw"], twh, hq["zone_d_lowest_twh"])),
                     (y, loc) -> chpe_series(params["chpe"], loc, tday, mode)]
    if hq["new_england"] != "none"
        ne = model("new_england_schedule.toml")
        push!(flows, market_flow(Market("new_england", ne, ne["shapes"][hq["new_england_shape"]], ne["fit_lo_mw"],
                                        hq["new_england_limit_mw"], region_level(hq, "new_england"), -Inf)))
        push!(flows, (y, loc) -> necec_series(hq["necec_twh"], params["chpe"]["cold"], loc, tday, necec))
    end
    if hq["ontario"] != "none"
        on = model("ontario_schedule.toml")
        water["levels"]["ontario"] = on["level"]
        push!(flows, market_flow(Market("ontario", on, on["shapes"][hq["ontario_shape"]], on["lo_mw"], on["hi_mw"],
                                        region_level(hq, "ontario"), -Inf)))
    end
    length(flows) == length(sources) || error("$(length(sources)) Sources but $(length(flows)) flows")
    for y in todo
        loc = eastern.(standard_hours(y))
        columns = [s => f(y, loc) for (s, f) in zip(sources, flows)]
        write_schedule(out(y), columns)
        println("$y: ", join([@sprintf("%s %.2f TWh", s, sum(c) / 1e6) for (s, c) in columns], ", "),
                @sprintf("; the water's release anomaly %.1f TWh",
                         release_anomaly(record, runoff, water["rule"], study, climate, y)))
        flush(stdout)
    end
end

main(ARGS)
