# Calibration of TGW's wind and solar capacity factors against the EIA-923 generation of the EIA-860 wind and PV
# plants of NYISO, ISO-NE and PJM, with checks of the wind's hourly shape against NYISO's and EIA-930's generation.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/calibrate.jl --data-root <data root> \
#       --extraction <folder> --eia923 <CSV> --nyiso <CSV> --eia930 <CSV> [--eia860 <CSV>] \
#       [--fit-years 2012-2018] [--test-years 2019] [--calibration-years 2012-2019] [--alpha <CSV>] \
#       [--terms data/calibration/terms_tgw.csv] [--checks data/calibration/checks]
#
# Inputs:
# - --extraction: extract_tgw_sites.py's out directory, whose historical experiment (study.toml's historical climate)
#   holds cells.csv and tgw_<year>.arrow for the calibration years, at the sites of --eia860;
# - --eia860: the EIA-860 site table (eia860_sites.jl; default data/calibration/eia860_sites_2019.csv);
# - --eia923: the plants' monthly generation (eia923.jl); --nyiso: NYISO's hourly fuel mix (nyiso_fuel_mix.jl);
#   --eia930: hourly wind and solar generation by balancing authority (eia930.jl);
# - the least-cost run's config/gen/wind_config.csv and solar_upv_config.csv in the data root, for NYISO zones;
# - --alpha: acorn-julia's wind-shear exponents (default data/weather/alpha_2007_2013.csv).
#
# Each generator takes the weather of the extracted cell nearest it, and its region from its balancing authority (NYIS,
# ISONE for ISNE, PJM). Wind speed at 100 m comes from tgw.jl's acorn-julia profile, with the exponents of the NYISO
# zone of the nearest New York wind or utility PV unit of the least-cost run, as in cf_neighbors.jl, then RenewableCF's
# power law (exponent 1/7) to each farm's hub height. Each wind generator gets the IEC class composite power curve of
# its design wind speed (EIA-860's average annual wind speed at the site): class III up to 7.5 m/s, class II up to
# 8.5 m/s and class I above, the classes' reference speeds in EIA-860's instructions, compared at the 0.1 m/s to which
# the reported miles per hour convert. A PV generator keeps its tracking, tilt, azimuth and DC-to-AC ratio, with
# these replacements: dual-axis trackers are modeled as single-axis trackers and east-west fixed arrays as horizontal
# fixed arrays (RenewableCF models neither); a single-axis tracker's tilt above 30 degrees, probably a rotation limit
# rather than an axis tilt, becomes 0; an azimuth facing north of east or west becomes 180; a missing tracking takes
# RenewableCF's utility PV defaults; a DC-to-AC ratio outside 1-2 takes RenewableCF's 1.1. PV generators of the same
# region in the same cell with the same tracking are one site, with their capacity-weighted mean tilt, azimuth and
# ratio.
#
# The fit uses each plant's annual EIA-923 generation (the sum of its twelve months, prime mover WT for wind and PV for
# PV) in the years in which every one of its generators of that kind was online for the whole year by EIA-860's
# operating and retirement months. Block Island, the only offshore plant (prime mover WS), is left out of the wind
# fits. For each region, RenewableCF's fit_wind (method = :energy) fits the bias epsilon of onshore wind, and fit_pv
# fits the irradiance scale of utility PV, over --fit-years. The checks then apply the terms as cf_runs.jl does:
# calibrate_wind solves each wind generator's offset once over the weather of --calibration-years, and PV takes the
# fitted scale. The years of --test-years are held out of the fit and compared with EIA-923.
#
# Hourly checks of wind: each region's fleet (every EIA-860 wind generator online, Block Island included) against
# NYISO's statewide wind (hours with all twelve five-minute values) for NYIS, and against EIA-930's wind for ISNE and
# PJM (hours EIA imputed left out), over the hours both have in --calibration-years. Both observed series are
# hour-ending means in UTC, and TGW's values are instantaneous at its UTC time stamps. RenewableCF's fit_wind with
# method = :least_squares and with method = :energy, each fitted to the same hours, compares a least-squares speed scale
# with Staffell and Pfenninger's eq. 6 (a = 0.6 epsilon + 0.2).
#
# Writes:
# - --terms: calibration terms (tgw.jl's header describes the format) for each region (NYIS, ISONE, PJM, IESO) and kind
#   (onshore_wind, offshore_wind, utility_pv, distributed_pv): epsilon (observed over uncalibrated generation in the
#   fitted plant-years), speed_scale (0.6 epsilon + 0.2, wind), ghi_scale (PV), fit_years, plants (plants fitted) and
#   source ("fit", or the row whose terms a row copies: offshore wind takes its region's onshore wind terms,
#   distributed PV its region's utility PV terms, and IESO, which EIA-860 doesn't cover, NYIS's);
# - in --checks: plant_years.csv (each fitted or held-out plant-year's observed, uncalibrated and calibrated MWh),
#   annual.csv (the same by region, kind and year, with each year's epsilon), hourly.csv (hourly correlation, means,
#   root-mean-square error and epsilon by region and year, all years as year 0), diurnal.csv (mean capacity factor by
#   hour of the day in Eastern Standard Time), seasonal.csv (by month), quantiles.csv, lag.csv (correlation with the
#   simulated series shifted by -6 to 6 hours) and least_squares.csv. Capacity factors here are generation over the
#   EIA-860 capacity online.

