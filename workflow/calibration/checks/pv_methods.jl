# A check of the hourly shape of PV output under three calibrations, for the report's sections "Epsilon against an
# irradiance scale for PV" and "Clear-sky index mapping for PV" (data/calibration/README.md). It compares three
# simulated fleets with EIA-930's hourly solar for ISONE and PJM: the uncalibrated fleet from TGW's instantaneous
# weather (divided by its mean, the same series as the epsilon correction used until 15 December 2026), the same with
# an irradiance scale fitted to the same plant-years (RenewableCF's fit_pv, used until 14 December 2026), and the fleet
# that cf_runs.jl computes with the terms: hour means, GHI corrected by the clear-sky index mapping, and the region's
# fitted losses. The workflow does not run this script.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/checks/pv_methods.jl --data-root <data root> \
#       --extraction <folder> --eia923 <CSV> --nyiso <CSV> --eia930 <CSV> --uscrn <folder> --demand <CSV> \
#       --out <folder>
#
# Inputs: calibrate.jl's arguments and defaults (--fit-years 2012-2018 and so on; --terms and --kc-mapping are read,
# and --alpha, --stations and --checks are ignored), and --demand, eia930_demand.jl's hourly demand by BA. It reads
# calibrate.jl without its final main(ARGS) to share its functions.
#
# For each of ISONE and PJM, the fleet is every modeled utility PV generator online, as in calibrate.jl's solar lag
# check. For the first two series, each simulated hour is the mean of the fleet's output at the observed hour's two
# ends; the mapped series is computed from hour means, and its value at the hour's end is the hour's. ISONE's
# EIA-930 values are hour-ending means; PJM's are taken as hour-beginning, since the lag check (solar_lag.csv) peaks an
# hour later for PJM than for ISONE. Each series is divided by its own mean over the hours EIA-930 reports (July 2018
# to December 2019, imputed hours left out), because EIA-930's solar covers only part of EIA-923's (14% in ISONE and
# 51% in PJM in 2019). Demand is paired with solar by the same EIA-930 time stamp, in PJM as well.
#
# Writes, in --out:
# - pv_methods.csv: by region and series (observed, uncalibrated_epsilon, irradiance_scale, kc_mapping), the hours,
#   the fitted epsilon and irradiance scale, quantiles of the normalized hourly series (q50 to q999), the correlation
#   and root-mean-square error against the observed, and, for the simulated series, the 99% and 99.9% quantiles and the
#   maximum of the fleet's hourly capacity factor (generation over the capacity online; for the epsilon correction,
#   epsilon times the uncalibrated capacity factor);
# - pv_methods_diurnal.csv: the mean normalized series by season (summer, June-August; winter, December-February) and
#   hour ending (EST), which plot_pv_methods.jl draws;
# - pv_methods_peaks.csv: the mean normalized series in the hours of the season's top 1% and top 10% of the BA's demand;
# - pv_methods_hourly.csv: the normalized hourly series, with the hour ending (EST) and the BA's demand.

const CALIBRATE = normpath(joinpath(@__DIR__, "..", "calibrate.jl"))
let code = read(CALIBRATE, String)
    include_string(Main, replace(code, r"\nmain\(ARGS\)\s*$" => "\n"), CALIBRATE)
end

const PROBS = [0.5, 0.9, 0.95, 0.99, 0.999]
const SEASONS = (summer=(6, 7, 8), winter=(12, 1, 2))
const HOUR_BEGINNING = Set(["PJM"])         # regions whose EIA-930 solar is stamped at the start of its hour

"""calibrate.jl's arguments, and this script's own --demand and --out."""
function methods_arguments(args)
    rest = String[]
    own = Dict{String, String}()
    i = 1
    while i <= length(args)
        if args[i] in ("--demand", "--out")
            own[args[i][3:end]] = args[i + 1]
            i += 2
        else
            push!(rest, args[i])
            i += 1
        end
    end
    haskey(own, "demand") && haskey(own, "out") || error("--demand and --out are required")
    return arguments(rest), own["demand"], own["out"]
end

"""Capacity online (MW) in each hour of `times`, of the generators in `gens`."""
function capacity_online(gens, times)
    out = zeros(length(times))
    for r in eachrow(gens)
        ismissing(r.online) && continue
        on = times .>= DateTime(r.online)
        ismissing(r.retired) || (on .&= times .< DateTime(r.retired))
        out .+= r.capacity_mw .* on
    end
    return out
end

