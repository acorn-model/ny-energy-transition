# The batch specification of the production runs, for ACORN's batch/manifest.py: the runs that --runs names, in every
# weather year of the climates of --climates. Each run lists the folders of its series: the shared series, its own wind
# and solar series, time_series/<climate>/ties/ (Hydro-Québec's schedules, which every policy shares) and the neighbors'
# series. It doesn't list its policy's hourly tie limits (ties/<policy>/), which only runs with neighbors = "sources"
# need. A specification has one list of years, so the climates of one specification must share their years: the
# historical climate (1982-2019) in one, and TGW's four 2020-2059 experiments, whose study years are 2022-2059, in
# another.
#
# Every job runs with study.toml's [options], which build_runs.jl wrote into each run, and these ACORN options
# (PRODUCTION_OPTIONS), which replace study.toml's where both set one (tie_limits and thermal_formulation):
# - neighbors = "nodes" and overlap_days = 7: the neighboring regions as load and generators, and a 7-day overlap at
#   each end of the year, as in experiments.toml's base variant;
# - tie_limits = "rna2026": the flows between New York and ISO-NE, PJM and IESO (Ontario) stay within the limits of
#   NYISO's 2026 Reliability Needs Assessment in every hour, as New York's interfaces do. The neighbors' own load and
#   generators decide what they can send. Hydro-Québec's ties keep their fixed schedules (study.toml's [hq]);
# - cut_scheduled_exports = true: the model can cut the scheduled exports to Hydro-Québec where a MWh cut saves more
#   than half a MWh of shedding, in New York or in a neighbor region;
# - thermal_formulation = "full_load_dispatch", with each New York nuclear unit's floor at 60% of its Pmax
#   (ny_output_floor), as in the demonstration batches' 0.6 variants;
# - thermal_derating = 0.5: in each hour, every thermal unit loses the average forced outage rate of its unit type at the
#   temperature of its zone or region (Murphy, Lavin and Apt 2020, Table 5). It covers nuclear and hydrogen units and
#   the neighbors' thermal units. 0.9 instead gives a stress case, the capacity out that each fleet exceeds one time in
#   ten. ACORN reads the temperatures from temperature_<year>.csv, which workflow/load/build_load.sbatch writes with
#   the load series;
# - thermal_ratings = "temperature": each thermal unit's capacity also follows its zone's or region's temperature, along
#   the line through its winter and summer ratings, and stays at the winter rating in colder hours. The outage rates
#   above apply to what is left. GenXTools writes the ratings (workflow/ratings/ derives them from EIA-860 and ERA5). It
#   needs ACORN v1.5.0 or later, and manifest.py's check stops on an older ACORN;
# - tie_hurdle = 1.0: a cost of 1 $/MWh on each neighbor's net flow with New York. Without it, sending power between
#   New York and a neighbor that are both shedding load costs nothing, since the shedding penalties are equal;
# - price_duals = true: zonal prices and the shadow prices of the lines and interfaces, about 21 MB more of results in
#   each job.
#
# Each policy's jobs run in the variant "base", with the options above. cp_hh's jobs also run in the variant "rng_gas"
# (PRODUCTION_VARIANTS), in which New York's gas plants burn renewable natural gas at 29.26 $/MMBtu, cp_rng's price, in
# place of fossil gas, and ACORN counts their CO2 as biogenic (ny_gas_fuel and rng_fuel_price),
# to show how much their fuel changes the dispatch. A specification's variants apply to all its runs, so production.jl
# stops if --runs mixes cp_hh's runs with another policy's.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/batch/production.jl --climates historical \
#       --runs cp_rng,hh_nonuc_jk,capnuc_noh2_j workflow/batch/production_historical.toml
#   julia +1.12 --project=workflow workflow/batch/production.jl --climates historical --runs cp_hh \
#       workflow/batch/production_historical_cp_hh.toml
#   julia +1.12 --project=workflow workflow/batch/production.jl \
#       --climates rcp45cooler_2020_2059,rcp45hotter_2020_2059,rcp85cooler_2020_2059,rcp85hotter_2020_2059 \
#       --runs cp_rng,hh_nonuc_jk,capnuc_noh2_j workflow/batch/production_future.toml
#   julia +1.12 --project=workflow workflow/batch/production.jl \
#       --climates rcp45cooler_2020_2059,rcp45hotter_2020_2059,rcp85cooler_2020_2059,rcp85hotter_2020_2059 \
#       --runs cp_hh workflow/batch/production_future_cp_hh.toml
# --climates chooses the climates, so that a batch can leave out some of the future ones; --runs, which is required,
# takes runs (<policy>/<run>) and policies, as build_runs.jl does. Then expand and submit each specification as
# experiments.toml's header describes:
#   python <ACORN checkout>/batch/manifest.py workflow/batch/production_historical.toml --data-root <data root>
#   DATA_ROOT=<data root> CODE_ROOT=<ACORN checkout> <ACORN checkout>/batch/slurm/submit.sh <site> \
#       workflow/batch/production_historical.csv
# In the historical climate, the specification of cp_rng, hh_nonuc_jk and capnuc_noh2_j has 6,954 jobs (183 runs in 38
# weather years), and cp_hh's 4,636 (61 runs in two variants). Each future climate, also 38 years (2022-2059), adds as
# many. workflow/batch/production.sh writes one specification for each policy and climate instead, 2,318 jobs each and
# 4,636 for cp_hh, and a script that submits them, each policy's climates in turn.
#
# Writes the specification (name "production"): results go to <results root>/production/<policy>/<run>/<variant>/
# <climate>/<year>/.

