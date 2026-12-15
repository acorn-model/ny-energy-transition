# TGW's global horizontal irradiance (GHI; WRF's SWDOWN) at the extracted cell nearest each ground station, against the
# stations' measurements over 2012-2019, for the report's section "Epsilon against an irradiance scale for PV"
# (data/calibration/README.md), which uses seven stations. The workflow does not run this script.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/checks/ground_ghi.jl --extraction <folder> --uscrn <folder> \
#       --surfrad <folder> --out <folder> [--study <study file>]
#
# Inputs:
# - --extraction: extract_tgw_sites.py's out directory, as for calibrate.jl (the historical experiment's
#   tgw_<year>.arrow and cells.csv for 2012-2019);
# - --uscrn: USCRN's hourly files CRNH0203-<year>-<station>.txt for 2012-2019, from
#   https://www.ncei.noaa.gov/pub/data/uscrn/products/hourly02/<year>/, for the stations NH_Durham_2_N, RI_Kingston_1_W,
#   NY_Ithaca_13_E, NY_Millbrook_3_W, PA_Avondale_2_N and VA_Charlottesville_2_SSE (the script reads every station in
#   the folder); https://www.ncei.noaa.gov/pub/data/uscrn/products/hourly02/readme.txt describes the columns;
# - --surfrad: SURFRAD's monthly means for Penn State, psu<yy>ave.dat for 2012-2019, from
#   https://gml.noaa.gov/aftp/data/radiation/surfrad/averages/.
# The report gives the download date and the files' SHA-256 sums. The files are not in the repository.
#
# USCRN's SOLARAD is the mean GHI (W/m2) over the hour ending at the UTC stamp; hours whose flag is not 0 or whose
# value is missing are left out, and negative values are set to 0. TGW's values are instantaneous, so TGW's value for an
# hour is the mean of its values at the hour's two ends. SURFRAD's monthly mean downwelling global solar is compared
# with TGW's mean of the month's hourly values, in months with measurements in at least 90% of their minutes. A daytime
# hour has cos z at least 0.15 at its middle, z the solar zenith angle; it is clear if its GHI is at least 0.8 of
# Haurwitz's clear-sky GHI there, 1098 cos z exp(-0.057 / cos z).
#
# Writes <out>/ground_ghi.csv, one row per station:
# - for every station: its region, position, nearest cell and distance (km), hours (months for SURFRAD), mean GHI
#   measured and in TGW, and the ratio of TGW's sum to the station's overall, in June-August, in December-February
#   and by year (the number of years, minimum and maximum; at a USCRN station, years with more than 4,000 hours);
# - for the USCRN stations only: correlations of the measured hourly means with TGW's mean, end and start values;
#   the daytime hours and the shares of them clear at the station and in TGW, overall and in each season; the ratio
#   in the hours clear at the station, clear at both (also in December-February alone) and cloudy at the station; and
#   the hours clear at both, with the mean of measured and of TGW's GHI over the clear-sky GHI in them.

include(joinpath(@__DIR__, "..", "..", "study.jl"))
include(joinpath(@__DIR__, "..", "..", "weather", "tgw.jl"))
using ArgParse
using Printf

function ghi_arguments(args)
    s = ArgParseSettings(; description="TGW's GHI against USCRN and SURFRAD ground stations")
    @add_arg_table! s begin
        "--extraction"
            required = true
            help = "extract_tgw_sites.py's out directory"
        "--uscrn"
            required = true
            help = "folder of USCRN's hourly02 files"
        "--surfrad"
            required = true
            help = "folder of SURFRAD's monthly means for Penn State"
        "--out"
            required = true
            help = "folder for ground_ghi.csv"
        "--study"
            default = STUDY
            help = "study file"
    end
    return parse_args(args, s)
end