"""
The simulated value for each observed hour: the mean of the instantaneous `sim` (at `times`) at the two ends of the
hour the observation covers. EIA-930 stamps each hour (`obs_times`, UTC) at its end; with `hour_beginning`, the stamp
is taken as the hour's start. Returns the values and the hour ending (EST) of the covered hour; an hour whose ends
are not both in `times` gives `missing`.
"""
function hourly_means(sim, times, obs_times, hour_beginning)
    idx = Dict(t => i for (i, t) in enumerate(times))
    shift = hour_beginning ? Hour(1) : Hour(0)
    vals = Vector{Union{Missing, Float64}}(missing, length(obs_times))
    for (k, t) in enumerate(obs_times)
        e = t + shift
        haskey(idx, e) && haskey(idx, e - Hour(1)) && (vals[k] = (sim[idx[e] - 1] + sim[idx[e]]) / 2)
    end
    ending_est = [hour(t + shift - Hour(5)) for t in obs_times]
    return vals, ending_est
end

"""
The simulated value for each observed hour from a series of hour means `sim` stamped at the end of their hour
(`times`): the value at the end of the hour the observation covers, as in hourly_means, or `missing`.
"""
function hour_values(sim, times, obs_times, hour_beginning)
    idx = Dict(t => i for (i, t) in enumerate(times))
    shift = hour_beginning ? Hour(1) : Hour(0)
    return [haskey(idx, t + shift) ? sim[idx[t + shift]] : missing for t in obs_times]
end

