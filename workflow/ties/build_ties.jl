# Hourly limits on ACORN's interconnect Sources for one climate's weather years, from the least-cost GenX solution's
# flows (GenXTools.build_ties).
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/ties/build_ties.jl --data-root <data root> [--genx data/genx] \
#       [--climate historical] [--years 2012-2013] [--norm-peak <MW>] [--force]
#
# Inputs: the GenX case of study.toml's [genx] (results/flow.csv and power_balance.csv, system/Network.csv and
# Demand_data.csv); the least-cost run's simulation.json and config/ (build_runs.jl); for each year, the shared
# load_{baseline,resstock,comstock,ev}_<year>.csv and hydro_<year>.csv and the least-cost run's solar_<year>.csv; and
# the shared load series of [ties] peak_years in peak_climate. The script stops first if the GenX case or the load
# series of a peak year are missing.
#
# GenXTools.build_ties matches each day of the weather year to the GenX representative day, within 45 calendar days,
# whose normalized New York net-load profile is nearest, and caps each Source's imports and exports in each hour by
# GenX's flow on its lines. The load is normalized by a reference peak, the same for every climate: the median annual
# peak of New York's load over [ties] peak_years of peak_climate, rounded to the MW. That load is each component
# times its load_scaling, summed over zones, and is not net of distributed PV or small hydro. --norm-peak gives the
# peak instead.
#
# Writes to <data root>/time_series/<climate>/ties/: tie_limits_<year>.csv, genx_day_map_<year>.csv and
# tie_limits_<year>_summary.csv; and the same files in <data root>/time_series/<climate>/ties_<name>/ for each
# [ties.sensitivity.<name>] of study.toml, with those Sources capped at the MW given in every hour. A year whose
# tie_limits_<year>.csv exists is skipped, unless --force is given.

using CSV
using DataFrames
using GenXTools
using JSON
using Statistics

include(joinpath(@__DIR__, "..", "study.jl"))

const LOAD_KEYS = ("baseline" => "base", "resstock" => "res", "comstock" => "com", "ev" => "ev")

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="Hourly tie limits from the least-cost GenX solution's flows"))
    @add_arg_table! s begin
        "--genx"
            default = joinpath(REPO, "data", "genx")
            help = "GenX folder (study.toml's [genx] paths are relative to it)"
        "--climate"
            default = "historical"
        "--years"
            help = "weather years (default: the climate's)"
        "--norm-peak"
            arg_type = Float64
            help = "reference peak in MW (default: the median annual peak over study.toml's [ties] peak_years)"
        "--force"
            action = :store_true
            help = "rewrite files that exist"
    end
    return parse_args(args, s)
end

"""The median annual peak (MW) of New York's scaled load over `years` of the series in `dir`, and each year's peak."""
function median_peak(dir, years, scaling)
    peaks = map(years) do y
        total = zeros(8760)
        for (name, key) in LOAD_KEYS
            t = CSV.read(joinpath(dir, "load_$(name)_$y.csv"), DataFrame; drop=[:datetime])
            total .+= Float64(scaling[key]) .* vec(sum(Matrix{Float64}(t); dims=2))
        end
        maximum(total)
    end
    return median(peaks), peaks
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root, climate = a["data-root"], a["climate"]
    years = climate_years(study, climate, a["years"])
    lc = study["runs"]["least_cost"]
    run_dir = joinpath(root, "runs", lc)
    genx = joinpath(a["genx"], study["genx"]["case"])
    ties = study["ties"]
    outs = [("ties", Dict{String, Float64}());
            [("ties_$name", Dict{String, Float64}(k => Float64(v) for (k, v) in caps))
             for (name, caps) in sort!(collect(get(ties, "sensitivity", Dict())); by=first)]]
    done(y) = all(isfile(joinpath(series_dir(root, climate, o), "tie_limits_$y.csv")) for (o, _) in outs)
    todo = a["force"] ? years : filter(!done, years)
    isempty(todo) && return println("$climate: every tie limit file exists for $(join(years, ", "))")
    check_genx(study, a["genx"], ("case",))

    peak = a["norm-peak"]
    if peak === nothing
        scaling = JSON.parsefile(joinpath(run_dir, "simulation.json"))["load_scaling"]
        peak_years = parse_years(ties["peak_years"])
        check_ny_load(root, ties["peak_climate"], peak_years, "the normalizing peak (study.toml's [ties] peak_years)";
                      components=first.(LOAD_KEYS))
        m, peaks = median_peak(series_dir(root, ties["peak_climate"], "shared"), peak_years, scaling)
        peak = round(m)
        println("normalizing peak $(Int(peak)) MW: the median annual peak of $(ties["peak_climate"]) " *
                "$(first(peak_years))-$(last(peak_years)) ($(round(m; digits=1)) MW; annual peaks " *
                "$(round(Int, minimum(peaks)))-$(round(Int, maximum(peaks))) MW)")
    end

    for y in todo
        # build_ties reads one folder of series: link the year's shared series and the least-cost run's into one
        ts = mktempdir()
        try
            for dir in (series_dir(root, climate, "shared"), series_dir(root, climate, "runs", lc))
                for f in filter(f -> endswith(f, "_$y.csv"), readdir(dir))
                    symlink(abspath(joinpath(dir, f)), joinpath(ts, f))
                end
            end
            for (o, fixed) in outs
                println("$y, $o:")
                GenXTools.build_ties(genx, run_dir, ts, y, series_dir(root, climate, o); norm_peak=peak, fixed)
            end
        finally
            rm(ts; recursive=true)
        end
        flush(stdout)
    end
end

main(ARGS)