include(joinpath(@__DIR__, "..", "study.jl"))

# The options of every production job, in the specification's order
const PRODUCTION_OPTIONS = ["neighbors" => "nodes", "overlap_days" => 7, "tie_limits" => "rna2026",
                            "cut_scheduled_exports" => true,
                            "thermal_formulation" => "full_load_dispatch", "ny_output_floor" => 0.6,
                            "thermal_derating" => 0.5, "thermal_ratings" => "temperature", "tie_hurdle" => 1.0,
                            "price_duals" => true]
# Each policy's variants besides "base", which every policy's jobs run in, with their options in the specification's
# order. rng_gas's price, 29.26, is cp_rng's hydrogen_fuel_price in study.toml, the price of renewable natural gas
# there: change them together.
const PRODUCTION_VARIANTS = Dict("cp_hh" => ["rng_gas" => ["ny_gas_fuel" => "rng", "rng_fuel_price" => 29.26]])

function arguments(args)
    s = ArgParseSettings(; description="The production batch specification")
    @add_arg_table! s begin
        "--climates"
            required = true
            help = "climates of study.toml, comma-separated, which must share their years"
        "--runs"
            required = true
            help = "runs (<policy>/<run>) or policies"
        "--study"
            default = STUDY
            help = "study file"
        "out"
            required = true
            help = "specification to write"
    end
    return parse_args(args, s)
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    climates = String.(strip.(split(a["climates"], ",")))
    years = [climate_years(study, c) for c in climates]
    all(==(first(years)), years) ||
        error("the climates' years differ (" *
              join(["$c $(years_string(y))" for (c, y) in zip(climates, years)], "; ") *
              "): write one specification per set of climates with the same years")
    runs = select_runs(study, a["runs"])
    none = Pair{String,Vector{Pair{String,Any}}}[]
    variants = unique(get(PRODUCTION_VARIANTS, first(split_run(r)), none) for r in runs)
    length(variants) == 1 ||
        error("--runs mixes policies whose production variants differ (PRODUCTION_VARIANTS): write the runs of " *
              "$(join(sort(collect(keys(PRODUCTION_VARIANTS))), ", ")) in a specification of their own")
    variants = only(variants)
    q(x) = "\"$x\""
    toml(options) = join(["$k = $(v isa AbstractString ? q(v) : v)" for (k, v) in options], ", ")
    open(a["out"], "w") do io
        println(io, "# The production batch, written by workflow/batch/production.jl from study.toml.")
        println(io, "name = \"production\"")
        ys = first(years)
        println(io, "years = ", ys == first(ys):last(ys) ? q("$(first(ys))-$(last(ys))") : "[$(join(ys, ", "))]")
        println(io, "climates = [$(join(q.(climates), ", "))]")
        println(io, "solver = \"site\"")
        println(io, "options = { ", toml(PRODUCTION_OPTIONS), " }")
        for run in runs
            series = ["time_series/{climate}/shared", "time_series/{climate}/runs/{run}", "time_series/{climate}/ties",
                      "time_series/{climate}/neighbors"]
            println(io, "\n[[runs]]\nname = $(q(run))\nseries = [$(join(q.(series), ", "))]")
        end
        isempty(variants) || println(io, "\n[[variants]]\nname = \"base\"")
        for (name, options) in variants
            println(io, "\n[[variants]]\nname = $(q(name))\noptions = { ", toml(options), " }")
        end
    end
    n = length(runs) * (1 + length(variants)) * length(climates) * length(first(years))
    println("wrote $(a["out"]): $(length(runs)) runs x $(1 + length(variants)) variants x $(length(climates)) " *
            "climates x $(length(first(years))) years = $n jobs")
end

main(ARGS)