include(joinpath(@__DIR__, "..", "study.jl"))
include(joinpath(@__DIR__, "..", "weather", "tgw.jl"))

using Printf

const BA_REGION = Dict("NYIS" => "NYIS", "ISNE" => "ISONE", "PJM" => "PJM")
const REGIONS = ["NYIS", "ISONE", "PJM"]
const IEC_CURVES = ((7.5, "IEC_Class3_Normalized_Industry_Composite"),
                    (8.5, "IEC_Class2_Normalized_Industry_Composite"),
                    (Inf, "IEC_Class1_Normalized_Industry_Composite"))
const MAX_TRACKER_TILT = 30.0
const DC_AC_RANGE = (1.0, 2.0)
const MAX_CELL_KM = 15.0
const NYISO_SAMPLES = 12
const LAGS = -6:6
const PROBABILITIES = [0.01; 0.05:0.05:0.95; 0.99]
const EST = Hour(5)                         # Eastern Standard Time is UTC - 5 h

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="Calibration of TGW's wind and solar capacity factors"))
    @add_arg_table! s begin
        "--extraction"
            required = true
            help = "extract_tgw_sites.py's out directory (a folder per TGW experiment)"
        "--eia860"
            default = joinpath(REPO, "data", "calibration", "eia860_sites_2019.csv")
            help = "EIA-860 site table"
        "--eia923"
            required = true
            help = "EIA-923 monthly generation (eia923.jl)"
        "--nyiso"
            required = true
            help = "NYISO's hourly fuel mix (nyiso_fuel_mix.jl)"
        "--eia930"
            required = true
            help = "EIA-930 hourly wind and solar generation (eia930.jl)"
        "--fit-years"
            default = "2012-2018"
        "--test-years"
            default = "2019"
        "--calibration-years"
            default = "2012-2019"
            help = "weather years over which calibrate_wind solves the offsets, as cf_runs.jl does"
        "--alpha"
            default = ALPHA
            help = "acorn-julia's wind-shear exponents"
        "--terms"
            default = joinpath(REPO, "data", "calibration", "terms_tgw.csv")
            help = "calibration terms to write"
        "--checks"
            default = joinpath(REPO, "data", "calibration", "checks")
            help = "folder for the check tables"
    end
    return parse_args(args, s)
end

"""The IEC class composite power curve for a site's annual mean wind speed (m/s)."""
iec_curve(v::Real) = last(IEC_CURVES[findfirst(c -> round(v; digits=1) <= first(c), IEC_CURVES)])

"""Whether a generator was online for the whole of `year`, by its first and retirement months."""
whole_year(online, retired, year) = !ismissing(online) && online < Date(year, 1, 1) &&
                                    (ismissing(retired) || retired >= Date(year + 1, 1, 1))

