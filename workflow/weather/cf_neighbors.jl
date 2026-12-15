# ACORN's series for the neighboring regions' wind, solar and hydro units (the neighbors = "nodes" option): onshore
# wind and PV from TGW weather extracted at the neighbors' sites, offshore wind and hydro from New York's series
# (below). The onshore wind and PV series are uncalibrated unless --terms is given.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/weather/cf_neighbors.jl --data-root <data root> --extraction <folder> \
#       --sites <site table> [--sites <site table> ...] [--eia860 data/calibration/eia860_sites_2019.csv] \
#       [--climate historical] [--years 2012-2013] [--terms <CSV>] [--calibration-years 2012-2019] [--alpha <CSV>] \
#       [--region-cf-dir <folder>] [--force]
# Run it after cf_runs.jl (for the least-cost run's wind) and hydro.jl; cf.sbatch runs cf_runs.jl and then this
# script on a SLURM cluster.
#
# Inputs:
# - --extraction: extract_tgw_sites.jl's out directory, with a folder per TGW experiment (cells.csv, tgw_<year>.arrow);
# - --sites: the site tables given to the extraction (sites.jl writes one), whose source column marks the EIA-860
#   generators of ISO-NE and PJM (eia860_ISNE, eia860_PJM; name is the generator's Name in --eia860) and the grid
#   around southern Ontario (ontario_grid);
# - --eia860: each generator's kind and capacity (eia860_sites.jl);
# - the least-cost run's config/gen/ (each neighbor site takes the exponents of the NYISO zone of the nearest New
#   York wind or utility PV unit) and its wind_<year>.csv; the shared hydro_<year>.csv (hydro.jl);
# - every run's config/neighbors/renewable_config.csv and hydro_config.csv (build_runs.jl);
# - --alpha, --terms and --calibration-years, as in cf_runs.jl; the regions are ISONE, PJM and IESO.
#
# Each region's capacity factor of a technology: ISO-NE's and PJM's onshore wind is the weighted mean over the sites
# of their EIA-860 onshore wind generators, and their utility and distributed PV the weighted mean over the sites of
# their utility PV generators, computed with RenewableCF's utility PV and distributed PV models respectively. A site's
# weight is the capacity of the first EIA-860 generator at its coordinates (sites.jl keeps one site per coordinate
# pair). IESO, which EIA-860 does not cover, takes the unweighted mean over the Ontario grid's points for every
# technology; the grid (42.0-45.5 N, 83.0-74.5 W) also covers New York's zones A-C. Wind speeds come from tgw.jl's
# hub-height profile. Proxies where no sites were extracted: offshore wind takes the mean of the least-cost run's New
# York offshore wind columns; hydro in IESO takes the mean of Niagara and St. Lawrence (hydro_00, hydro_03), and in
# ISO-NE and PJM the mean of New York's other four hydro units.
#
# Writes <data root>/time_series/<climate>/neighbors/neighbor_wind_<year>.csv, neighbor_solar_<year>.csv and
# neighbor_hydro_<year>.csv: a datetime column (ACORN's 2019 calendar, UTC), then one column per unit of any run's
# config/neighbors, sorted by name, rounded to 4 decimals. With --region-cf-dir, also each year's regional capacity
# factors, region_cf_<year>.csv (time, then <region>_<technology>). A year whose three files exist is skipped, unless
# --force is given; as in cf_runs.jl, series written with other terms, such as the earlier PV irradiance scale, need
# --force to be written again.

include(joinpath(@__DIR__, "..", "study.jl"))
include(joinpath(@__DIR__, "tgw.jl"))

const REGIONS_860 = (("ISONE", "ISNE"), ("PJM", "PJM"))
# the region's technology => the EIA-860 kind whose plants stand for it
const TECHNOLOGIES = (("onshore_wind", "onshore_wind"), ("utility_pv", "utility_pv"), ("distributed_pv", "utility_pv"))
const HYDRO_PROXY = Dict("IESO" => ["hydro_00", "hydro_03"],
                         "ISONE" => ["hydro_01", "hydro_02", "hydro_04", "hydro_05"],
                         "PJM" => ["hydro_01", "hydro_02", "hydro_04", "hydro_05"])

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
        "--calibration-years"
            default = "2012-2019"
            help = "historical weather years over which the wind series' offsets are found, for terms with epsilon"
        "--alpha"
            default = ALPHA
            help = "acorn-julia's wind-shear exponents"
        "--region-cf-dir"
            help = "also write the regional capacity factors here"
        "--force"
            action = :store_true
            help = "rewrite files that exist"
    end
    return parse_args(args, s)
