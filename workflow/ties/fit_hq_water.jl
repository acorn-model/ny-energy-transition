# How Hydro-Québec's exports follow its water: fits the rule for a year's release from the year's inflow and the energy
# stored in its reservoirs, simulates the release from 1943, and sets the levels of zone D's ties and of New England's
# older lines at normal water. data/ties/README.md describes the method and the sources; hq_schedule.jl reads the
# result and simulates each climate's release with it.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/ties/fit_hq_water.jl [--data data/ties] [--out data/ties/hq_water.toml]
#
# Inputs, in --data:
# - quebec_water.csv: each year's inflow to Hydro-Québec's system, as a deviation from the mean (TWh), 1943-2025;
# - quebec_storage.csv: the energy stored on 1 January (TWh), 2007-2025;
# - quebec_runoff.csv: TGW's yearly runoff over Hydro-Québec's basins (mm) in each experiment, from tgw_runoff.py;
# - quebec_trade.csv: Québec's generation and use and its net flows to New York and New England (TWh), 2016-2025, from
#   fit_new_england_schedule.py.
#
# The release anomaly of year t is its inflow deviation less the change in storage from 1 January of t to 1 January of
# t + 1: the energy released beyond a year's normal inflow. The rule is
#   anomaly = inflow * deviation + storage * (stored - normal_storage_twh),
# by least squares over the years with both records. The simulation starts at normal storage in 1943 and takes each
# year's anomaly from the rule, so that a dry year lowers the exports of the years after it as well.
#
# A market's share is the slope of its yearly net flow on Québec's generation less use. Its level at normal water is its
# mean flow over BASE_YEARS less the share times those years' mean release anomaly and the energy of the two export
# contracts that started in 2026 (CONTRACTS_TWH), which take energy that Québec sold on these ties before.
#
# For the change in water with warming, the script also sets the energy of a mm of TGW's runoff over Hydro-Québec's
# basins, the mean inflow over the mean runoff, and compares the runoff of 1980-2019 with the recorded inflow.

using ArgParse
using CSV
using DataFrames
using LinearAlgebra
using Printf
using Statistics

include(joinpath(@__DIR__, "hq_water.jl"))

const REPO = dirname(dirname(@__DIR__))
const BASE_YEARS = 2016:2022
const CONTRACTS_TWH = 10.4 + 9.45        # CHPE's and the New England Clean Energy Connect's (NECEC) contracts, a year
const MEAN_INFLOW_TWH = 222.4             # a year's mean inflow, 1943-2025 (HEC Montréal, État de l'énergie 2026)
const HISTORICAL = "historical_1980_2019"
const CHECK_YEARS = 2023:2025            # years after BASE_YEARS that test the levels
const MARKETS = ("new_york" => :new_york_twh, "new_england" => :new_england_twh)

function arguments(args)
    s = ArgParseSettings(; description="How Hydro-Québec's exports follow its water")
    @add_arg_table! s begin
        "--data"
            default = joinpath(REPO, "data", "ties")
            help = "folder of quebec_water.csv, quebec_storage.csv and quebec_trade.csv"
        "--out"
            default = joinpath(REPO, "data", "ties", "hq_water.toml")
            help = "the file to write"
    end
    return parse_args(args, s)
end

