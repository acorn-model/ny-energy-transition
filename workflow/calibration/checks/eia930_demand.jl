# Hourly demand of ISO-NE (ISNE) and PJM from EIA-930, for pv_methods.jl's check of PV output in the hours of highest
# demand.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/checks/eia930_demand.jl <out CSV> <BALANCE CSV>...
#
# Reads EIA-930's six-month BALANCE files, the ones eia930.jl downloads (for data/calibration/README.md,
# EIA930_BALANCE_2018_Jul_Dec.csv, EIA930_BALANCE_2019_Jan_Jun.csv and EIA930_BALANCE_2019_Jul_Dec.csv). Writes one
# row per BA and hour: time (UTC, the end of the hour, without a time zone, as in eia930.jl), ba and demand_mw.
# demand_mw is the "Demand (MW) (Adjusted)" column, or "Demand (MW)" where that is blank, with EIA-930's thousands
# separators removed. Hours with neither are left out.

using CSV
using DataFrames
using Dates

const BAS = ("ISNE", "PJM")
const UTC_FORMAT = dateformat"mm/dd/yyyy HH:MM:SS p"
const COLUMNS = ["Balancing Authority", "UTC Time at End of Hour", "Demand (MW) (Adjusted)", "Demand (MW)"]

clean(x) = ismissing(x) ? "" : replace(strip(x), "," => "")

function main(args)
    length(args) >= 2 || error("usage: eia930_demand.jl <out CSV> <BALANCE CSV>...")
    out, files = args[1], args[2:end]
    parts = DataFrame[]
    for f in files
        d = CSV.read(f, DataFrame; select=COLUMNS, types=String)
        d = d[in.(coalesce.(d[!, "Balancing Authority"], ""), Ref(BAS)), :]
        demand = [isempty(clean(a)) ? clean(r) : clean(a)
                  for (a, r) in zip(d[!, "Demand (MW) (Adjusted)"], d[!, "Demand (MW)"])]
        keep = .!isempty.(demand)
        push!(parts, DataFrame(time=Dates.format.(DateTime.(d[keep, "UTC Time at End of Hour"], UTC_FORMAT),
                                                  "yyyy-mm-dd HH:MM:SS"),
                               ba=d[keep, "Balancing Authority"], demand_mw=demand[keep]))
    end
    t = reduce(vcat, parts)
    mkpath(dirname(abspath(out)))
    CSV.write(out, t)
    println("wrote $out: $(nrow(t)) rows")
end

main(ARGS)
