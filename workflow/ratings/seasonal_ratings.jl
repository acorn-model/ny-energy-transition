# Summer and winter capacity of the existing thermal generators of NYISO, ISO-NE and PJM by type, from EIA-860: the
# table src/data/seasonal_ratings.csv of GenXTools, which gives each unit of a run its summer rating.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/ratings/seasonal_ratings.jl <EIA-860 folder> <out CSV>
#
# <EIA-860 folder> is one year's EIA-860 release, unzipped (e.g. eia8602024.zip from
# https://www.eia.gov/electricity/data/eia860/), holding 2___Plant_Y<year>.xlsx and 3_1_Generator_Y<year>.xlsx.
# GenXTools' table is from the 2024 release. EIA's net summer and winter capacities are the most a generator can
# supply at the time of the season's peak demand, as demonstrated by a multi-hour test.
#
# Writes one row per region (NY, ISONE and PJM: plants whose balancing authority is NYIS, ISNE or PJM) and unit type:
# the number of generators and their summed summer and winter capacity (MW), for the generators on the Operable sheet
# that report both. The types follow the prime mover: CA, CT and CS are combined cycles, GT combustion turbines (EIA
# doesn't tell jet engines apart), IC internal combustion, and ST nuclear or other steam turbines.

using CSV
using DataFrames
using XLSX

const REGION = Dict("NYIS" => "NY", "ISNE" => "ISONE", "PJM" => "PJM")

function unit_type(mover, source)
    ismissing(mover) && return missing       # the sheet's footnotes
    mover in ("CA", "CT", "CS") && return "Combined Cycle"
    mover == "GT" && return "Combustion Turbine"
    mover == "IC" && return "Internal Combustion"
    mover == "ST" && return isequal(source, "NUC") ? "Nuclear" : "Steam Turbine"
    return missing
end

"""The sheet of the only workbook in `folder` whose name starts with `prefix`; its header is on the second row."""
function sheet(folder, prefix, name)
    path = only(filter(f -> startswith(basename(f), prefix) && endswith(f, ".xlsx"), readdir(folder; join=true)))
    return DataFrame(XLSX.readtable(path, name; first_row=2, infer_eltypes=false))
end

function main(folder, out)
    plants = sheet(folder, "2___Plant", "Plant")
    ba = Dict(r["Plant Code"] => r["Balancing Authority Code"] for r in eachrow(plants))
    g = sheet(folder, "3_1_Generator", "Operable")
    rows = DataFrame(region=String[], unit_type=String[], summer_mw=Float64[], winter_mw=Float64[])
    for r in eachrow(g)
        region = get(REGION, coalesce(get(ba, r["Plant Code"], missing), ""), nothing)
        type = unit_type(r["Prime Mover"], r["Energy Source 1"])
        s, w = r["Summer Capacity (MW)"], r["Winter Capacity (MW)"]
        (region === nothing || ismissing(type) || !(s isa Real) || !(w isa Real)) && continue
        push!(rows, (region, type, s, w))
    end
    table = sort!(combine(groupby(rows, [:region, :unit_type]), nrow => :generators, [:summer_mw, :winter_mw] .=>
                          (x -> round(sum(x); digits=1)) .=> [:summer_mw, :winter_mw]), [:region, :unit_type])
    CSV.write(out, table)
    show(stdout, transform(table, [:summer_mw, :winter_mw] => ByRow((s, w) -> round(s / w; digits=3)) => :ratio);
         allrows=true, summary=false)
    println()
end

length(ARGS) == 2 || error("usage: seasonal_ratings.jl <EIA-860 folder> <out CSV>")
main(ARGS...)
