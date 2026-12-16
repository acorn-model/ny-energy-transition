# Calibration of TGW's wind and solar capacity factors against the EIA-923 generation of the EIA-860 wind and PV
# plants of NYISO, ISO-NE and PJM, with checks of the wind's hourly shape against NYISO's and EIA-930's generation.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/calibrate.jl --data-root <data root> \
#       --extraction <folder> --eia923 <CSV> --nyiso <CSV> --eia930 <CSV> --uscrn <folder> [--eia860 <CSV>] \
#       [--stations data/calibration/uscrn_stations.csv] [--fit-years 2012-2018] [--test-years 2019] \
#       [--calibration-years 2012-2019] [--alpha <CSV>] [--terms data/calibration/terms_tgw.csv] \
#       [--kc-mapping data/calibration/kc_mapping_tgw.csv] [--checks data/calibration/checks]
#
# Inputs:
# - --extraction: extract_tgw_sites.jl's out directory, whose historical experiment (study.toml's historical climate)
#   holds cells.csv and tgw_<year>.arrow for the calibration years, at the sites of --eia860;
# - --eia860: the EIA-860 site table (eia860_sites.jl; default data/calibration/eia860_sites_2019.csv);
# - --eia923: the plants' monthly generation (eia923.jl); --nyiso: NYISO's hourly fuel mix (nyiso_fuel_mix.jl);
#   --eia930: hourly wind and solar generation by balancing authority (eia930.jl);
# - config/gen/wind_config.csv and solar_upv_config.csv of the least-cost run of study.toml's [runs] reference_policy
#   (cp_rng/lc) in the data root, for NYISO zones;
# - --alpha: acorn-julia's wind-shear exponents (default data/weather/alpha_2007_2013.csv);
# - --uscrn: USCRN's hourly files (uscrn.jl) for the stations of --stations (default
#   data/calibration/uscrn_stations.csv: station, site and region; a site can have two stations, one after the other).
#
# Each generator takes the weather of the extracted cell nearest it, and its region from its balancing authority (NYIS,
# ISONE for ISNE, PJM). Wind speed at 100 m comes from tgw.jl's acorn-julia profile, with the exponents of the NYISO
# zone of cp_rng/lc's nearest New York wind or utility PV unit (as in cf_neighbors.jl); RenewableCF's power law
# (exponent 1/7) then gives the wind at each farm's hub height. Each wind generator gets the IEC class composite power
# curve of its design wind speed (EIA-860's average annual wind speed at the site): class III up to 7.5 m/s, class II up
# to 8.5 m/s and class I above, the classes' annual average wind speeds in Table 5 of EIA-860's instructions; the design
# wind speed, converted from miles per hour, is rounded to 0.1 m/s before the comparison. A PV generator keeps its
# tracking, tilt, azimuth and DC-to-AC ratio, with these replacements:
# - dual-axis trackers are modeled as single-axis trackers, and east-west fixed arrays as horizontal fixed arrays
#   (RenewableCF models neither);
# - every single-axis tracker gets a north-south axis (azimuth 180), because RenewableCF reads a tracker's azimuth as
#   its axis's, while EIA-860 asks for the unit's; a tracker's tilt above 30 degrees, probably a rotation limit rather
#   than an axis tilt, becomes 0;
# - a fixed array's azimuth facing north of east or west becomes 180, and a missing tilt 20 degrees (RenewableCF's
#   distributed PV default);
# - a missing tracking takes RenewableCF's utility PV defaults, and a DC-to-AC ratio missing or outside 1-2 takes
#   RenewableCF's 1.1.
# PV generators of the same region in the same cell with the same tracking are one site, with their capacity-weighted
# mean tilt, azimuth and ratio.
#
# The fit uses each plant's annual EIA-923 generation (the sum of its twelve months, prime mover WT for wind and PV for
# PV) in the years in which every one of its generators of that kind was online for the whole year by EIA-860's
# operating and retirement months; a plant-year whose twelve months are all zero is taken as a missing report and left
# out of the fit and the hold-out. Block Island, the only offshore plant (prime mover WS), is left out of the wind
# fits. For each region, RenewableCF's fit_wind (method = :energy) fits the bias epsilon of onshore wind over
# --fit-years.
#
# PV is calibrated in two steps, on hour means of TGW's weather with the sun at the middle of the hour (tgw.jl's
# pv_weather). First, a clear-sky index mapping corrects TGW's GHI (RenewableCF's fit_kc_mapping): the clear-sky index
# kc is the hour's GHI over Haurwitz's clear-sky GHI, in hours with cos z at least 0.15 at the middle of the hour, z the
# solar zenith angle. The observed sample is the kc of the USCRN stations over --fit-years, the reference sample TGW's
# kc at the cells of the EIA-860 PV generators over the same years, each pooled over all three regions. For each
# month, the mapping stores both samples' 1-99% quantiles over a centered three-month window; correct_ghi applies it by
# quantile delta mapping in its ratio form, each cell a year at a time (tgw.jl). Second, for each region, RenewableCF's
# fit_pv_losses fits the DC losses (one value for the region's sites) for which the generation simulated from the
# corrected weather equals EIA-923's generation of the plant-years in --fit-years. The residual bias is fitted as a DC
# loss rather than as an irradiance scale, which would dim again the clear hours that the mapping corrects.
#
# The checks then apply the terms as cf_runs.jl does: calibrate_wind finds each wind generator's offset once over the
# weather of --calibration-years, and PV generation is computed from the corrected weather with the fitted losses.
# The years of --test-years are held out of the fit and compared with EIA-923; their weather is part of the record over
# which the offsets are found, but not their generation. Uncalibrated PV generation is that of the hour means without
# the mapping, with RenewableCF's default losses (14.08%).
#
# Hourly checks of wind: each region's fleet (every modeled wind generator online, Block Island included) against
# NYISO's statewide wind for NYIS (hours with at least twelve values; fewer means missing intervals), and against
# EIA-930's wind for ISONE and PJM (hours EIA imputed left out), over the hours both have in --calibration-years. Both
# observed series are hour-ending means in UTC, and TGW's values are instantaneous at its UTC time stamps, so each
# observed hour is compared with the simulated value at its end, half an hour after its middle: for a simulation with
# the right timing, the lagged correlation should peak at about -0.5 h, between shifts -1 and 0. The same lag check for
# solar compares EIA-930's solar of ISONE and PJM with the uncalibrated utility PV fleet, whose hour means should peak
# at shift 0 for hour-ending observations. Fitting RenewableCF's fit_wind to the same hours with method =
# :least_squares and with method = :energy compares a least-squares speed scale with Staffell and Pfenninger's eq. 6
# (a = 0.6 epsilon + 0.2).
#
# Writes:
# - --terms: calibration terms (tgw.jl's header describes the format) for each region (NYIS, ISONE, PJM, IESO) and kind
#   (onshore_wind, offshore_wind, utility_pv, distributed_pv): epsilon (wind: observed over uncalibrated generation in
#   the fitted plant-years), eq6_speed_scale (0.6 epsilon + 0.2, wind; for information only, since it holds only with
#   each site's own offset, which cf_runs.jl finds), losses (PV: the fitted DC losses), fit_years, plants (plants
#   fitted) and source ("fit", or the row whose terms a row copies: offshore wind takes its region's onshore wind terms,
#   distributed PV its region's utility PV terms, and IESO, which EIA-860 and EIA-923 don't cover, NYIS's);
# - --kc-mapping: the clear-sky index mapping (RenewableCF.kc_mapping_table's table, one row per month and quantile
#   level), which cf_runs.jl and cf_neighbors.jl read with the terms;
# - in --checks: plant_years.csv (each fitted or held-out plant-year's observed, uncalibrated and calibrated MWh),
#   annual.csv (the same by region, kind and year, with each year's epsilon), monthly.csv (the same by region, kind,
#   year and month), kc.csv (the distribution of kc by season at the stations, in TGW at the PV cells, and in TGW
#   corrected by the mapping), kc_stations.csv (each station's coordinates, nearest extracted cell and hours with a
#   kc), hourly.csv (wind: hourly correlation, means, root-mean-square error and epsilon by region and year, all years
#   as year 0), diurnal.csv (mean capacity factor by hour of the day in Eastern Standard Time, hour ending),
#   seasonal.csv (by month), quantiles.csv, lag.csv (correlation with the simulated series shifted by -6 to 6 hours),
#   solar_lag.csv (the same for solar) and least_squares.csv. Capacity factors here are generation over the EIA-860
#   capacity online.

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
            help = "extract_tgw_sites.jl's out directory (a folder per TGW experiment)"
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
            help = "weather years over which calibrate_wind finds the offsets, as cf_runs.jl does"
        "--alpha"
            default = ALPHA
            help = "acorn-julia's wind-shear exponents"
        "--terms"
            default = joinpath(REPO, "data", "calibration", "terms_tgw.csv")
            help = "calibration terms to write"
        "--checks"
            default = joinpath(REPO, "data", "calibration", "checks")
            help = "folder for the check tables"
        "--uscrn"
            required = true
            help = "folder of USCRN's hourly files (uscrn.jl)"
        "--stations"
            default = joinpath(REPO, "data", "calibration", "uscrn_stations.csv")
            help = "USCRN stations of the clear-sky index mapping"
        "--kc-mapping"
            default = joinpath(REPO, "data", "calibration", "kc_mapping_tgw.csv")
            help = "clear-sky index mapping to write"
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
        return ("single_axis", t, 180.0, ratio)     # RenewableCF's tracker azimuth is the axis's: north-south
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
    report("DC-to-AC ratio missing or outside $(DC_AC_RANGE[1])-$(DC_AC_RANGE[2]) replaced",
           [!isequal(r.dc_ac_ratio, r.dc_capacity_mw / r.capacity_mw) for r in eachrow(p)])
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
plant and year in which EIA-923 has all twelve months of `prime_mover`, not all of them zero, and every generator of the
plant in `gens` (all of one kind) was online for the whole year. Twelve zero months are taken as a missing report.
`gens` has a column `used` that is false for a generator the model leaves out; a plant with such a generator is left
out. Prints how many plant-years the zero rule leaves out, by year.
"""
function plant_years(gens, e923, prime_mover, years)
    e = e923[(e923.prime_mover .== prime_mover) .& in.(e923.year, Ref(years)), :]
    a = combine(groupby(e, [:plant_code, :year]; sort=true), :month => (m -> length(unique(m))) => :months,
                :mwh => sum => :mwh, :mwh => (m -> all(iszero, m)) => :all_zero)
    by_plant = Dict(k.plant_code => v for (k, v) in pairs(groupby(gens, :plant_code)))
    eligible = map(eachrow(a)) do r
        gs = get(by_plant, r.plant_code, nothing)
        gs !== nothing && r.months == 12 && all(gs.used) &&
            all(whole_year(o, x, r.year) for (o, x) in zip(gs.online, gs.retired))
    end
    zero = eligible .& a.all_zero
    say("$prime_mover: $(count(zero)) plant-years with twelve zero months left out as missing reports" *
        (any(zero) ? " ($(join(["$y: $(count(zero .& (a.year .== y)))" for y in sort(unique(a.year[zero]))], ", ")))" :
         ""))
    return select(a[eligible .& .!a.all_zero, :], :plant_code, :year, :mwh)
end

"""
Annual generation (MWh) of each plant-year in `py` from the hourly capacity factors `cf` (a column per site): each
generator of the plant (`plant_gens`) contributes its capacity (`gen_capacity`) times its site's (`gen_site`) sum.
"""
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

"""
    lag_cor(obs, sim, rows, k)

