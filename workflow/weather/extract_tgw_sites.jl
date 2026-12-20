# Hourly TGW weather at the grid cells nearest wind and solar sites, for one TGW experiment.
#
# Usage, from the repository root on the cluster that holds TGW, with the workflow's environment instantiated:
#   julia +1.12 --project=workflow workflow/weather/extract_tgw_sites.jl <TGW directory> <experiment> \
#       <out directory> <site table> [<site table> ...] [--years 1983,2015-2019] [--grid <TGW grid table>] \
#       [--max-files N] [--force]
# extract_tgw_sites.sbatch runs it for every experiment and decade, or for one year per task.
#
# <TGW directory> holds one folder per experiment (e.g. historical_1980_2019, rcp85hotter_2060_2099), each with weekly
# files hourly/tgw_wrf_<scenario>_hourly_<start>.nc. Each site table is a CSV with a name column (Name or name),
# latitude and longitude, such as the table that sites.jl writes. --years keeps only those years (by the UTC hour);
# without it, every year in the files' names is extracted. --max-files reads only the first N files, for a quick test;
# a year it does not read to its end is not written.
#
# Each site gets the cell whose center is nearest by great-circle distance. The cell centers come from XLAT and XLONG
# in the first file or, when the files lack them, from --grid: a table of 1-based indices and coordinates that CDO
# prints, as for NYLoadModel.jl's neighbor weights,
#   cdo -s -outputtab,xind,yind,lat,lon -seltimestep,1 -selname,T2 <TGW file> > tgw_grid.txt
#
# Writes to <out directory>/<experiment>/:
# - cells.csv: one row per site: table (the site table's file name), name, latitude, longitude, x and y (WRF's 1-based
#   west_east and south_north indices), cell (x<x>_y<y>), cell_latitude, cell_longitude, cell_km (distance to the
#   cell's center) and lu_index (the cell's land-use category, LU_INDEX, in the first file's first hour; empty if the
#   files lack it).
# - variables.csv: the units and description attributes of each extracted variable and of LU_INDEX, from the first
#   file.
# - attributes.csv: the first file's global attributes (name, value). In WRF output these record the physics options
#   (e.g. SF_SFCLAY_PHYSICS, the surface layer scheme that computes UST and ZOL), the land-use classification (MMINLU)
#   and its water category (ISWATER).
# - tgw_<year>.arrow: the year's hours at every distinct cell, as an Arrow IPC file with zstd compression: time (WRF's
#   Times, UTC, stored without a time zone), cell (dictionary-encoded), and one Float32 column per variable in
#   VARIABLES, with NaN where a value is missing (the variable's fill value). Rows are in time order, the cells of each
#   hour together.
# TGW's weekly files do not overlap (each runs from 01:00 on its start date to 00:00 on the next file's); if an hour
# appears in two files, the value from the file whose name sorts first is kept. The run prints, per year, the number of
# hours against the year's, gaps in the hourly index and missing values per variable.
#
# Resuming: a year whose tgw_<year>.arrow exists is not extracted again, unless --force is given. Within a year, each
# weekly file's hours are saved in <out directory>/<experiment>/.partial_<years>/ as the file is read, so a run that
# stops partway (a time limit, a failed node) starts again from the first file it had not finished. A year's saved
# hours are removed once its file is written, and the folder once all its years are. Every file is written to a
# temporary name and renamed, so a stopped run leaves no partial tgw_<year>.arrow.

using Arrow
using CSV
using DataFrames
using Dates
using NCDatasets
using Printf

include(joinpath(@__DIR__, "..", "study.jl"))

# Hourly 2-D variables of TGW (Jones et al. (2022), https://doi.org/10.57931/1885756) used for wind and solar output:
# wind at 10 m and at the lowest model level, friction velocity, stability (z/L and the bulk Richardson number),
# surface pressure, 2 m temperature and water vapor mixing ratio, and downward shortwave flux at the ground.
const VARIABLES = ("U10", "V10", "WSPD", "UST", "ZOL", "BR", "PSFC", "T2", "Q2", "SWDOWN")
const EARTH_KM = 6371.0
const FILE_START = r"_(\d{4})-(\d{2})-(\d{2})"
const WRF_TIME = dateformat"yyyy-mm-dd_HH:MM:SS"
const SECOND = Arrow.Flatbuf.TimeUnit.SECOND        # time as seconds, without a time zone
const UNIX_EPOCH = DateTime(1970)
# Attributes under which netCDF readers differ in what they mask or how they unpack; the extraction stops if a variable
# has one, rather than read it differently from the Python version it replaces.
const UNHANDLED = ("valid_min", "valid_max", "valid_range", "scale_factor", "add_offset")

