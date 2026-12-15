# Leave-one-site-out validation of the clear-sky index mapping that calibrate.jl fits to TGW's GHI. The workflow does
# not run this script.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/calibration/checks/kc_loso.jl --data-root <data root> \
#       --extraction <folder> --eia923 <CSV> --nyiso <CSV> --eia930 <CSV> --uscrn <folder> --out <folder>
#
# Inputs: calibrate.jl's arguments and defaults (--fit-years 2012-2018, --stations and so on; --alpha, --terms,
# --kc-mapping and --checks are accepted and ignored). It reads calibrate.jl without its final main(ARGS) to share its
# functions.
#
# For each site of --stations (a site has one station, or two in turn), the mapping is fitted again without the site's
# stations, against the same TGW sample as calibrate.jl's (the cells of the EIA-860 PV generators), and applied to
# TGW's kc at the extracted cell nearest each of the site's stations, one year at a time, as cf_runs.jl applies it. The
# result is compared with the station's measured kc over the years the station has measurements in --fit-years, with
# TGW's uncorrected kc and with the mapping fitted to every station (in sample).
#
# Writes <out>/kc_loso.csv, one row per station and season (all, DJF, JJA): the station's hours with a kc and those of
# its cell; for each series (station, tgw, loso, in_sample), the mean kc and the share of hours with kc at least 0.8
# (clear); for each TGW series, the mean absolute difference between its 1-99% quantiles and the station's
# (quantile_mae_*) and the ratio of its GHI to the station's summed over the hours both have a kc (ghi_ratio_*).

const CALIBRATE = normpath(joinpath(@__DIR__, "..", "calibrate.jl"))
let code = read(CALIBRATE, String)
    include_string(Main, replace(code, r"\nmain\(ARGS\)\s*$" => "\n"), CALIBRATE)
end

const SEASONS = (all=1:12, DJF=(12, 1, 2), JJA=(6, 7, 8))
const PROBS_1_99 = 0.01:0.01:0.99

"""calibrate.jl's arguments, and this script's own --out."""
function loso_arguments(args)
    i = findfirst(==("--out"), args)
    i === nothing && error("--out is required")
    return arguments([args[1:(i - 1)]; args[(i + 2):end]]), args[i + 1]
end

function main_loso(args)
    a, out = loso_arguments(args)
    study = read_study(a["study"])
    fit_years = parse_years(a["fit-years"])
    dir_of(y) = joinpath(a["extraction"], experiment(study, "historical", y))
    cells = read_cells(dir_of(first(parse_years(a["calibration-years"]))))
    gen = joinpath(a["data-root"], "runs", study["runs"]["least_cost"], "config", "gen")
    ny = vcat([CSV.read(joinpath(gen, f), DataFrame; select=[:zone, :latitude, :longitude], types=Dict(:zone => String))
               for f in ("wind_config.csv", "solar_upv_config.csv")]...)
    _, psites = pv_sites(generators(a["eia860"], cells, ny))
    stations = CSV.read(a["stations"], DataFrame; types=Dict(:station => String, :site => String, :region => String))
    obs, info = station_kc(stations, a["uscrn"], fit_years, cells)
    ref_kc = cell_kc(cells[in.(cells.cell, Ref(Set(psites.cell))), :], dir_of, fit_years)
    ref = reduce(vcat, [select(t, :month, :cos_zenith, :kc) for t in values(ref_kc)])
    ref_kc = nothing
    at_station = cell_kc(cells[in.(cells.cell, Ref(Set(info.cell))), :], dir_of, fit_years)
    full = fit_kc_mapping(obs, ref)
    rows = DataFrame[]
    for site in unique(stations.site)
        loso = fit_kc_mapping(obs[obs.site .!= site, :], ref)
        for st in eachrow(info[info.site .== site, :])
            o = obs[obs.station .== st.station, :]
            t = at_station[st.cell]
            t = t[in.(year.(t.time), Ref(Set(year.(o.time)))), :]
            series = (tgw=t.kc, loso=mapped_by_year(loso, t), in_sample=mapped_by_year(full, t))
            o_ghi = Dict(zip(o.time, o.kc .* clearsky_haurwitz.(o.cos_zenith)))
            cs = clearsky_haurwitz.(t.cos_zenith)
            paired = findall(x -> haskey(o_ghi, x), t.time)
            for (season, ms) in pairs(SEASONS)
                so = in.(o.month, Ref(ms))
                sc = in.(t.month, Ref(ms))
                sp = paired[in.(t.month[paired], Ref(ms))]
                qo = quantile(o.kc[so], PROBS_1_99)
                row = DataFrame(station=st.station, site=site, region=st.region, cell_km=st.cell_km,
                                season=String(season), station_hours=count(so), cell_hours=count(sc),
                                mean_station=mean(o.kc[so]), clear_station=mean(o.kc[so] .>= KC_CLEAR))
                observed = sum(o_ghi[x] for x in t.time[sp])
                for (name, x) in pairs(series)
                    row[!, "mean_$name"] = [mean(x[sc])]
                    row[!, "clear_$name"] = [mean(x[sc] .>= KC_CLEAR)]
                    row[!, "quantile_mae_$name"] = [mean(abs.(quantile(x[sc], PROBS_1_99) .- qo))]
                    row[!, "ghi_ratio_$name"] = [sum(x[sp] .* cs[sp]) / observed]
                end
                push!(rows, row)
            end
        end
        say("$site: done")
    end
    result = vcat(rows...)
    write_table(joinpath(out, "kc_loso.csv"), result)
    show(stdout, result[result.season .== "all",
                        [:station, :mean_station, :mean_tgw, :mean_loso, :mean_in_sample, :clear_station, :clear_tgw,
                         :clear_loso, :quantile_mae_tgw, :quantile_mae_loso, :ghi_ratio_tgw, :ghi_ratio_loso]];
         summary=false, eltypes=false, allcols=true)
    println()
end

main_loso(ARGS)
