# Helpers for TGW weather extracted at grid cells by extract_tgw_sites.py, shared by cf_runs.jl and cf_neighbors.jl
# (each includes study.jl first, then this file): an extraction's weather tables, the 8,760 hours of a year without
# 29 February (RenewableCF.standard_hours), hub-height wind from acorn-julia's profile, the nearest extracted cell of a
# site, calibration terms and the capacity factors.
#
# Hub-height wind (acorn-julia's profile): the 100 m wind is TGW's 10 m wind times 10^alpha, with alpha by month, UTC
# hour and NYISO zone from data/weather/alpha_2007_2013.csv (data/weather/README.md gives its source); zones H and I
# take G's exponents. RenewableCF's power law with exponent 1/7 then estimates each turbine's hub-height wind from the
# 100 m wind.
#
# Calibration terms (optional): a CSV table with columns region (NYIS for New York, or ISONE, PJM or IESO), kind
# (onshore_wind, offshore_wind, utility_pv or distributed_pv) and any of RenewableCF's site-table columns
# speed_scale, speed_offset and ghi_scale. Each site of that region and kind takes the row's values; other sites keep
# RenewableCF's defaults, which leave the capacity factors uncalibrated.

using Arrow
using CSV
using DataFrames
using Dates
using RenewableCF
using Statistics

const ALPHA = joinpath(REPO, "data", "weather", "alpha_2007_2013.csv")
const CALIBRATION_COLUMNS = ("speed_scale", "speed_offset", "ghi_scale")

"""acorn-julia's wind-shear exponents, (month, UTC hour, zone) => alpha, from a table with those columns."""
function read_alpha(path::AbstractString=ALPHA)
    a = CSV.read(path, DataFrame; types=Dict(:zone => String))
    return Dict((r.month, r.hour, r.zone) => Float64(r.alpha) for r in eachrow(a))
end

"""The zone whose exponents a NYISO zone takes (H and I have none of their own)."""
alpha_zone(zone::AbstractString) = zone in ("H", "I") ? "G" : String(zone)

"""A copy of the weather table `w` whose wind_speed is the 100 m wind of acorn-julia's profile in `zone`."""
function acorn_weather(w::AbstractDataFrame, zone::AbstractString, alpha::AbstractDict)
    z = alpha_zone(zone)
    out = copy(w)
    out.wind_speed = [u * 10^alpha[(month(t), hour(t), z)] for (u, t) in zip(w.wind_speed, w.time)]
    return out
end

"""
    weather_tables(path)

The weather tables of one tgw_<year>.arrow, by cell, in RenewableCF's columns: time, wind_speed (the 10 m wind's
speed from U10 and V10), temperature (T2), pressure (PSFC), specific_humidity (from the mixing ratio Q2) and ghi
(SWDOWN).
"""
function weather_tables(path::AbstractString)
    t = DataFrame(Arrow.Table(path); copycols=true)
    t.cell = String.(t.cell)
    out = Dict{String, DataFrame}()
    for g in groupby(t, :cell)
        out[g.cell[1]] = DataFrame(time=DateTime.(g.time), wind_speed=Float64.(hypot.(g.U10, g.V10)),
                                   temperature=Float64.(g.T2), pressure=Float64.(g.PSFC),
                                   specific_humidity=Float64.(g.Q2 ./ (1 .+ g.Q2)), ghi=Float64.(g.SWDOWN))
    end
    return out
end

"""
    fill_hours(w, year)

Every standard hour of `year` (RenewableCF.standard_hours). An hour the extraction lacks takes the weather of the next
hour it has, or of the last hour at the end of the year. Returns the table and the number of hours filled.
"""
function fill_hours(w::AbstractDataFrame, year::Integer)
    hours = standard_hours(year)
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
    cols = intersect(names(t), CALIBRATION_COLUMNS)
    isempty(cols) && error("$path has none of the columns $(join(CALIBRATION_COLUMNS, ", "))")
    nrow(unique(t, [:region, :kind])) == nrow(t) || error("$path repeats a region and kind")
    return t
end

"""
    site_table_for(site_names, kinds, latitudes, longitudes, regions, terms)

RenewableCF's site table for the given sites, with each site's calibration terms from `terms` (by region and kind), or
RenewableCF's defaults where `terms` is `nothing` or has no row for the site.
"""
function site_table_for(site_names, kinds, latitudes, longitudes, regions, terms)
    sites = DataFrame(name=site_names, kind=kinds, latitude=latitudes, longitude=longitudes)
    if terms !== nothing
        rows = Dict((r.region, r.kind) => r for r in eachrow(terms))
        for c in intersect(names(terms), CALIBRATION_COLUMNS)
            sites[!, c] = [haskey(rows, (r, k)) ? rows[(r, k)][c] : missing for (r, k) in zip(regions, kinds)]
        end
    end
    return site_table(sites)
end

"""
    tgw_capacity_factors(sites, weather, cell_of, zone_of, alpha)

Capacity factors of RenewableCF's site table `sites`, each site taking the weather of its cell (`cell_of[name]`), with
the 100 m wind of acorn-julia's profile in its zone (`zone_of[name]`) for wind sites.
"""
function tgw_capacity_factors(sites, weather, cell_of, zone_of, alpha)
    w = Dict{String, DataFrame}()
    for s in eachrow(sites)
        c = weather[cell_of[s.name]]
        w[s.name] = endswith(s.kind, "wind") ? acorn_weather(c, zone_of[s.name], alpha) : c
    end
    return capacity_factors(sites, w; profile=PowerLaw(), wind_height=100)
end
