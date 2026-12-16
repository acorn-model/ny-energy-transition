# The batch specification of the production runs, for ACORN's batch/manifest.py: every run of every policy of study.toml
# (or those of --runs) in every weather year of the climates of --climates. Each run reads the shared series, its own
# wind and solar series, the files, if any, in time_series/<climate>/ties/ itself, which every policy shares, its
# policy's tie limits in ties/<policy>/ and the neighbors' series. A batch-wide series list cannot name a policy's
# folder, so each run lists its own folders. Runs have the neighbors as load and generators (ACORN's neighbors =
# "nodes") and a 7-day overlap at each end of the year, as in experiments.toml's base variant. A specification has one
# list of years, so the climates of one specification must share their years: the historical climate (1982-2019) in one,
# and TGW's four 2020-2059 experiments, whose study years are 2022-2059, in another.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/batch/production.jl --climates historical \
#       workflow/batch/production_historical.toml
#   julia +1.12 --project=workflow workflow/batch/production.jl \
#       --climates rcp45cooler_2020_2059,rcp45hotter_2020_2059,rcp85cooler_2020_2059,rcp85hotter_2020_2059 \
#       workflow/batch/production_future.toml
# --climates chooses the climates, so that a batch can leave out some of the future ones; --runs takes runs
# (<policy>/<run>) and policies, as build_runs.jl does. Then expand and submit each specification as experiments.toml's
# header describes:
#   python <ACORN checkout>/batch/manifest.py workflow/batch/production_historical.toml --data-root <data root>
#   DATA_ROOT=<data root> CODE_ROOT=<ACORN checkout> <ACORN checkout>/batch/slurm/submit.sh <site> \
#       workflow/batch/production_historical.csv
# The historical specification has 9,272 jobs: 244 runs (61 for each of the four policies) in 38 weather years. Each
# future climate, also 38 years (2022-2059), adds as many.
#
# Writes the specification (name "production"): results go to <results root>/production/<policy>/<run>/base/
# <climate>/<year>/.

include(joinpath(@__DIR__, "..", "study.jl"))

function arguments(args)
    s = ArgParseSettings(; description="The production batch specification")
    @add_arg_table! s begin
        "--climates"
            required = true
            help = "climates of study.toml, comma-separated, which must share their years"
        "--runs"
            help = "runs (<policy>/<run>) or policies (default: every run of the study)"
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
    q(x) = "\"$x\""
    open(a["out"], "w") do io
        println(io, "# The production batch, written by workflow/batch/production.jl from study.toml.")
        println(io, "name = \"production\"")
        ys = first(years)
        println(io, "years = ", ys == first(ys):last(ys) ? q("$(first(ys))-$(last(ys))") : "[$(join(ys, ", "))]")
        println(io, "climates = [$(join(q.(climates), ", "))]")
        println(io, "solver = \"site\"")
        println(io, "options = { neighbors = \"nodes\", overlap_days = 7 }")
        for run in runs
            policy, _ = split_run(run)
            series = ["time_series/{climate}/shared", "time_series/{climate}/runs/{run}", "time_series/{climate}/ties",
                      "time_series/{climate}/ties/$policy", "time_series/{climate}/neighbors"]
            println(io, "\n[[runs]]\nname = $(q(run))\nseries = [$(join(q.(series), ", "))]")
        end
    end
    println("wrote $(a["out"]): $(length(runs)) runs x $(length(climates)) climates x $(length(first(years))) " *
            "years = " *
            "$(length(runs) * length(climates) * length(first(years))) jobs")
end

main(ARGS)