function arguments(args)
    s = ArgParseSettings(; description="Hourly TGW weather at the grid cells nearest wind and solar sites")
    @add_arg_table! s begin
        "tgw_dir"
            required = true
            help = "TGW directory, with one folder per experiment"
        "experiment"
            required = true
            help = "experiment folder, e.g. historical_1980_2019"
        "out_dir"
            required = true
            help = "output directory (the experiment's folder is made in it)"
        "site_tables"
            nargs = '+'
            required = true
            help = "CSV files with a name column (Name or name), latitude and longitude"
        "--years"
            help = "years to keep, e.g. 1983,2015-2019 (default: every year in the files' names)"
        "--grid"
            help = "CDO grid table, for files without XLAT and XLONG"
        "--max-files"
            arg_type = Int
            help = "read only the first N files"
        "--force"
            action = :store_true
            help = "extract again the years whose tgw_<year>.arrow exists, and ignore saved weekly files"
    end
    return parse_args(args, s)
end

"""The start date in a weekly file's name."""
function file_start(path)
    m = match(FILE_START, basename(path))
    m === nothing && error("cannot read a start date in the file name $(basename(path))")
    return Date(parse(Int, m[1]), parse(Int, m[2]), parse(Int, m[3]))
end

"""The years the weekly files can hold hours of, from their names: the year each starts in and the year a week later."""
file_years(files) = sort(unique(vcat(year.(file_start.(files)), year.(file_start.(files) .+ Day(7)))))

"""Files that can hold hours of the years: those starting in a year, or in the last week of the year before."""
select_files(files, years) =
    filter(f -> any(Date(y - 1, 12, 31) - Day(7) <= file_start(f) <= Date(y, 12, 31) for y in years), files)

function read_sites(paths)
    tables = map(paths) do p
        t = CSV.read(p, DataFrame)
        name = "Name" in names(t) ? "Name" : "name"
        missing_ = setdiff([name, "latitude", "longitude"], names(t))
        isempty(missing_) || error("$p lacks the columns $(sort(missing_))")
        DataFrame(table=fill(basename(p), nrow(t)), name=string.(t[!, name]), latitude=Float64.(t.latitude),
                  longitude=Float64.(t.longitude))
    end
    return reduce(vcat, tables)
end

"""A 2-D field (west_east, south_north), or the first hour of a (west_east, south_north, Time) one."""
first_hour(v) = ndims(v) == 3 ? v[:, :, 1] : v[:, :]

"""Cell centers as two (west_east, south_north) matrices of latitude and longitude."""
function read_grid(first_file, grid_table=nothing)
    if grid_table !== nothing
        rows = [parse.(Float64, split(strip(l))) for l in eachline(grid_table) if !isempty(strip(l)) &&
                !startswith(strip(l), "#")]
        x, y = [Int(r[1]) for r in rows], [Int(r[2]) for r in rows]
        lat, lon = fill(NaN, maximum(x), maximum(y)), fill(NaN, maximum(x), maximum(y))
        for (r, i, j) in zip(rows, x, y)
            lat[i, j], lon[i, j] = r[3], r[4]
        end
        return lat, lon
    end
    NCDataset(first_file) do ds
        (haskey(ds, "XLAT") && haskey(ds, "XLONG")) ||
            error("$first_file has no XLAT and XLONG; pass --grid with CDO's grid table (see the header)")
        return Float64.(first_hour(ds["XLAT"])), Float64.(first_hour(ds["XLONG"]))
    end
end

"""1-based (x, y) of the cell nearest each site, and the distance to its center (km). Ties go to the first cell in
column-major order (x varying fastest), as in a search of every cell."""
function nearest_cells(sites, lat, lon)
    # Plain vectors, so that the search (a function barrier) is compiled for Float64 rather than for a data frame's
    # columns, whose type Julia cannot infer
    k, h = nearest_indices(vec(deg2rad.(Float64.(lat))), vec(deg2rad.(Float64.(lon))),
                           deg2rad.(Vector{Float64}(sites.latitude)), deg2rad.(Vector{Float64}(sites.longitude)))
    cart = CartesianIndices(lat)
    return [cart[i][1] for i in k], [cart[i][2] for i in k], 2 .* EARTH_KM .* asin.(sqrt.(h))
end

