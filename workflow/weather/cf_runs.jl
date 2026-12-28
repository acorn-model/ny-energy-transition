# Wind and solar capacity factors for every run's units from TGW weather extracted at grid cells.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/weather/cf_runs.jl --data-root <data root> --extraction <folder> \
#       [--climate historical] [--years 2012-2013] [--runs cp_rng/lc,cp_hh] [--terms <CSV> --kc-mapping <CSV>] \
#       [--force]
# cf.sbatch runs it on a SLURM cluster, one array task per group of years.
#
# Inputs:
# - --extraction: extract_tgw_sites.jl's out directory, with a folder per TGW experiment of the climate (study.toml's
#   [climates]) holding cells.csv and tgw_<year>.arrow;
# - each run's config/gen/wind_config.csv, solar_upv_config.csv and solar_dpv_config.csv (build_runs.jl);
# - --terms: calibration terms by region and kind (tgw.jl describes the table; default none, uncalibrated), such as
#   data/calibration/terms_tgw.csv. The runs' units are in region NYIS. Each wind series takes NYIS's speed scale and
#   each PV series its losses, by kind;
# - --kc-mapping: the clear-sky index mapping of TGW's GHI (data/calibration/kc_mapping_tgw.csv), which --terms needs;
#   without --terms it is optional. tgw.jl's header describes how the PV series use it.
# Each unit takes the extracted cell nearest its coordinates; a name starting with "offshore" marks offshore wind.
# GridWeather computes one series per cell and kind, with its default PV systems and its default turbines at a hub
# height of 100 m.
#
# Writes, rounded to 4 decimals, in ACORN's format (GridWeather.write_sienna_series):
# - <data root>/time_series/<climate>/runs/<policy>/<run>/wind_<year>.csv and solar_<year>.csv (utility PV, then
#   distributed PV columns);
# - <data root>/time_series/<climate>/runs/summary_<first year>_<last year>.csv: the mean capacity factor by run, year
#   and kind, over the distinct series of each kind.
# A year whose files exist for every run is skipped, unless --force is given. The check looks only at the files, so
# series written with other terms or an earlier wind model need --force to be written again.

include(joinpath(@__DIR__, "..", "study.jl"))
include(joinpath(@__DIR__, "tgw.jl"))

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="Wind and solar capacity factors for the runs' units"))
    @add_arg_table! s begin
        "--extraction"
            required = true
            help = "extract_tgw_sites.jl's out directory (a folder per TGW experiment)"
        "--climate"
            default = "historical"
        "--years"
            help = "weather years (default: the climate's)"
        "--runs"
            help = "runs (<policy>/<run>) or policies, e.g. cp_rng/lc,cp_hh (default: every run of the study)"
        "--terms"
            help = "calibration terms by region and kind (default: none)"
        "--kc-mapping"
            help = "clear-sky index mapping of TGW's GHI (needed with --terms)"
        "--force"
            action = :store_true
            help = "rewrite files that exist"
    end
    return parse_args(args, s)
end

"""A run's wind and solar units: Name, kind, file (wind or solar), latitude and longitude."""
function unit_table(run_dir)
    g = joinpath(run_dir, "config", "gen")
    table(f) = CSV.read(joinpath(g, f), DataFrame; types=Dict(:Name => String))
    w, u, d = table("wind_config.csv"), table("solar_upv_config.csv"), table("solar_dpv_config.csv")
    wk = [startswith(n, "offshore") ? "offshore_wind" : "onshore_wind" for n in w.Name]
    return vcat(DataFrame(Name=w.Name, kind=wk, file="wind", latitude=w.latitude, longitude=w.longitude),
                DataFrame(Name=u.Name, kind="utility_pv", file="solar", latitude=u.latitude, longitude=u.longitude),
                DataFrame(Name=d.Name, kind="distributed_pv", file="solar", latitude=d.latitude, longitude=d.longitude))
end

"""Each run's units with their cell and series key (cell|kind), for the cells of one experiment."""
function assign_cells(root, runs, cells)
    units = Dict{String, DataFrame}()
    for r in runs
        u = unit_table(joinpath(root, "runs", r))
        m = [nearest_cell(cells, a, b) for (a, b) in zip(u.latitude, u.longitude)]
        u.cell, u.km = first.(m), last.(m)
        u.key = u.cell .* "|" .* u.kind
        maximum(u.km) > 15 && println("$r: farthest unit $(round(maximum(u.km); digits=1)) km from its cell")
        units[r] = u
    end
    return units
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    years = climate_years(study, climate, a["years"])
    runs = select_runs(study, a["runs"])
    terms = read_terms(a["terms"])
    mapping = read_kc_mapping(a["kc-mapping"], terms)
    out_root = series_dir(root, climate, "runs")
    done(y) = all(isfile(joinpath(out_root, r, "$(f)_$y.csv")) for r in runs for f in ("wind", "solar"))
    todo = a["force"] ? years : filter(!done, years)
    isempty(todo) && return println("$climate: every run's wind and solar files exist for $(join(years, ", "))")

    summary = DataFrame(run=String[], year=Int[], kind=String[], mean_cf=Float64[])
    setup = Dict{String, Any}()                  # by experiment: the units' cells and the site table
    for y in todo
        t0 = time()
        exp = experiment(study, climate, y)
        dir = joinpath(a["extraction"], exp)
        if !haskey(setup, exp)
            cells = read_cells(dir)
            units = assign_cells(root, runs, cells)
            keys_ = unique(reduce(vcat, [u.key for u in values(units)]))
            parts = split.(keys_, "|")
            pos = Dict(c.cell => (c.cell_latitude, c.cell_longitude) for c in eachrow(cells))
            sites = site_table_for(keys_, [String(p[2]) for p in parts], [pos[p[1]][1] for p in parts],
                                   [pos[p[1]][2] for p in parts], fill("NYIS", length(keys_)), terms)
            cell_of = Dict(k => String(p[1]) for (k, p) in zip(keys_, parts))
            setup[exp] = (units=units, sites=sites, cell_of=cell_of)
            println("$exp: $(length(runs)) runs, $(nrow(sites)) series (cell and kind)")
        end
        s = setup[exp]
        weather, filled = year_weather(dir, y)
        cf = tgw_capacity_factors(s.sites, weather, s.cell_of, mapping)
        for r in runs
            u = s.units[r]
            d = joinpath(out_root, r)
            for f in ("wind", "solar")
                v = u[u.file .== f, :]
                t = DataFrame(time=cf.time)
                for row in eachrow(v)
                    t[!, row.Name] = round.(cf[!, row.key]; digits=4)
                end
                # :start writes the values at their own stamps: tgw_capacity_factors has already moved PV to the start of
                # its hour, and wind is TGW's value at the stamp
                write_sienna_series(joinpath(d, "$(f)_$y.csv"), t, y; sites=v.Name, stamps=:start)
            end
            for k in unique(u.kind)
                push!(summary, (r, y, k, mean(Matrix(cf[:, unique(u.key[u.kind .== k])]))))
            end
        end
        println("$y: $(round(Int, time() - t0)) s; filled at most $filled hours per cell")
        flush(stdout)
    end
    CSV.write(joinpath(out_root, "summary_$(first(todo))_$(last(todo)).csv"), summary)
end

main(ARGS)
