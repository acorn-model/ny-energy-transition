# Helpers for TGW weather extracted at grid cells by extract_tgw_sites.jl, shared by cf_runs.jl, cf_neighbors.jl and
# calibration/calibrate.jl (each includes study.jl first, then this file): an extraction's weather tables, the 8,760
# hours of a year without 29 February (RenewableCF.standard_hours), the weather of several years at once, the wind
# model, the PV weather (hour means, with GHI corrected by the clear-sky index mapping), the nearest extracted cell of a
# site, calibration terms and the capacity factors.
#
# Hub-height wind: a power law whose exponent is found each hour from TGW's own wind at two heights, 10 m (U10 and V10)
# and the lowest model level (WSPD): RenewableCF's TwoHeightPowerLaw. The exponent therefore follows the weather of each
# hour, over land and sea and in every climate (docs/study_design.md). The runs' wind units have hubs at 100 m
# (HUB_HEIGHT).
#
# PV weather: TGW's values are instantaneous at its UTC stamps, and a PV series is computed from hour means, the mean of
# the values at the two ends of the hour ending at each stamp (GHI, temperature and wind speed), with the sun's position
# at the middle of the hour (PV_SUN_OFFSET). ACORN's load is stamped at the start of its hour, so the PV series are
# written at the start of theirs too (start_of_hour). With a clear-sky index mapping (calibrate.jl's
# data/calibration/kc_mapping_tgw.csv), each cell's GHI is then corrected by RenewableCF.correct_ghi, one weather year
# at a time: an hour's quantile level is taken within its cell's year (pv_weather).
#
# Calibration terms (optional): a CSV table with columns region (NYIS for New York, or ISONE, PJM or IESO), kind
# (onshore_wind, offshore_wind, utility_pv or distributed_pv) and any of:
# - one or both of RenewableCF's site-table columns speed_scale and speed_offset, which each wind site of the row's
#   region and kind takes as they are. calibrate.jl fits speed_scale alone.
# - losses (PV only): the DC losses of each PV site of the row's region and kind (RenewableCF's site-table column),
#   fitted to the weather corrected by the clear-sky index mapping. Terms therefore need the mapping (read_kc_mapping).
# Other columns are ignored, such as bias, fit_years, plants and source in the table calibrate.jl writes
# (data/calibration/terms_tgw.csv). Wind sites without a row keep RenewableCF's defaults, which leave the capacity
# factors uncalibrated. Every PV site needs losses: with terms, a PV site whose region and kind have no row, or blank
# losses, is an error (site_table_for). A table with an epsilon column, from an earlier calibrate.jl, is an error too:
# its wind series would be uncalibrated. The regions are balancing authorities: cf_neighbors.jl gives PJM_East's and
# PJM_Rest's sites PJM's rows.

using Arrow
using CSV
using DataFrames
using Dates
using RenewableCF
using Statistics

const CALIBRATION_COLUMNS = ("speed_scale", "speed_offset")
const LOSSES_COLUMN = "losses"
const PV_COLUMNS = [:ghi, :temperature, :wind_speed]
const PV_SUN_OFFSET = Minute(-30)           # PV weather is hour means stamped at the end of the hour
const TERMS_REGIONS = ("NYIS", "ISONE", "PJM", "IESO")    # the terms' regions, balancing authorities
const LOWEST_LEVEL = 25.0                   # m, TGW's lowest model level: the middle of a 50 m layer (DZBOT)
const WIND_MODEL = (profile=TwoHeightPowerLaw(), wind_height=10, upper_height=LOWEST_LEVEL)
const HUB_HEIGHT = 100.0                    # m, of the runs' wind units
const WIND_COLUMNS = [:wind_speed, :wind_speed_upper, :temperature, :pressure, :specific_humidity]

"""
    pv_weather(w, latitude, longitude, mapping)

The PV weather of a cell (at `latitude`, `longitude`) from its weather table `w` (one weather year of TGW's
instantaneous values): time and hour means of ghi, temperature and wind_speed (RenewableCF.hour_means; an hour that
follows a gap in `w`, such as 1 March 00:00 without 29 February, keeps its own values), with GHI corrected by the
clear-sky index mapping `mapping` (RenewableCF.correct_ghi) unless it is `nothing`.
"""
function pv_weather(w::AbstractDataFrame, latitude::Real, longitude::Real, mapping)
    out = DataFrame(time=w.time)
    for c in PV_COLUMNS
        out[!, c] = hour_means(w[!, c], w.time)
    end
    mapping === nothing ||
        (out.ghi = correct_ghi(mapping, out.ghi, out.time, latitude, longitude; sun_offset=PV_SUN_OFFSET))
    return out
end

"""
    read_kc_mapping(path, terms)

The clear-sky index mapping of TGW's GHI in `path` (RenewableCF.KcMapping, from a table such as calibrate.jl's
data/calibration/kc_mapping_tgw.csv), or `nothing` if `path` is `nothing`. Calibration terms (`terms`, not `nothing`)
without a mapping are an error, since their PV losses were fitted to the corrected weather.
"""
function read_kc_mapping(path, terms)
    if path === nothing
        terms === nothing || error("calibration terms need the clear-sky index mapping (--kc-mapping, such as " *
                                   "data/calibration/kc_mapping_tgw.csv): their PV losses were fitted with it")
        return nothing
    end
    return KcMapping(CSV.read(path, DataFrame))
