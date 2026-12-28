# The release rule of Hydro-Québec's water, which fit_hq_water.jl fits and hq_schedule.jl applies. data/ties/README.md
# describes it.

"""The yearly deviation of Québec's inflow from its mean (TWh), year => TWh, from data/ties/quebec_water.csv."""
function read_water(path)
    w = CSV.read(path, DataFrame)
    all(==(1), diff(w.year)) || error("$path must have every year in order")
    return Dict(Int.(w.year) .=> Float64.(w.deviation_twh))
end

"""TGW's yearly runoff over Hydro-Québec's basins (mm), (experiment, year) => mm, from data/ties/quebec_runoff.csv."""
function read_runoff(path)
    r = CSV.read(path, DataFrame)
    return Dict(zip(String.(r.experiment), Int.(r.year)) .=> Float64.(r.runoff_mm))
end

"""
    simulate_release(deviations, inflow, storage)

The energy released beyond a normal year's (TWh) in each year of `deviations`, consecutive years' inflow deviations
(TWh), and the energy stored at the start of each year above normal storage. The first year starts at normal storage.
Each year's release is `inflow` times its deviation plus `storage` times the energy stored above normal, and the rest
of the deviation goes into storage.
"""
function simulate_release(deviations, inflow, storage)
    release, stored, s = Float64[], Float64[], 0.0
    for d in deviations
        push!(stored, s)
        push!(release, inflow * d + storage * s)
        s += d - release[end]
    end
    return release, stored
end