"""The EIA-860 generators with their cell, cell coordinates, NYISO zone (for wind shear) and region."""
function generators(path, cells, ny)
    g = CSV.read(path, DataFrame; types=Dict(:Name => String, :generator_id => String, :ba => String,
                                             :kind => String, :tracking => String))
    m = [nearest_cell(cells, a, b) for (a, b) in zip(g.latitude, g.longitude)]
    g.cell, g.cell_km = first.(m), last.(m)
    maximum(g.cell_km) > MAX_CELL_KM && error("a generator is $(maximum(g.cell_km)) km from its nearest cell")
    pos = Dict(r.cell => (r.cell_latitude, r.cell_longitude) for r in eachrow(cells))
    g.cell_latitude = [pos[c][1] for c in g.cell]
    g.cell_longitude = [pos[c][2] for c in g.cell]
    g.zone = [nearest_zone(ny, a, b) for (a, b) in zip(g.latitude, g.longitude)]
    g.region = [BA_REGION[b] for b in g.ba]
    return g
end

"""
    wind_sites(g)

RenewableCF's site table of the wind generators that have a hub height and a design wind speed, with capacity,
online_date and retirement_date for the fits, and plant_code, region, cell and zone.
"""
function wind_sites(g)
    w = g[g.kind .== "onshore_wind", :]
    bad = ismissing.(w.hub_height_m) .| ismissing.(w.design_wind_speed_ms)
    for r in eachrow(w[bad, :])
        say("left out: wind generator $(r.Name) ($(r.plant_name), $(r.capacity_mw) MW) has no hub height or " *
                "design wind speed")
    end
    w = w[.!bad, :]
    return site_table(DataFrame(name=w.Name, kind="onshore_wind", latitude=w.cell_latitude,
                                longitude=w.cell_longitude, turbine=iec_curve.(w.design_wind_speed_ms),
                                hub_height=Float64.(w.hub_height_m), capacity=Float64.(w.capacity_mw),
                                online_date=w.online, retirement_date=w.retired, plant_code=w.plant_code,
                                region=w.region, cell=w.cell, zone=w.zone))
end

"""A PV generator's modeled tracking, tilt and azimuth (the header lists the replacements) and DC-to-AC ratio."""
function pv_config(tracking, tilt, azimuth, dc, ac)
    d = RenewableCF.PV_DEFAULTS.utility_pv
    ratio = coalesce(dc / ac, NaN)
    ratio = DC_AC_RANGE[1] <= ratio <= DC_AC_RANGE[2] ? ratio : d.dc_ac_ratio
    ismissing(tracking) && return ("single_axis", d.tilt, d.azimuth, ratio)
    facing(a) = ismissing(a) || !(90 <= a <= 270) ? 180.0 : Float64(a)
    if tracking in ("single_axis", "dual_axis")
        t = tracking == "dual_axis" || ismissing(tilt) || tilt > MAX_TRACKER_TILT ? 0.0 : Float64(tilt)
        return ("single_axis", t, tracking == "dual_axis" ? 180.0 : facing(azimuth), ratio)
    end
    tracking == "east_west_fixed" && return ("fixed", 0.0, 180.0, ratio)
    return ("fixed", ismissing(tilt) ? RenewableCF.PV_DEFAULTS.distributed_pv.tilt : Float64(tilt), facing(azimuth),
            ratio)
end