end

"""
    site_groups(nb, eia, ny)

The sites of each region and technology ("<region>_<technology>"): a table of cell, zone (the NYISO zone of the
nearest New York unit in `ny`) and weight (the capacity of the EIA-860 generator that names the site, the first at
its coordinates, or 1 on the Ontario grid).
"""
function site_groups(nb, eia, ny)
    zone(lat, lon) = nearest_zone(ny, lat, lon)
    eia_idx = Dict(r.Name => r for r in eachrow(eia))
    groups = Dict{String, DataFrame}()
    for (region, ba) in REGIONS_860
        rows = nb[(nb.source .== "eia860_$ba") .& haskey.(Ref(eia_idx), nb.name), :]
        for (tech, kind) in TECHNOLOGIES
            sel = rows[[eia_idx[n].kind == kind for n in rows.name], :]
            groups["$(region)_$tech"] = DataFrame(cell=sel.cell, zone=zone.(sel.latitude, sel.longitude),
                                                  weight=[Float64(eia_idx[n].capacity_mw) for n in sel.name])
        end
    end
    on = nb[nb.source .== "ontario_grid", :]
    for (tech, _) in TECHNOLOGIES
        groups["IESO_$tech"] = DataFrame(cell=on.cell, zone=zone.(on.latitude, on.longitude),
                                         weight=ones(nrow(on)))
    end
    return sort!(collect(groups); by=first)
end

"""Split "<region>_<technology>" at its first underscore."""
region_tech(g) = (r = split(g, "_"; limit=2); (String(r[1]), String(r[2])))

"""The series key of each site of a group: cell|technology|zone|region."""
group_keys(g, d) = ((region, tech) = region_tech(g); string.(d.cell, "|", tech, "|", d.zone, "|", region))

"""Every run's neighbor units of a config/neighbors table, each name once, sorted by name."""
function neighbor_units(root, file, cols)
    runs = sort(filter(r -> isdir(joinpath(root, "runs", r, "config", "neighbors")), readdir(joinpath(root, "runs"))))
    isempty(runs) && error("no run in $(joinpath(root, "runs")) has config/neighbors")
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
    lc = study["runs"]["least_cost"]
    out = series_dir(root, climate, "neighbors")
    done(y) = all(isfile(joinpath(out, "neighbor_$(k)_$y.csv")) for k in ("wind", "solar", "hydro"))
    todo = a["force"] ? years : filter(!done, years)
    isempty(todo) && return println("$climate: every neighbor series file exists for $(join(years, ", "))")
    mkpath(out)
    alpha = read_alpha(a["alpha"])
    terms = read_terms(a["terms"])
    calibration_years = parse_years(a["calibration-years"])
    history(y) = joinpath(a["extraction"], experiment(study, "historical", y))

    renewable, nruns = neighbor_units(root, "renewable_config.csv", [:Name, :region, :kind, :technology])
    hydro, _ = neighbor_units(root, "hydro_config.csv", [:Name, :region])
    println("$(nrow(renewable)) wind and solar units and $(nrow(hydro)) hydro units over $nruns runs")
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
                println("$g: $(nrow(d)) sites in $(length(unique(d.cell))) cells, weight $(round(sum(d.weight)))")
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
        cf = tgw_capacity_factors(s.sites, weather, s.cell_of, s.zone_of, alpha)
        region_cf = DataFrame(time=cf.time)
        for (g, d) in s.groups
            w = combine(groupby(DataFrame(col=group_keys(g, d), weight=d.weight), :col), :weight => sum => :weight)
            region_cf[!, g] = Matrix(cf[:, w.col]) * (w.weight ./ sum(w.weight))    # plants can share a cell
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
        write_units(joinpath(out, "neighbor_hydro_$y.csv"), stamps, hydro, u -> row_mean(shared, HYDRO_PROXY[u.region]))
        println("$y: $(round(Int, time() - t0)) s; regional means " *
                join(["$g $(round(mean(region_cf[!, g]); digits=3))" for (g, _) in s.groups], ", "))
        flush(stdout)
    end
end

main(ARGS)