const YEARS = 2012:2019
const CLEAR = 0.8
const MIN_COS = 0.15
const PSU = (name="SURFRAD Penn State", latitude=40.72, longitude=-77.93)
const REGION = Dict("NY" => "NYIS", "RI" => "ISONE", "NH" => "ISONE", "PA" => "PJM", "VA" => "PJM")

haurwitz(cz) = cz > 0 ? 1098 * cz * exp(-0.057 / cz) : 0.0

function read_uscrn(folder, station)
    times, ghi = DateTime[], Float64[]
    lat = lon = NaN
    for y in YEARS
        f = joinpath(folder, "CRNH0203-$y-$station.txt")
        isfile(f) || continue
        for line in eachline(f)
            p = split(line)
            lon, lat = parse(Float64, p[7]), parse(Float64, p[8])
            v, flag = parse(Float64, p[14]), p[15]
            (v < -9000 || flag != "0") && continue
            push!(times, DateTime(p[2], dateformat"yyyymmdd") + Hour(parse(Int, p[3][1:end-2])))
            push!(ghi, max(v, 0.0))
        end
    end
    return times, ghi, lat, lon
end

function read_surfrad_months(folder)
    out = DataFrame(month=Date[], ghi=Float64[], share=Float64[])
    for y in YEARS
        f = joinpath(folder, @sprintf("psu%02dave.dat", y % 100))
        isfile(f) || continue
        start = nothing
        for line in eachline(f)
            m = match(r"from\s+(\d+)-(\w+)-(\d{4})", line)
            if m !== nothing
                start = Date("$(m[1])-$(titlecase(m[2]))-$(m[3])", dateformat"d-u-yyyy")
                continue
            end
            m = match(r"Downwelling global solar\s+([-\d.]+)\s+W/m\^2\s+\(\s*(\d+)\)", line)
            if m !== nothing && start !== nothing
                minutes = daysinmonth(start) * 1440
                push!(out, (start, parse(Float64, m[1]), parse(Int, m[2]) / minutes))
            end
        end
    end
    return out
end

"""TGW's sum over the station's in the calendar months `months`, from the monthly means in `m` weighted by `days`."""
function season_ratio(m, days, months)
    k = in.(month.(m.month), Ref(months))
    return sum((m.tgw .* days)[k]) / sum((m.ghi .* days)[k])
end

