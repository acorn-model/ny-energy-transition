# The timing of TGW's sunlight: for each week, whether WRF ran with a fixed or an adaptive time step, how often it
# computed sunlight and, with a fixed step, the minutes from each hour to the sun's position it used. sunlight_at_stamp
# in tgw.jl corrects those weeks with these minutes.
#
# Usage, from the repository root, on a machine that holds the TGW files (<TGW directory>/<experiment>/hourly/*.nc):
#   julia +1.12 --project=workflow workflow/weather/tgw_radiation.jl <TGW directory>
#   julia +1.12 --project=workflow workflow/weather/tgw_radiation.jl <TGW directory> --experiments historical_1980_2019
# It reads the attributes of every weekly file, and two hours of the sunlight in the weeks with a fixed step. --out
# names another output file.
#
# Writes data/weather/tgw_radiation.csv, which is in git: one row for each period with the same settings and shift, with
# the columns
# - experiment: the TGW experiment's folder;
# - first_hour, last_hour: the hours covered (UTC), from the first file's first hour to the last file's last;
# - time_step: "adaptive" if the files have WRF's attribute ADAPT_DT_MAX, which WRF writes only for runs with an
#   adaptive time step, otherwise "fixed";
# - radiation_minutes: the time between computations of sunlight (RADT);
# - sun_shift: with a fixed step, the minutes from an hour's stamp to the sun's position used for its sunlight, negative
#   if earlier (sun_shift below); blank with an adaptive step, where it differs from hour to hour;
# - weeks: the number of files.
# It stops if a file has SWINT_OPT other than 0: WRF then interpolated the sunlight itself.

using ArgParse
using CSV
using DataFrames
using Dates
using NCDatasets

const OUT = joinpath(dirname(dirname(@__DIR__)), "data", "weather", "tgw_radiation.csv")
const FILE_START = r"_hourly_(\d{4}-\d{2}-\d{2}_\d{2}_\d{2}_\d{2})\.nc$"
const SHIFT_HOUR = 12            # UTC, an hour in which the line between night and day crosses the map in every season

"""
    cos_zenith(time, latitude, longitude)

The cosine of the sun's zenith angle as WRF 4.2.1 computes it (radconst and calc_coszen in module_radiation_driver.F).
sun_shift uses WRF's own formula, so a difference between two formulas isn't counted as a shift.
"""
function cos_zenith(time::DateTime, latitude, longitude)
    minutes = Dates.value(time - DateTime(year(time))) / 60_000
    julian = minutes / 1440                                                     # days since 1 January
    declination = asin(sind(23.5) * sind((julian >= 80 ? julian - 80 : julian + 285) * 360 / 365))
    a = 2π * (julian - 1) / 365
    equation_of_time = 229.18 * (0.000075 + 0.001868cos(a) - 0.032077sin(a) - 0.014615cos(2a) - 0.04089sin(2a))
    hours = (minutes % 1440 + equation_of_time) / 60
    return @. sind(latitude) * sin(declination) +
              cosd(latitude) * cos(declination) * cosd(15 * (hours - 12) + longitude)
end

"""
    sun_shift(sunlight, time, latitude, longitude)

The minutes from `time` to the time of the sun's position that the map of sunlight (SWDOWN) was computed for: the
shift, to a quarter of a minute, at which the places where the sun is up best match the places with sunlight. If
several shifts match equally well, it returns their middle.
"""
function sun_shift(sunlight, time::DateTime, latitude, longitude)
    lit = sunlight .> 0
    0.01 < count(lit) / length(lit) < 0.99 || error("the line between night and day is not on the map at $time")
    misses(s) = count((cos_zenith(time + Second(round(Int, 60s)), latitude, longitude) .> 0) .!= lit)
    best(shifts) = (m = misses.(shifts); shifts[m .== minimum(m)])
    near = best(-13.0:1.0:13.0)
    shifts = best(first(near)-1:0.25:last(near)+1)
    s = (first(shifts) + last(shifts)) / 2
    misses(s) <= 0.002 * length(lit) || error("no shift of the sun matches the sunlight at $time")
    return s
