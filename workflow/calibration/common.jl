# Helpers shared by the scripts in workflow/calibration that download and tabulate the observed generation and the
# EIA-860 site table: downloading a file once, the month ranges of the command line, and numbers written as Python's
# "%.6g" writes them, so that the tables keep the format of the Python scripts these replaced.

using CSV
using DataFrames
using Dates
using Downloads
using Printf

"""
    fetch_once(url, path; check = bytes -> true)

Download `url` to `path` unless `path` exists, writing `path`.part first and renaming it only if `check` accepts the
first 1,000 bytes (eia.gov answers a missing file with an HTML page). Returns `path`, or `nothing` if `check` refuses
the download, whose part file is then removed.
"""
function fetch_once(url::AbstractString, path::AbstractString; check=bytes -> true, timeout::Real=600)
    isfile(path) && return path
    mkpath(dirname(path))
    part = path * ".part"
    Downloads.download(url, part; timeout=timeout)
    head = open(io -> read(io, 1000), part)
    if !check(head)
        rm(part)
        return nothing
    end
    mv(part, path; force=true)
    return path
end

"""Months from "2016-01:2019-12" (first:last) or "2019-07" (one month), as the first day of each month."""
function parse_months(text::AbstractString)
    a, b = occursin(":", text) ? split(text, ":"; limit=2) : (text, text)
    first_, last_ = Date(strip(a), dateformat"yyyy-mm"), Date(strip(b), dateformat"yyyy-mm")
    first_ <= last_ || error("months $text run backward")
    return collect(first_:Month(1):last_)
end

"""A number as Python's "%.6g" formats it (six significant digits, trailing zeros dropped), or `missing`."""
g6(x) = ismissing(x) || (x isa AbstractFloat && isnan(x)) ? missing : @sprintf("%.6g", x)

"""A number to one decimal, as Python's "%.1f" formats it, or `missing`."""
f1(x) = ismissing(x) || (x isa AbstractFloat && isnan(x)) ? missing : @sprintf("%.1f", x)

"""Write a table as CSV, creating the folder; `missing` becomes an empty field."""
function write_csv(path::AbstractString, t::AbstractDataFrame)
    isempty(dirname(path)) || mkpath(dirname(path))
    CSV.write(path, t)
end