"""
    pv_sites(g)

The PV generators with their modeled configuration and site (pv|<region>|<cell>|<tracking>), and RenewableCF's site
table of the sites: one per region, cell and tracking, with the capacity-weighted mean tilt, azimuth and DC-to-AC
ratio.
"""
function pv_sites(g)
    p = g[g.kind .== "utility_pv", :]
    c = [pv_config(r.tracking, r.tilt, r.azimuth, r.dc_capacity_mw, r.capacity_mw) for r in eachrow(p)]
    p.model_tracking, p.model_tilt, p.model_azimuth, p.dc_ac_ratio = getindex.(c, 1), getindex.(c, 2),
                                                                     getindex.(c, 3), getindex.(c, 4)
    p.site = string.("pv|", p.region, "|", p.cell, "|", p.model_tracking)
    mw(rows) = round(sum(p.capacity_mw[rows]); digits=1)
    report(what, rows) = say("PV: $what for $(count(rows)) of $(nrow(p)) generators, $(mw(rows)) of " *
                             "$(mw(trues(nrow(p)))) MW")
    differs(x, y) = !ismissing(x) && !isequal(x, y)
    report("tracking, tilt or azimuth missing", [ismissing(r.tracking) || ismissing(r.tilt) || ismissing(r.azimuth)
                                                 for r in eachrow(p)])
    report("reported tracking, tilt or azimuth replaced",
           [differs(r.tracking, r.model_tracking) || differs(r.tilt, r.model_tilt) ||
            differs(r.azimuth, r.model_azimuth) for r in eachrow(p)])
    report("DC-to-AC ratio outside $(DC_AC_RANGE[1])-$(DC_AC_RANGE[2]) replaced",
           [!(DC_AC_RANGE[1] <= coalesce(r.dc_capacity_mw / r.capacity_mw, NaN) <= DC_AC_RANGE[2])
            for r in eachrow(p)])
    wmean(x, w) = sum(x .* w) / sum(w)
    s = combine(groupby(p, :site; sort=true), :region => first => :region, :cell => first => :cell,
                :cell_latitude => first => :latitude, :cell_longitude => first => :longitude,
                :model_tracking => first => :tracking,
                [:model_tilt, :capacity_mw] => wmean => :tilt, [:model_azimuth, :capacity_mw] => wmean => :azimuth,
                [:dc_ac_ratio, :capacity_mw] => wmean => :dc_ac_ratio)
    s.name = s.site
    s.kind .= "utility_pv"
    return p, site_table(select(s, Not(:site)))
end

"""
    plant_years(gens, e923, prime_mover, years)

The plant-years used in the fit and the hold-out: plant_code, year and mwh (EIA-923's twelve months summed) for each
plant and year in which EIA-923 has all twelve months of `prime_mover`, and every generator of the plant in `gens` (all
of one kind) was online for the whole year. `gens` has a column `used` that is false for a generator the model leaves
out; such a plant is left out.
"""
function plant_years(gens, e923, prime_mover, years)
    e = e923[(e923.prime_mover .== prime_mover) .& in.(e923.year, Ref(years)), :]
    a = combine(groupby(e, [:plant_code, :year]; sort=true), :month => (m -> length(unique(m))) => :months,
                :mwh => sum => :mwh)
    by_plant = Dict(k.plant_code => v for (k, v) in pairs(groupby(gens, :plant_code)))
    keep = map(eachrow(a)) do r
        gs = get(by_plant, r.plant_code, nothing)
        gs !== nothing && r.months == 12 && all(gs.used) &&
            all(whole_year(o, x, r.year) for (o, x) in zip(gs.online, gs.retired))
    end
    return select(a[keep, :], :plant_code, :year, :mwh)
end

"""Annual generation (MWh) of each plant-year in `py` from hourly capacity factors `cf` of `sites` (by name)."""
function simulated_years(py, cf, gen_site, gen_capacity, plant_gens)
    yr = year.(cf.time)
    hours = Dict(y => findall(==(y), yr) for y in unique(py.year))
    cache = Dict{Tuple{String, Int}, Float64}()
    cfsum(s, y) = get!(() -> sum(@view cf[hours[y], s]), cache, (s, y))
    return [sum(gen_capacity[n] * cfsum(gen_site[n], r.year) for n in plant_gens[r.plant_code]) for r in eachrow(py)]
end

"""Hourly generation (MW) of the generators `names` from their capacity online and their sites' capacity factors."""
function fleet_mw(names, cf, cap, gen_site)
    out = zeros(nrow(cf))
    for n in names
        out .+= cap[!, n] .* cf[!, gen_site[n]]
    end
    return out
end

"""Print a line and flush, so that a log shows progress."""
say(x) = (println(x); flush(stdout))

rmse(a, b) = sqrt(mean(abs2, a .- b))
r4(x) = round(x; digits=4)
shifted_cor(x, y, k) = k >= 0 ? cor(x[1:end-k], y[1+k:end]) : cor(x[1-k:end], y[1:end+k])

