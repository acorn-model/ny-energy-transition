# The hydro capacity factor of IESO's units for cf_neighbors.jl (which includes study.jl first, then this file), from
# the terms that workflow/hydro/ieso.jl derives from IESO's reports into <data root>/ieso (data/hydro/README.md gives
# the method):
#
#   cf(t) = w * GL(t) + (1 - w) * R(month, hour)
#
# - w: the Great Lakes plants' (Sir Adam Beck's and Saunders's) share of the hydro capacity in IESO's reports;
# - GL(t): New York's Niagara (hydro_00) and St. Lawrence (hydro_03) series, each multiplied by a fixed factor that
#   makes its mean over the great-lakes years equal Beck's or Saunders's, capped at 1, and averaged with Beck's and
#   Saunders's capacities as weights. Year-to-year changes in New York's two series carry through;
# - R: the mean capacity factor of the rest of the hydro in IESO's reports by month and hour, the same in every
#   weather year and climate. Its hour is IESO's delivery hour (ending at h:00 Eastern Standard Time), so an hour
#   beginning at UTC stamp t takes R(month(t - 5 h), hour(t - 5 h) + 1).

const IESO_UTC_SHIFT = Hour(5)          # Eastern Standard Time is UTC - 5 h

"""
    read_ieso_hydro(dir)

The IESO hydro terms in `dir`: a named tuple of the parameters (a Dict of ieso_hydro_parameters.csv's name => value)
and the rest's climatology, a 12 x 24 matrix by month and IESO delivery hour (ieso_hydro_rest_cf.csv).
"""
function read_ieso_hydro(dir)
    files = joinpath.(dir, ["ieso_hydro_parameters.csv", "ieso_hydro_rest_cf.csv"])
    absent = filter(!isfile, files)
    isempty(absent) || error("no $(join(absent, " or ")): run workflow/hydro/ieso.jl --data-root <data root> " *
                             "--downloads <folder> first, which writes IESO's hydro terms to <data root>/ieso")
    p = CSV.read(joinpath(dir, "ieso_hydro_parameters.csv"), DataFrame; types=Dict(:name => String))
    params = Dict(zip(p.name, Float64.(p.value)))
    need = ["great_lakes_share", "beck_capacity_mw", "saunders_capacity_mw", "niagara_factor", "st_lawrence_factor"]
    absent = setdiff(need, keys(params))
    isempty(absent) || error("$(joinpath(dir, "ieso_hydro_parameters.csv")) lacks $(join(absent, ", "))")
    r = CSV.read(joinpath(dir, "ieso_hydro_rest_cf.csv"), DataFrame)
    rest = fill(NaN, 12, 24)
    for row in eachrow(r)
        rest[row.month, row.hour] = row.cf
    end
    any(isnan, rest) && error("$(joinpath(dir, "ieso_hydro_rest_cf.csv")) lacks some of the 288 months and hours")
    return (params=params, rest=rest)
end

"""
    ieso_hydro_cf(shared, times, ieso)

IESO's hydro capacity factor at each hour, from a year's shared hydro table (hydro.jl's hydro_<year>.csv, whose rows
are the hours of `times`, each the UTC DateTime at which the hour begins) and the terms of `read_ieso_hydro`.
"""
function ieso_hydro_cf(shared, times, ieso)
    p = ieso.params
    niagara = min.(p["niagara_factor"] .* Float64.(shared.hydro_00), 1.0)
    st_lawrence = min.(p["st_lawrence_factor"] .* Float64.(shared.hydro_03), 1.0)
    beck, saunders = p["beck_capacity_mw"], p["saunders_capacity_mw"]
    great_lakes = (beck .* niagara .+ saunders .* st_lawrence) ./ (beck + saunders)
    est = times .- IESO_UTC_SHIFT
    rest = [ieso.rest[month(t), hour(t) + 1] for t in est]
    w = p["great_lakes_share"]
    return w .* great_lakes .+ (1 - w) .* rest
end
