# ACORN's series for the neighboring regions' wind, solar and hydro units (the neighbors = "nodes" option): onshore
# wind and PV from TGW weather extracted at the neighbors' sites, offshore wind and hydro from New York's series
# (below). The onshore wind and PV series are uncalibrated unless --terms is given.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/weather/cf_neighbors.jl --data-root <data root> --extraction <folder> \
#       --sites <site table> [--sites <site table> ...] [--eia860 data/calibration/eia860_sites_2019.csv] \
#       [--climate historical] [--years 2012-2013] [--terms <CSV> --kc-mapping <CSV>] [--calibration-years 2012-2019] \
#       [--alpha <CSV>] [--ieso-hydro <data root>/ieso] [--region-cf-dir <folder>] [--force]
# Run it after cf_runs.jl (for the least-cost run's wind), hydro.jl and hydro/ieso.jl; cf.sbatch runs cf_runs.jl and
# then this script on a SLURM cluster.
#
# Inputs:
# - --extraction: extract_tgw_sites.jl's out directory, with a folder per TGW experiment (cells.csv, tgw_<year>.arrow);
# - --sites: the site tables given to the extraction (sites.jl writes one), whose source column marks the EIA-860
#   generators of ISO-NE and PJM (eia860_ISNE, eia860_PJM; name is the generator's Name in --eia860) and the grid
#   around southern Ontario (ontario_grid);
# - --eia860: each generator's kind, capacity, state and coordinates (eia860_sites.jl);
# - cp_rng/lc's config/gen/ (each neighbor site takes the exponents of the NYISO zone of the nearest New
#   York wind or utility PV unit) and its wind_<year>.csv; the shared hydro_<year>.csv (hydro.jl);
# - every run's config/neighbors/renewable_config.csv and hydro_config.csv (build_runs.jl);
# - --ieso-hydro: the IESO hydro terms ieso_hydro_parameters.csv and ieso_hydro_rest_cf.csv, which
#   workflow/hydro/ieso.jl derives from IESO's reports into <data root>/ieso;
# - --alpha, --terms, --kc-mapping and --calibration-years, as in cf_runs.jl. The regions are ISONE, PJM_East,
#   PJM_Rest and IESO, as in ACORN and GenXTools; the calibration terms are by balancing authority, so PJM_East's and
#   PJM_Rest's sites take PJM's rows (TERMS_REGION).
#
# Each region's capacity factor of a technology: ISO-NE's, PJM_East's and PJM_Rest's onshore wind is the weighted mean
# over the sites of their EIA-860 onshore wind generators, and their utility and distributed PV the weighted mean over
# the sites of their utility PV generators, computed with RenewableCF's utility PV and distributed PV models
# respectively. PJM's generators go to PJM_East or PJM_Rest by state and coordinates (pjm_region, in pjm.jl). A site's
# weight is the capacity of the first EIA-860 generator at its coordinates (sites.jl keeps one site per coordinate
# pair). IESO, which EIA-860 does not cover, takes the unweighted mean over the Ontario grid's points for every
# technology; the grid (42.0-45.5 N, 83.0-74.5 W) also covers New York's zones A-C. A region and technology without a
# site is an error. Wind speeds come from tgw.jl's hub-height profile. Proxies where no sites were extracted: offshore
# wind takes the mean of the least-cost run's New York offshore wind columns; hydro in ISO-NE, PJM_East and PJM_Rest
# takes the mean of New York's four hydro units other than Niagara and St. Lawrence. Hydro in IESO combines New York's
# Niagara and St. Lawrence series, rescaled to the Ontario plants on the same rivers, with a climatology of the rest of
# Ontario's hydro (ieso_hydro.jl; data/hydro/README.md).
#
# Writes <data root>/time_series/<climate>/neighbors/neighbor_wind_<year>.csv, neighbor_solar_<year>.csv and
# neighbor_hydro_<year>.csv: a datetime column (ACORN's 2019 calendar, UTC), then one column per unit of any run's
# config/neighbors, sorted by name, rounded to 4 decimals. With --region-cf-dir, also each year's regional capacity
# factors, region_cf_<year>.csv (time, then <region>_<technology>). A year whose three files exist with a column for
# each unit is skipped, unless --force is given; as in cf_runs.jl, series written with other terms, such as the
# earlier PV terms or the earlier IESO hydro (the mean of Niagara and St. Lawrence), need --force to be written again.
# Units of the region PJM, from runs built before PJM was split, are an error: build_runs.jl --force rebuilds those
# runs.

