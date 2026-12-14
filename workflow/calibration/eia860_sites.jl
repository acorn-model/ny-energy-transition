# Wind and solar generators of NYISO, ISO-NE and PJM from EIA-860, as a site table for calibrating capacity factors.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/eia860_sites.jl <EIA-860 folder> <out CSV> \
#       [--bas NYIS,ISNE,PJM] [--since 2015]
#
# <EIA-860 folder> is one year's EIA-860 release, unzipped (e.g. eia8602019.zip from
# https://www.eia.gov/electricity/data/eia860/), holding 2___Plant_Y<year>.xlsx, 3_2_Wind_Y<year>.xlsx and
# 3_3_Solar_Y<year>.xlsx. Generators are kept if their plant's balancing authority (Balancing Authority Code) is one of
# --bas, and if they are operable or were retired in --since or later; canceled generators are dropped.
#
# Writes one row per generator: Name (<plant code>_<generator id>), plant_code, generator_id, plant_name, state, ba,
# kind (onshore_wind or utility_pv; offshore wind is not told apart here), latitude and longitude (the plant's),
# capacity_mw (nameplate, AC), online (first day of the operating month), retired (first day of the retirement month,
# empty if operable), and by technology:
# - wind: turbines, manufacturer, model, hub_height_m (from feet), design_wind_speed_ms (from mph; EIA-860's form
#   asks for the average annual wind speed at the site);
# - solar: dc_capacity_mw, tracking (single_axis, dual_axis, fixed or east_west_fixed, from the first of those the
#   generator reports, else empty), tilt and azimuth (degrees, as reported).
# Solar generators that are not photovoltaic (prime mover other than PV) are dropped. Numbers are written to six
# significant digits.

include(joinpath(@__DIR__, "common.jl"))

using ArgParse
using XLSX

const FEET_TO_M = 0.3048
const MPH_TO_MS = 0.44704
# the first flag in this order that a generator reports sets its tracking
const TRACKING = ("Single-Axis Tracking?" => "single_axis", "Dual-Axis Tracking?" => "dual_axis",
                  "Fixed Tilt?" => "fixed", "East West Fixed Tilt?" => "east_west_fixed")
const COLUMNS = [:Name, :plant_code, :generator_id, :plant_name, :state, :ba, :kind, :latitude, :longitude,
                 :capacity_mw, :online, :retired, :turbines, :manufacturer, :model, :hub_height_m,
                 :design_wind_speed_ms, :dc_capacity_mw, :tracking, :tilt, :azimuth]

function arguments(args)
    s = ArgParseSettings(; description="EIA-860 wind and solar generators as a site table")
    @add_arg_table! s begin
        "folder"
            required = true
            help = "one year's EIA-860 release, unzipped"
        "out"
            required = true
            help = "site table to write"
        "--bas"
            default = "NYIS,ISNE,PJM"
            help = "balancing authority codes"
        "--since"
            arg_type = Int
            default = 2015
            help = "keep generators retired in this year or later"
    end
    return parse_args(args, s)
end

"""The workbook <stem>_Y<year>.xlsx in `folder` (the year is read from the file name)."""
function workbook(folder, stem)
    files = sort(filter(f -> startswith(f, "$(stem)_Y") && endswith(f, ".xlsx"), readdir(folder)))
    length(files) == 1 || error("expected one $(stem)_Y<year>.xlsx in $folder, found $files")
    return joinpath(folder, files[1])
end

"""A cell's value, with blank strings (EIA-860 often writes " ") as `missing`."""
clean(x) = x isa AbstractString && isempty(strip(x)) ? missing : x

"""One sheet as a table of raw values; EIA-860's workbooks have a title row above the header."""
function read_sheet(path, sheet)
    m = XLSX.readxlsx(path)[sheet][:]
    header = string.(m[2, :])
    body = m[3:end, :]
    keep = [any(!ismissing, r) for r in eachrow(body)]
    return DataFrame([clean.(body[keep, j]) for j in eachindex(header)], header)
end

"""A number from a cell (Python's pd.to_numeric with errors="coerce"): numbers as they are, numeric text parsed."""
number(x::Number) = Float64(x)
number(x::AbstractString) = something(tryparse(Float64, strip(x)), missing)
number(::Missing) = missing

"""The first day of the month, or `missing` if the year or month is missing."""
month_start(y, m) = ismissing(number(y)) || ismissing(number(m)) ? missing :
                    Date(Int(number(y)), Int(number(m)), 1)

"""Text of a cell as pandas' astype(str) writes it, stripped."""
text(x::Integer) = string(x)
text(x::AbstractFloat) = string(x)
text(x::AbstractString) = String(strip(x))
text(::Missing) = missing

