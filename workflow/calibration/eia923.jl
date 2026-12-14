# Monthly net generation of wind and solar plants from EIA-923, for calibrating capacity factors.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/eia923.jl <zip folder> <site table> <out CSV> \
#       [--years 2012-2019]
#
# Downloads EIA-923's annual archives f923_<year>.zip (https://www.eia.gov/electricity/data/eia923/) into <zip folder>,
# skipping archives already there. In December 2026 the archives of 2008-2024 were in
# https://www.eia.gov/electricity/data/eia923/archive/xls/ and those of 2025 and 2026 in
# https://www.eia.gov/electricity/data/eia923/xls/; the script tries both. Each archive holds the workbook
# EIA923_Schedules_2_3_4_5_..._<year>_Final_Revision.xlsx (the name varies by year).
#
# From its sheet Page 1 Generation and Fuel Data, the script keeps the rows with prime mover WT (onshore wind), WS
# (offshore wind) or PV (photovoltaic) of the plants in <site table>, a site table from eia860_sites.jl. The sheet has
# title rows above its header, which is the sixth row in 2012-2019. Netgen January to Netgen December (Netgen_Jan and so
# on in 2013) are net generation in MWh; a plant with more than one row for a prime mover gets their sum. Months shown
# as "." (before a plant came online or after it stopped) are left out, and so are EIA's State-Fuel Level Increment
# rows.
#
# The respondent frequency of each plant comes from the sheet Page 6 Plant Frame (Reporting Frequency in 2012-2017,
# Respondent Frequency from 2018): M for a plant that reports monthly and A for one that reports annually, as the
# workbooks' Page 7 File Layout defines them. Form EIA-923's instructions
# (https://www.eia.gov/survey/form/eia_923/instructions.pdf) did not ask annual respondents for monthly wind or solar
# generation in the three versions whose approval expired in December 2015, May 2017 and March 2020, read from the
# Internet Archive. The first asked for monthly data only on Schedules 3A, 5A and 8D, for steam-electric plants, and the
# other two did not require monthly data on Schedule 3D, which collects wind and solar generation. The version at that
# address in December 2026, whose approval expires in July 2029, does ask for it. In the files of 2012-2019, EIA filled
# in the monthly values of annual respondents: within a state, year and prime mover, nearly every annual respondent's
# monthly values are the same fractions of its annual total (to within 0.0001 for 552 of 553 wind and 3,598 of 3,618 PV
# plant-years, among the plants of NYIS, ISNE and PJM in states with three or more annual respondents of one prime
# mover), while those of monthly respondents differ from plant to plant. A fit to monthly generation should drop the
# plants with frequency A. In 2019 they were most of the plants of the 2019 site table: 147 of 190 wind plants and 1,107
# of 1,138 PV plants. In NYIS, 21 of 24 wind plants reported annually in 2017, against 4 of 23 in 2016, so a monthly fit
# of NYIS wind has few plants after 2016.
#
# Writes one row per plant, prime mover, year and month: plant_code, prime_mover, year, month, mwh (to six significant
# digits) and respondent_frequency.

include(joinpath(@__DIR__, "common.jl"))
include(joinpath(@__DIR__, "..", "study.jl"))   # parse_years

using XLSX
using ZipArchives

const URLS = ["https://www.eia.gov/electricity/data/eia923/archive/xls/f923_{year}.zip",
              "https://www.eia.gov/electricity/data/eia923/xls/f923_{year}.zip"]
const PAGE1 = "Page 1 Generation and Fuel Data"
const PAGE6 = "Page 6 Plant Frame"
const PRIME_MOVERS = ("WT", "WS", "PV")
const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
const NETGEN = r"^netgen[ _]([a-z]+)$"           # "Netgen\nJanuary", and "Netgen_Jan" in 2013

function arguments(args)
    s = ArgParseSettings(; description="Monthly net generation of wind and solar plants from EIA-923")
    @add_arg_table! s begin
        "zip_dir"
            required = true
            help = "folder for EIA-923's annual archives"
        "sites"
            required = true
            help = "site table from eia860_sites.jl (its plant_code column is used)"
        "out"
            required = true
            help = "table to write"
        "--years"
            default = "2012-2019"
            help = "years, e.g. 2012-2019"
    end
    return parse_args(args, s)
end

function download(year, folder)
    path = joinpath(folder, "f923_$year.zip")
    isfile(path) && return path
    for url in URLS
        u = replace(url, "{year}" => string(year))
        got = try
            fetch_once(u, path; check=bytes -> length(bytes) >= 2 && bytes[1:2] == b"PK")
        catch e
            e isa Downloads.RequestError || rethrow()
            nothing
        end
        got === nothing || return got
    end
    error("no f923_$year.zip at $(join(replace.(URLS, "{year}" => string(year)), " or "))")
