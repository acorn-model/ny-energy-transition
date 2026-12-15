# Each PJM_East and PJM_Rest bus's share of its region's load and capacity, from the net generation of PJM's plants,
# for build_runs.jl (GenXTools.build_neighbors' bus_shares). The table it writes is data/neighbors/pjm_bus_shares.csv.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/runs/pjm_bus_shares.jl <EIA-860 folder> <EIA-923 zip folder> \
#       <bus_config.csv> <out CSV> [--year 2019]
#
# Inputs:
# - <EIA-860 folder>: one year's EIA-860 release, unzipped, as for workflow/calibration/eia860_sites.jl. Its
#   2___Plant_Y<year>.xlsx gives each plant's state and coordinates.
# - <EIA-923 zip folder>: holds f923_<year>.zip, as workflow/calibration/eia923.jl downloads it.
# - <bus_config.csv>: an ACORN run's config/grid/bus_config.csv in which PJM's external buses have the zones PJM_East
#   and PJM_Rest (ACORN's test_run from NY-Energy-Transition/ACORN.jl#43 on), for the buses' coordinates.
#
# Vivek Srikrishnan decided on 2026-12-14 that PJM's buses take shares of its load and capacity in proportion to
# generation rather than to their ties' ratings. A plant's generation is its net generation in <year> summed over its
# rows of EIA-923's sheet Page 1 Generation and Fuel Data whose balancing authority code is PJM, over every fuel and
# prime mover, and 0 if that sum is negative. Each plant goes to PJM_East or PJM_Rest by pjm_region (workflow/pjm.jl),
# from its state and coordinates in EIA-860's plant workbook, and then to the nearest bus of that region by
# great-circle distance to the bus's xcoord and ycoord. A bus's share is its plants' generation over its region's.
# EIA's State-Fuel Level Increment rows (plant 99999) are left out; any other plant missing from EIA-860 or without
# coordinates is an error.
#
# Writes one row per bus: region, bus_id, share, plants (how many plants it takes) and net_generation_mwh (rounded to
# the MWh). GenXTools reads region, bus_id and share.

include(joinpath(@__DIR__, "..", "study.jl"))
include(joinpath(@__DIR__, "..", "pjm.jl"))

using CSV
using DataFrames
using Printf
using RenewableCF: haversine_km
using XLSX
using ZipArchives

const PAGE1 = "Page 1 Generation and Fuel Data"
const REGIONS = ("PJM_East", "PJM_Rest")

function arguments(args)
    s = ArgParseSettings(; description="PJM_East's and PJM_Rest's bus shares from the net generation of PJM's plants")
    @add_arg_table! s begin
        "eia860"
            required = true
            help = "one year's EIA-860 release, unzipped"
        "eia923"
            required = true
            help = "folder holding EIA-923's f923_<year>.zip"
        "bus_config"
            required = true
            help = "an ACORN run's config/grid/bus_config.csv, with the zones PJM_East and PJM_Rest"
        "out"
            required = true
            help = "table to write"
        "--year"
            arg_type = Int
            default = 2019
            help = "year of EIA-923's net generation and of EIA-860's plant workbook"
    end
    return parse_args(args, s)
end

"""A header cell as it is compared: its words joined by single spaces, lowercased."""
header_name(x) = lowercase(join(split(ismissing(x) ? "missing" : string(x)), " "))

"""The rows of a sheet below its header row, as a table. The header row is the first of the sheet's first ten rows
that has a cell in `names`."""
function with_header(m::AbstractMatrix, names)
    for i in 1:min(10, size(m, 1))
        columns = header_name.(m[i, :])
        any(in(names), columns) && return DataFrame([m[i+1:end, j] for j in axes(m, 2)], columns; makeunique=true)
    end
    error("no header row with any of $(collect(names))")
end

"""A number from a cell, or `missing` for text that isn't one (such as ".")."""
number(x::Number) = Float64(x)
number(x::AbstractString) = something(tryparse(Float64, strip(x)), missing)
number(::Missing) = missing

