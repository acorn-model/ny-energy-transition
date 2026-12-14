# Hourly wind and solar net generation of balancing authorities from EIA-930, for calibrating capacity factors.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/eia930.jl <CSV folder> <out CSV> [--bas NYIS,ISNE,PJM] \
#       [--months 2018-07:2019-12]
#
# Downloads the six-month BALANCE files of EIA's Hourly Electric Grid Monitor,
# https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/EIA930_BALANCE_<year>_<Jan_Jun or Jul_Dec>.csv, into <CSV
# folder>, skipping files already there. EIA lists the files and their update dates in EIA930_File_List_Meta.csv in the
# same folder; on 13 December 2026 it gave every file that date, so a file downloaded on another day can differ. Each
# file holds one half-year, by the balancing authority's (BA's) local date (Data Date), with one row per BA and hour;
# --months selects by that date too. Generation by energy source starts in July 2018, and earlier files have no wind or
# solar columns. EIA-930 counts only the generators that a BA manages or can see: in 2019 its solar was 14% of the PV
# generation that EIA-923 gives for ISNE's plants in the 2019 site table of eia860_sites.jl, 51% for PJM's and none for
# NYIS's, while its wind was 97-99% of EIA-923's in all three.
#
# Each quantity comes in three columns: the value the BA reported, "(Imputed)" and "(Adjusted)". EIA's notes on the data
# (https://www.eia.gov/electricity/930-content/about.html, under Imputation) say that EIA imputes net generation by
# energy source when the reported value is missing or anomalous (negative, zero, or at least 1.5 times the BA's past
# maximum total net generation, with exceptions such as small negative and zero values at generation-only BAs), using
# the previous hour's value, else that of the same hour of the previous day, and otherwise none. The (Imputed) column
# holds a value only in the hours EIA imputed. EIA rarely did so for wind and solar: in the files for July 2018 to
# December 2019, it imputed none of the reported zeros and 119 of the 24,252 negative values of all BAs. Catalyst
# Cooperative's PUDL data dictionary (https://docs.catalyst.coop/pudl/) describes the (Adjusted) values as reported
# values that EIA adjusted for pseudo-ties and dynamic scheduling. In the files for July 2018 to December 2019, though,
# the (Adjusted) value of every quantity, BA and hour equals the reported value where EIA did not impute and the imputed
# value where it did. A fit should drop the imputed hours, because each repeats the generation of an earlier hour.
#
# Writes one row per hour, BA and fuel: time (UTC, the end of the hour, without a time zone), ba, fuel (wind or solar),
# mw (the reported value, or EIA's imputed value where there is one, to six significant digits; from July 2024, the sum
# of the columns "without Integrated Battery Storage" and "with Integrated Battery Storage") and imputed (true in the
# hours EIA imputed). The script also prints, by BA and fuel, the hours in which (Adjusted) differs from mw. Hours with
# neither a reported nor an imputed value are left out: PJM, for example, reported no generation by energy source from
# 10 July to 18 September 2018, and EIA imputed only the 24 hours of 10 July. NYIS reported 0 MW of solar in every hour
# of July 2018 to December 2019, and those rows are kept.

include(joinpath(@__DIR__, "common.jl"))

using ArgParse
using Statistics

const URL = "https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/"
const FIRST_MONTH = Date(2018, 7, 1)             # first month with net generation by energy source
const BASE = ["Balancing Authority", "Data Date", "UTC Time at End of Hour"]
# "Net Generation (MW) from Wind", "... from Wind (Imputed)", and from July 2024 "... from Wind without Integrated
# Battery Storage (Adjusted)" and the like; one adjusted column is spelled "Solar witho Integrated Battery Storage".
const COLUMN = Regex("^Net Generation \\(MW\\) from (Wind|Solar)(?: with\\w* Integrated Battery Storage)?\\s*" *
                     "(?:\\((Imputed|Adjusted)\\))?\$")
const UTC_FORMAT = dateformat"mm/dd/yyyy HH:MM:SS p"

function arguments(args)
    s = ArgParseSettings(; description="Hourly wind and solar net generation of balancing authorities from EIA-930")
    @add_arg_table! s begin
        "csv_dir"
            required = true
            help = "folder for EIA-930's six-month files"
        "out"
            required = true
            help = "table to write"
        "--bas"
            default = "NYIS,ISNE,PJM"
            help = "balancing authority codes"
        "--months"
            default = "2018-07:2019-12"
            help = "first:last month, by the BAs' local dates"
    end
    return parse_args(args, s)
end

"""File names of the half-years that hold the months."""
half_years(months) = ["EIA930_BALANCE_$(y)_$(h).csv"
                      for (y, h) in sort(unique([(year(m), month(m) <= 6 ? "Jan_Jun" : "Jul_Dec") for m in months]))]