"""For each site, the index of the nearest cell and its haversine (the squared sine of half the angle between them)."""
function nearest_indices(glat::Vector{Float64}, glon::Vector{Float64}, slat::Vector{Float64}, slon::Vector{Float64})
    cos_glat = cos.(glat)
    ks, hs = Int[], Float64[]
    for (la, lo) in zip(slat, slon)
        # A first guess by a flat-earth distance, which needs no trigonometry
        guess, g, c = Inf, 0, cos(la)
        for i in eachindex(glat)
            d = (glat[i] - la)^2 + (c * (glon[i] - lo))^2
            if !isnan(d) && d < guess
                guess, g = d, i
            end
        end
        g == 0 && error("no grid cell with coordinates")
        # A cell's haversine is at least sin(Δlatitude / 2)^2, so a cell farther in latitude alone than the guess is
        # from the site cannot be nearer: only the cells within that band of latitude are measured exactly
        hg = sin((glat[g] - la) / 2)^2 + c * cos_glat[g] * sin((glon[g] - lo) / 2)^2
        band = 2 * asin(sqrt(min(hg, 1.0))) * (1 + 1e-9) + 1e-12
        best, k = Inf, 0
        for i in eachindex(glat)
            abs(glat[i] - la) <= band || continue
            h = sin((glat[i] - la) / 2)^2 + c * cos_glat[i] * sin((glon[i] - lo) / 2)^2
            if !isnan(h) && h < best
                best, k = h, i
            end
        end
        push!(ks, k); push!(hs, best)
    end
    return ks, hs
end

function site_cells(sites, first_file, grid_table=nothing)
    lat, lon = read_grid(first_file, grid_table)
    s = copy(sites)
    s.x, s.y, s.cell_km = nearest_cells(s, lat, lon)
    s.cell = string.("x", s.x, "_y", s.y)
    s.cell_latitude = [lat[i, j] for (i, j) in zip(s.x, s.y)]
    s.cell_longitude = [lon[i, j] for (i, j) in zip(s.x, s.y)]
    lu = NCDataset(ds -> haskey(ds, "LU_INDEX") ? first_hour(ds["LU_INDEX"]) : nothing, first_file)
    s.lu_index = lu === nothing ? fill(missing, nrow(s)) :
                 [Float32(coalesce(lu[i, j], NaN32)) for (i, j) in zip(s.x, s.y)]
    return s[:, [:table, :name, :latitude, :longitude, :x, :y, :cell, :cell_latitude, :cell_longitude, :cell_km,
                 :lu_index]]
end

function variable_table(first_file)
    NCDataset(first_file) do ds
        missing_ = [v for v in VARIABLES if !haskey(ds, v)]
        isempty(missing_) || error("$first_file lacks $missing_")
        names_ = [v for v in (VARIABLES..., "LU_INDEX") if haskey(ds, v)]
        DataFrame(variable=collect(names_), units=[string(get(ds[v].attrib, "units", "")) for v in names_],
                  description=[string(get(ds[v].attrib, "description", "")) for v in names_])
    end
end

"""An attribute's value as Python's str() prints a NumPy value: 0.5 rather than 0.5f0, [1 2] for an array."""
attribute_string(x::Float32) = replace(string(x), r"f0$" => "", "f" => "e")
attribute_string(x::AbstractVector) = "[" * join(attribute_string.(x), " ") * "]"
attribute_string(x) = string(x)

attribute_table(first_file) = NCDataset(first_file) do ds
    DataFrame(name=collect(keys(ds.attrib)), value=[attribute_string(ds.attrib[k]) for k in keys(ds.attrib)])
end

"""The (hours, cells) matrix of one variable from its box: NaN where a value is missing (its _FillValue or
missing_value) or equals `fill`, the netCDF fill value, which marks values never written when a variable has no
_FillValue attribute. A separate function, so that the loop is compiled for the box's element type."""
function cell_matrix(box, xi, yi, x0, y0, fill)
    m = Matrix{Float32}(undef, size(box, 3), length(xi))
    for (c, (i, j)) in enumerate(zip(xi, yi)), t in axes(box, 3)
        b = box[i - x0 + 1, j - y0 + 1, t]
        m[t, c] = ismissing(b) || b == fill ? NaN32 : Float32(b)
    end
    return m
end