"""Least squares of `y` on the columns of `X`: the coefficients, their covariance, R² and the residuals' standard
deviation."""
function ols(X, y)
    b = X \ y
    e = y - X * b
    s2 = sum(abs2, e) / (length(y) - size(X, 2))
    return (; b, cov=s2 * inv(X' * X), r2=1 - sum(abs2, e) / sum(abs2, y .- mean(y)), sd=sqrt(s2))
end

"""The rule's fit to the years of `storage` whose next year is also there: the least-squares fit and its years."""
function fit_rule(water, storage; years=[y for y in sort!(collect(keys(storage))) if haskey(storage, y + 1)])
    anomaly = [water[y] - (storage[y + 1] - storage[y]) for y in years]
    X = [ones(length(years)) [water[y] for y in years] [storage[y] for y in years]]
    return ols(X, anomaly), years
end

"""The [runoff] table of hq_water.toml, from TGW's runoff (`read_runoff`) and the recorded inflow deviations `water`."""
function runoff_lines(runoff, water)
    years = sort!([y for (e, y) in keys(runoff) if e == HISTORICAL])
    mm, inflow = [runoff[HISTORICAL, y] for y in years], [water[y] for y in years]
    X = [ones(length(years)) mm]
    left_out = [dot(X[i, :], X[setdiff(eachindex(years), i), :] \ inflow[setdiff(eachindex(years), i)])
                for i in eachindex(years)]
    twh_per_mm = MEAN_INFLOW_TWH / mean(mm)
    lines = ["",
             "# TGW's runoff over Hydro-Québec's basins. A mm of runoff is twh_per_mm of inflow, the mean inflow over the",
             "# mean runoff. slope_twh_per_mm is instead the slope of the recorded inflow on the runoff.",
             "[runoff]",
             "years = [$(first(years)), $(last(years))]",
             "mean_inflow_twh = $MEAN_INFLOW_TWH", @sprintf("mean_runoff_mm = %.1f", mean(mm)),
             @sprintf("twh_per_mm = %.4f", twh_per_mm), @sprintf("slope_twh_per_mm = %.3f", (X \ inflow)[2]),
             "# the runoff's correlation with the recorded inflow, and that of the inflow predicted for each year from the",
             "# others",
             @sprintf("correlation = %.2f", cor(mm, inflow)),
             @sprintf("leave_one_out_correlation = %.2f", cor(left_out, inflow)),
             @sprintf("leave_one_out_rmse_twh = %.1f", sqrt(mean(abs2, left_out .- inflow))),
             @sprintf("inflow_sd_twh = %.1f", std(inflow)),
             "# the mean change in inflow (TWh a year) from 1982-2019 to the years with the same weather in 2022-2059"]
    @printf("runoff: correlation %.2f with the inflow, %.2f leave-one-out\n", cor(mm, inflow), cor(left_out, inflow))
    for e in sort!(unique(first.(keys(runoff))))
        e == HISTORICAL && continue
        change = mean(runoff[e, y + 40] - runoff[HISTORICAL, y] for y in 1982:2019) * twh_per_mm
        push!(lines, @sprintf("%s = %.1f", e, change))
        @printf("  %s: %+.1f TWh a year\n", e, change)
    end
    return lines
end

function main(args)
    a = arguments(args)
    table(name) = CSV.read(joinpath(a["data"], name), DataFrame)
    s, trade = table("quebec_storage.csv"), table("quebec_trade.csv")
    water = read_water(joinpath(a["data"], "quebec_water.csv"))
    stored = Dict(Int.(s.year) .=> Float64.(s.january_twh))

    rule, years = fit_rule(water, stored)
    c, inflow, storage = rule.b
    normal = -c / storage
    left_out = [fit_rule(water, stored; years=setdiff(years, y))[1].b for y in years]
    all_years = sort!(collect(keys(water)))
    released, simulated = simulate_release([water[y] for y in all_years], inflow, storage)
    anomaly, simulated = Dict(all_years .=> released), Dict(all_years .=> simulated)
    both = sort!(collect(keys(stored)))
    correlation = cor([simulated[y] for y in both], [stored[y] for y in both])

    # the anomaly with the storage on record, for the level at normal water and its check
    recorded(y) = inflow * water[y] + storage * (stored[y] - normal)
    base = mean(recorded(y) for y in BASE_YEARS)
    x = [1, mean(water[y] for y in BASE_YEARS), mean(stored[y] for y in BASE_YEARS)]
    base_se = sqrt(x' * rule.cov * x)
    net = trade.generation_twh .- trade.use_twh

    lines = ["# How Hydro-Québec's exports follow its water, written by workflow/ties/fit_hq_water.jl and read by",
             "# workflow/ties/hq_schedule.jl; data/ties/README.md describes the method and its sources. TWh; se is a",
             "# standard error.",
             "",
             "# A year's release anomaly (TWh) is inflow times its inflow's deviation plus storage times the energy",
             "# stored on 1 January above normal_storage_twh.",
             "[rule]",
             "years = [$(first(years)), $(last(years))]",
             @sprintf("inflow = %.4f", inflow), @sprintf("inflow_se = %.4f", sqrt(rule.cov[2, 2])),
             @sprintf("storage = %.4f", storage), @sprintf("storage_se = %.4f", sqrt(rule.cov[3, 3])),
             @sprintf("normal_storage_twh = %.1f", normal), @sprintf("r2 = %.2f", rule.r2),
             @sprintf("residual_sd_twh = %.1f", rule.sd),
             "# the smallest and largest coefficient when one year is left out",
             @sprintf("inflow_leave_one_out = [%.2f, %.2f]", extrema(b[2] for b in left_out)...),
             @sprintf("storage_leave_one_out = [%.2f, %.2f]", extrema(b[3] for b in left_out)...),
             "# the simulated storage's correlation with the recorded one, and its range over the simulation",
             "simulated_years = [$(first(all_years)), $(last(all_years))]",
             @sprintf("simulated_storage_correlation = %.2f", correlation),
             @sprintf("simulated_storage_twh = [%.0f, %.0f]", (extrema(values(simulated)) .+ normal)...),
             "",
             "# Each market's share of a change in Québec's release, and its yearly net flow at normal water with the",
             "# two contracts in force: base_twh less the share times (base_anomaly_twh + contracts_twh).",
             "[levels]",
             "base_years = [$(first(BASE_YEARS)), $(last(BASE_YEARS))]",
             @sprintf("base_anomaly_twh = %.1f", base), @sprintf("base_anomaly_se = %.1f", base_se),
             @sprintf("contracts_twh = %.2f", CONTRACTS_TWH)]
    @printf("rule: anomaly = %.3f (se %.3f) x deviation + %.3f (%.3f) x (storage - %.1f); R2 %.2f, residual sd %.1f\n",
            inflow, sqrt(rule.cov[2, 2]), storage, sqrt(rule.cov[3, 3]), normal, rule.r2, rule.sd)
    @printf("simulated storage: correlation %.2f with the record, %.0f to %.0f TWh\n", correlation,
            (extrema(values(simulated)) .+ normal)...)
    @printf("release anomaly of %d-%d: %.1f TWh (se %.1f) with recorded storage, %.1f simulated\n",
            first(BASE_YEARS), last(BASE_YEARS), base, base_se, mean(anomaly[y] for y in BASE_YEARS))
    for (name, column) in MARKETS
        flow = trade[!, column]
        share = ols([ones(length(net)) net], flow)
        b, se = share.b[2], sqrt(share.cov[2, 2])
        average = mean(flow[in.(trade.year, Ref(BASE_YEARS))])
        change = CONTRACTS_TWH + base
        level = average - b * change
        level_se = hypot(change * se, b * base_se)
        check = [average + b * (recorded(y) - base) for y in CHECK_YEARS]
        observed = flow[in.(trade.year, Ref(CHECK_YEARS))]
        append!(lines, ["", "[levels.$name]",
                        @sprintf("share = %.3f", b), @sprintf("share_se = %.3f", se),
                        @sprintf("share_r2 = %.2f", share.r2),
                        @sprintf("base_twh = %.2f", average), @sprintf("normal_twh = %.2f", level),
                        @sprintf("normal_se = %.1f", level_se),
                        "# $(first(CHECK_YEARS))-$(last(CHECK_YEARS)), from the water and storage and as observed",
                        "predicted_twh = [$(join([@sprintf("%.1f", v) for v in check], ", "))]",
                        "observed_twh = [$(join([@sprintf("%.1f", v) for v in observed], ", "))]"])
        @printf("%s: share %.3f (se %.3f, R2 %.2f); mean of %d-%d %.2f TWh; at normal water %.2f TWh (se %.1f)\n",
                name, b, se, share.r2, first(BASE_YEARS), last(BASE_YEARS), average, level, level_se)
        println("  $(first(CHECK_YEARS))-$(last(CHECK_YEARS)): predicted $(round.(check; digits=1)), observed ",
                round.(observed; digits=1))
    end
    append!(lines, runoff_lines(read_runoff(joinpath(a["data"], "quebec_runoff.csv")), water))
    write(a["out"], join(lines, "\n") * "\n")
    println("wrote ", a["out"])
end

main(ARGS)