end

"""
    weather_tables(path; cells = nothing)

The weather tables of one tgw_<year>.arrow, by cell, in RenewableCF's columns: time, wind_speed (the 10 m wind's
speed from U10 and V10), wind_speed_upper (the lowest model level's, WSPD), temperature (T2), pressure (PSFC),
specific_humidity (from the mixing ratio Q2) and ghi (SWDOWN). With `cells`, only those cells.
"""
function weather_tables(path::AbstractString; cells=nothing)
    a = Arrow.Table(path)
    rows = cells === nothing ? (1:length(a.cell)) : findall(in(Set(String.(cells))), a.cell)
    t = DataFrame([c => getproperty(a, c)[rows] for c in (:time, :cell, :U10, :V10, :WSPD, :T2, :PSFC, :Q2, :SWDOWN)])
    t.cell = String.(t.cell)
    out = Dict{String, DataFrame}()
    for g in groupby(t, :cell)
        out[g.cell[1]] = DataFrame(time=DateTime.(g.time), wind_speed=Float64.(hypot.(g.U10, g.V10)),
                                   wind_speed_upper=Float64.(g.WSPD),
                                   temperature=Float64.(g.T2), pressure=Float64.(g.PSFC),
                                   specific_humidity=Float64.(g.Q2 ./ (1 .+ g.Q2)), ghi=Float64.(g.SWDOWN))
    end
    return out
end

"""
    fill_hours(w, year)
    fill_hours(w, hours)

Every standard hour of `year` (RenewableCF.standard_hours), or the given `hours`. An hour the extraction lacks takes
the weather of the next hour it has, or of the last hour at the end. Returns the table and the number of hours filled.
"""
fill_hours(w::AbstractDataFrame, year::Integer) = fill_hours(w, standard_hours(year))

function fill_hours(w::AbstractDataFrame, hours::AbstractVector{DateTime})
    idx = Dict(t => i for (i, t) in enumerate(w.time))
    have = sort(collect(keys(idx)))
    filled = 0
    rows = map(hours) do h
        haskey(idx, h) && return idx[h]
        filled += 1
        j = searchsortedfirst(have, h)
        idx[have[clamp(j, 1, length(have))]]
    end
    out = w[rows, :]
    out.time = hours
    return out, filled
end

"""The weather tables of every cell for `year`, from <extraction>/<experiment>/tgw_<year>.arrow, every hour filled."""
function year_weather(dir::AbstractString, year::Integer)
    wt = weather_tables(joinpath(dir, "tgw_$year.arrow"))
    filled = 0
    for (c, w) in wt
        wt[c], n = fill_hours(w, year)
        filled = max(filled, n)
    end
    return wt, filled
end

"""Every hour of `year` (UTC), 29 February included."""
calendar_hours(year::Integer) = collect(DateTime(year, 1, 1):Hour(1):DateTime(year, 12, 31, 23))

"""
    record_weather(dir_of, years, cells; columns = nothing)

The weather tables of `cells` over every hour of `years` (calendar_hours, so 29 February is kept), from
<dir_of(year)>/tgw_<year>.arrow, with hours the extraction lacks filled as fill_hours fills them, and with only time
and `columns` if given. Calibration uses these: the fits need whole calendar years. Returns the tables by cell and the
most hours filled in one cell and year.
"""
function record_weather(dir_of, years, cells; columns=nothing)
    parts = Dict(String(c) => DataFrame[] for c in cells)
    filled = 0
    for y in years
        wt = weather_tables(joinpath(dir_of(y), "tgw_$y.arrow"); cells=cells)
        for (c, p) in parts
            haskey(wt, c) || error("cell $c is not in $(joinpath(dir_of(y), "tgw_$y.arrow"))")
            w, n = fill_hours(wt[c], calendar_hours(y))
            push!(p, columns === nothing ? w : select(w, [:time; columns]))
            filled = max(filled, n)
        end
    end
    return Dict(c => reduce(vcat, p) for (c, p) in parts), filled
end

"""The extracted cells of an experiment's folder: cell, cell_latitude, cell_longitude, from its cells.csv."""
read_cells(dir::AbstractString) =
    unique(CSV.read(joinpath(dir, "cells.csv"), DataFrame; types=Dict(:cell => String)),
           :cell)[:, [:cell, :cell_latitude, :cell_longitude]]

"""The extracted cell nearest a site, by great-circle distance, and that distance in km."""
function nearest_cell(cells::AbstractDataFrame, lat::Real, lon::Real)
    d = haversine_km.(lat, lon, cells.cell_latitude, cells.cell_longitude)
    k = argmin(d)
    return cells.cell[k], d[k]
end

