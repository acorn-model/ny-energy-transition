# Hourly measurements of ground stations of USCRN (NOAA's U.S. Climate Reference Network), for the clear-sky index
# mapping of TGW's GHI in calibrate.jl.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/uscrn.jl <folder> \
#       [--stations data/calibration/uscrn_stations.csv] [--years 2012-2019]
#
# Downloads https://www.ncei.noaa.gov/pub/data/uscrn/products/hourly02/<year>/CRNH0203-<year>-<station>.txt for each
# station in the column station of --stations and each year of --years into <folder>, skipping files already there.
# https://www.ncei.noaa.gov/pub/data/uscrn/products/hourly02/readme.txt describes the columns; calibrate.jl reads the
# station's coordinates and SOLARAD, the mean GHI (W/m2) over the hour ending at the UTC stamp, with its flag. A
# station without a file for a year (OH_Coshocton_8_NNE has none after 2016, OH_Wooster_3_SSE none before 2016) is
# reported and skipped. NCEI can update a file when it reprocesses a station's record, so a file downloaded on another
# day can differ; data/calibration/README.md gives the download date and the files' SHA-256 sums.
#
# Writes the files in <folder> and prints, for each station, the years downloaded or already there and those missing.

include(joinpath(@__DIR__, "common.jl"))

using ArgParse

const URL = "https://www.ncei.noaa.gov/pub/data/uscrn/products/hourly02/"

function arguments(args)
    s = ArgParseSettings(; description="Hourly measurements of USCRN ground stations")
    @add_arg_table! s begin
        "folder"
            required = true
            help = "folder for the station files"
        "--stations"
            default = joinpath(@__DIR__, "..", "..", "data", "calibration", "uscrn_stations.csv")
            help = "table of stations (column station)"
        "--years"
            default = "2012-2019"
            help = "years, e.g. 2012-2019 or 2019"
    end
    return parse_args(args, s)
end

"""Years from "2012-2019" (first-last) or "2019"."""
function year_list(text::AbstractString)
    a, b = occursin("-", text) ? split(text, "-"; limit=2) : (text, text)
    first_, last_ = parse(Int, a), parse(Int, b)
    first_ <= last_ || error("years $text run backward")
    return first_:last_
end

# a station file starts with the station's WBAN number; a missing one comes back as an error or an HTML page
station_file(bytes) = !isempty(bytes) && isdigit(Char(bytes[1]))

function main(args)
    a = arguments(args)
    stations = CSV.read(a["stations"], DataFrame; types=Dict(:station => String)).station
    years = year_list(a["years"])
    for st in stations
        have, absent = Int[], Int[]
        for y in years
            name = "CRNH0203-$y-$st.txt"
            path = joinpath(a["folder"], name)
            got = try
                fetch_once("$URL$y/$name", path; check=station_file)
            catch e
                e isa Downloads.RequestError || rethrow()
                isfile(path * ".part") && rm(path * ".part")
                nothing
            end
            push!(got === nothing ? absent : have, y)
        end
        println("$st: ", isempty(have) ? "no files" : "$(join(have, ", "))",
                isempty(absent) ? "" : "; missing $(join(absent, ", "))")
        flush(stdout)
    end
end

main(ARGS)