end

"""A header cell as the Python script compared it: words joined by single spaces, lowercased."""
header_name(x) = lowercase(join(split(ismissing(x) ? "missing" : string(x)), " "))

"""The rows of a sheet below its header, the first of its first ten rows with a cell in `names`, as a table."""
function with_header(m::AbstractMatrix, names)
    for i in 1:min(10, size(m, 1))
        columns = header_name.(m[i, :])
        if any(in(names), columns)
            return DataFrame([m[i+1:end, j] for j in axes(m, 2)], columns; makeunique=true)
        end
    end
    error("no header row with any of $(collect(names))")
end

"""A number from a cell, or `missing` for text that isn't one (such as ".")."""
number(x::Number) = Float64(x)
number(x::AbstractString) = something(tryparse(Float64, strip(x)), missing)
number(::Missing) = missing

function read_year(path, year, plants)
    z = ZipReader(read(path))
    names_ = filter(n -> occursin("Schedules_2_3_4_5", n) && endswith(n, ".xlsx"), zip_names(z))
    length(names_) == 1 || error("expected one Schedules_2_3_4_5 workbook in $(basename(path)), found $names_")
    book = XLSX.readxlsx(IOBuffer(zip_readentry(z, only(names_))))

    g = with_header(book[PAGE1][:], ("plant id",))
    pm = string.(coalesce.(g[!, "reported prime mover"], ""))
    g = g[in.(pm, Ref(PRIME_MOVERS)), :]
    g.plant_code = Int.(number.(g[!, "plant id"]))
    g = g[in.(g.plant_code, Ref(plants)), :]     # also drops EIA's State-Fuel Level Increment rows (plant 99999)
    years = unique(number.(g.year))
    years == [year] || isempty(years) || error("$(only(names_)) holds years $years, not $year")
    netgen = Dict{String, Int}()
    for c in names(g)
        m = match(NETGEN, c)
        m === nothing || (netgen[c] = findfirst(==(first(m[1], 3)), MONTHS))
    end
    sort(collect(values(netgen))) == 1:12 ||
        error("$(only(names_)): expected twelve Netgen columns, found $(keys(netgen))")
    long = DataFrame(plant_code=Int[], prime_mover=String[], month=Int[], mwh=Union{Missing, Float64}[])
    for r in eachrow(g), (c, mo) in netgen
        push!(long, (r.plant_code, string(r["reported prime mover"]), mo, number(r[c])))
    end
    out = combine(groupby(long, [:plant_code, :prime_mover, :month]; sort=true),
                  :mwh => (x -> all(ismissing, x) ? missing : sum(skipmissing(x))) => :mwh)
    out = out[.!ismissing.(out.mwh), :]

    frame = with_header(book[PAGE6][:], ("plant id", "eia plant id"))
    plant = "plant id" in names(frame) ? "plant id" : "eia plant id"
    frequency = names(frame)[findfirst(c -> startswith(c, "reporting frequency") ||
                                            startswith(c, "respondent frequency"), names(frame))]
    code = number.(frame[!, plant])
    frame = DataFrame(plant_code=Int.(code[.!ismissing.(code)]),
                      respondent_frequency=String.(strip.(string.(frame[.!ismissing.(code), frequency]))))
    allunique(frame.plant_code) || error("$(only(names_)): plants listed twice in $PAGE6")
    out = leftjoin(out, frame; on=:plant_code, order=:left)
    out.year .= year
    return select(out, :plant_code, :prime_mover, :year, :month, :mwh, :respondent_frequency)
end

function main(args)
    a = arguments(args)
    plants = Set(CSV.read(a["sites"], DataFrame; select=[:plant_code]).plant_code)
    mkpath(a["zip_dir"])
    out = vcat([read_year(download(y, a["zip_dir"]), y, plants) for y in parse_years(a["years"])]...)
    unknown = sort(unique(out.plant_code[ismissing.(out.respondent_frequency)]))
    isempty(unknown) || error("no respondent frequency for the plants $unknown")
    t = copy(out)
    t.mwh = g6.(t.mwh)
    write_csv(a["out"], t)
    summary = combine(groupby(out, [:year, :prime_mover]; sort=true),
                      :plant_code => (x -> length(unique(x))) => :plants,
                      [:plant_code, :respondent_frequency] =>
                          ((p, f) -> length(unique(p[f .== "A"]))) => :annual_respondents,
                      :mwh => (x -> round(sum(x) / 1e3; digits=1)) => :gwh)
    show(stdout, summary; summary=false, eltypes=false)
    println()
    println("wrote $(a["out"]): $(nrow(out)) plant-months of $(length(unique(out.plant_code))) of the " *
            "$(length(plants)) plants in $(a["sites"])")
end

main(ARGS)
