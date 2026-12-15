# pv_shape.png, the figure of the report's sections "Epsilon against an irradiance scale for PV" and "Clear-sky index
# mapping for PV" (data/calibration/README.md): mean PV output over its mean for July 2018 to December 2019, by hour
# ending (EST), EIA-930's against the epsilon correction (the uncalibrated shape), the irradiance scale and the
# clear-sky index mapping, for ISONE and PJM in June-August and December-February.
#
# Usage, from the repository root (this folder's environment has Plots; see plot_checks.jl):
#   julia +1.12 --project=figures/calibration figures/calibration/plot_pv_methods.jl <pv_methods_diurnal.csv> \
#       figures/calibration/pv_shape.png
#
# Reads pv_methods_diurnal.csv, which workflow/calibration/checks/pv_methods.jl writes, and writes the PNG.

using CSV
using DataFrames
using Plots

default(; fontfamily="Helvetica", titlefontsize=10, guidefontsize=9, tickfontsize=8, legendfontsize=8,
        framestyle=:box, grid=false, dpi=200)
length(ARGS) == 2 || error("usage: plot_pv_methods.jl <pv_methods_diurnal.csv> <out PNG>")
d = CSV.read(ARGS[1], DataFrame)
panels = []
for region in ("ISONE", "PJM"), (season, months) in (("summer", "June-August"), ("winter", "December-February"))
    s = sort(d[(d.region .== region) .& (d.season .== season), :], :hour_ending_est)
    with_legend = length(panels) == 1                 # the legend in the ISONE winter panel, which has room for it
    p = plot(; title="$region, $season ($months)", xlabel="Hour ending (EST)",
             ylabel="PV output / mean, Jul 2018-Dec 2019", xticks=0:3:24, xlims=(0, 23), ylims=(0, 4.3),
             legend=with_legend ? :topright : false)
    plot!(p, s.hour_ending_est, s.observed; color="#000000", linewidth=2, label="observed (EIA-930)")
    plot!(p, s.hour_ending_est, s.uncalibrated_epsilon; color="#0072B2", linewidth=1.5,
          label="epsilon (uncalibrated shape)")
    plot!(p, s.hour_ending_est, s.irradiance_scale; color="#D55E00", linewidth=1.5, linestyle=:dash,
          label="irradiance scale")
    plot!(p, s.hour_ending_est, s.kc_mapping; color="#009E73", linewidth=2, label="clear-sky index mapping")
    push!(panels, p)
end
savefig(plot(panels...; layout=(2, 2), size=(900, 640), left_margin=4Plots.mm, bottom_margin=3Plots.mm), ARGS[2])
println("wrote ", ARGS[2])
