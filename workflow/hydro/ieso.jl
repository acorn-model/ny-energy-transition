# Ontario's (IESO's) hydro terms for cf_neighbors.jl, from IESO's hourly output and capability of each transmission-
# connected generator (data/hydro/README.md gives the sources, the method and IESO's terms of use).
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/hydro/ieso.jl --data-root <data root> --goc-years <folder> \
#       --goc-months <folder> [--out data/hydro] [--rest-years 2010-2025] [--great-lakes-years 2010-2019] \
#       [--capacity-years 2023-2025]
#
# Inputs:
# - --goc-years: IESO's yearly workbooks of each generator's hourly output and capability, GOC-<year>.xlsx for
#   2010-2018 and GOC-2019-Jan-April.xlsx, named as on IESO's data directory;
# - --goc-months: IESO's monthly reports PUB_GenOutputCapabilityMonth_<yyyymm>.csv from May 2019 on, which also give
#   each generator's fuel type (the workbooks do not);
# - the historical climate's shared hydro_<year>.csv (hydro.jl) for the great-lakes years: New York's Niagara
#   (hydro_00) and St. Lawrence (hydro_03) series.
#
# IESO's hydro generators are those whose fuel type is HYDRO in the monthly reports, and SMOKY (Smoky Falls, reported
# until 2015). Beck is BECK1, BECK2 and BECK2 PGS (Sir Adam Beck I and II and the pump-generating station's
# generation), Saunders is SAUNDERS, and the rest is every other hydro generator. A generator's capacity in a year is
# the 99th percentile of its hourly capabilities above 0 MW, or its highest hourly output if it reports no capability.
# A group's capacity in a year sums its generators with output that year, and its hourly capacity factor is its output
# (negative values taken as 0) over that capacity. Hours without any hydro output are reporting gaps and are left out.
# Over the capacity years, a generator's capacity is the median of its capacities in the years it had output, so that
# one year's reporting error, such as BECK1's capability of 1,060-1,123 MW in March-June 2024, does not count.
#
# Writes to --out:
# - ieso_hydro_rest_cf.csv: month, hour and cf, the rest's mean capacity factor over the rest years by month and hour
#   of day, both 1-based and on IESO's clock: hour h is IESO's delivery hour h, which ends at h:00 Eastern Standard
#   Time, in that clock's month;
# - ieso_hydro_parameters.csv: name, value and description: the Great Lakes share of capacity over the capacity years,
#   Beck's and Saunders's capacities over those years, their mean capacity factors over the great-lakes years, New
#   York's Niagara and St. Lawrence means over the same years, and the factors that rescale those series to Beck's and
#   Saunders's means. The factors hold for the hydro_<year>.csv series they were computed from: rerun this script when
#   hydro.jl's Niagara or St. Lawrence series change.

using CSV
using DataFrames
using Dates
using Printf
using Statistics
using XLSX

include(joinpath(@__DIR__, "..", "study.jl"))

const BECK = ("BECK1", "BECK2", "BECK2 PGS")
const SAUNDERS = ("SAUNDERS",)
const EARLY_HYDRO = ("SMOKY",)          # hydro generators that left IESO's reports before May 2019
const CAPACITY_QUANTILE = 0.99

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="IESO's hydro terms for cf_neighbors.jl"))
    @add_arg_table! s begin
        "--goc-years"
            required = true
            help = "folder of IESO's yearly workbooks GOC-<year>.xlsx (2010-2018) and GOC-2019-Jan-April.xlsx"
        "--goc-months"
            required = true
            help = "folder of IESO's monthly reports PUB_GenOutputCapabilityMonth_<yyyymm>.csv (May 2019 on)"
        "--out"
            default = joinpath(REPO, "data", "hydro")
            help = "folder of the two tables written"
        "--rest-years"
            default = "2010-2025"
            help = "years over which the rest's climatology is taken"
        "--great-lakes-years"
            default = "2010-2019"
            help = "years over which Beck's, Saunders's and New York's means are taken"
        "--capacity-years"
            default = "2023-2025"
            help = "years over which the capacities (the Great Lakes share and Beck's and Saunders's weights) are taken"
    end
    return parse_args(args, s)
end

"""The monthly report of a year and month."""
month_file(dir, y, m) = joinpath(dir, @sprintf("PUB_GenOutputCapabilityMonth_%04d%02d.csv", y, m))

"""
    read_month(path)

A monthly report as a long table of date, hour (IESO's delivery hour, 1-24), gen, fuel, measurement and value. The
report's first three lines are titles, the fourth the header, and its rows end with a comma.
"""
function read_month(path)
    lines = readlines(path)
    h = findfirst(l -> startswith(l, "Delivery Date"), lines)
    h === nothing && error("$path: no header line")
    header = split(lines[h], ",")
    header[1:4] == ["Delivery Date", "Generator", "Fuel Type", "Measurement"] || error("$path: header $(header[1:4])")
    hours = [parse(Int, replace(c, "Hour " => "")) for c in header[5:28]]
    date, hour, gen, fuel, meas, value = Date[], Int[], String[], String[], String[], Union{Missing, Float64}[]
    for l in lines[(h + 1):end]
        f = split(l, ",")
        length(f) < 28 && continue
        d = Date(f[1])
        for (j, hr) in enumerate(hours)
            v = tryparse(Float64, f[4 + j])
            push!(date, d); push!(hour, hr); push!(gen, f[2]); push!(fuel, f[3]); push!(meas, f[4])
            push!(value, v === nothing ? missing : v)
        end
    end
    return DataFrame(; date, hour, gen, fuel, measurement=meas, value)