include(joinpath(@__DIR__, "..", "study.jl"))
include(joinpath(@__DIR__, "..", "pjm.jl"))
include(joinpath(@__DIR__, "tgw.jl"))
include(joinpath(@__DIR__, "ieso_hydro.jl"))

const NEIGHBOR_REGIONS = ("ISONE", "PJM_East", "PJM_Rest", "IESO")
# each region with EIA-860 sites => the balancing authority of its generators
const REGIONS_860 = (("ISONE", "ISNE"), ("PJM_East", "PJM"), ("PJM_Rest", "PJM"))
# each region => the region of the calibration terms it takes: the terms are by balancing authority, as EIA-923 and
# EIA-930 report generation
const TERMS_REGION = Dict("ISONE" => "ISONE", "PJM_East" => "PJM", "PJM_Rest" => "PJM", "IESO" => "IESO")
# the region's technology => the EIA-860 kind whose plants stand for it
const TECHNOLOGIES = (("onshore_wind", "onshore_wind"), ("utility_pv", "utility_pv"), ("distributed_pv", "utility_pv"))
# each region but IESO => the New York hydro units whose mean it takes (IESO: ieso_hydro.jl)
const HYDRO_PROXY = Dict("ISONE" => ["hydro_01", "hydro_02", "hydro_04", "hydro_05"],
                         "PJM_East" => ["hydro_01", "hydro_02", "hydro_04", "hydro_05"],
                         "PJM_Rest" => ["hydro_01", "hydro_02", "hydro_04", "hydro_05"])

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="Series for the neighboring regions' wind, solar and hydro"))
    @add_arg_table! s begin
        "--extraction"
            required = true
            help = "extract_tgw_sites.jl's out directory (a folder per TGW experiment)"
        "--sites"
            action = :append_arg
            required = true
            help = "a site table given to the extraction (repeatable)"
        "--eia860"
            default = joinpath(REPO, "data", "calibration", "eia860_sites_2019.csv")
            help = "EIA-860 site table"
        "--climate"
            default = "historical"
        "--years"
            help = "weather years (default: the climate's)"
        "--terms"
            help = "calibration terms by region and kind (default: none)"
        "--kc-mapping"
            help = "clear-sky index mapping of TGW's GHI (needed with --terms)"
        "--calibration-years"
            default = "2012-2019"
            help = "historical weather years over which the wind series' offsets are found, for terms with epsilon"
        "--alpha"
            default = ALPHA
            help = "acorn-julia's wind-shear exponents"
        "--ieso-hydro"
            help = "folder of the IESO hydro terms (default: <data root>/ieso, written by workflow/hydro/ieso.jl)"
        "--region-cf-dir"
            help = "also write the regional capacity factors here"
        "--force"
            action = :store_true
            help = "rewrite files that exist"
    end
    return parse_args(args, s)
end

"""The region of an EIA-860 generator `g` (a row of the --eia860 table) of balancing authority `ba`."""
region_of(g, ba) =
    ba == "PJM" ? pjm_region(g.state, g.latitude, g.longitude) : only(r for (r, b) in REGIONS_860 if b == ba)

"""
    site_groups(nb, eia, ny)

The sites of each region and technology, keyed (region, technology): a table of cell, zone (the NYISO zone of the
nearest New York unit in `ny`) and weight (the capacity of the EIA-860 generator that names the site, the first at
its coordinates, or 1 on the Ontario grid). A group without a site is an error, since its capacity factors would be 0.
"""
function site_groups(nb, eia, ny)
    zone(lat, lon) = nearest_zone(ny, lat, lon)
    eia_idx = Dict(r.Name => r for r in eachrow(eia))
    groups = Dict{Tuple{String, String}, DataFrame}()
    for (region, ba) in REGIONS_860
        rows = nb[(nb.source .== "eia860_$ba") .& haskey.(Ref(eia_idx), nb.name), :]
        rows = rows[[region_of(eia_idx[n], ba) == region for n in rows.name], :]
        for (tech, kind) in TECHNOLOGIES
            sel = rows[[eia_idx[n].kind == kind for n in rows.name], :]
            groups[(region, tech)] = DataFrame(cell=sel.cell, zone=zone.(sel.latitude, sel.longitude),
                                               weight=[Float64(eia_idx[n].capacity_mw) for n in sel.name])
        end
    end
    on = nb[nb.source .== "ontario_grid", :]
    for (tech, _) in TECHNOLOGIES
        groups[("IESO", tech)] = DataFrame(cell=on.cell, zone=zone.(on.latitude, on.longitude), weight=ones(nrow(on)))
    end
    empty = [group_name(g) for (g, d) in groups if nrow(d) == 0]
    isempty(empty) || error("no sites for $(join(sort(empty), ", ")) in the site tables")
    return sort!(collect(groups); by=first)
