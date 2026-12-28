# Figures of the calibration checks that workflow/calibration/calibrate.jl writes.
#
# Usage, from the repository root (this folder has its own environment, so the workflow's has no plotting package):
#   julia +1.12 --project=figures/calibration -e 'using Pkg; Pkg.instantiate()'
#   julia +1.12 --project=figures/calibration figures/calibration/plot_checks.jl data/calibration/checks \
#       data/calibration/terms_tgw.csv figures/calibration
#
# Reads annual.csv, monthly.csv, kc.csv, hourly.csv, diurnal.csv, seasonal.csv, quantiles.csv, lag.csv and
# solar_lag.csv from the checks folder, and the terms table. Writes PNG files to the output folder:
# - bias_by_year.png: each year's bias (observed over uncalibrated generation) by region, for onshore wind and utility
#   PV, from EIA-923's plant-years and, for wind, from the hourly series in years with at least three quarters of their
#   hours; the fitted wind bias as a dashed line (PV has none: its terms are the clear-sky index mapping and losses);
# - holdout.png: the held-out years' simulated over observed generation, uncalibrated and calibrated, by region and
#   kind, offshore wind (Block Island) included;
# - monthly.png: calibrated over observed generation by calendar month, summed over the fit years, with the held-out
#   years' months as points, by region, for utility PV and onshore wind;
# - kc_quantiles.png: quantiles of the clear-sky index by season at the USCRN stations, in TGW at the PV cells, and in
#   TGW corrected by the mapping;
# - wind_shape.png: mean wind capacity factor by hour of the day (Eastern Standard Time, hour ending) and by month;
# - wind_quantiles.png: quantiles of the hourly wind capacity factor, simulated against observed;
# - lag.png: correlation of the observed hourly wind and solar with the uncalibrated simulated series shifted by -6 to
#   6 hours, with the shifts at which a correctly timed simulation peaks: -0.5 h for wind (observed hour-ending means
#   against TGW's instantaneous values) and 0 for solar (against hour means).

using CSV
using DataFrames
using Plots

const REGIONS = ["NYIS", "ISONE", "PJM"]
const REGION_COLOR = Dict("NYIS" => "#0072B2", "ISONE" => "#D55E00", "PJM" => "#009E73")    # Okabe and Ito
const OBSERVED, UNCALIBRATED, CALIBRATED = "#000000", "#E69F00", "#0072B2"
const HOURLY_SOURCE = Dict("NYIS" => "NYISO", "ISONE" => "EIA-930", "PJM" => "EIA-930")
const MIN_HOURS = 0.75 * 8760

default(; fontfamily="Helvetica", titlefontsize=10, guidefontsize=9, tickfontsize=8, legendfontsize=8,
        framestyle=:box, grid=false, dpi=200)

function bias_by_year(checks, terms)
    annual = CSV.read(joinpath(checks, "annual.csv"), DataFrame)
    hourly = CSV.read(joinpath(checks, "hourly.csv"), DataFrame)
    test = unique(annual.year[annual.set .== "test"])
    years = minimum(annual.year):maximum(annual.year)
    panels = map((("onshore_wind", "Onshore wind"), ("utility_pv", "Utility PV"))) do (kind, title)
        p = plot(; title=title, xlabel="Year", ylabel="Observed / uncalibrated generation", legend=:outertopright,
                 xticks=years)
        vspan!(p, [minimum(test) - 0.5, maximum(test) + 0.5]; color=:gray90, linewidth=0, label="held out")
        kind == "onshore_wind" && hline!(p, [NaN]; color=:gray40, linestyle=:dash, label="fitted bias")
        for region in REGIONS
            a = sort(annual[(annual.region .== region) .& (annual.kind .== kind), :], :year)
            c = REGION_COLOR[region]
            plot!(p, a.year, a.bias; color=c, marker=:circle, markersize=3, label="$region, EIA-923")
            fitted = collect(skipmissing(terms.bias[(terms.region .== region) .& (terms.kind .== kind)]))
            isempty(fitted) || hline!(p, fitted; color=c, linestyle=:dash, label="")
            if kind == "onshore_wind"
                # the hourly series' years with at least three quarters of their hours (EIA-930 starts in July 2018)
                h = hourly[(hourly.region .== region) .& (hourly.year .> 0) .& (hourly.hours .>= MIN_HOURS), :]
                scatter!(p, h.year, h.bias; color=:white, markerstrokecolor=c, marker=:diamond, markersize=4,
                         label="$region, $(HOURLY_SOURCE[region])")
            end
        end
        p
    end
    return plot(panels...; layout=(1, 2), size=(1100, 380), left_margin=5Plots.mm, bottom_margin=5Plots.mm)