end

"""One weekly file's hours and radiation settings."""
function file_settings(path)
    m = match(FILE_START, basename(path))
    m === nothing && error("cannot read a start time in the file name $(basename(path))")
    first_hour = DateTime(m[1], dateformat"yyyy-mm-dd_HH_MM_SS")
    return NCDataset(path) do ds
        ds.attrib["SWINT_OPT"] == 0 || error("$path: WRF interpolated its sunlight (SWINT_OPT is not 0)")
        hours = first_hour .+ Hour.(0:ds.dim["Time"]-1)
        fixed = !haskey(ds.attrib, "ADAPT_DT_MAX")
        shift = missing
        if fixed
            lat, lon = ds["XLAT"].var[:, :, 1], ds["XLONG"].var[:, :, 1]
            at = findall(==(SHIFT_HOUR), hour.(hours))
            found = [sun_shift(ds["SWDOWN"].var[:, :, i], hours[i], lat, lon) for i in (first(at), last(at))]
            abs(found[1] - found[2]) <= 0.5 || error("$path: the shift changes within the week ($found minutes)")
            shift = sum(found) / 2
        end
        (; first_hour, last_hour=last(hours), time_step=fixed ? "fixed" : "adaptive",
         radiation_minutes=Float64(ds.attrib["RADT"]), sun_shift=shift)
    end
end

"""The files' settings (in time order), with neighboring files of the same settings in one row. Weeks whose shifts are
within half a minute of each other count as having the same shift, and their row has the median."""
function merge_weeks(experiment, files)
    same(a, b) = a.time_step == b.time_step && a.radiation_minutes == b.radiation_minutes &&
                 a.last_hour + Hour(1) == b.first_hour &&
                 (a.time_step == "adaptive" || abs(a.sun_shift - b.sun_shift) <= 0.5)
    groups = Vector{eltype(files)}[]
    for f in files
        if !isempty(groups) && f.first_hour <= groups[end][end].last_hour
            error("$experiment: two files hold $(f.first_hour)")
        end
        isempty(groups) || !same(groups[end][end], f) ? push!(groups, [f]) : push!(groups[end], f)
    end
    middle(g) = g[1].time_step == "adaptive" ? missing : sort([f.sun_shift for f in g])[(length(g) + 1) ÷ 2]
    return DataFrame([(; experiment, g[1].first_hour, g[end].last_hour, g[1].time_step, g[1].radiation_minutes,
                       sun_shift=middle(g), weeks=length(g)) for g in groups])
end

function main(args)
    s = ArgParseSettings(; description="The timing of TGW's sunlight")
    @add_arg_table! s begin
        "tgw_dir"
            required = true
            help = "TGW directory, with one folder per experiment"
        "--experiments"
            help = "experiment folders, separated by commas (default: every folder with hourly files)"
        "--out"
            default = OUT
            help = "the table to write"
    end
    a = parse_args(args, s)
    hourly(e) = joinpath(a["tgw_dir"], e, "hourly")
    experiments = a["experiments"] === nothing ? filter(e -> isdir(hourly(e)), readdir(a["tgw_dir"])) :
                  String.(split(a["experiments"], ","))
    tables = map(experiments) do e
        files = sort!(filter(f -> endswith(f, ".nc"), readdir(hourly(e); join=true)))
        isempty(files) && error("no hourly files in $(hourly(e))")
        t = merge_weeks(e, file_settings.(files))
        println("$e: $(length(files)) files, $(sum(t.weeks[t.time_step .== "fixed"]; init=0)) with a fixed time step")
        t
    end
    CSV.write(a["out"], reduce(vcat, tables))
end

abspath(PROGRAM_FILE) == @__FILE__() && main(ARGS)