"""
    hourly_checks(region, t, obs, unc, cal, cap)

The hourly check tables of one region: obs, unc and cal are the observed, uncalibrated and calibrated generation (MW)
at times `t` (hour-ending, UTC), and cap the capacity online (MW).
"""
function hourly_checks(region, t, obs, unc, cal, cap)
    years = year.(t)
    summary = DataFrame()
    for y in [0; sort(unique(years))]
        i = y == 0 ? eachindex(t) : findall(==(y), years)
        push!(summary, (region=region, year=y, hours=length(i), obs_cf=sum(obs[i]) / sum(cap[i]),
                        uncalibrated_cf=sum(unc[i]) / sum(cap[i]), calibrated_cf=sum(cal[i]) / sum(cap[i]),
                        epsilon=sum(obs[i]) / sum(unc[i]), cor_uncalibrated=cor(obs[i], unc[i]),
                        cor_calibrated=cor(obs[i], cal[i]), rmse_uncalibrated=rmse(obs[i], unc[i]),
                        rmse_calibrated=rmse(obs[i], cal[i])))
    end
    cf(x) = x ./ cap
    groups(key) = combine(groupby(DataFrame(key=key, obs=cf(obs), unc=cf(unc), cal=cf(cal)), :key; sort=true),
                          :obs => mean => :observed, :unc => mean => :uncalibrated, :cal => mean => :calibrated)
    diurnal = rename!(groups(hour.(t .- EST)), :key => :hour_est)
    seasonal = rename!(groups(month.(t)), :key => :month)
    insertcols!(diurnal, 1, :region => region)
    insertcols!(seasonal, 1, :region => region)
    q = DataFrame(region=region, p=PROBABILITIES, observed=quantile(cf(obs), PROBABILITIES),
                  uncalibrated=quantile(cf(unc), PROBABILITIES), calibrated=quantile(cf(cal), PROBABILITIES))
    # shift k: the observed series at t against the simulated one at t + k hours, over consecutive hours only
    consecutive = all(diff(t) .== Hour(1))
    lag = DataFrame(region=region, shift_hours=collect(LAGS),
                    cor_uncalibrated=[consecutive ? shifted_cor(obs, unc, k) : lag_cor(t, obs, unc, k) for k in LAGS],
                    cor_calibrated=[consecutive ? shifted_cor(obs, cal, k) : lag_cor(t, obs, cal, k) for k in LAGS])
    return summary, diurnal, seasonal, q, lag
end

"""Correlation of x at t with y at t + k hours, over the times at which both exist."""
function lag_cor(t, x, y, k)
    at = Dict(ti => i for (i, ti) in enumerate(t))
    pairs_ = [(i, at[t[i] + Hour(k)]) for i in eachindex(t) if haskey(at, t[i] + Hour(k))]
    return cor(x[first.(pairs_)], y[last.(pairs_)])
end

"""Observed hourly wind (MW) by region: NYISO's (complete hours) for NYIS and EIA-930's (not imputed) for the others."""
function observed_hourly(nyiso_path, eia930_path)
    stamp = dateformat"yyyy-mm-dd HH:MM:SS"
    n = CSV.read(nyiso_path, DataFrame; types=Dict(:time => DateTime, :fuel => String), dateformat=stamp)
    n = n[(n.fuel .== "Wind") .& (n.samples .== NYISO_SAMPLES) .& .!ismissing.(n.mw), :]
    e = CSV.read(eia930_path, DataFrame; types=Dict(:time => DateTime, :ba => String, :fuel => String),
                 dateformat=stamp)
    e = e[(e.fuel .== "wind") .& .!e.imputed, :]
    out = Dict("NYIS" => DataFrame(time=n.time, generation=Float64.(n.mw)))
    for (ba, region) in (("ISNE", "ISONE"), ("PJM", "PJM"))
        d = e[e.ba .== ba, :]
        out[region] = DataFrame(time=d.time, generation=Float64.(d.mw))
    end
    return out
end

"""Write a table with floats to six significant digits."""
function write_table(path, t)
    out = copy(t)
    for c in names(out)
        eltype(out[!, c]) <: Union{Missing, AbstractFloat} && (out[!, c] = [ismissing(x) || isnan(x) ? missing :
                                                                           @sprintf("%.6g", x) for x in out[!, c]])
    end
    mkpath(dirname(path))
    CSV.write(path, out)
end