end

function holdout(checks)
    annual = CSV.read(joinpath(checks, "annual.csv"), DataFrame)
    t = combine(groupby(annual[annual.set .== "test", :], [:region, :kind]),
                [:uncalibrated, :observed] => ((u, o) -> sum(u) / sum(o)) => :uncalibrated,
                [:calibrated, :observed] => ((c, o) -> sum(c) / sum(o)) => :calibrated)
    t.label = [string(r, ", ", replace(k, "_wind" => " wind", "utility_pv" => "utility PV"))
               for (r, k) in zip(t.region, t.kind)]
    sort!(t, [:kind, order(:region; by=r -> findfirst(==(r), REGIONS))]; rev=true)
    y = 1:nrow(t)
    p = plot(; xlabel="Simulated / observed generation, $(join(unique(annual.year[annual.set .== "test"]), ", "))",
             yticks=(y, t.label), legend=:outertopright, size=(700, 320), left_margin=5Plots.mm,
             bottom_margin=5Plots.mm)
    vspan!(p, [0.95, 1.05]; color=:gray90, linewidth=0, label="within 5%")
    vline!(p, [1.0]; color=:gray50, label="")
    scatter!(p, t.uncalibrated, y; color=UNCALIBRATED, markerstrokewidth=0, markersize=6, label="uncalibrated")
    scatter!(p, t.calibrated, y; color=CALIBRATED, markerstrokewidth=0, markersize=6, label="calibrated")
    return p
end

function shape(checks)
    panels = Any[]
    for (file, x, xlabel, ticks) in (("diurnal.csv", :hour_est, "Hour ending (EST)", 0:6:24),
                                     ("seasonal.csv", :month, "Month", 1:2:12))
        d = CSV.read(joinpath(checks, file), DataFrame)
        for (i, region) in enumerate(REGIONS)
            r = sort(d[d.region .== region, :], x)
            p = plot(; title=file == "diurnal.csv" ? "$region ($(HOURLY_SOURCE[region]))" : "", xlabel=xlabel,
                     ylabel=i == 1 ? "Mean capacity factor" : "", xticks=ticks,
                     legend=(i == 3 && file == "diurnal.csv") ? :outertopright : false)
            plot!(p, r[!, x], r.observed; color=OBSERVED, linewidth=2, label="observed")
            plot!(p, r[!, x], r.uncalibrated; color=UNCALIBRATED, linewidth=2, linestyle=:dash, label="uncalibrated")
            plot!(p, r[!, x], r.calibrated; color=CALIBRATED, linewidth=2, label="calibrated")
            push!(panels, p)
        end
    end
    return plot(panels...; layout=(2, 3), size=(1150, 620), left_margin=5Plots.mm, bottom_margin=5Plots.mm,
                ylims=(0, :auto))
end

function quantiles(checks)
    d = CSV.read(joinpath(checks, "quantiles.csv"), DataFrame)
    panels = map(enumerate(REGIONS)) do (i, region)
        r = d[d.region .== region, :]
        p = plot([0, 1], [0, 1]; color=:gray60, label="", title="$region ($(HOURLY_SOURCE[region]))",
                 xlabel="Observed capacity factor", ylabel=i == 1 ? "Simulated capacity factor" : "",
                 aspect_ratio=:equal, xlims=(0, 1), ylims=(0, 1), legend=i == 1 ? :topleft : false)
        scatter!(p, r.observed, r.uncalibrated; color=UNCALIBRATED, markersize=3, markerstrokewidth=0,
                 label="uncalibrated")
        scatter!(p, r.observed, r.calibrated; color=CALIBRATED, markersize=3, markerstrokewidth=0, label="calibrated")
        p
    end
    return plot(panels...; layout=(1, 3), size=(1050, 380), left_margin=5Plots.mm, bottom_margin=5Plots.mm)
end