"""Times (UTC) and each variable at the cells (x, y) as an (hours, cells) Float32 matrix, NaN where missing. The file is
read whole into `bytes` (reused from file to file) and opened from memory: on the shared file system where it was timed,
one sequential read of a weekly file takes about 1.5 s, where reading the variables' chunks (an hour of 150 x 212 cells
each) one by one took about 26 s."""
function read_file(path, xi, yi; bytes=UInt8[])
    x0, x1, y0, y1 = extrema(xi)..., extrema(yi)...
    resize!(bytes, filesize(path))
    open(io -> read!(io, bytes), path)
    NCDataset(path, "r"; memory=bytes) do ds
        raw = ds["Times"].var[:, :]
        times = [DateTime(String(raw[:, t]), WRF_TIME) for t in axes(raw, 2)]
        out = Dict{String, Matrix{Float32}}()
        for v in VARIABLES
            odd = [k for k in UNHANDLED if haskey(ds[v].attrib, k)]
            isempty(odd) || error("$v in $path has the attributes $odd, which this script does not handle")
            out[v] = cell_matrix(ds[v][x0:x1, y0:y1, :], xi, yi, x0, y0, fillvalue(ds[v].var))
        end
        return times, out
    end
end

"""Write `content` with `write!(tmp)` to a temporary file beside `path`, then rename it to `path`, so that a stopped run
leaves no partial file."""
function write_atomic(write!, path)
    tmp = tempname(dirname(path); cleanup=false)
    write!(tmp)
    mv(tmp, path; force=true)
end

write_arrow_atomic(path, columns) = write_atomic(tmp -> Arrow.write(tmp, columns; compress=:zstd), path)
write_csv_atomic(path, df) = write_atomic(tmp -> CSV.write(tmp, df), path)

"""A chunk of hours (times, values) as columns in the output's layout: time order, the cells of each hour together."""
function chunk_columns(times, values, cells)
    n, m = length(times), length(cells)
    seconds = [Arrow.Timestamp{SECOND, nothing}(Dates.value(t - UNIX_EPOCH) ÷ 1000) for t in times]
    cols = Pair{Symbol, AbstractVector}[:time => repeat(seconds; inner=m), :cell => Arrow.DictEncode(repeat(cells, n))]
    for v in VARIABLES
        push!(cols, Symbol(v) => vec(permutedims(values[v])))
    end
    return (; cols...)
end

"""Read back a chunk that `extract` saved in the partial folder: times and (hours, cells) matrices. The file is read
into memory rather than mapped, since it may be deleted while the run goes on."""
function load_chunk(path, ncells)
    t = Arrow.Table(read(path))
    times = DateTime.(t.time)[1:ncells:end]
    values = Dict(v => permutedims(reshape(collect(Float32, getproperty(t, Symbol(v))), ncells, :)) for v in VARIABLES)
    return times, values
end

function write_year(year, chunks, cells, folder, log)
    times = reduce(vcat, first.(chunks))
    values = Dict(v => reduce(vcat, [c[2][v] for c in chunks]) for v in VARIABLES)
    rows = unique(i -> times[i], eachindex(times))          # the first file's value for a repeated hour
    rows = rows[sortperm(times[rows])]
    times = times[rows]
    values = Dict(v => a[rows, :] for (v, a) in values)
    path = joinpath(folder, "tgw_$year.arrow")
    write_arrow_atomic(path, chunk_columns(times, values, cells))
    gaps = count(!=(Hour(1)), diff(times))
    missing_ = filter(p -> p.second > 0, [v => count(isnan, values[v]) for v in VARIABLES])
    log("$year: $(length(times)) of $(24 * daysinyear(year)) hours, $(first(times)) to $(last(times)) UTC, " *
        "$gaps gaps; missing values " *
        (isempty(missing_) ? "none" : join(["$(p.first) $(p.second)" for p in missing_], ", ")) * "; wrote $path")
end