"""Each PJM plant's net generation in `year` (MWh, summed over its rows), from EIA-923's archive in `folder`."""
function net_generation(folder, year)
    path = joinpath(folder, "f923_$year.zip")
    isfile(path) || error("no $path: workflow/calibration/eia923.jl downloads it")
    z = ZipReader(read(path))
    names_ = filter(n -> occursin("Schedules_2_3_4_5", n) && endswith(n, ".xlsx"), zip_names(z))
    length(names_) == 1 || error("expected one Schedules_2_3_4_5 workbook in $(basename(path)), found $names_")
    g = with_header(XLSX.readxlsx(IOBuffer(zip_readentry(z, only(names_))))[PAGE1][:], ("plant id",))
    netgen = only(filter(c -> startswith(c, "net generation"), names(g)))
    unique(number.(g.year)) == [year] || error("$(only(names_)) holds years $(unique(g.year)), not $year")
    g = g[coalesce.(string.(g[!, "balancing authority code"]) .== "PJM", false), :]
    plant = Int.(number.(g[!, "plant id"]))
    mwh = coalesce.(number.(g[!, netgen]), 0.0)
    t = combine(groupby(DataFrame(plant_code=plant, mwh=mwh), :plant_code; sort=true), :mwh => sum => :mwh)
    return t[t.plant_code .!= 99999, :]              # EIA's State-Fuel Level Increment rows
end

"""Each plant's state, latitude and longitude, from EIA-860's plant workbook of `year` in `folder`."""
function plant_locations(folder, year)
    path = joinpath(folder, "2___Plant_Y$year.xlsx")
    isfile(path) || error("no $path: give the EIA-860 release of $year")
    m = XLSX.readxlsx(path)["Plant"][:]
    header = string.(m[2, :])                        # a title row above the header
    col(name) = m[3:end, only(findall(==(name), header))]
    code = number.(col("Plant Code"))
    keep = .!ismissing.(code)
    return DataFrame(plant_code=Int.(code[keep]), state=string.(col("State")[keep]),
                     latitude=number.(col("Latitude")[keep]), longitude=number.(col("Longitude")[keep]))
end

"""The external buses of each region in `REGIONS`: (bus, latitude, longitude) from bus_config.csv's zone column."""
function region_buses(path)
    bus = CSV.read(path, DataFrame; types=Dict(:zone => String))
    out = Dict{String,Vector{Tuple{Int,Float64,Float64}}}()
    for r in REGIONS
        rows = bus[coalesce.(bus.zone .== r, false), :]
        nrow(rows) > 0 || error("$path has no bus of zone $r: give a run whose PJM buses are split " *
                                "(ACORN's test_run from NY-Energy-Transition/ACORN.jl#43 on)")
        out[r] = [(Int(b.busIdx), Float64(b.ycoord), Float64(b.xcoord)) for b in eachrow(rows)]
    end
    return out
end

function main(args)
    a = arguments(args)
    year = a["year"]
    gen = net_generation(a["eia923"], year)
    loc = plant_locations(a["eia860"], year)
    t = leftjoin(gen, loc; on=:plant_code, order=:left)
    lost = t.plant_code[ismissing.(t.latitude) .| ismissing.(t.longitude)]
    isempty(lost) || error("PJM plants in EIA-923 without EIA-860 coordinates: $(join(lost, ", "))")
    buses = region_buses(a["bus_config"])

    mwh, plants = Dict{Int,Float64}(), Dict{Int,Int}()
    for p in eachrow(t)
        region = pjm_region(p.state, p.latitude, p.longitude)
        b = first(argmin(x -> haversine_km(p.latitude, p.longitude, x[2], x[3]), buses[region]))
        mwh[b] = get(mwh, b, 0.0) + max(p.mwh, 0.0)
        plants[b] = get(plants, b, 0) + 1
    end
    out = DataFrame(region=String[], bus_id=Int[], share=Float64[], plants=Int[], net_generation_mwh=Int[])
    for r in REGIONS
        ids = sort(first.(buses[r]))
        total = sum(get(mwh, b, 0.0) for b in ids)
        for b in ids
            push!(out, (r, b, get(mwh, b, 0.0) / total, get(plants, b, 0), round(Int, get(mwh, b, 0.0))))
        end
        @printf("%s: %d plants, %.1f TWh: %s\n", r, sum(get(plants, b, 0) for b in ids), total / 1e6,
                join([@sprintf("bus %d %.3f", b, get(mwh, b, 0.0) / total) for b in ids], ", "))
    end
    @printf("plants with negative net generation, counted as 0: %d (%.2f TWh)\n", count(<(0), t.mwh),
            sum(t.mwh[t.mwh .< 0]) / 1e6)
    isempty(dirname(a["out"])) || mkpath(dirname(a["out"]))
    CSV.write(a["out"], out)
    println("wrote $(a["out"])")
end

main(ARGS)
