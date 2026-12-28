# Running totals of runoff and precipitation over Québec from TGW, once a month, for one or more TGW experiments.
#
# Usage, with the workflow's environment:
#   julia +1.12 --project=workflow workflow/ties/extract_runoff.jl <TGW directory> <out directory> \
#       <experiment> [<experiment> ...]
#
# TGW's runoff and precipitation are totals since the start of each simulation, so the total over any period is the
# difference between its two ends. Only one hour a month is read: the first hour (01:00 UTC) of the first weekly file that
# starts in each month, and the last hour of the last file, which closes the last year. The files start on January 1 and
# every seven days after it, so each year's first record is January 1 at 01:00.
#
# Writes <out directory>/<experiment>.nc, on the part of TGW's grid that holds Québec (WINDOW), with:
# - time (UTC), lat, lon, x and y (WRF's 1-based indices) and lu_index (land-use category, first hour);
# - SFROFF and UDROFF (surface and underground runoff, mm since the start), RAINC, RAINSH and RAINNC (precipitation, mm
#   since the start; their sum is all precipitation) and SNOW (water held in snow, mm, at that hour).
# An experiment whose file exists is skipped. The file is written under a temporary name and renamed, so a stopped run
# leaves none. A running total that falls between two records would mean that a simulation restarted its count: the script
# prints the number of falls of more than 0.1 mm and stops if there are any.

using Dates
using NCDatasets

const TOTALS = ("SFROFF", "UDROFF", "RAINC", "RAINSH", "RAINNC")
const VARIABLES = (TOTALS..., "SNOW")
const WINDOW = (x=310:424, y=212:299)       # west_east and south_north
const FILE_START = r"_(\d{4})-(\d{2})-(\d{2})_"
const WRF_TIME = dateformat"yyyy-mm-dd_HH:MM:SS"

file_start(f) = Date(parse.(Int, match(FILE_START, basename(f)).captures)...)

"""The first file that starts in each month."""
function monthly_files(files)
    first_of = Dict{Tuple{Int, Int}, String}()
    for f in sort(files)
        get!(first_of, yearmonth(file_start(f)), f)
    end
    return sort(collect(values(first_of)); by=file_start)
end

"""The time and the window of each variable at one hour of a file (`hour` is an index, or `end` for the last)."""
function read_hour(path, hour)
    NCDataset(path) do ds
        t = hour === :last ? ds.dim["Time"] : hour
        time = DateTime(String(ds["Times"].var[:, t]), WRF_TIME)
        fields = map(VARIABLES) do v
            a = ds[v][WINDOW.x, WINDOW.y, t]
            any(ismissing, a) && error("$v has missing values in $(basename(path))")
            Float32.(a)
        end
        return time, fields
    end
end

function extract(folder, out)
    files = joinpath.(folder, sort(filter(f -> occursin(r"^tgw_wrf_.*_hourly_.*\.nc$", f), readdir(folder))))
    isempty(files) && error("no TGW files in $folder")
    records = vcat([(f, 1) for f in monthly_files(files)], [(last(files), :last)])
    println("$(basename(dirname(folder))): $(length(records)) records from $(length(files)) weekly files")
    flush(stdout)
    lat, lon, lu, units = NCDataset(first(files)) do ds
        map(v -> Float32.(ds[v][WINDOW.x, WINDOW.y, 1]), ("XLAT", "XLONG", "LU_INDEX"))...,
        Dict(v => string(get(ds[v].attrib, "units", "")) for v in VARIABLES)
    end
    n = length(records)
    times = Vector{DateTime}(undef, n)
    data = Dict(v => Array{Float32}(undef, length(WINDOW.x), length(WINDOW.y), n) for v in VARIABLES)
    start = time()
    for (k, (f, hour)) in enumerate(records)
        times[k], fields = read_hour(f, hour)
        for (v, a) in zip(VARIABLES, fields)
            data[v][:, :, k] = a
        end
        k % 60 == 0 && (println("  $k/$n $(times[k]) ($(round(Int, time() - start)) s)"); flush(stdout))
    end
    issorted(times; lt=<=) || error("the records are not in order of time")
    falls = sum(count(<(-0.1f0), diff(data[v]; dims=3)) for v in TOTALS)
    println("  $(first(times)) to $(last(times)) UTC; running totals that fall between records: $falls")
    falls == 0 || error("a running total restarts in $folder")
    tmp = out * ".tmp"
    NCDataset(tmp, "c") do ds
        dims = ("x", "y", "time")
        defVar(ds, "time", times, ("time",))
        defVar(ds, "x", collect(Int32, WINDOW.x), ("x",))
        defVar(ds, "y", collect(Int32, WINDOW.y), ("y",))
        for (name, a) in (("lat", lat), ("lon", lon), ("lu_index", lu))
            defVar(ds, name, a, ("x", "y"))
        end
        for v in VARIABLES
            defVar(ds, v, data[v], dims; deflatelevel=4, shuffle=true, attrib=["units" => units[v]])
        end
    end
    mv(tmp, out; force=true)
    println("  wrote $(basename(out)), $(round(filesize(out) / 1e6; digits=1)) MB")
    flush(stdout)
end

function main(args)
    length(args) >= 3 || error("usage: extract_runoff.jl <TGW directory> <out directory> <experiment>...")
    tgw, out = args[1], mkpath(args[2])
    for e in args[3:end]
        path = joinpath(out, "$e.nc")
        isfile(path) ? println("$e: already extracted") : extract(joinpath(tgw, e, "hourly"), path)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS)
end