"""
    extract(files, cells, folder, partial; years, read_to_end=true, log=println)

Read the files in order and write each year in `years` once a later year has been read, and the rest at the end, unless
the run stopped reading before the year's last hour without reading the experiment's last file (`read_to_end` false,
as with --max-files). Each file's hours of the years wanted are saved in `partial` as the file is read, with a marker
listing every year of its hours; a file whose marker is there, with a saved chunk for each of its years wanted now, is
not read again. Returns whether every year wanted was written.
"""
function extract(files, cells, folder, partial; years, read_to_end=true, log=println)
    names_ = unique(cells.cell)
    firsts = cells[indexin(names_, cells.cell), :]
    xi, yi = firsts.x, firsts.y
    buffer = Dict{Int, Vector{Tuple{Vector{DateTime}, Dict{String, Matrix{Float32}}}}}()
    bytes = UInt8[]
    saved = joinpath(partial, "cells.txt")
    if isfile(saved) && readlines(saved) != names_
        log("  the saved hours in $partial are for other cells; reading every file again")
        foreach(f -> rm(joinpath(partial, f)), readdir(partial))
    end
    isfile(saved) || write(saved, join(names_, "\n") * "\n")
    chunk_path(stem, y) = joinpath(partial, "$(stem)_$y.arrow")
    start, resumed = time(), 0
    for (k, f) in enumerate(files)
        stem = splitext(basename(f))[1]
        done = joinpath(partial, "$stem.done")
        marked = isfile(done) ? parse.(Int, split(readline(done))) : Int[]       # every year of the file's hours
        wanted = filter(in(years), marked)
        if !isempty(marked) && all(y -> isfile(chunk_path(stem, y)), wanted)
            for y in wanted
                push!(get!(buffer, y, []), load_chunk(chunk_path(stem, y), length(names_)))
            end
            last_year = maximum(marked)
            resumed += 1
        else
            t, d = read_file(f, xi, yi; bytes)
            for y in filter(in(years), sort(unique(year.(t))))
                sel = year.(t) .== y
                chunk = (t[sel], Dict(v => a[sel, :] for (v, a) in d))
                write_arrow_atomic(chunk_path(stem, y), chunk_columns(chunk..., names_))
                push!(get!(buffer, y, []), chunk)
            end
            last_year = maximum(year.(t))
            write_atomic(tmp -> write(tmp, join(sort(unique(year.(t))), " ") * "\n"), done)
        end
        for y in sort([y for y in keys(buffer) if y < last_year])
            write_year(y, pop!(buffer, y), names_, folder, log)
            drop_saved(partial, y)
        end
        if (k - 1) % 50 == 0 || k == length(files)
            log(@sprintf("  %d/%d %s (%.0f s%s)", k, length(files), basename(f), time() - start,
                         resumed > 0 ? ", $resumed from saved hours" : ""))
        end
    end
    complete = true
    for y in sort(collect(keys(buffer)))
        last_hour = maximum(maximum(first(c)) for c in buffer[y])
        if last_hour < DateTime(y, 12, 31, 23) && !read_to_end
            log("$y: read only to $last_hour UTC; not written, and its saved hours stay in $partial")
            complete = false
            continue
        end
        write_year(y, pop!(buffer, y), names_, folder, log)
        drop_saved(partial, y)
    end
    return complete
end

"""Remove the saved hours of a year once its file is written; the files' markers stay, and a file whose chunk for a
year wanted later is gone is read again."""
drop_saved(partial, y) = foreach(f -> endswith(f, "_$y.arrow") && rm(joinpath(partial, f)), readdir(partial))

function main(args)
    a = arguments(args)
    hourly = joinpath(a["tgw_dir"], a["experiment"], "hourly")
    isdir(hourly) || error("no folder $hourly")
    files = sort(filter(f -> occursin(r"^tgw_wrf_.*_hourly_.*\.nc$", f), readdir(hourly)))
    isempty(files) && error("no tgw_wrf_*_hourly_*.nc files in $hourly")
    files = joinpath.(hourly, files)
    years = a["years"] === nothing ? file_years(files) : parse_years(a["years"])
    folder = mkpath(joinpath(a["out_dir"], a["experiment"]))
    if !a["force"]
        done = filter(y -> isfile(joinpath(folder, "tgw_$y.arrow")), years)
        isempty(done) || println("$(a["experiment"]): $(join(done, ", ")) already extracted (--force extracts again)")
        years = setdiff(years, done)
        isempty(years) && return
    end
    selected = select_files(files, years)
    selected = a["max-files"] === nothing ? selected : first(selected, a["max-files"])
    isempty(selected) && error("no file in $hourly holds the years $years")
    sites = read_sites(a["site_tables"])
    println("$(a["experiment"]): placing $(nrow(sites)) sites on TGW's grid")
    flush(stdout)
    cells = site_cells(sites, files[1], a["grid"])
    write_csv_atomic(joinpath(folder, "cells.csv"), cells)
    write_csv_atomic(joinpath(folder, "variables.csv"), variable_table(files[1]))
    write_csv_atomic(joinpath(folder, "attributes.csv"), attribute_table(files[1]))
    partial = joinpath(folder, ".partial_" * (a["years"] === nothing ? "all" : replace(a["years"], "," => "_")))
    a["force"] && rm(partial; recursive=true, force=true)
    mkpath(partial)
    println("$(a["experiment"]): $(length(selected)) files, $(nrow(cells)) sites in $(length(unique(cells.cell))) " *
            @sprintf("cells (farthest %.1f km from its cell's center)", maximum(cells.cell_km)))
    flush(stdout)
    complete = extract(selected, cells, folder, partial; years=Set(years), read_to_end=last(selected) == last(files),
                       log=m -> (println(m); flush(stdout)))
    complete && rm(partial; recursive=true)
end

if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS)
end