"""Calibration terms from a CSV file (tgw.jl's header describes it), or `nothing` for none."""
function read_terms(path)
    path === nothing && return nothing
    t = CSV.read(path, DataFrame; types=Dict(:region => String, :kind => String))
    "epsilon" in names(t) && error("$path has an epsilon column, from an earlier version of calibrate.jl; its " *
                                   "wind terms are now speed_scale, and its PV terms losses")
    used = (CALIBRATION_COLUMNS..., LOSSES_COLUMN)
    isempty(intersect(names(t), used)) && error("$path has none of the columns $(join(used, ", "))")
    nrow(unique(t, [:region, :kind])) == nrow(t) || error("$path repeats a region and kind")
    unknown = setdiff(unique(t.region), TERMS_REGIONS)
    isempty(unknown) || error("$path has rows for $(join(unknown, ", ")): the terms' regions are the balancing " *
                              "authorities $(join(TERMS_REGIONS, ", "))")
    pv = in.(t.kind, Ref(RenewableCF.PV_KINDS))
    label(rows) = join(t.region[rows] .* " " .* t.kind[rows], ", ")
    if LOSSES_COLUMN in names(t)
        bad = [!ismissing(x) && !(0 <= x < 1) for x in t.losses]
        any(bad) && error("$path: losses must be in [0, 1)")
        wind = .!pv .& .!ismissing.(t.losses)
        any(wind) && error("$path: losses for $(label(wind)); the terms' losses are PV's")
    end
    return t
end

"""
    site_table_for(site_names, kinds, latitudes, longitudes, regions, terms)

RenewableCF's site table for the given sites, with wind hubs at HUB_HEIGHT, each wind site's calibration columns
(speed_scale, speed_offset) and each PV site's losses from `terms` (by region and kind), or RenewableCF's defaults
where `terms` is `nothing` or has no row for a wind site. With `terms`, a PV site without losses (no row for its
region and kind, or a blank value) is an error.
"""
function site_table_for(site_names, kinds, latitudes, longitudes, regions, terms)
    sites = DataFrame(name=site_names, kind=kinds, latitude=latitudes, longitude=longitudes,
                      hub_height=[k in RenewableCF.WIND_KINDS ? HUB_HEIGHT : missing for k in kinds])
    if terms !== nothing
        rows = Dict((r.region, r.kind) => r for r in eachrow(terms))
        for c in intersect(names(terms), CALIBRATION_COLUMNS)
            sites[!, c] = [haskey(rows, (r, k)) ? rows[(r, k)][c] : missing for (r, k) in zip(regions, kinds)]
        end
        pv = in.(kinds, Ref(RenewableCF.PV_KINDS))
        loss(r, k) = haskey(rows, (r, k)) && LOSSES_COLUMN in names(terms) ? rows[(r, k)][LOSSES_COLUMN] : missing
        sites[!, LOSSES_COLUMN] = [p ? loss(r, k) : missing for (p, r, k) in zip(pv, regions, kinds)]
        none = findall(pv .& ismissing.(sites[!, LOSSES_COLUMN]))
        if !isempty(none)
            groups = sort(unique(string.(regions[none], " ", kinds[none])))
            error("the calibration terms give no PV losses for $(length(none)) PV sites ($(join(groups, ", "))), " *
                  "such as $(join(first(site_names[none], 5), ", ")); their series would be uncalibrated")
        end
    end
    return site_table(sites)
end

"""
    tgw_capacity_factors(sites, weather, cell_of, mapping)

Capacity factors of RenewableCF's site table `sites`, each site taking the weather of its cell (`cell_of[name]`): for
wind sites, the wind at hub height by WIND_MODEL; for PV sites, pv_weather's hour means, with GHI corrected by
`mapping` unless it is `nothing`, and the sun at the middle of the hour, stamped at the start of the hour
(start_of_hour). `weather` holds one weather year.
"""
function tgw_capacity_factors(sites, weather, cell_of, mapping)
    w = Dict{String, DataFrame}()
    pv = Dict{String, DataFrame}()          # by cell: a cell's PV sites share its PV weather
    for s in eachrow(sites)
        c = cell_of[s.name]
        w[s.name] = s.kind in RenewableCF.WIND_KINDS ? weather[c] :
                    get!(() -> pv_weather(weather[c], s.latitude, s.longitude, mapping), pv, c)
    end
    cf = capacity_factors(sites, w; WIND_MODEL..., sun_offset=PV_SUN_OFFSET)
    return start_of_hour(cf, sites.name[in.(sites.kind, Ref(RenewableCF.PV_KINDS))])
end

"""
    start_of_hour(cf, names)

The capacity factors `cf` of one year with the columns `names`, whose values are for the hour ending at each stamp,
moved to the stamp at which their hour starts, as ACORN's load is stamped. The year's last hour, from 23:00 to 24:00
UTC on 31 December, gets 0: it is after sunset across the study's regions.
"""
function start_of_hour(cf, names)
    out = copy(cf)
    for n in names
        out[!, n] = [cf[2:end, n]; 0.0]
    end
    return out
end
