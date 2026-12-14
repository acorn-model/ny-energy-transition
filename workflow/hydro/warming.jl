# The warming of each TGW experiment over the Great Lakes, for matching it to Liu et al.'s hydropower scenarios
# (workflow/hydro/hydro.jl): the mean 2-m temperature of ny-load-model's Ontario (ON), ATSI (around Cleveland) and
# ComEd (around Chicago) zones over the experiment's hours, minus their mean over the historical experiment's hours,
# averaged over the three zones. The three zones' population centers lie on Lakes Ontario, Erie and Michigan; TGW
# applies one warming signal to the whole period, so the difference of means is that signal near the lakes.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/hydro/warming.jl <folder of T2_zones_<experiment>.parquet> <out CSV>
#
# The folder is ny-load-model's neighbor-temperature output (its README, "Neighboring regions"), with one file per
# TGW experiment, historical_1980_2019 included. Writes a CSV with the columns experiment, ON, ATSI, COMED and
# warming_c (their mean), in degrees C, one row per future experiment found in the folder.

using CSV
using DataFrames
using NYLoadModel
using Printf
using Statistics

const ZONES = ["ON", "ATSI", "COMED"]
const HISTORICAL = "historical_1980_2019"

zone_means(path) = (t = NYLoadModel.read_zonal_temperature(path; zones=ZONES);
                    Dict(z => mean(skipmissing(t[!, z])) for z in ZONES))

function main(args)
    length(args) == 2 || error("usage: warming.jl <folder of T2_zones_<experiment>.parquet> <out CSV>")
    dir, out = args
    file(e) = joinpath(dir, "T2_zones_$(e).parquet")
    isfile(file(HISTORICAL)) || error("$(file(HISTORICAL)) is missing")
    base = zone_means(file(HISTORICAL))
    experiments = sort([m[1] for m in (match(r"^T2_zones_(.+)\.parquet$", f) for f in readdir(dir))
                        if m !== nothing && m[1] != HISTORICAL])
    isempty(experiments) && error("$dir has no future experiment's T2_zones file")
    rows = DataFrame(experiment=String[], ON=Float64[], ATSI=Float64[], COMED=Float64[], warming_c=Float64[])
    for e in experiments
        m = zone_means(file(e))
        d = [m[z] - base[z] for z in ZONES]
        push!(rows, (e, round.(d; digits=3)..., round(mean(d); digits=3)))
        @printf("%-24s %s  mean %.3f C\n", e, join(["$z $(round(x; digits=3))" for (z, x) in zip(ZONES, d)], "  "),
                mean(d))
    end
    mkpath(dirname(abspath(out)))
    CSV.write(out, rows)
    println("warming: wrote $out")
end

main(ARGS)