end

"""A group's column in region_cf: "<region>_<technology>"."""
group_name((region, tech)) = "$(region)_$tech"

"""The series key of each site of a group: cell|technology|zone|terms region (TERMS_REGION)."""
group_keys((region, tech), d) = string.(d.cell, "|", tech, "|", d.zone, "|", TERMS_REGION[region])

"""The column names of a series file other than datetime, or `nothing` if it does not exist."""
series_columns(path) = isfile(path) ? split(readline(path), ",")[2:end] : nothing

"""Every built run's neighbor units of a config/neighbors table, each name once, sorted by name."""
function neighbor_units(root, study, file, cols)
    runs = filter(r -> isdir(joinpath(root, "runs", r, "config", "neighbors")), study_runs(study))
    isempty(runs) && error("no run of the study in $(joinpath(root, "runs")) has config/neighbors")
    t = vcat([CSV.read(joinpath(root, "runs", r, "config", "neighbors", file), DataFrame; select=cols,
                       types=Dict(c => String for c in cols)) for r in runs]...)
    return sort!(unique(t, :Name), :Name), length(runs)
end

"""Row means of the given columns, summed in column order (as pandas does)."""
function row_mean(t, cols)
    isempty(cols) && error("no columns to average")
    s = zeros(nrow(t))
    for c in cols
        s .+= Float64.(t[!, c])
    end
    return s ./ length(cols)
end