end

"""The hydro generators' output and capability in a monthly report: date, hour, gen, output, capability."""
function month_hydro(path)
    t = read_month(path)
    t = t[(t.fuel .== "HYDRO") .& in.(t.measurement, Ref(("Output", "Capability"))), :]
    w = unstack(t, [:date, :hour, :gen], :measurement, :value; combine=first)
    return select(w, :date, :hour, :gen, :Output => :output, :Capability => :capability)
end

"""
    sheet_long(m, gens, col)

A workbook sheet (a matrix whose first row names the columns: date, hour, then a column per generator, with totals or
blank columns between) as a long table of date, hour, gen and `col`, for the generators in `gens`. Rows that are not
hours are left out, and a repeated hour keeps its first row.
"""
function sheet_long(m, gens, col)
    header = m[1, :]
    cols = [j for j in 3:length(header) if header[j] isa AbstractString && strip(header[j]) in gens]
    date, hour, gen, value = Date[], Int[], String[], Union{Missing, Float64}[]
    seen = Set{Tuple{Date, Int}}()
    for i in 2:size(m, 1)
        d, h = m[i, 1], m[i, 2]
        (d isa Union{Date, DateTime} && h isa Real) || continue
        key = (Date(d), Int(h))
        key in seen && continue
        push!(seen, key)
        for j in cols
            v = m[i, j]
            push!(date, key[1]); push!(hour, key[2]); push!(gen, strip(header[j]))
            push!(value, v isa Real ? Float64(v) : missing)
        end
    end
    return DataFrame(:date => date, :hour => hour, :gen => gen, col => value)
end

"""A yearly workbook's hydro output and capability (its sheet Output and the sheet whose name begins Capabilit)."""
function workbook_hydro(path, gens)
    xf = XLSX.readxlsx(path)
    cap = only(filter(n -> startswith(lowercase(n), "capabilit"), XLSX.sheetnames(xf)))
    out = sheet_long(xf["Output"][:], gens, :output)
    return outerjoin(out, sheet_long(xf[cap][:], gens, :capability); on=[:date, :hour, :gen])
end

"""Every hydro generator's hourly output and capability in the given years."""
function read_hydro(year_dir, month_dir, years)
    months = [(y, m) for y in years for m in 1:12 if (y, m) >= (2019, 5)]
    missing_files = [month_file(month_dir, y, m) for (y, m) in months if !isfile(month_file(month_dir, y, m))]
    isempty(missing_files) || error("missing monthly reports, e.g. $(first(missing_files))")
    parts = [month_hydro(month_file(month_dir, y, m)) for (y, m) in months]
    gens = union(Set(String.(reduce(vcat, [p.gen for p in parts]; init=String[]))), EARLY_HYDRO)
    for y in filter(<=(2019), years)
        path = joinpath(year_dir, y == 2019 ? "GOC-2019-Jan-April.xlsx" : "GOC-$y.xlsx")
        isfile(path) || error("$path does not exist")
        w = workbook_hydro(path, gens)
        push!(parts, w[year.(w.date) .== y, :])
    end
    d = vcat(parts...)
    nrow(unique(d, [:date, :hour, :gen])) == nrow(d) || error("an hour of a generator is reported twice")
    d.year = year.(d.date)
    d.output = max.(coalesce.(d.output, 0.0), 0.0)
    d.group = [g in BECK ? "beck" : g in SAUNDERS ? "saunders" : "rest" for g in d.gen]
    return d
end

"""A generator's capacity in a year from its hourly capabilities and outputs (the header gives the rule)."""
function capacity(cap, out)
    c = filter(>(0), collect(skipmissing(cap)))
    return isempty(c) ? maximum(out) : quantile(c, CAPACITY_QUANTILE)
end