function lag(checks)
    wind = CSV.read(joinpath(checks, "lag.csv"), DataFrame)
    solar = CSV.read(joinpath(checks, "solar_lag.csv"), DataFrame)
    p = plot(; xlabel="Shift k (hours): observed hour ending at t against TGW at t + k",
             ylabel="Hourly correlation", xticks=-6:6, legend=:outertopright, size=(800, 380),
             ylims=(min(0, minimum(solar.cor_uncalibrated)) - 0.05, 1), left_margin=5Plots.mm,
             bottom_margin=5Plots.mm)
    vline!(p, [-0.5]; color=:gray50, linestyle=:dot, label="wind: peak for correct timing")
    vline!(p, [0]; color=:gray50, linestyle=:dashdot, label="solar: peak for correct timing")
    for region in REGIONS
        r = sort(wind[wind.region .== region, :], :shift_hours)
        plot!(p, r.shift_hours, r.cor_uncalibrated; color=REGION_COLOR[region], marker=:circle, markersize=3,
              label="$region wind ($(HOURLY_SOURCE[region]))")
    end
    for region in REGIONS
        r = sort(solar[solar.region .== region, :], :shift_hours)
        nrow(r) == 0 && continue
        plot!(p, r.shift_hours, r.cor_uncalibrated; color=REGION_COLOR[region], linestyle=:dash, marker=:diamond,
              markersize=3, label="$region solar (EIA-930)")
    end
    return p
end

function monthly(checks)
    d = CSV.read(joinpath(checks, "monthly.csv"), DataFrame)
    panels = map((("utility_pv", "Utility PV"), ("onshore_wind", "Onshore wind"))) do (kind, title)
        p = plot(; title=title, xlabel="Month", ylabel="Calibrated / observed generation (EIA-923)", xticks=1:12,
                 legend=kind == "utility_pv" ? :outertopright : false)
        hline!(p, [1.0]; color=:gray50, label="")
        for region in REGIONS
            r = d[(d.region .== region) .& (d.kind .== kind), :]
            c = REGION_COLOR[region]
            fit = combine(groupby(r[r.set .== "fit", :], :month; sort=true), :calibrated => sum => :cal,
                          :observed => sum => :obs)
            plot!(p, fit.month, fit.cal ./ fit.obs; color=c, marker=:circle, markersize=3,
                  label="$region, $(minimum(r.year[r.set .== "fit"]))-$(maximum(r.year[r.set .== "fit"]))")
            t = r[r.set .== "test", :]
            scatter!(p, t.month, t.calibrated ./ t.observed; color=:white, markerstrokecolor=c, marker=:diamond,
                     markersize=4, label="$region, $(join(unique(t.year), ", ")) (held out)")
        end
        p
    end
    return plot(panels...; layout=(1, 2), size=(1100, 380), left_margin=5Plots.mm, bottom_margin=5Plots.mm)
end

function kc_quantiles(checks)
    d = CSV.read(joinpath(checks, "kc.csv"), DataFrame)
    qcols = filter(c -> occursin(r"^q\d+$", c), names(d))
    probs = [parse(Int, c[2:end]) / 100 for c in qcols]
    samples = (("stations", "USCRN stations", OBSERVED, :solid), ("tgw", "TGW", UNCALIBRATED, :dash),
               ("tgw_mapped", "TGW, mapped", CALIBRATED, :solid))
    titles = (DJF="December-February", MAM="March-May", JJA="June-August", SON="September-November")
    panels = map(enumerate(pairs(titles))) do (i, (season, title))
        p = plot(; title=title, xlabel="Quantile level", ylabel=isodd(i) ? "Clear-sky index kc" : "",
                 xlims=(0, 1), ylims=(0, 1.3), legend=i == 1 ? :bottomright : false)
        for (sample, label, color, style) in samples
            r = d[(d.season .== String(season)) .& (d.sample .== sample), :]
            plot!(p, probs, collect(r[1, qcols]); color=color, linestyle=style, linewidth=2, marker=:circle,
                  markersize=3, markerstrokewidth=0, label=label)
        end
        p
    end
    return plot(panels...; layout=(2, 2), size=(900, 640), left_margin=5Plots.mm, bottom_margin=3Plots.mm)
end

function main(args)
    length(args) == 3 || error("usage: plot_checks.jl <checks folder> <terms CSV> <output folder>")
    checks, terms_path, out = args
    terms = CSV.read(terms_path, DataFrame)
    mkpath(out)
    savefig(bias_by_year(checks, terms), joinpath(out, "bias_by_year.png"))
    savefig(holdout(checks), joinpath(out, "holdout.png"))
    savefig(monthly(checks), joinpath(out, "monthly.png"))
    savefig(kc_quantiles(checks), joinpath(out, "kc_quantiles.png"))
    savefig(shape(checks), joinpath(out, "wind_shape.png"))
    savefig(quantiles(checks), joinpath(out, "wind_quantiles.png"))
    savefig(lag(checks), joinpath(out, "lag.png"))
    println("wrote the figures to $out")
end

main(ARGS)