"""Write a table of a datetime column and the given named columns, rounded to 4 decimals."""
function write_units(path, stamps, units, column)
    t = DataFrame(datetime=stamps)
    for u in eachrow(units)
        t[!, u.Name] = round.(column(u); digits=4)
    end
    CSV.write(path, t)
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    years = climate_years(study, climate, a["years"])
    lc = reference_lc(study)                     # the least-cost run of [runs] reference_policy
    out = series_dir(root, climate, "neighbors")
    renewable, nruns = neighbor_units(root, study, "renewable_config.csv", [:Name, :region, :kind, :technology])
    hydro, _ = neighbor_units(root, study, "hydro_config.csv", [:Name, :region])
    println("$(nrow(renewable)) wind and solar units and $(nrow(hydro)) hydro units over $nruns runs")
    unknown = setdiff(unique(vcat(renewable.region, hydro.region)), NEIGHBOR_REGIONS)
    isempty(unknown) || error("config/neighbors has units of $(join(unknown, ", ")), not of " *
                              "$(join(NEIGHBOR_REGIONS, ", ")): runs built before PJM was split, which " *
                              "build_runs.jl --force rebuilds")
    units = Dict("wind" => renewable.Name[renewable.kind .== "wind"],
                 "solar" => renewable.Name[renewable.kind .== "solar"], "hydro" => hydro.Name)
    done(y) = all(series_columns(joinpath(out, "neighbor_$(k)_$y.csv")) == units[k] for k in keys(units))
    todo = a["force"] ? years : filter(!done, years)
    isempty(todo) && return println("$climate: every neighbor series file exists, with a column for each unit, for " *
                                    join(years, ", "))
    mkpath(out)
    alpha = read_alpha(a["alpha"])
    ieso = read_ieso_hydro(something(a["ieso-hydro"], ieso_dir(a["data-root"])))
    terms = read_terms(a["terms"])
    mapping = read_kc_mapping(a["kc-mapping"], terms)
    calibration_years = parse_years(a["calibration-years"])
    history(y) = joinpath(a["extraction"], experiment(study, "historical", y))
    nb = vcat([CSV.read(p, DataFrame; types=Dict(:Name => String, :name => String, :source => String))
               for p in a["sites"]]...; cols=:union)
    nb = nb[in.(nb.source, Ref(("eia860_ISNE", "eia860_PJM", "ontario_grid"))), :]
    eia = CSV.read(a["eia860"], DataFrame; types=Dict(:Name => String, :kind => String))
    gen = joinpath(root, "runs", lc, "config", "gen")
    ny = vcat([CSV.read(joinpath(gen, f), DataFrame; select=[:zone, :latitude, :longitude], types=Dict(:zone => String))
               for f in ("wind_config.csv", "solar_upv_config.csv")]...)

    setup = Dict{String, Any}()                  # by experiment: the groups and the site table
    for y in todo
        t0 = time()
        exp = experiment(study, climate, y)
        dir = joinpath(a["extraction"], exp)
        if !haskey(setup, exp)
            cells = CSV.read(joinpath(dir, "cells.csv"), DataFrame; types=Dict(:name => String, :cell => String))
            site_cell = Dict(zip(cells.name, cells.cell))
            absent = setdiff(nb.Name, keys(site_cell))
            isempty(absent) || error("$(length(absent)) neighbor sites are not in $(joinpath(dir, "cells.csv")), " *
                                     "e.g. $(first(absent))")
            sites_nb = transform(nb, :Name => ByRow(n -> site_cell[n]) => :cell)
            groups = site_groups(sites_nb, eia, ny)
            for (g, d) in groups
                println("$(group_name(g)): $(nrow(d)) sites in $(length(unique(d.cell))) cells, " *
                        "weight $(round(sum(d.weight)))")
            end
            keys_ = unique(reduce(vcat, [group_keys(g, d) for (g, d) in groups]))
            parts = split.(keys_, "|")
            cpos = read_cells(dir)
            pos = Dict(c.cell => (c.cell_latitude, c.cell_longitude) for c in eachrow(cpos))
            sites = site_table_for(keys_, [String(p[2]) for p in parts], [pos[p[1]][1] for p in parts],
                                   [pos[p[1]][2] for p in parts], [String(p[4]) for p in parts], terms)
            cell_of = Dict(k => String(p[1]) for (k, p) in zip(keys_, parts))
            zone_of = Dict(k => String(p[3]) for (k, p) in zip(keys_, parts))
            sites = calibrate_sites(sites, [String(p[4]) for p in parts], terms, cell_of, zone_of, alpha, history,
                                    calibration_years)
            setup[exp] = (groups=groups, sites=sites, cell_of=cell_of, zone_of=zone_of)
            println("$exp: $(nrow(sites)) series (cell, technology, zone and region)")
        end
        s = setup[exp]
        weather, _ = year_weather(dir, y)
        cf = tgw_capacity_factors(s.sites, weather, s.cell_of, s.zone_of, alpha, mapping)
        region_cf = DataFrame(time=cf.time)
        for (g, d) in s.groups
            w = combine(groupby(DataFrame(col=group_keys(g, d), weight=d.weight), :col), :weight => sum => :weight)
            region_cf[!, group_name(g)] = Matrix(cf[:, w.col]) * (w.weight ./ sum(w.weight))  # plants can share a cell
        end
        if a["region-cf-dir"] !== nothing
            mkpath(a["region-cf-dir"])
            CSV.write(joinpath(a["region-cf-dir"], "region_cf_$y.csv"), region_cf)
        end

        length(region_cf.time) == 8760 || error("$y: $(length(region_cf.time)) hours, not 8760")
        stamps = Dates.format.(DateTime.(2019, month.(region_cf.time), day.(region_cf.time), hour.(region_cf.time)),
                               dateformat"yyyy-mm-dd HH:MM:SS")
        wind_lc = CSV.read(joinpath(series_dir(root, climate, "runs", lc), "wind_$y.csv"), DataFrame;
                           types=Dict(:datetime => String))
        offshore = row_mean(wind_lc, filter(c -> startswith(c, "offshore"), names(wind_lc)))
        shared = CSV.read(joinpath(series_dir(root, climate, "shared"), "hydro_$y.csv"), DataFrame;
                          types=Dict(:datetime => String))
        for kind in ("wind", "solar")
            write_units(joinpath(out, "neighbor_$(kind)_$y.csv"), stamps, renewable[renewable.kind .== kind, :],
                        u -> u.technology == "offshore_wind" ? offshore : region_cf[!, "$(u.region)_$(u.technology)"])
        end
        ieso_cf = ieso_hydro_cf(shared, DateTime.(stamps, dateformat"yyyy-mm-dd HH:MM:SS"), ieso)
        write_units(joinpath(out, "neighbor_hydro_$y.csv"), stamps, hydro,
                    u -> u.region == "IESO" ? ieso_cf : row_mean(shared, HYDRO_PROXY[u.region]))
        println("$y: $(round(Int, time() - t0)) s; regional means " *
                join(["$(group_name(g)) $(round(mean(region_cf[!, group_name(g)]); digits=3))" for (g, _) in s.groups],
                     ", "))
        flush(stdout)
    end
end

main(ARGS)