function main(args)
    a = ghi_arguments(args)
    extraction, uscrn, surfrad, out = a["extraction"], a["uscrn"], a["surfrad"], a["out"]
    study = read_study(a["study"])
    dir_of(y) = joinpath(extraction, experiment(study, "historical", y))
    cells = read_cells(dir_of(first(YEARS)))
    stations = sort(unique(replace.(filter(startswith("CRNH0203-"), readdir(uscrn)), r"^CRNH0203-\d{4}-|\.txt$" => "")))
    rows = DataFrame[]
    for st in stations
        t, g, lat, lon = read_uscrn(uscrn, st)
        cell, km = nearest_cell(cells, lat, lon)
        w, _ = record_weather(dir_of, YEARS, [cell]; columns=[:ghi])
        w = w[cell]
        idx = Dict(x => i for (i, x) in enumerate(w.time))
        keep = [haskey(idx, x) && haskey(idx, x - Hour(1)) for x in t]
        t, g = t[keep], g[keep]
        tg = [(w.ghi[idx[x] - 1] + w.ghi[idx[x]]) / 2 for x in t]
        tg_end = [w.ghi[idx[x]] for x in t]
        tg_start = [w.ghi[idx[x] - 1] for x in t]
        cz = cosd.(sun_position(lat, lon, t; offset=Minute(-30)).zenith)
        cs = haurwitz.(cz)
        day = cz .>= MIN_COS
        kg, kt = g ./ max.(cs, 1.0), tg ./ max.(cs, 1.0)
        clear_g = day .& (kg .>= CLEAR)
        clear_t = day .& (kt .>= CLEAR)
        both = clear_g .& clear_t
        yr = year.(t)
        mo = month.(t .- Hour(5))
        summer, winter = in.(mo, Ref((6, 7, 8))), in.(mo, Ref((12, 1, 2)))
        by_year = [sum(tg[yr .== y]) / sum(g[yr .== y]) for y in YEARS if count(==(y), yr) > 4000]
        push!(rows, DataFrame(station=st, region=REGION[st[1:2]], latitude=lat, longitude=lon, cell=cell,
                              cell_km=round(km; digits=1), hours=length(t), years=length(by_year),
                              ground_mean=mean(g), tgw_mean=mean(tg), ratio=sum(tg) / sum(g),
                              ratio_year_min=minimum(by_year), ratio_year_max=maximum(by_year),
                              cor_mean=cor(tg, g), cor_end=cor(tg_end, g), cor_start=cor(tg_start, g),
                              day_hours=count(day), clear_ground=count(clear_g) / count(day),
                              clear_tgw=count(clear_t) / count(day),
                              ratio_clear_ground=sum(tg[clear_g]) / sum(g[clear_g]),
                              ratio_clear_both=sum(tg[both]) / sum(g[both]), both_hours=count(both),
                              ratio_cloudy_ground=sum(tg[day .& .!clear_g]) / sum(g[day .& .!clear_g]),
                              k_ground_clear=mean(kg[both]), k_tgw_clear=mean(kt[both]),
                              ratio_summer=sum(tg[summer]) / sum(g[summer]),
                              ratio_winter=sum(tg[winter]) / sum(g[winter]),
                              clear_ground_summer=count(clear_g .& summer) / count(day .& summer),
                              clear_tgw_summer=count(clear_t .& summer) / count(day .& summer),
                              clear_ground_winter=count(clear_g .& winter) / count(day .& winter),
                              clear_tgw_winter=count(clear_t .& winter) / count(day .& winter),
                              ratio_clear_both_winter=sum(tg[both .& winter]) / sum(g[both .& winter])))
        @printf("%s: cell %s at %.1f km, %d hours, ratio %.3f\n", st, cell, km, length(t), sum(tg) / sum(g))
    end
    m = read_surfrad_months(surfrad)
    cell, km = nearest_cell(cells, PSU.latitude, PSU.longitude)
    w, _ = record_weather(dir_of, YEARS, [cell]; columns=[:ghi])
    w = w[cell]
    w.month = firstdayofmonth.(Date.(w.time))
    tm = combine(groupby(w, :month), :ghi => mean => :tgw)
    m = innerjoin(m[m.share .>= 0.9, :], tm; on=:month)
    days = daysinmonth.(m.month)
    by_year = combine(groupby(transform(m, :month => ByRow(year) => :year), :year),
                      [:tgw, :ghi, :month] => ((x, y, c) -> sum(x .* daysinmonth.(c)) / sum(y .* daysinmonth.(c)))
                      => :r)
    push!(rows, DataFrame(station="SURFRAD_PSU", region="PJM", latitude=PSU.latitude, longitude=PSU.longitude,
                          cell=cell, cell_km=round(km; digits=1), hours=nrow(m), years=nrow(by_year),
                          ground_mean=sum(m.ghi .* days) / sum(days), tgw_mean=sum(m.tgw .* days) / sum(days),
                          ratio=sum(m.tgw .* days) / sum(m.ghi .* days), ratio_year_min=minimum(by_year.r),
                          ratio_year_max=maximum(by_year.r),
                          ratio_summer=season_ratio(m, days, (6, 7, 8)),
                          ratio_winter=season_ratio(m, days, (12, 1, 2))))
    @printf("SURFRAD PSU: cell %s at %.1f km, %d months, ratio %.3f\n", cell, km, nrow(m), rows[end].ratio[1])
    res = vcat(rows...; cols=:union)
    mkpath(out)
    CSV.write(joinpath(out, "ground_ghi.csv"), res)
    show(stdout, res; allcols=true, summary=false, eltypes=false)
    println()
end

main(ARGS)