function main_methods(args)
    a, demand_path, out = methods_arguments(args)
    study = read_study(a["study"])
    terms = read_terms(a["terms"])
    mapping = read_kc_mapping(a["kc-mapping"], terms)
    losses = Dict(r.region => r.losses for r in eachrow(terms) if r.kind == "utility_pv")
    fit_years, test_years = parse_years(a["fit-years"]), parse_years(a["test-years"])
    years = sort(union(fit_years, test_years))
    dir_of(y) = joinpath(a["extraction"], experiment(study, "historical", y))
    cells = read_cells(dir_of(first(parse_years(a["calibration-years"]))))
    gen = joinpath(a["data-root"], "runs", study["runs"]["least_cost"], "config", "gen")
    ny = vcat([CSV.read(joinpath(gen, f), DataFrame; select=[:zone, :latitude, :longitude], types=Dict(:zone => String))
               for f in ("wind_config.csv", "solar_upv_config.csv")]...)
    g = generators(a["eia860"], cells, ny)
    e923 = CSV.read(a["eia923"], DataFrame; types=Dict(:prime_mover => String))
    _, observed_solar = observed_hourly(a["nyiso"], a["eia930"])
    demand = CSV.read(demand_path, DataFrame; types=Dict(:time => DateTime, :ba => String),
                      dateformat=dateformat"yyyy-mm-dd HH:MM:SS")
    pg, psites = pv_sites(g)
    pg.used = trues(nrow(pg))
    py_pv = plant_years(pg, e923, "PV", years)
    pv_plant_gens = Dict(k.plant_code => v.Name for (k, v) in pairs(groupby(pg, :plant_code)))
    pv_site = Dict(r.Name => r.site for r in eachrow(pg))
    pv_capacity = Dict(r.Name => Float64(r.capacity_mw) for r in eachrow(pg))
    pv_region = Dict(r.plant_code => r.region for r in eachrow(pg))
    stats, diurnal, peaks, hourly = DataFrame[], DataFrame[], DataFrame[], DataFrame[]
    for (region, ba) in (("ISONE", "ISNE"), ("PJM", "PJM"))
        sites = psites[psites.region .== region, :]
        by_cell, _ = record_weather(dir_of, years, unique(sites.cell); columns=[:ghi, :temperature, :wind_speed])
        weather = Dict(s.name => by_cell[s.cell] for s in eachrow(sites))
        times = by_cell[first(sites.cell)].time
        py = py_pv[[pv_region[p] == region for p in py_pv.plant_code], :]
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
        obs_years = combine(groupby(fit_py, :year; sort=true), :mwh => sum => :generation)
        fit = fit_pv(sites, weather, obs_years; capacity=cap)
        say("$region: epsilon $(r4(fit.epsilon)), irradiance scale $(r4(fit.ghi_scale))")

        # the fleets over the years EIA-930 covers
        o = observed_solar[region]
        o = o[in.(year.(o.time), Ref(years)), :]
        sim_years = sort(unique(year.(o.time)))
        h = findall(in(Set(sim_years)), year.(times))
        gens = pg[pg.region .== region, :]
        unc, scl, kcm = zeros(length(h)), zeros(length(h)), zeros(length(h))
        scaled = copy(sites)
        scaled.ghi_scale .= fit.ghi_scale
        calibrated = copy(sites)
        calibrated.losses .= losses[region]
        pos = Dict(r.cell => (r.latitude, r.longitude) for r in eachrow(sites))
        for y in sim_years
            hy = findall(==(y), year.(times[h]))
            wy = Dict(s.name => by_cell[s.cell][h[hy], :] for s in eachrow(sites))
            unc[hy] = pv_fleet_mw(gens, capacity_factors(sites, wy; profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT))
            scl[hy] = pv_fleet_mw(gens, capacity_factors(scaled, wy; profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT))
            pw = Dict(c => pv_weather(by_cell[c][h[hy], :], pos[c]..., mapping) for c in unique(sites.cell))
            cf_k = capacity_factors(calibrated, Dict(s.name => pw[s.cell] for s in eachrow(sites));
                                    profile=WIND_PROFILE, wind_height=PROFILE_HEIGHT, sun_offset=PV_SUN_OFFSET)
            kcm[hy] = pv_fleet_mw(gens, cf_k)
        end
        online = capacity_online(gens, times[h])
        hb = region in HOUR_BEGINNING
        u, ending = hourly_means(unc, times[h], o.time, hb)
        s, _ = hourly_means(scl, times[h], o.time, hb)
        c, _ = hourly_means(online, times[h], o.time, hb)
        k = hour_values(kcm, times[h], o.time, hb)
        ok = .!ismissing.(u) .& .!ismissing.(k)
        obs, u, s, c, k, ending, t = o.generation[ok], Float64.(u[ok]), Float64.(s[ok]), Float64.(c[ok]),
                                     Float64.(k[ok]), ending[ok], o.time[ok]
        series = (observed=obs ./ mean(obs), uncalibrated_epsilon=u ./ mean(u), irradiance_scale=s ./ mean(s),
                  kc_mapping=k ./ mean(k))
        d = demand[demand.ba .== ba, :]
        dem = Dict(zip(d.time, d.demand_mw))
        load = [get(dem, x, missing) for x in t]
        push!(hourly, DataFrame(region=region, time=t, hour_ending_est=ending, demand=load, observed=series.observed,
                                uncalibrated_epsilon=series.uncalibrated_epsilon,
                                irradiance_scale=series.irradiance_scale, kc_mapping=series.kc_mapping))
        cf = (observed=missing, uncalibrated_epsilon=fit.epsilon .* u ./ c, irradiance_scale=s ./ c,
              kc_mapping=k ./ c)
        for (name, x) in pairs(series)
            q = quantile(x, PROBS)
            row = DataFrame(region=region, series=String(name), hours=length(x), epsilon=fit.epsilon,
                            ghi_scale=fit.ghi_scale, q50=q[1], q90=q[2], q95=q[3], q99=q[4], q999=q[5],
                            cor=cor(x, series.observed), rmse=sqrt(mean((x .- series.observed) .^ 2)))
            f = cf[name]
            qc = ismissing(f) ? fill(missing, 3) : quantile(f, [0.99, 0.999, 1.0])
            row.cf_q99, row.cf_q999, row.cf_max = [qc[1]], [qc[2]], [qc[3]]
            push!(stats, row)
        end
        m = month.(t .- Hour(5))
        for (season, months) in pairs(SEASONS)
            in_season = in.(m, Ref(months))
            for hr in 0:23
                k = in_season .& (ending .== hr)
                push!(diurnal, DataFrame([:region => [region], :season => [String(season)], :hour_ending_est => [hr],
                                          [n => [mean(x[k])] for (n, x) in pairs(series)]...]))
            end
            has = in_season .& .!ismissing.(load)
            l = Float64.(load[has])
            for top in (0.01, 0.10)
                k = findall(has)[l .>= quantile(l, 1 - top)]
                push!(peaks, DataFrame([:region => [region], :season => [String(season)], :top_share => [top],
                                        :hours => [length(k)], [n => [mean(x[k])] for (n, x) in pairs(series)]...]))
            end
        end
        by_cell = weather = nothing
        GC.gc()
    end
    write_table(joinpath(out, "pv_methods.csv"), vcat(stats...))
    write_table(joinpath(out, "pv_methods_diurnal.csv"), vcat(diurnal...))
    write_table(joinpath(out, "pv_methods_peaks.csv"), vcat(peaks...))
    write_table(joinpath(out, "pv_methods_hourly.csv"), vcat(hourly...))
    show(stdout, vcat(stats...); summary=false, eltypes=false, allcols=true)
    println()
    show(stdout, vcat(peaks...); summary=false, eltypes=false, allcols=true)
    println()
end

main_methods(ARGS)