Correlation of the observed series with the simulated one `k` hours later: `sim` holds the simulated series at
`times`, the hours of the weather record, and `rows` the observed hours' positions in it. Observed hours whose shifted
hour is not in the record are left out.
"""
function lag_cor(obs, sim, rows, times, k)
    ok = findall(r -> 1 <= r + k <= length(times) && times[r + k] - times[r] == Hour(k), rows)
    return cor(obs[ok], sim[rows[ok] .+ k])
end

"""
Hourly generation (MW) of the PV generators `gens` (with site, capacity_mw, online and retired) from their sites'
capacity factors `cf`, each generator counted from the first hour of its first month to its retirement month.
"""
function pv_fleet_mw(gens, cf)
    out = zeros(nrow(cf))
    for r in eachrow(gens)
        ismissing(r.online) && continue
        on = cf.time .>= DateTime(r.online)
        ismissing(r.retired) || (on .&= cf.time .< DateTime(r.retired))
        out .+= r.capacity_mw .* cf[!, r.site] .* on
    end
    return out
end

"""
    hourly_checks(region, t, obs, unc_all, cal_all, rows, times, cap)

The hourly check tables of one region, as a named tuple (hourly, diurnal, seasonal, quantiles, lag): obs is the
observed generation (MW) at times `t` (hour-ending, UTC), unc_all and cal_all the uncalibrated and calibrated
generation at `times`, the hours of the weather record, rows the observed hours' positions in the record, and cap the
capacity online (MW) in the observed hours.
"""
function hourly_checks(region, t, obs, unc_all, cal_all, rows, times, cap)
    unc, cal = unc_all[rows], cal_all[rows]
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
    lag = DataFrame(region=region, shift_hours=collect(LAGS),
                    cor_uncalibrated=[lag_cor(obs, unc_all, rows, times, k) for k in LAGS],
                    cor_calibrated=[lag_cor(obs, cal_all, rows, times, k) for k in LAGS])
    return (hourly=summary, diurnal=diurnal, seasonal=seasonal, quantiles=q, lag=lag)
end

"""
Observed hourly generation (MW) by region: wind, NYISO's (hours with at least twelve values) for NYIS and EIA-930's
(not imputed) for the others; and solar, EIA-930's (not imputed) for ISONE and PJM. Returns (wind, solar), each a Dict
of tables (time, generation).
"""
function observed_hourly(nyiso_path, eia930_path)
    stamp = dateformat"yyyy-mm-dd HH:MM:SS"
    n = CSV.read(nyiso_path, DataFrame; types=Dict(:time => DateTime, :fuel => String), dateformat=stamp)
    n = n[(n.fuel .== "Wind") .& (n.samples .>= NYISO_SAMPLES) .& .!ismissing.(n.mw), :]
    e = CSV.read(eia930_path, DataFrame; types=Dict(:time => DateTime, :ba => String, :fuel => String),
                 dateformat=stamp)
    e = e[.!e.imputed .& .!ismissing.(e.mw), :]
    wind = Dict("NYIS" => DataFrame(time=n.time, generation=Float64.(n.mw)))
    solar = Dict{String, DataFrame}()
    for (ba, region) in (("ISNE", "ISONE"), ("PJM", "PJM"))
        for (fuel, out) in (("wind", wind), ("solar", solar))
            d = e[(e.ba .== ba) .& (e.fuel .== fuel), :]
            out[region] = DataFrame(time=d.time, generation=Float64.(d.mw))
        end
    end
    return wind, solar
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

year_range(ys) = length(ys) == 1 ? string(only(ys)) :
                 ys == first(ys):last(ys) ? "$(first(ys))-$(last(ys))" : join(ys, ",")

"""
    read_uscrn(folder, station, years)