year_range(ys) = length(ys) == 1 ? string(only(ys)) : "$(first(ys))-$(last(ys))"

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    fit_years, test_years = parse_years(a["fit-years"]), parse_years(a["test-years"])
    record_years = parse_years(a["calibration-years"])
    issubset(fit_years, record_years) && issubset(test_years, record_years) ||
        error("--calibration-years must include the fit and test years")
    years = sort(union(fit_years, test_years))
    alpha = read_alpha(a["alpha"])
    dir_of(y) = joinpath(a["extraction"], experiment(study, "historical", y))
    cells = read_cells(dir_of(first(record_years)))
    gen = joinpath(a["data-root"], "runs", study["runs"]["least_cost"], "config", "gen")
    ny = vcat([CSV.read(joinpath(gen, f), DataFrame; select=[:zone, :latitude, :longitude], types=Dict(:zone => String))
               for f in ("wind_config.csv", "solar_upv_config.csv")]...)
    g = generators(a["eia860"], cells, ny)
    e923 = CSV.read(a["eia923"], DataFrame; types=Dict(:prime_mover => String))
    offshore = Set(e923.plant_code[e923.prime_mover .== "WS"])
    plant_rows, annual_rows = DataFrame[], DataFrame[]
    terms = DataFrame(region=String[], kind=String[], epsilon=Float64[], speed_scale=Union{Missing, Float64}[],
                      ghi_scale=Union{Missing, Float64}[], fit_years=String[], plants=Int[], source=String[])

    # wind: the fit by region, then the terms applied as cf_runs.jl applies them
    ws = wind_sites(g)
    wind_cells = unique(ws.cell)
    t0 = time()
    record, filled = record_weather(dir_of, record_years, wind_cells)
    say("wind: $(nrow(ws)) generators in $(length(wind_cells)) cells; weather of $(year_range(record_years)) " *
            "read in $(round(Int, time() - t0)) s (at most $filled hours filled in a cell and year)")
    acorn = Dict(k => acorn_weather(record[k[1]], k[2], alpha) for k in unique(zip(ws.cell, ws.zone)))
    record = nothing
    weather = Dict(s.name => acorn[(s.cell, s.zone)] for s in eachrow(ws))
    wg = g[g.kind .== "onshore_wind", :]
    wg.used = in.(wg.Name, Ref(Set(ws.name)))
    wg = wg[.!in.(wg.plant_code, Ref(offshore)), :]
    py_all = plant_years(wg, e923, "WT", years)
    plant_gens = Dict(k.plant_code => v.Name for (k, v) in pairs(groupby(wg, :plant_code)))
    epsilon = Dict{String, Float64}()
    for region in REGIONS
        in_region = Set(wg.plant_code[wg.region .== region])
        py = py_all[in.(py_all.year, Ref(fit_years)) .& in.(py_all.plant_code, Ref(in_region)), :]
        names_ = unique(reduce(vcat, [plant_gens[p] for p in py.plant_code]))
        sites = ws[in.(ws.name, Ref(Set(names_))), :]
        obs = DataFrame(year=py.year, site=[plant_gens[p] for p in py.plant_code], generation=py.mwh)
        fit = fit_wind(sites, weather, obs; method=:energy, profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT)
        epsilon[region] = fit.epsilon
        n = length(unique(py.plant_code))
        say("$region onshore wind: epsilon $(r4(fit.epsilon)), speed_scale $(r4(fit.speed_scale)), offsets " *
                "$(r4(minimum(fit.speed_offset))) to $(r4(maximum(fit.speed_offset))) m/s; $n plants, " *
                "$(nrow(py)) plant-years")
        push!(terms, (region, "onshore_wind", fit.epsilon, fit.speed_scale, missing, year_range(fit_years), n, "fit"))
    end
    t0 = time()
    wind_terms = DataFrame(region=REGIONS, kind="onshore_wind", epsilon=[epsilon[r] for r in REGIONS])
    calibrated = calibrate_sites(ws, ws.region, wind_terms, Dict(zip(ws.name, ws.cell)), Dict(zip(ws.name, ws.zone)),
                                 alpha, dir_of, record_years)
    cf_unc = capacity_factors(ws, weather; profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT)
    cf_cal = capacity_factors(calibrated, weather; profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT)
    say("wind: offsets over $(year_range(record_years)) and capacity factors in $(round(Int, time() - t0)) s")
    gen_site = Dict(n => n for n in ws.name)
    gen_capacity = Dict(r.name => r.capacity for r in eachrow(ws))
    py_all.region = [only(unique(wg.region[wg.plant_code .== p])) for p in py_all.plant_code]
    py_all.uncalibrated = simulated_years(py_all, cf_unc, gen_site, gen_capacity, plant_gens)
    py_all.calibrated = simulated_years(py_all, cf_cal, gen_site, gen_capacity, plant_gens)
    insertcols!(py_all, 1, :kind => "onshore_wind")
    push!(plant_rows, py_all)

    # wind, hourly: each region's whole fleet, Block Island included
    observed = observed_hourly(a["nyiso"], a["eia930"])
    cap = online_capacity(ws, cf_unc.time)
    hourly_tables = [DataFrame[] for _ in 1:5]
    ls_rows = DataFrame()
    for region in REGIONS
        names_ = ws.name[ws.region .== region]
        o = observed[region]
        o = o[in.(o.time, Ref(Set(cf_unc.time))), :]
        idx = Dict(t => i for (i, t) in enumerate(cf_unc.time))
        rows = [idx[t] for t in o.time]
        unc = fleet_mw(names_, cf_unc, cap, gen_site)[rows]
        cal = fleet_mw(names_, cf_cal, cap, gen_site)[rows]
        capacity = vec(sum(Matrix(cap[rows, names_]); dims=2))
        for (k, t) in enumerate(hourly_checks(region, o.time, o.generation, unc, cal, capacity))
            push!(hourly_tables[k], t)
        end
        sites = ws[ws.region .== region, :]
        e = fit_wind(sites, weather, o; method=:energy, profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT)
        l = fit_wind(sites, weather, o; method=:least_squares, profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT)
        push!(ls_rows, (region=region, first_hour=minimum(o.time), last_hour=maximum(o.time), hours=nrow(e.series),
                        epsilon=e.epsilon, eq6_speed_scale=e.speed_scale,
                        eq6_mean_offset=mean(filter(!isnan, e.speed_offset)),    # NaN: no capacity online in the hours
                        ls_speed_scale=l.speed_scale, ls_speed_offset=only(unique(l.speed_offset)),
                        rmse_uncalibrated=rmse(e.series.observed, e.series.uncorrected),
                        rmse_eq6=rmse(e.series.observed, e.series.corrected),
                        rmse_ls=rmse(l.series.observed, l.series.corrected),
                        cor_eq6=cor(e.series.observed, e.series.corrected),
                        cor_ls=cor(l.series.observed, l.series.corrected),
                        mean_ratio_ls=sum(l.series.corrected) / sum(l.series.observed)))
        say("$region hourly: $(length(rows)) hours; correlation $(r4(cor(o.generation, unc))) uncalibrated, " *
                "$(r4(cor(o.generation, cal))) calibrated; least squares a $(r4(l.speed_scale)), " *
                "b $(r4(ls_rows.ls_speed_offset[end])); eq. 6 a $(r4(e.speed_scale))")
    end
    weather = acorn = cf_unc = cf_cal = cap = nothing
    GC.gc()

    # utility PV, one region at a time
    pg, psites = pv_sites(g)
    pg.used = trues(nrow(pg))
    py_pv = plant_years(pg, e923, "PV", years)
    pv_plant_gens = Dict(k.plant_code => v.Name for (k, v) in pairs(groupby(pg, :plant_code)))
    pv_site = Dict(r.Name => r.site for r in eachrow(pg))
    pv_capacity = Dict(r.Name => Float64(r.capacity_mw) for r in eachrow(pg))
    pv_region = Dict(r.plant_code => r.region for r in eachrow(pg))
    for region in REGIONS
        t0 = time()
        sites = psites[psites.region .== region, :]
        record, _ = record_weather(dir_of, years, unique(sites.cell))
        by_cell = Dict(c => select(w, :time, :ghi, :temperature, :wind_speed) for (c, w) in record)
        record = nothing
        weather = Dict(s.name => by_cell[s.cell] for s in eachrow(sites))
        py = py_pv[[pv_region[p] == region for p in py_pv.plant_code], :]
        times = weather[first(sites.name)].time
        # capacity online in each hour: the generators of the plant-years used, by site
        fit_py = py[in.(py.year, Ref(fit_years)), :]
        fit_hours = findall(in(Set(fit_years)), year.(times))
        cap = DataFrame(time=times[fit_hours])
        for s in sites.name
            cap[!, s] = zeros(length(fit_hours))
        end
        yr = year.(cap.time)
        for r in eachrow(fit_py), n in pv_plant_gens[r.plant_code]
            cap[yr .== r.year, pv_site[n]] .+= pv_capacity[n]
        end
        obs = combine(groupby(fit_py, :year; sort=true), :mwh => sum => :generation)
        fit = fit_pv(sites, weather, obs; capacity=cap)
        n = length(unique(fit_py.plant_code))
        say("$region utility PV: epsilon $(r4(fit.epsilon)), ghi_scale $(r4(fit.ghi_scale)); $n plants, " *
                "$(nrow(fit_py)) plant-years; $(round(Int, time() - t0)) s")
        push!(terms, (region, "utility_pv", fit.epsilon, missing, fit.ghi_scale, year_range(fit_years), n, "fit"))
        scaled = copy(sites)
        scaled.ghi_scale .= fit.ghi_scale
        unc, cal = zeros(nrow(py)), zeros(nrow(py))
        for y in years
            h = findall(==(y), year.(times))
            cell_year = Dict(c => w[h, :] for (c, w) in by_cell)
            wy = Dict(s.name => cell_year[s.cell] for s in eachrow(sites))
            for (out, s) in ((unc, sites), (cal, scaled))
                cf = capacity_factors(s, wy; profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT)
                rows = findall(==(y), py.year)
                out[rows] = simulated_years(py[rows, :], cf, pv_site, pv_capacity, pv_plant_gens)
            end
        end
        py.region .= region
        py.uncalibrated, py.calibrated = unc, cal
        insertcols!(py, 1, :kind => "utility_pv")
        push!(plant_rows, py)
        weather = by_cell = nothing
        GC.gc()
    end

    # terms: copies for offshore wind, distributed PV and IESO
    fitted = copy(terms)
    for r in eachrow(fitted)
        other = r.kind == "onshore_wind" ? "offshore_wind" : "distributed_pv"
        push!(terms, (r.region, other, r.epsilon, r.speed_scale, r.ghi_scale, r.fit_years, r.plants,
                      "$(r.region) $(r.kind)"))
    end
    for r in eachrow(terms[terms.region .== "NYIS", :])
        push!(terms, ("IESO", r.kind, r.epsilon, r.speed_scale, r.ghi_scale, r.fit_years, r.plants,
                      r.source == "fit" ? "NYIS $(r.kind)" : r.source))
    end
    kinds = ["onshore_wind", "offshore_wind", "utility_pv", "distributed_pv"]
    sort!(terms, [order(:region; by=r -> findfirst(==(r), [REGIONS; "IESO"])),
                  order(:kind; by=k -> findfirst(==(k), kinds))])
    write_table(a["terms"], terms)

    plants = vcat(plant_rows...)
    plants.set = [y in fit_years ? "fit" : "test" for y in plants.year]
    select!(plants, :region, :kind, :plant_code, :year, :set, :mwh => :observed, :uncalibrated, :calibrated)
    sort!(plants, [:region, :kind, :year, :plant_code])
    annual = combine(groupby(plants, [:region, :kind, :year, :set]; sort=true), nrow => :plants,
                     :observed => sum => :observed, :uncalibrated => sum => :uncalibrated,
                     :calibrated => sum => :calibrated)
    annual.epsilon = annual.observed ./ annual.uncalibrated
    annual.calibrated_over_observed = annual.calibrated ./ annual.observed
    d = a["checks"]
    write_table(joinpath(d, "plant_years.csv"), plants)
    write_table(joinpath(d, "annual.csv"), annual)
    for (k, f) in enumerate(("hourly", "diurnal", "seasonal", "quantiles", "lag"))
        write_table(joinpath(d, "$f.csv"), vcat(hourly_tables[k]...))
    end
    write_table(joinpath(d, "least_squares.csv"), ls_rows)

    say("\nheld out ($(year_range(test_years))): calibrated over EIA-923")
    show(stdout, annual[annual.set .== "test", [:region, :kind, :plants, :observed, :calibrated_over_observed]];
         summary=false, eltypes=false)
    say("\nwrote $(a["terms"]) and the checks in $d")
end

main(ARGS)