"""Operable generators and those retired in `since` or later, from both sheets of a technology workbook."""
function generators(path, since)
    op = read_sheet(path, "Operable")
    gone = read_sheet(path, "Retired and Canceled")
    gone = gone[coalesce.(gone.Status .== "RE", false) .&
                coalesce.(number.(gone[!, "Retirement Year"]) .>= since, false), :]
    g = vcat(op, gone; cols=:union)
    g.online = month_start.(g[!, "Operating Year"], g[!, "Operating Month"])
    g.retired = month_start.(g[!, "Retirement Year"], g[!, "Retirement Month"])
    return g
end

"""The columns that wind and solar generators share, with each plant's coordinates and balancing authority."""
function common(g, plants, kind)
    code = Int.(number.(g[!, "Plant Code"]))
    p = [get(plants, c, nothing) for c in code]
    any(isnothing, p) && error("plants missing from the plant workbook: $(unique(code[isnothing.(p)]))")
    gid = text.(g[!, "Generator ID"])
    return DataFrame(Name=string.(code, "_", gid), plant_code=code, generator_id=gid,
                     plant_name=text.(g[!, "Plant Name"]), state=text.(g[!, "State"]),
                     ba=[x.ba for x in p], kind=kind, latitude=[x.latitude for x in p],
                     longitude=[x.longitude for x in p], capacity_mw=number.(g[!, "Nameplate Capacity (MW)"]),
                     online=g.online, retired=g.retired)
end

function wind(folder, plants, since)
    g = generators(workbook(folder, "3_2_Wind"), since)
    out = common(g, plants, "onshore_wind")
    out.turbines = number.(g[!, "Number of Turbines"])
    out.manufacturer = text.(g[!, "Predominant Turbine Manufacturer"])
    out.model = text.(g[!, "Predominant Turbine Model Number"])
    out.hub_height_m = number.(g[!, "Turbine Hub Height (Feet)"]) .* FEET_TO_M
    out.design_wind_speed_ms = number.(g[!, "Design Wind Speed (mph)"]) .* MPH_TO_MS
    return out
end

function solar(folder, plants, since)
    g = generators(workbook(folder, "3_3_Solar"), since)
    g = g[coalesce.(g[!, "Prime Mover"] .== "PV", false), :]
    out = common(g, plants, "utility_pv")
    out.dc_capacity_mw = number.(g[!, "DC Net Capacity (MW)"])
    out.tracking = map(eachrow(g)) do r
        i = findfirst(((c, _),) -> coalesce(r[c] == "Y", false), TRACKING)
        i === nothing ? missing : last(TRACKING[i])
    end
    out.tilt = number.(g[!, "Tilt Angle"])
    out.azimuth = number.(g[!, "Azimuth Angle"])
    return out
end

function sites(folder, bas, since)
    p = read_sheet(workbook(folder, "2___Plant"), 1)
    plants = Dict(Int(number(r["Plant Code"])) => (latitude=number(r.Latitude), longitude=number(r.Longitude),
                                                   ba=text(r["Balancing Authority Code"])) for r in eachrow(p))
    out = vcat(wind(folder, plants, since), solar(folder, plants, since); cols=:union)
    out = out[[!ismissing(b) && b in bas for b in out.ba], :]
    nocoord = unique(out.plant_code[ismissing.(out.latitude)])
    isempty(nocoord) || error("no coordinates for the plants $(sort(nocoord))")
    twice = out.Name[nonunique(out, :Name)]
    isempty(twice) || error("generators listed twice: $(sort(twice))")
    return sort!(select!(out, COLUMNS), [:kind, :ba, :plant_code, :generator_id])
end

function main(args)
    a = arguments(args)
    s = sites(a["folder"], String.(strip.(split(a["bas"], ","))), a["since"])
    t = copy(s)
    for c in (:latitude, :longitude, :capacity_mw, :turbines, :hub_height_m, :design_wind_speed_ms, :dc_capacity_mw,
              :tilt, :azimuth)
        t[!, c] = g6.(t[!, c])
    end
    write_csv(a["out"], t)
    summary = combine(groupby(s, [:kind, :ba]), nrow => :generators, :plant_code => (x -> length(unique(x))) => :plants,
                      :capacity_mw => (x -> round(sum(x); digits=1)) => :mw,
                      :retired => (x -> count(!ismissing, x)) => :retired)
    show(stdout, summary; summary=false, eltypes=false)
    println()
    println("wrote $(a["out"]): $(nrow(s)) generators at $(nrow(unique(s, [:latitude, :longitude]))) sites")
end

main(ARGS)