A USCRN station's hourly GHI over `years` from its files CRNH0203-<year>-<station>.txt in `folder` (uscrn.jl): a table
of time (UTC, the end of the hour) and ghi (SOLARAD, the hour's mean, W/m2), and the station's latitude and longitude
(as its last file gives them). Hours whose flag is not 0 or whose value is missing are left out, negative values
become 0, and years without a file are skipped.
"""
function read_uscrn(folder, station, years)
    time, ghi = DateTime[], Float64[]
    lat = lon = NaN
    for y in years
        f = joinpath(folder, "CRNH0203-$y-$station.txt")
        isfile(f) || continue
        for line in eachline(f)
            p = split(line)
            lon, lat = parse(Float64, p[7]), parse(Float64, p[8])
            v, flag = parse(Float64, p[14]), p[15]
            (v < -9000 || flag != "0") && continue
            push!(time, DateTime(p[2], dateformat"yyyymmdd") + Hour(parse(Int, p[3][1:(end - 2)])))
            push!(ghi, max(v, 0.0))
        end
    end
    return DataFrame(time=time, ghi=ghi), lat, lon
end

"""
    station_kc(stations, folder, years, cells)

The clear-sky index kc of each station in `stations` (data/calibration/uscrn_stations.csv's table) over `years`, from
its files in `folder`: RenewableCF.kc_table of its hourly GHI, with the sun at the middle of the hour, keeping the
hours with a kc, stacked, with columns station and site. Also returns a table of the stations with their region,
coordinates, the nearest extracted cell of `cells` and its distance (km), and the hours with a kc.
"""
function station_kc(stations, folder, years, cells)
    parts = DataFrame[]
    info = DataFrame(station=String[], site=String[], region=String[], latitude=Float64[], longitude=Float64[],
                     cell=String[], cell_km=Float64[], kc_hours=Int[])
    for r in eachrow(stations)
        w, lat, lon = read_uscrn(folder, r.station, years)
        nrow(w) > 0 || error("no USCRN hours of $(r.station) in $(year_range(years)) in $folder")
        k = kc_table(w.ghi, w.time, lat, lon; sun_offset=PV_SUN_OFFSET)
        k = k[isfinite.(k.kc), :]
        k.station .= r.station
        k.site .= r.site
        push!(parts, k)
        cell, km = nearest_cell(cells, lat, lon)
        push!(info, (r.station, r.site, r.region, lat, lon, cell, km, nrow(k)))
    end
    return vcat(parts...), info
end

"""
    cell_kc(cells, dir_of, years)

TGW's clear-sky index kc at each of `cells` (a table with cell, cell_latitude and cell_longitude) over every hour of
`years`, one year at a time: RenewableCF.kc_table of the hour means of its GHI (pv_weather's, without a mapping),
keeping the hours with a kc. Returns a Dict from cell to its table (time, month, cos_zenith, kc).
"""
function cell_kc(cells, dir_of, years)
    parts = Dict(c => DataFrame[] for c in cells.cell)
    for y in years
        wt = weather_tables(joinpath(dir_of(y), "tgw_$y.arrow"); cells=cells.cell)
        for c in eachrow(cells)
            haskey(wt, c.cell) || error("cell $(c.cell) is not in $(joinpath(dir_of(y), "tgw_$y.arrow"))")
            w, _ = fill_hours(wt[c.cell], calendar_hours(y))
            k = kc_table(hour_means(w.ghi, w.time), w.time, c.cell_latitude, c.cell_longitude;
                         sun_offset=PV_SUN_OFFSET)
            push!(parts[c.cell], k[isfinite.(k.kc), [:time, :month, :cos_zenith, :kc]])
        end
    end
    return Dict(c => reduce(vcat, p) for (c, p) in parts)
end

"""
    write_mapping(path, mapping)

Write a clear-sky index mapping as RenewableCF.kc_mapping_table's table, with floats to six significant digits, and
return the mapping read back from it, so that the fit uses the mapping as cf_runs.jl reads it.
"""
function write_mapping(path, mapping)
    write_table(path, kc_mapping_table(mapping))
    return KcMapping(CSV.read(path, DataFrame))
end

const KC_PROBS = [0.05, 0.1, 0.25, 0.5, 0.75, 0.9, 0.95]
const KC_CLEAR = 0.8                        # an hour with kc at least this is clear
const KC_SEASONS = (all=1:12, DJF=(12, 1, 2), MAM=(3, 4, 5), JJA=(6, 7, 8), SON=(9, 10, 11))

"""
    mapped_by_year(mapping, t)

The kc of one cell's table `t` (cell_kc's) corrected by `mapping` (RenewableCF.apply_kc_mapping) one year at a time,
as correct_ghi corrects a year of weather in cf_runs.jl.
"""
function mapped_by_year(mapping, t)
    y = year.(t.time)
    out = similar(t.kc)
    for v in unique(y)
        i = findall(==(v), y)
        out[i] = apply_kc_mapping(mapping, t.kc[i], t.month[i])
    end
    return out
end

"""
    kc_checks(obs, by_cell, mapping)

The distribution of kc by season in the stations' sample `obs` (station_kc), TGW's sample `by_cell` (cell_kc) and
TGW's sample corrected by `mapping` as cf_runs.jl corrects it (each cell's year at a time): hours, mean kc, the share
of hours with kc at least KC_CLEAR, and the quantiles KC_PROBS.
"""
function kc_checks(obs, by_cell, mapping)
    raw = reduce(vcat, [t.kc for t in values(by_cell)])
    months = reduce(vcat, [t.month for t in values(by_cell)])
    mapped = reduce(vcat, [mapped_by_year(mapping, t) for t in values(by_cell)])
    rows = DataFrame()
    for (season, ms) in pairs(KC_SEASONS), (sample, kc, mo) in (("stations", obs.kc, obs.month), ("tgw", raw, months),
                                                                ("tgw_mapped", mapped, months))
        x = kc[in.(mo, Ref(ms))]
        q = (Symbol("q", round(Int, 100p)) => v for (p, v) in zip(KC_PROBS, quantile(x, KC_PROBS)))
        push!(rows, (; season=String(season), sample=sample, hours=length(x), mean_kc=mean(x),
                     clear_share=mean(x .>= KC_CLEAR), q...))
    end
    return rows
end

"""
Monthly generation (MWh) of each plant-year in `py`, as simulated_years computes the annual: a matrix with a row per
plant-year and a column per month, from the hourly capacity factors `cf` (a column per site).
"""
function simulated_months(py, cf, gen_site, gen_capacity, plant_gens)
    yr, mo = year.(cf.time), month.(cf.time)
    idx = Dict((y, k) => findall((yr .== y) .& (mo .== k)) for y in unique(py.year) for k in 1:12)
    cache = Dict{Tuple{String, Int}, Vector{Float64}}()
    msum(s, y) = get!(() -> [sum(@view cf[idx[(y, k)], s]) for k in 1:12], cache, (s, y))
    out = zeros(nrow(py), 12)
    for (i, r) in enumerate(eachrow(py)), n in plant_gens[r.plant_code]
        out[i, :] .+= gen_capacity[n] .* msum(gen_site[n], r.year)
    end
    return out
end

"""
    monthly_rows(kind, region, py, unc, cal, e923, prime_mover, fit_years)

The monthly check of one region and kind: for each year and month of the plant-years `py`, EIA-923's generation of
those plants (`prime_mover`) and the sums of the uncalibrated and calibrated monthly generation (`unc`, `cal`;
simulated_months's matrices, a row per plant-year).
"""
function monthly_rows(kind, region, py, unc, cal, e923, prime_mover, fit_years)
    e = e923[e923.prime_mover .== prime_mover, :]
    mwh = Dict{Tuple{Int, Int, Int}, Float64}()
    for r in eachrow(e)
        k = (r.plant_code, r.year, r.month)
        mwh[k] = get(mwh, k, 0.0) + r.mwh
    end
    out = DataFrame()
    for y in sort(unique(py.year)), m in 1:12
        i = findall(==(y), py.year)
        push!(out, (kind=kind, region=region, year=y, month=m, set=y in fit_years ? "fit" : "test", plants=length(i),
                    observed=sum(get(mwh, (p, y, m), 0.0) for p in py.plant_code[i]),
                    uncalibrated=sum(unc[i, m]), calibrated=sum(cal[i, m])))
    end
    return out
end

"""
    fit_capacity(sites, times, py, plant_gens, gen_site, gen_capacity)

Capacity online (MW) of each PV site in each hour of `times`, counting only the generators of the plant-years `py` in
their year: the capacity table for RenewableCF's fits with one row per year (all of a year's plant-years together).
"""
function fit_capacity(sites, times, py, plant_gens, gen_site, gen_capacity)
    cap = DataFrame(time=times)
    for s in sites.name
        cap[!, s] = zeros(length(times))
    end
    yr = year.(times)
    rows = Dict(y => findall(==(y), yr) for y in unique(py.year))
    for r in eachrow(py), n in plant_gens[r.plant_code]
        cap[rows[r.year], gen_site[n]] .+= gen_capacity[n]
    end
    return cap
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    fit_years, test_years = parse_years(a["fit-years"]), parse_years(a["test-years"])
    record_years = parse_years(a["calibration-years"])
    issubset(fit_years, record_years) && issubset(test_years, record_years) ||
        error("--calibration-years must include the fit and test years")
    isdisjoint(fit_years, test_years) || error("--fit-years and --test-years overlap")
    years = sort(union(fit_years, test_years))
    alpha = read_alpha(a["alpha"])
    dir_of(y) = joinpath(a["extraction"], experiment(study, "historical", y))
    cells = read_cells(dir_of(first(record_years)))
    gen = joinpath(a["data-root"], "runs", reference_lc(study), "config", "gen")
    ny = vcat([CSV.read(joinpath(gen, f), DataFrame; select=[:zone, :latitude, :longitude], types=Dict(:zone => String))
               for f in ("wind_config.csv", "solar_upv_config.csv")]...)
    g = generators(a["eia860"], cells, ny)
    e923 = CSV.read(a["eia923"], DataFrame; types=Dict(:prime_mover => String))
    offshore = Set(e923.plant_code[e923.prime_mover .== "WS"])
    plant_rows, annual_rows = DataFrame[], DataFrame[]
    terms = DataFrame(region=String[], kind=String[], epsilon=Union{Missing, Float64}[],
                      eq6_speed_scale=Union{Missing, Float64}[], losses=Union{Missing, Float64}[], fit_years=String[],
                      plants=Int[], source=String[])
    monthly = DataFrame[]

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
        # RenewableCF leaves out, without a warning, rows with missing weather at a site online
        nrow(fit.series) == nrow(obs) || error("$region wind: fitted $(nrow(fit.series)) of $(nrow(obs)) plant-years")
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
    for region in REGIONS
        i = findall(==(region), py_all.region)
        py = py_all[i, :]
        push!(monthly, monthly_rows("onshore_wind", region, py,
                                    simulated_months(py, cf_unc, gen_site, gen_capacity, plant_gens),
                                    simulated_months(py, cf_cal, gen_site, gen_capacity, plant_gens), e923, "WT",
                                    fit_years))
    end
    insertcols!(py_all, 1, :kind => "onshore_wind")
    push!(plant_rows, py_all)

    # wind, hourly: each region's whole fleet, Block Island included
    observed, observed_solar = observed_hourly(a["nyiso"], a["eia930"])
    cap = online_capacity(ws, cf_unc.time)
    idx = Dict(t => i for (i, t) in enumerate(cf_unc.time))
    hourly_tables = Dict(k => DataFrame[] for k in (:hourly, :diurnal, :seasonal, :quantiles, :lag))
    ls_rows = DataFrame()
    for region in REGIONS
        names_ = ws.name[ws.region .== region]
        o = observed[region]
        o = o[haskey.(Ref(idx), o.time), :]
        rows = [idx[t] for t in o.time]
        unc_all = fleet_mw(names_, cf_unc, cap, gen_site)
        cal_all = fleet_mw(names_, cf_cal, cap, gen_site)
        capacity = vec(sum(Matrix(cap[rows, names_]); dims=2))
        tables = hourly_checks(region, o.time, o.generation, unc_all, cal_all, rows, cf_unc.time, capacity)
        for (k, t) in pairs(tables)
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
        say("$region hourly: $(length(rows)) hours; correlation $(r4(cor(o.generation, unc_all[rows]))) " *
                "uncalibrated, $(r4(cor(o.generation, cal_all[rows]))) calibrated; least squares a " *
                "$(r4(l.speed_scale)), b $(r4(ls_rows.ls_speed_offset[end])); eq. 6 a $(r4(e.speed_scale))")
    end
    weather = acorn = cf_unc = cf_cal = cap = nothing
    GC.gc()

    # utility PV: the clear-sky index mapping of TGW's GHI, pooled over the stations and the PV plants' cells, then
    # the DC losses by region
    pg, psites = pv_sites(g)
    pg.used = trues(nrow(pg))
    py_pv = plant_years(pg, e923, "PV", years)
    pv_plant_gens = Dict(k.plant_code => v.Name for (k, v) in pairs(groupby(pg, :plant_code)))
    pv_site = Dict(r.Name => r.site for r in eachrow(pg))
    pv_capacity = Dict(r.Name => Float64(r.capacity_mw) for r in eachrow(pg))
    pv_region = Dict(r.plant_code => r.region for r in eachrow(pg))
    t0 = time()
    stations = CSV.read(a["stations"], DataFrame; types=Dict(:station => String, :site => String, :region => String))
    obs_kc, station_info = station_kc(stations, a["uscrn"], fit_years, cells)
    pv_cells = cells[in.(cells.cell, Ref(Set(psites.cell))), :]
    ref_kc = cell_kc(pv_cells, dir_of, fit_years)
    mapping = fit_kc_mapping(obs_kc, reduce(vcat, [select(t, :month, :cos_zenith, :kc) for t in values(ref_kc)]))
    mapping = write_mapping(a["kc-mapping"], mapping)
    kc_check = kc_checks(obs_kc, ref_kc, mapping)
    say("clear-sky index mapping: $(nrow(stations)) stations ($(length(unique(stations.site))) sites), " *
        "$(nrow(obs_kc)) station hours, $(nrow(pv_cells)) cells; $(round(Int, time() - t0)) s")
    show(stdout, kc_check[kc_check.season .== "all", :]; summary=false, eltypes=false)
    println()
    ref_kc = nothing
    GC.gc()

    solar_lag = DataFrame[]
    for region in REGIONS
        t0 = time()
        sites = psites[psites.region .== region, :]
        pos = Dict(r.cell => (r.latitude, r.longitude) for r in eachrow(sites))
        by_cell, _ = record_weather(dir_of, years, unique(sites.cell); columns=PV_COLUMNS)
        times = by_cell[first(sites.cell)].time
        hours = Dict(y => findall(==(y), year.(times)) for y in years)
        weather_year(y, m) = Dict(c => pv_weather(w[hours[y], :], pos[c]..., m) for (c, w) in by_cell)
        mapped = Dict(c => DataFrame[] for c in keys(by_cell))
        for y in years, (c, w) in weather_year(y, mapping)
            push!(mapped[c], w)
        end
        mapped = Dict(c => reduce(vcat, p) for (c, p) in mapped)
        py = py_pv[[pv_region[p] == region for p in py_pv.plant_code], :]
        fit = in.(py.year, Ref(fit_years))
        issetequal(py.year[fit], fit_years) || error("$region PV: no plant-years in some of the fit years")
        fit_hours = findall(in(Set(fit_years)), year.(times))
        cap = fit_capacity(sites, times[fit_hours], py[fit, :], pv_plant_gens, pv_site, pv_capacity)
        obs_years = combine(groupby(py[fit, :], :year; sort=true), :mwh => sum => :generation)
        f = fit_pv_losses(sites, Dict(s.name => mapped[s.cell] for s in eachrow(sites)), obs_years; capacity=cap,
                          sun_offset=PV_SUN_OFFSET)
        nrow(f.series) == nrow(obs_years) || error("$region PV: fitted $(nrow(f.series)) of $(nrow(obs_years)) years")
        calibrated_sites = copy(sites)
        calibrated_sites.losses .= f.losses
        n = length(unique(py.plant_code[fit]))
        push!(terms, (region, "utility_pv", missing, missing, f.losses, year_range(fit_years), n, "fit"))

        # each year as cf_runs.jl computes it: uncalibrated (hour means) and calibrated (mapping and fitted losses)
        unc, cal = zeros(nrow(py)), zeros(nrow(py))
        unc_m, cal_m = zeros(nrow(py), 12), zeros(nrow(py), 12)
        fleet = zeros(length(times))           # the region's uncalibrated PV generation (MW), for the solar lag check
        gens = pg[pg.region .== region, :]
        kw = (profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT, sun_offset=PV_SUN_OFFSET)
        for y in years
            raw = weather_year(y, nothing)
            cf_u = capacity_factors(sites, Dict(s.name => raw[s.cell] for s in eachrow(sites)); kw...)
            cal_w = Dict(s.name => mapped[s.cell][hours[y], :] for s in eachrow(sites))
            cf_c = capacity_factors(calibrated_sites, cal_w; kw...)
            rows = findall(==(y), py.year)
            unc[rows] = simulated_years(py[rows, :], cf_u, pv_site, pv_capacity, pv_plant_gens)
            cal[rows] = simulated_years(py[rows, :], cf_c, pv_site, pv_capacity, pv_plant_gens)
            unc_m[rows, :] = simulated_months(py[rows, :], cf_u, pv_site, pv_capacity, pv_plant_gens)
            cal_m[rows, :] = simulated_months(py[rows, :], cf_c, pv_site, pv_capacity, pv_plant_gens)
            fleet[hours[y]] = pv_fleet_mw(gens, cf_u)
        end
        say("$region utility PV: losses $(r4(f.losses)) (observed over simulated with the mapping and " *
            "$(r4(RenewableCF.PVWATTS_LOSSES)) losses: $(r4(f.epsilon)); over uncalibrated: " *
            "$(r4(sum(py.mwh[fit]) / sum(unc[fit])))); $n plants, $(count(fit)) plant-years; " *
            "$(round(Int, time() - t0)) s")
        push!(monthly, monthly_rows("utility_pv", region, py, unc_m, cal_m, e923, "PV", fit_years))
        if haskey(observed_solar, region)
            idx = Dict(t => i for (i, t) in enumerate(times))
            o = observed_solar[region]
            o = o[haskey.(Ref(idx), o.time), :]
            rows = [idx[t] for t in o.time]
            push!(solar_lag, DataFrame(region=region, shift_hours=collect(LAGS), hours=length(rows),
                                       cor_uncalibrated=[lag_cor(o.generation, fleet, rows, times, k) for k in LAGS]))
        end
        py.region .= region
        py.uncalibrated, py.calibrated = unc, cal
        insertcols!(py, 1, :kind => "utility_pv")
        push!(plant_rows, py)
        by_cell = mapped = nothing
        GC.gc()
    end

    # terms: copies for offshore wind, distributed PV and IESO
    fitted = copy(terms)
    for r in eachrow(fitted)
        other = r.kind == "onshore_wind" ? "offshore_wind" : "distributed_pv"
        push!(terms, (r.region, other, r.epsilon, r.eq6_speed_scale, r.losses, r.fit_years, r.plants,
                      "$(r.region) $(r.kind)"))
    end
    for r in eachrow(terms[terms.region .== "NYIS", :])
        push!(terms, ("IESO", r.kind, r.epsilon, r.eq6_speed_scale, r.losses, r.fit_years, r.plants,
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
    for (k, tables) in hourly_tables
        write_table(joinpath(d, "$k.csv"), vcat(tables...))
    end
    write_table(joinpath(d, "solar_lag.csv"), vcat(solar_lag...))
    m = vcat(monthly...)
    m.calibrated_over_observed = m.calibrated ./ m.observed
    write_table(joinpath(d, "monthly.csv"), m)
    write_table(joinpath(d, "kc.csv"), kc_check)
    write_table(joinpath(d, "kc_stations.csv"), station_info)
    write_table(joinpath(d, "least_squares.csv"), ls_rows)

    say("\nheld out ($(year_range(test_years))): calibrated over EIA-923")
    show(stdout, annual[annual.set .== "test", [:region, :kind, :plants, :observed, :calibrated_over_observed]];
         summary=false, eltypes=false)
    say("\nwrote $(a["terms"]), $(a["kc-mapping"]) and the checks in $d")
end

main(ARGS)