function main(args)
    a = arguments(args)
    rest_years = parse_years(a["rest-years"])
    gl_years = parse_years(a["great-lakes-years"])
    cap_years = parse_years(a["capacity-years"])
    years = sort(union(rest_years, gl_years, cap_years))
    d = read_hydro(a["goc-years"], a["goc-months"], years)
    println("$(length(unique(d.gen))) hydro generators, $(nrow(d)) generator-hours, $(first(years))-$(last(years))")

    gen_year = combine(groupby(d, [:year, :gen, :group]), [:capability, :output] => capacity => :capacity,
                       :output => sum => :energy)
    gen_year = gen_year[gen_year.energy .> 0, :]
    caps = unstack(combine(groupby(gen_year, [:year, :group]), :capacity => sum => :capacity), :year, :group,
                   :capacity)
    caps.total = caps.beck .+ caps.saunders .+ caps.rest
    cap_of = Dict(r.year => r for r in eachrow(caps))

    hourly = unstack(combine(groupby(d, [:date, :hour, :group]), :output => sum => :output), [:date, :hour], :group,
                     :output)
    hourly.total = hourly.beck .+ hourly.saunders .+ hourly.rest
    gaps = hourly.total .<= 0
    println("$(count(gaps)) hours without hydro output (left out)")
    hourly = hourly[.!gaps, :]
    hourly.year = year.(hourly.date)
    for g in ("beck", "saunders", "rest", "total")
        hourly[!, "$(g)_cf"] = hourly[!, g] ./ [cap_of[y][g] for y in hourly.year]
    end
    cf_cols = [Symbol("$(g)_cf") for g in ("beck", "saunders", "rest", "total")]
    summary = combine(groupby(hourly, :year), nrow => :hours, :total => (x -> sum(x) / 1e6) => :twh,
                      [c => mean => c for c in cf_cols]...)
    summary = innerjoin(caps, summary; on=:year)
    println("Capacity (MW), energy (TWh) and mean capacity factors by year:")
    for r in eachrow(summary)
        @printf("  %d: capacity %5.0f (Beck %4.0f, Saunders %4.0f, rest %4.0f); %5.2f TWh; ", r.year, r.total, r.beck,
                r.saunders, r.rest, r.twh)
        @printf("CF Beck %.3f, Saunders %.3f, rest %.3f, all %.3f\n", r.beck_cf, r.saunders_cf, r.rest_cf, r.total_cf)
    end

    gl = hourly[in.(hourly.year, Ref(gl_years)), :]
    beck_mean, saunders_mean = mean(gl.beck_cf), mean(gl.saunders_cf)
    shared = series_dir(a["data-root"], "historical", "shared")
    ny = vcat([CSV.read(joinpath(shared, "hydro_$y.csv"), DataFrame; select=[:hydro_00, :hydro_03])
               for y in gl_years]...)
    niagara_mean, stl_mean = mean(Float64.(ny.hydro_00)), mean(Float64.(ny.hydro_03))
    cy = gen_year[in.(gen_year.year, Ref(cap_years)), :]
    sort(unique(cy.year)) == cap_years || error("capacity years without data: $(setdiff(cap_years, cy.year))")
    gen_cap = combine(groupby(cy, [:gen, :group]), :capacity => median => :capacity)
    group_cap(g) = sum(gen_cap.capacity[gen_cap.group .== g])
    beck_cap, saunders_cap = group_cap("beck"), group_cap("saunders")
    total_cap = beck_cap + saunders_cap + group_cap("rest")
    gl_str, cap_str = years_string(gl_years), years_string(cap_years)
    params = DataFrame(name=String[], value=Float64[], description=String[])
    push!(params, ("great_lakes_share", round((beck_cap + saunders_cap) / total_cap; digits=4),
                   "Beck's and Saunders's capacity over IESO's hydro capacity, over $cap_str"))
    push!(params, ("beck_capacity_mw", round(beck_cap), "Beck's capacity (BECK1, BECK2, BECK2 PGS) over $cap_str"))
    push!(params, ("saunders_capacity_mw", round(saunders_cap), "Saunders's capacity over $cap_str"))
    push!(params, ("total_capacity_mw", round(total_cap), "IESO's hydro capacity over $cap_str"))
    push!(params, ("beck_mean_cf", round(beck_mean; digits=4), "Beck's mean hourly capacity factor over $gl_str"))
    push!(params, ("saunders_mean_cf", round(saunders_mean; digits=4),
                   "Saunders's mean hourly capacity factor over $gl_str"))
    push!(params, ("niagara_mean_cf", round(niagara_mean; digits=4),
                   "mean of New York's Niagara series (hydro_00) over $gl_str"))
    push!(params, ("st_lawrence_mean_cf", round(stl_mean; digits=4),
                   "mean of New York's St. Lawrence series (hydro_03) over $gl_str"))
    push!(params, ("niagara_factor", round(beck_mean / niagara_mean; digits=4), "beck_mean_cf / niagara_mean_cf"))
    push!(params, ("st_lawrence_factor", round(saunders_mean / stl_mean; digits=4),
                   "saunders_mean_cf / st_lawrence_mean_cf"))

    rest = hourly[in.(hourly.year, Ref(rest_years)), :]
    clim = combine(groupby(transform(rest, :date => ByRow(month) => :month), [:month, :hour]), :rest_cf => mean => :cf)
    sort!(clim, [:month, :hour])
    nrow(clim) == 288 || error("the rest's climatology has $(nrow(clim)) month-hours, not 288")
    clim.cf = round.(clim.cf; digits=4)

    mkpath(a["out"])
    CSV.write(joinpath(a["out"], "ieso_hydro_parameters.csv"), params)
    CSV.write(joinpath(a["out"], "ieso_hydro_rest_cf.csv"), clim)
    for r in eachrow(params)
        println("  $(r.name) = $(r.value)")
    end
    @printf("rest climatology (%s): mean %.4f, range %.4f-%.4f\n", years_string(rest_years), mean(clim.cf),
            minimum(clim.cf), maximum(clim.cf))
end

main(ARGS)