function download(name, folder)
    path = fetch_once(URL * name, joinpath(folder, name); check=bytes -> occursin("Balancing Authority",
                                                                               String(bytes[1:min(100, end)])))
    path === nothing && error("$(URL * name) is not an EIA-930 BALANCE file")   # eia.gov answers with an HTML page
    return path
end

"""A value of the file: numbers carry thousands separators; empty is missing."""
megawatts(x::AbstractString) = (s = replace(strip(x), "," => ""); isempty(s) ? missing : parse(Float64, s))
megawatts(::Missing) = missing

"""The sum of the values that are not missing, or `missing` if all are (pandas' sum with min_count=1)."""
sum1(xs) = all(ismissing, xs) ? missing : sum(skipmissing(xs))

"""Wind and solar of the BAs in one six-month file, by hour: mw, imputed and the (Adjusted) value."""
function read_file(path, bas, months)
    d = CSV.read(path, DataFrame; select=(i, c) -> String(c) in BASE || occursin(COLUMN, String(c)), types=String)
    columns = Dict{Tuple{String, String}, Vector{String}}()       # (fuel, variant) => the columns to add up
    for c in names(d)
        m = match(COLUMN, c)
        m === nothing || push!(get!(columns, (lowercase(m[1]), something(m[2], "Reported")), String[]), c)
    end
    isempty(columns) && error("$(basename(path)) has no wind or solar columns (EIA-930 has them from July 2018)")
    d = d[in.(d[!, "Balancing Authority"], Ref(bas)), :]
    d = d[in.(firstdayofmonth.(Date.(d[!, "Data Date"], dateformat"mm/dd/yyyy")), Ref(months)), :]
    time = DateTime.(d[!, "UTC Time at End of Hour"], UTC_FORMAT)
    frames = DataFrame[]
    for fuel in ("wind", "solar")
        reported, imputed, adjusted = (get(columns, (fuel, v), String[]) for v in ("Reported", "Imputed", "Adjusted"))
        if isempty(reported) || sort(imputed) != sort(["$r (Imputed)" for r in reported]) ||
           length(adjusted) != length(reported)
            error("$(basename(path)): unexpected $fuel columns $(vcat(reported, imputed, adjusted))")
        end
        value(c) = megawatts.(d[!, c])
        parts = [coalesce.(value("$r (Imputed)"), value(r)) for r in reported]
        imp = [value(c) for c in imputed]
        adj = [value(c) for c in adjusted]
        push!(frames, DataFrame(time=time, ba=d[!, "Balancing Authority"], fuel=fuel,
                                mw=[sum1(getindex.(parts, i)) for i in eachindex(time)],
                                imputed=[any(!ismissing, getindex.(imp, i)) for i in eachindex(time)],
                                adjusted=[sum1(getindex.(adj, i)) for i in eachindex(time)]))
    end
    return vcat(frames...)
end

function main(args)
    a = arguments(args)
    months = parse_months(a["months"])
    first(months) < FIRST_MONTH && error("EIA-930 has generation by energy source from 2018-07 on")
    bas = String.(strip.(split(a["bas"], ",")))
    mkpath(a["csv_dir"])
    d = vcat([read_file(download(n, a["csv_dir"]), bas, months) for n in half_years(months)]...)
    missing_bas = sort(setdiff(bas, d.ba))
    isempty(missing_bas) || error("no rows for the BAs $missing_bas")
    twice = nonunique(d, [:time, :ba, :fuel])
    any(twice) && error("hours listed twice: $(unique(d[twice, [:time, :ba, :fuel]]))")
    d.differs = [!(isequal(x, y)) for (x, y) in zip(d.adjusted, d.mw)]
    out = sort!(d[.!ismissing.(d.mw), [:time, :ba, :fuel, :mw, :imputed]], [:ba, :fuel, :time])
    t = copy(out)
    t.time = Dates.format.(t.time, dateformat"yyyy-mm-dd HH:MM:SS")
    t.mw = g6.(t.mw)
    write_csv(a["out"], t)
    summary = combine(groupby(d, [:ba, :fuel]; sort=true),
                      :mw => (x -> count(!ismissing, x)) => :hours, :imputed => sum => :imputed,
                      :mw => (x -> count(ismissing, x)) => :no_value,
                      :mw => (x -> round(mean(skipmissing(x)))) => :mean_mw,
                      :mw => (x -> round(maximum(skipmissing(x)))) => :max_mw, :differs => sum => :adjusted_differs)
    show(stdout, summary; summary=false, eltypes=false)
    println()
    println("wrote $(a["out"]): $(nrow(out)) rows, $(minimum(out.time)) to $(maximum(out.time)) UTC")
end

main(ARGS)
