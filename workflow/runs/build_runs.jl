# ACORN run folders for the study's GenX solutions (study.toml's [policies] and [runs]): each policy's least-cost
# solution and each of its MGA iterations.
#
# Usage, from the repository root:
#   julia +1.12 --project=workflow workflow/runs/build_runs.jl --data-root <data root> --acorn <ACORN checkout> \
#       [--genx data/genx] [--runs cp_rng/lc,cp_hh/min29,hh_nonuc_jk] [--efs-dir <dir>] [--force]
# --runs takes runs (<policy>/<run>) and policies (all of a policy's runs).
#
# Inputs: under --genx, the GenX case of study.toml's [genx] and each policy's MGA table and expansion table (and CPA
# table, when the policy sets cpa_table) and the case's hourly fuel prices (system/Fuels_data.csv, for [fuel]); ACORN's
# reference run and weekly fuel prices ([acorn], relative to --acorn); from build_load.jl, the data root's load_config/
# and, with [neighbors] growth = "ny" or "efs", New York's load series of every year of [neighbors]' factor_years
# (1982-2019), for the monthly load factors; [neighbors]' bus_shares (data/neighbors/pjm_bus_shares.csv, from
# pjm_bus_shares.jl); when load_scaling.jl has written it, load_scaling.json; with growth = "genx" (the study's
# setting), the neighbors' load series of [load.levels]' climate and weather year
# (time_series/historical/neighbors/neighbor_load_2012.csv, from build_load.jl); when a region of [neighbors.firm] sets
# reserve_margin (IESO), the neighbors' load series of every factor year; and with growth = "efs", EFS's profiles of New
# York and of the neighbor regions' states in --efs-dir (downloaded when absent). The script stops before
# building any run if the GenX files, load_config/, or the series that [neighbors] growth needs are missing: New York's
# of each factor year with "ny" or "efs", or the neighbors' of 2012 with "genx" (and of each factor year with
# reserve_margin).
#
# Writes, for each run, <data root>/runs/<policy>/<run>/:
# - config/gen/ from GenXTools.build_run: the GenX solution's generators and storage at ACORN's buses, from its rows
#   of the policy's MGA table (MGA = Results for the least-cost run), with the nuclear units priced from the GenX case
#   ([genx]'s case) and the hydrogen units at the policy's hydrogen_fuel_price. New wind and solar are spread over
#   each pool's buses in proportion to the reference run's wind and solar, or placed at their candidate project areas
#   when the policy has a cpa_table. config/grid/, config/load/ and simulation.json start as the reference run's;
# - config/load/load_{baseline,resstock,comstock}_config.csv: NYLoadModel.jl's bus participation factors, from
#   load_config/;
# - simulation.json with study.toml's [options], fuel_price_file (fuel/<[fuel] file>), neighbor_ev = true when [load]
#   neighbor_ev_efs is true, neighbor_renewables = "bus" when [neighbors] renewables is "bus" (ACORN then builds one
#   wind, one solar and one hydro unit per neighbor bus), hydrogen_fuel when the policy sets it (with "rng", ACORN
#   reports the stack CO2 of New York's hydrogen units as biogenic, and with neighbors = "modeled" also the neighbors',
#   in co2_biogenic_t rather than co2_t), and load_scaling from load_scaling.json.
#   Before load_scaling.jl has written that file (it needs the runs' distributed PV series), the reference run's
#   load_scaling is removed, so that ACORN stops on a run whose levels are not yet set;
# - config/neighbors/ from GenXTools.build_neighbors, for ACORN's neighbors = "modeled" option: the neighboring regions'
#   fleets from GenX's neighbor zones of the same solution, their load buses, and the monthly load factors.
#   PJM_East's and PJM_Rest's buses take the shares of bus_shares, and ISONE's and IESO's their tie-rating shares.
#   Their nuclear units are priced from the GenX case, and their hydrogen units take their heat rates from it and the
#   policy's hydrogen_fuel_price, priced as New York's are (heat rate times price); New York's hydrogen units all take
#   6.08 MMBtu/MWh.
#   [neighbors] thermal chooses one thermal unit per GenX technology and bus ("units") or one per fuel and unit type
#   at each bus ("type"), and [neighbors] storage one storage unit per technology and bus ("units") or one per bus
#   ("bus"). [neighbors] growth chooses New York's factors for every region ("ny"), New York's scaled by each
#   region's EFS growth ("efs"; IESO, outside EFS, keeps New York's), or factors that scale each region's load in
#   2012 weather to the GenX case's demand month by month ("genx"). The "ny" and "efs" factors depend on the load
#   levels: until load_scaling.jl has fitted them, the reference run's levels stand in. The "genx" factors do not
#   depend on them. Each time load_scaling.jl runs, it rewrites the runs' monthly_factors.csv, so run it again after
#   [neighbors] growth changes. With growth "genx", the regions of [neighbors] additive_growth (IESO) have their
#   growth added to their load as a constant MW in each month (monthly_factors.csv's add_mw) rather than scaling it.
#   The regions of [neighbors] restore_retired (IESO) keep the capacity GenX retired. The technologies of
#   [neighbors.fleet.<region>] (IESO) take the capacities given there in place of GenX's; config/neighbors/
#   genx_solution.csv holds the solution's rows with those capacities, which build_neighbors reads. Each region of
#   [neighbors.firm] (IESO) gets combustion turbines up to its capacity requirement (GenXTools.FirmCapacity):
#   requirement_mw, or the median annual peak of the region's modeled load (modeled_peak) times 1 + reserve_margin. The
#   turbines burn gas, hydrogen or rng; hydrogen turbines take the policy's hydrogen_fuel_price, as the other hydrogen
#   units do.
#   Each region's gas and coal units take the price column that [neighbors.fuel_columns] gives them, one of the GenX
#   case's columns in [fuel]'s file.
# - config/grid/interfaceflow_limits.csv, interfaceflow_mapping.csv, external_interconnects.csv and
#   transmission_expansion.csv from GenXTools.add_transmission, with the transmission that the run's GenX solution
#   builds (the solution's rows of the policy's expansion_table, on the lines of [genx]'s case). New York's
#   interfaces take the limits that [transmission] interface_limits names, and with add_genx_builds the builds widen
#   them. In every case the builds widen the reference run's interconnect limits. The script writes these limits for
#   every run each time it runs, whether it keeps or rebuilds config/gen; add_transmission starts from the same tables
#   each time, so the builds are never added twice. simulation.json's interface_limits tells ACORN to use its own copy
#   of the table, or interfaceflow_limits.csv where GenX sets or widens New York's limits.
#   With [hq] new_england, external_interconnects.csv also gets New England's trades with Hydro-Québec, which
#   GenXTools' line map leaves out (add_new_england!): HQ_NE, the lines in service before 2026, at the GenX line's
#   existing capacity, and HQ_NECEC at the capacity that the run's solution adds to it, both at [hq] new_england_bus.
#   ACORN's runs with neighbors = "modeled" hold them to the schedules of ties/hq_schedule.jl. With [hq] ontario, the
#   file gets Ontario's trade with Québec in the same way (add_ontario!): HQ_ON, at the capacity of GenX's line between
#   them.
# It also writes [fuel]'s weekly fuel prices to <data root>/fuel/<[fuel] file> (write_fuel_prices) and each run's build
# log to <data root>/logs/<policy>/build_<run>.log. ACORN does not read config/gen/'s COST_1; for New York's gas units
# it holds their heat rate times their zone's mean gas price in [acorn] fuel_prices, which equals the zone's yearly mean
# in the GenX case.
# A run whose config/gen/capacity_check.csv exists is not built again. A run keeps its neighbor tables if, in its
# config/neighbors/:
# - build_settings.json records the [neighbors] settings that build_neighbors applies (growth, additive_growth,
#   factor_years, thermal, storage, restore_retired, fleet, firm and fuel_columns) as study.toml gives them, with a
#   reserve_margin as the requirement in MW that it leads to;
# - loads.csv holds the bus shares that build_neighbors would write;
# - thermal_config.csv and storage_config.csv have each region's thermal and storage capacity and added turbines for
#   the run's solution.
# --force deletes runs/<policy>/<run>/ and builds it again, so a changed hydrogen_fuel_price or cpa_table needs
# --force. The load buses, the neighbors' hydrogen price and the options are set every time. Run folders of the layout
# before the policy level (runs/lc/, runs/min<i>/, runs/max<i>/) are left as they are, and the scripts no longer read
# them.
# A run whose simulation.json has options under names from before ACORN v1.6.0 is an error: rebuild it with --force.
# A run built before PJM was split into PJM_East and PJM_Rest, whose config/grid/bus_config.csv has the zone PJM, is
# an error: rebuild it with --force, from an ACORN checkout whose reference run has the two regions.

using CSV
using DataFrames
using GenXTools
using JSON
using NYLoadModel
using Statistics

include(joinpath(@__DIR__, "..", "study.jl"))

const GENX_NEW_ENGLAND_LINE = "HQ_to_NENG_Rest"          # GenX's line from Hydro-Québec to New England
const GENX_ONTARIO_LINE = "IESO_to_HQ"                   # GenX's line between Ontario and Hydro-Québec

function arguments(args)
    s = add_common_args!(ArgParseSettings(; description="ACORN run folders for the study's GenX solutions"))
    @add_arg_table! s begin
        "--acorn"
            required = true
            help = "ACORN checkout, for the reference run and the fuel prices"
        "--genx"
            default = joinpath(REPO, "data", "genx")
            help = "GenX folder (study.toml's GenX paths are relative to it)"
        "--runs"
            help = "runs (<policy>/<run>) or policies to build, e.g. cp_rng/lc,cp_hh (default: every run of the study)"
        "--efs-dir"
            help = "folder of EFS's profiles, for [neighbors] growth = \"efs\" (downloaded when absent)"
        "--force"
            action = :store_true
            help = "build every run again"
    end
    return parse_args(args, s)
end

"""The [neighbors] settings that build_neighbors applies to a run's config/neighbors/, as plain values that
build_runs.jl records in each run's config/neighbors/build_settings.json: growth, additive_growth and factor_years for
monthly_factors.csv, thermal and storage for the units, restore_retired, the capacities of [neighbors.fleet], each
capacity requirement of `firm` (`neighbor_firm`) and the fuel price columns of [neighbors.fuel_columns]."""
function neighbor_settings(nb, thermal, storage, restore_retired, firm)
    requirement(f) = Dict(String(k) => getfield(f, k) for k in fieldnames(GenXTools.FirmCapacity))
    return Dict("growth" => get(nb, "growth", "ny"),
                "additive_growth" => sort(String.(get(nb, "additive_growth", String[]))),
                "factor_years" => nb["factor_years"], "thermal" => thermal, "storage" => storage,
                "restore_retired" => sort(restore_retired), "fleet" => get(nb, "fleet", Dict{String,Any}()),
                "firm" => requirement.(firm),
                "fuel_columns" => get(nb, "fuel_columns", Dict{String,Any}()))
end

"""
    write_fuel_prices(out, base, case, ny_columns, neighbor_columns)

Write the study's weekly fuel prices ([fuel]) to `out`, in the layout of ACORN's weekly fuel prices `base` ([acorn]
fuel_prices): `base`'s columns, with each New York gas column of `ny_columns` ([fuel.ny_columns]) replaced by the
weekly means of the GenX case's hourly prices (`case`'s system/Fuels_data.csv) in the first of the case's columns that
it names, and each of the case's columns in `neighbor_columns` added under its own name. The case's columns that one of
`base`'s columns stands for must have the same price in every hour. ACORN repeats each of `base`'s 53 rows for 168
hours from 1 January and keeps 8,760 hours, so row w is the mean of the case's hours 168(w - 1) + 1 to 168w, and row 53
that of its last 24 hours. Prices are rounded to 0.0001 \$/MMBtu, as in `base`. Returns the table.
"""
function write_fuel_prices(out, base, case, ny_columns, neighbor_columns)
    weekly = CSV.read(base, DataFrame)
    nrow(weekly) == 53 || error("$base has $(nrow(weekly)) rows, not ACORN's 53 weeks")
    path = joinpath(case, "system", "Fuels_data.csv")
    genx = CSV.read(path, DataFrame)
    hourly = genx[genx.Time_Index .> 0, :]          # the first row, Time_Index 0, holds the CO2 factors
    nrow(hourly) == 8760 || error("$path has $(nrow(hourly)) hours, not 8,760")
    week = (0:8759) .÷ 168 .+ 1
    function weekly_mean(c)
        c in names(hourly) || error("$path has no column $c")
        return [round(sum(hourly[week .== w, c]) / count(==(w), week); digits=4) for w in 1:53]
    end
    for (column, given) in ny_columns
        column in names(weekly) || error("$base has no column $column ([fuel.ny_columns])")
        cs = String.(given isa AbstractString ? [given] : given)
        isempty(cs) && error("[fuel.ny_columns] $column names no column of the GenX case")
        for c in cs
            c in names(hourly) || error("$path has no column $c ([fuel.ny_columns] $column)")
            hourly[!, c] == hourly[!, cs[1]] ||
                error("the GenX case's $c and $(cs[1]) prices differ, so $column cannot stand for both")
        end
        weekly[!, column] = weekly_mean(cs[1])
    end
    for c in sort(unique(String.(neighbor_columns)))
        c in names(weekly) && error("$base already has a column $c ([neighbors.fuel_columns])")
        weekly[!, c] = weekly_mean(c)
    end
    mkpath(dirname(out))
    CSV.write(out * ".tmp", weekly)
    mv(out * ".tmp", out; force=true)
    return weekly
end

"""Whether a run's config/neighbors/ is what build_neighbors would write now for the solution `sol`: its
build_settings.json records `settings` (`neighbor_settings`), its loads.csv holds the bus shares that build_neighbors
would write with `bus_shares`, and its thermal and storage units have the capacity that `restore_retired` and `firm`
give (`current_capacity`)."""
function current_neighbors(out, bus_shares, sol, restore_retired, firm, settings)
    dir = joinpath(out, "config", "neighbors")
    record = joinpath(dir, "build_settings.json")
    isfile(record) && JSON.parsefile(record) == JSON.parse(JSON.json(settings)) || return false
    path = joinpath(dir, "loads.csv")
    isfile(path) || return false
    have = CSV.read(path, DataFrame; types=Dict(:region => String))
    want = GenXTools.with_bus_shares(GenXTools.neighbor_shares(joinpath(out, "config", "grid")), bus_shares)
    (have.region == want.region && have.bus_id == want.bus_id && isapprox(have.share, want.share)) || return false
    all(f -> isfile(joinpath(dir, f)), ("thermal_config.csv", "storage_config.csv")) || return false
    units = CSV.read(joinpath(dir, "thermal_config.csv"), DataFrame)
    stores = CSV.read(joinpath(dir, "storage_config.csv"), DataFrame)
    added = nrow(units) == 0 ? Bool[] : occursin.("_added_", string.(units.Name))
    return current_capacity(units, added, stores, sol, restore_retired, firm)
end

"""Whether, in each region, the thermal units `units` of a run's config/neighbors/ (of which `added` marks the
turbines added for a capacity requirement) and its storage units `stores` have the capacity that build_neighbors
would write now for the solution `sol`: GenX's, with the capacity GenX retired in the regions of `restore_retired`,
and the turbines that `firm` adds. Totals agree within 0.01 MW or 1e-5 of the total, since the bus shares need only
sum to 1 within 1e-6 (GenXTools.with_bus_shares)."""
function current_capacity(units, added, stores, sol, restore_retired, firm)
    portfolio = GenXTools.neighbor_portfolio(sol.path; case_id=sol.case_id, iteration=sol.iteration, mga=sol.mga,
                                             restore_retired)
    kind = GenXTools.neighbor_kind.(portfolio.technology)
    is_thermal = in(values(GenXTools.NEIGHBOR_FUEL_LABEL))
    total(x) = foldl(+, x; init=0.0)
    column(df, c, rows) = nrow(df) == 0 ? Float64[] : df[rows, c]
    same(x, y) = isapprox(x, y; atol=0.01, rtol=1e-5)
    for (region, _) in GenXTools.NEIGHBOR_BUSES
        here = nrow(units) == 0 ? Bool[] : units.region .== region
        i = findfirst(f -> f.region == region, firm)
        mw = i === nothing ? 0.0 : GenXTools.firm_additions(portfolio, firm[i])
        same(total(column(units, :Pmax, added .& here)), mw) || return false
        mine = portfolio.region .== region
        same(total(column(units, :Pmax, .!added .& here)), total(portfolio.mw[mine .& is_thermal.(kind)])) ||
            return false
        stored = nrow(stores) == 0 ? Bool[] : stores.region .== region
        same(total(column(stores, :EndCap, stored)), total(portfolio.mw[mine .& (kind .== "storage")])) || return false
    end
    return true
end

"""
    modeled_peak(root, nb, growth, region)

The median, over [neighbors] `factor_years` of its climate, of `region`'s annual peak load (MW) as ACORN models it: the
load series of build_load.jl with the monthly factors of `growth` (GenXTools.genx_factors) applied.
"""
function modeled_peak(root, nb, growth, region)
    growth isa GenXTools.GenXGrowth ||
        error("study.toml's [neighbors.firm.$region]: reserve_margin needs [neighbors] growth = \"genx\"")
    factors = GenXTools.genx_factors(growth.case_dir, growth.neighbor_load; additive=growth.additive)
    factors = sort(factors[factors.region .== region, :], :month)
    add = "add_mw" in names(factors) ? factors.add_mw : zeros(12)
    dir = series_dir(root, nb["climate"], "neighbors")
    peaks = map(parse_years(nb["factor_years"])) do y
        path = joinpath(dir, "neighbor_load_$y.csv")
        isfile(path) || error("no $path, for $region's peak load ([neighbors.firm.$region] reserve_margin): run " *
                              "workflow/load/build_load.jl first")
        load = CSV.read(path, DataFrame; select=["datetime", region], types=Dict(:datetime => String))
        month = parse.(Int, SubString.(load.datetime, 6, 7))
        maximum(load[!, region] .* factors.factor[month] .+ add[month])
    end
    return median(peaks)
end

"""
The solution `sol` (study.jl's `solution`) with the capacities of `fleet` ([neighbors.fleet]: region => technology =>
MW) in place of GenX's, as a table that GenXTools reads: the solution's rows, written to `path`, with EndCap set and
nothing retired for each technology given. Returns `sol` with that table as its path, or `sol` unchanged when `fleet` is
empty. A technology that the region
doesn't have in the solution is an error.
"""
function with_fleet(sol, fleet, path)
    isempty(fleet) && return sol
    t = GenXTools.select_solution(GenXTools.read_genx_table(sol.path); case_id=sol.case_id, iteration=sol.iteration,
                                  mga=sol.mga)
    t = copy(t)
    zone = GenXTools.to_int_or_missing.(t.Zone)
    for (region, capacities) in fleet, (technology, mw) in capacities
        mw >= 0 || error("study.toml's [neighbors.fleet.$region] $technology is negative")
        rows = [!ismissing(z) && get(GenXTools.NEIGHBOR_ZONES, z, "") == region &&
                replace(string(r), GenXTools.NEIGHBOR_PREFIX => "") == technology for (z, r) in zip(zone, t.Resource)]
        count(rows) == 1 || error("study.toml's [neighbors.fleet.$region] $technology matches $(count(rows)) " *
                                  "resources of $(sol.path), not one")
        t.EndCap = convert(Vector{Any}, t.EndCap)
        t.RetCap = convert(Vector{Any}, t.RetCap)
        t.EndCap[rows] .= Float64(mw)
        t.RetCap[rows] .= 0.0
    end
    mkpath(dirname(path))
    CSV.write(path, t)
    return merge(sol, (path=path,))
end

"""The capacity requirements of [neighbors.firm], a GenXTools.FirmCapacity for each region, sorted by region. A region
with reserve_margin in place of requirement_mw must cover its own peak load (`peak_of(region)`, MW) plus that share of
it, rounded to the MW. The turbines added for a hydrogen requirement take each policy's hydrogen_fuel_price
(`price_neighbor_hydrogen!`), so a hydrogen requirement must not set fuel_price."""
function neighbor_firm(nb, peak_of)
    firm = GenXTools.FirmCapacity[]
    for (region, given) in sort(collect(get(nb, "firm", Dict{String,Any}())); by=first)
        d = Dict{String,Any}(given)
        if haskey(d, "reserve_margin")
            haskey(d, "requirement_mw") &&
                error("study.toml's [neighbors.firm.$region] gives both requirement_mw and reserve_margin")
            peak = peak_of(region)
            d["requirement_mw"] = round((1 + pop!(d, "reserve_margin")) * peak)
            println("$region: peak load $(round(Int, peak)) MW (median of the years), requirement " *
                    "$(round(Int, d["requirement_mw"])) MW")
        end
        push!(firm, GenXTools.FirmCapacity(region, d))
    end
    for f in firm
        f.fuel == "hydrogen" && f.fuel_price !== nothing &&
            error("study.toml's [neighbors.firm.$(f.region)]: hydrogen turbines take each policy's " *
                  "hydrogen_fuel_price, not fuel_price")
    end
    return firm
end

"""Set COST_1 of the hydrogen units in a run's config/neighbors/thermal_config.csv, the turbines added for a hydrogen
capacity requirement included, to their heat rate times `price` (\$/MMBtu), the policy's hydrogen price.
GenXTools.build_neighbors prices them at the GenX case's hydrogen price, and the policies differ from the case in that
price. The other columns are written back as they were read."""
function price_neighbor_hydrogen!(out, price)
    path = joinpath(out, "config", "neighbors", "thermal_config.csv")
    units = CSV.read(path, DataFrame; types=String, missingstring=nothing)
    h2 = units.FuelType .== "Hydrogen"
    any(h2) || return 0
    cost = Any[c for c in units.COST_1]
    for i in findall(h2)
        cost[i] = parse(Float64, units.heat_rate[i]) * price
    end
    units.COST_1 = cost
    GenXTools.write_table(path, units)
    return count(h2)
end

"""
    add_new_england!(out, genx_case, hq)

Add New England's trades with Hydro-Québec to a run's config/grid/external_interconnects.csv, with `hq`, study.toml's
[hq]: HQ_NE, whose limits are the existing capacity of GenX's line from Québec to New England, and HQ_NECEC, whose
limits are the capacity that the solution adds to the line (transmission_expansion.csv), left out when it adds none.
GenXTools.add_transmission writes both tables anew each time, without these rows. Returns the rows' limits, name => MW.
"""
function add_new_england!(out, genx_case, hq)
    hq["new_england"] == "none" && return Pair{String, Float64}[]
    grid, bus = joinpath(out, "config", "grid"), Int(hq["new_england_bus"])
    buses = CSV.read(joinpath(grid, "bus_config.csv"), DataFrame; select=[:busIdx, :zone])
    any((buses.busIdx .== bus) .& isequal.(buses.zone, "ISONE")) ||
        error("study.toml's [hq] new_england_bus is $bus, which is not a bus of ISONE in $grid")
    lines = GenXTools.genx_lines(genx_case)
    i = findfirst(==(GENX_NEW_ENGLAND_LINE), lines.path)
    i === nothing && error("the GenX case has no line $GENX_NEW_ENGLAND_LINE")

    expansion = joinpath(grid, "transmission_expansion.csv")
    report = GenXTools.read_table(expansion)
    row = findfirst(isequal(GENX_NEW_ENGLAND_LINE), report.genx_line)
    added = row === nothing ? 0.0 : Float64(report.new_mw[row])
    limits = ["HQ_NE" => lines.existing_mw[i]]
    if added > 0
        push!(limits, "HQ_NECEC" => added)
        report.table = convert(Vector{Any}, report.table)
        report.target = convert(Vector{Any}, report.target)
        report.note = convert(Vector{Any}, report.note)
        report.table[row], report.target[row], report.change_mw[row] = "interconnect", "Source_HQ_NECEC_$bus", added
        report.note[row] = "New England Clean Energy Connect, added by build_runs.jl"
        GenXTools.write_table(expansion, report; float_format="%.1f")
    end
    path = joinpath(grid, "external_interconnects.csv")
    ext = GenXTools.read_table(path)
    for (name, mw) in limits
        push!(ext, (; name, bus_id=bus, interface="HQ", if_min_mw=-mw, if_max_mw=mw, border_branches=missing);
              promote=true)
    end
    GenXTools.write_table(path, ext)
    return limits
end

"""
    add_ontario!(out, genx_case, hq)

Add Ontario's trade with Hydro-Québec, HQ_ON, to a run's config/grid/external_interconnects.csv at `hq`'s ontario_bus
(study.toml's [hq]), with the existing capacity of GenX's line between them as its limits. Every solution leaves the
line's capacity as it is. Returns the limit in MW, or `nothing` when `hq`'s ontario is "none".
"""
function add_ontario!(out, genx_case, hq)
    hq["ontario"] == "none" && return nothing
    grid, bus = joinpath(out, "config", "grid"), Int(hq["ontario_bus"])
    buses = CSV.read(joinpath(grid, "bus_config.csv"), DataFrame; select=[:busIdx, :zone])
    any((buses.busIdx .== bus) .& isequal.(buses.zone, "IESO")) ||
        error("study.toml's [hq] ontario_bus is $bus, which is not a bus of IESO in $grid")
    lines = GenXTools.genx_lines(genx_case)
    i = findfirst(==(GENX_ONTARIO_LINE), lines.path)
    i === nothing && error("the GenX case has no line $GENX_ONTARIO_LINE")
    report = GenXTools.read_table(joinpath(grid, "transmission_expansion.csv"))
    any(isequal(GENX_ONTARIO_LINE), report.genx_line) &&
        error("the solution changes the capacity of $GENX_ONTARIO_LINE, which add_ontario! doesn't allow for")
    mw = lines.existing_mw[i]
    path = joinpath(grid, "external_interconnects.csv")
    ext = GenXTools.read_table(path)
    push!(ext, (; name="HQ_ON", bus_id=bus, interface="HQ", if_min_mw=-mw, if_max_mw=mw, border_branches=missing);
          promote=true)
    GenXTools.write_table(path, ext)
    return mw
end

# The names before ACORN v1.6.0 of the options that study.toml or ACORN's reference run sets. ACORN stops on a run that
# sets an option under both its old and its new name.
const OLD_OPTION_NAMES = ("interconnect_prices", "source_schedules", "internal_interface_slack", "interface_penalty",
                          "zonal_shedding", "source_reservation")

"""Set this study's options, interface_limits, neighbor_ev (removed when false), neighbor_renewables (removed when
"units"), hydrogen_fuel (removed when `nothing`) and load_scaling (removed when `scaling` is `nothing`) in a run's
simulation.json, keeping the order of its keys."""
function set_options!(path, options, order, fuel, scaling, neighbor_ev::Bool, renewables, hydrogen_fuel,
                      interface_limits)
    config = JSON.parsefile(path)
    old = filter(k -> haskey(config, k), collect(OLD_OPTION_NAMES))
    isempty(old) || error("$path has options under names from before ACORN v1.6.0 ($(join(old, ", "))): rebuild the " *
                          "run with --force")
    config["_comment"] = options["_comment"]
    config["fuel_price_file"] = "fuel/$fuel"
    for k in order
        k == "_comment" || (config[k] = options[k])
    end
    config["interface_limits"] = interface_limits
    neighbor_ev ? (config["neighbor_ev"] = true) : delete!(config, "neighbor_ev")
    renewables == "bus" ? (config["neighbor_renewables"] = "bus") : delete!(config, "neighbor_renewables")
    hydrogen_fuel === nothing ? delete!(config, "hydrogen_fuel") : (config["hydrogen_fuel"] = hydrogen_fuel)
    if scaling === nothing
        delete!(config, "load_scaling")
    else
        haskey(config, "load_scaling") || (config["load_scaling"] = JSON.Object{String, Any}())
        for k in ("base", "res", "com", "ev")
            config["load_scaling"][k] = Float64(scaling[k])
        end
    end
    write_pyjson(path, config)
end

function main(args)
    a = arguments(args)
    study = read_study(a["study"])
    root = a["data-root"]
    isdefined(GenXTools, :build_neighbors) ||
        error("GenXTools $(pkgversion(GenXTools)) has no build_neighbors: update the workflow environment")
    "PJM_East" in values(GenXTools.NEIGHBOR_ZONES) ||
        error("GenXTools $(pkgversion(GenXTools)) sums PJM_East and PJM_Rest as PJM: update the workflow environment")
    all(f -> isdefined(GenXTools, f), (:with_bus_shares, :hydrogen_costs)) ||
        error("GenXTools $(pkgversion(GenXTools)) lacks the bus shares and hydrogen costs of GenXTools v0.3.0: " *
              "update the workflow environment")
    isdefined(GenXTools, :type_unit_name) ||
        error("GenXTools $(pkgversion(GenXTools)) cannot merge the neighbors' thermal units by fuel and unit type: " *
              "update the workflow environment")
    isdefined(GenXTools, :merge_storage) ||
        error("GenXTools $(pkgversion(GenXTools)) cannot merge the neighbors' storage by bus: update the workflow " *
              "environment")
    isdefined(GenXTools, :nuclear_costs) ||
        error("GenXTools $(pkgversion(GenXTools)) cannot price nuclear units from the GenX case: update the workflow " *
              "environment")
    isdefined(GenXTools, :FirmCapacity) ||
        error("GenXTools $(pkgversion(GenXTools)) cannot restore the neighbors' retired capacity or meet their " *
              "capacity requirements: update the workflow environment")
    isdefined(GenXTools, :fuel_column) ||
        error("GenXTools $(pkgversion(GenXTools)) cannot set the neighbors' fuel price columns: update the workflow " *
              "environment")
    isdefined(GenXTools, :acorn_interface_limits) ||
        error("GenXTools $(pkgversion(GenXTools)) lacks the interface limit options of GenXTools v0.9.0: update the " *
              "workflow environment")
    interface_limits = study["transmission"]["interface_limits"]
    interface_limits == "genx" || haskey(GenXTools.INTERFACE_TABLES, interface_limits) ||
        error("study.toml's [transmission] interface_limits must be one of " *
              "$(join(repr.([sort(collect(keys(GenXTools.INTERFACE_TABLES))); "genx"]), ", ")), not " *
              "$(repr(interface_limits))")
    add_genx_builds = study["transmission"]["add_genx_builds"]
    add_genx_builds isa Bool ||
        error("study.toml's [transmission] add_genx_builds must be true or false, not $(repr(add_genx_builds))")
    acorn_limits = GenXTools.acorn_interface_limits(interface_limits, add_genx_builds)
    runs = select_runs(study, a["runs"])
    policies = unique(first.(split_run.(runs)))
    check_genx(study, a["genx"]; policies)
    runs_dir = joinpath(root, "runs")
    old = isdir(runs_dir) ? filter(r -> occursin(r"^(lc|min\d+|max\d+)$", r), readdir(runs_dir)) : String[]
    isempty(old) || println("runs/ also holds $(join(old, ", ")), from before the policy level: the scripts read " *
                            "runs/<policy>/<run>/ only")
    nb = study["neighbors"]
    thermal = get(nb, "thermal", "units")
    thermal in ("units", "type") ||
        error("study.toml's [neighbors] thermal is \"units\" or \"type\", not $(repr(thermal))")
    storage, renewables = get(nb, "storage", "units"), get(nb, "renewables", "units")
    storage in ("units", "bus") ||
        error("study.toml's [neighbors] storage is \"units\" or \"bus\", not $(repr(storage))")
    renewables in ("units", "bus") ||
        error("study.toml's [neighbors] renewables is \"units\" or \"bus\", not $(repr(renewables))")
    factor_years = parse_years(nb["factor_years"])
    restore_retired = String.(get(nb, "restore_retired", String[]))
    fleet = get(nb, "fleet", Dict{String,Any}())
    acorn_version = VersionNumber(TOML.parsefile(joinpath(a["acorn"], "Project.toml"))["version"])
    acorn_version >= v"1.7.0" ||
        error("ACORN $acorn_version (--acorn) is too old for this study, which uses ACORN v1.7.0")
    growth = neighbor_growth(study, a["efs-dir"]; genx_dir=a["genx"], root)
    firm = neighbor_firm(nb, region -> modeled_peak(root, nb, growth, region))
    settings = neighbor_settings(nb, thermal, storage, restore_retired, firm)
    growth isa GenXTools.GenXGrowth ||
        check_ny_load(root, nb["climate"], factor_years, "the monthly load factors (study.toml's [neighbors] " *
                      "factor_years)")
    for c in ("baseline", "resstock", "comstock")
        path = joinpath(root, "load_config", "load_$(c)_config.csv")
        isfile(path) || error("no $path: run workflow/load/build_load.jl first")
    end
    neighbor_ev = neighbor_ev_efs(study)
    scaling_path = joinpath(root, "load_scaling.json")
    scaling = isfile(scaling_path) ? JSON.parsefile(scaling_path) : nothing
    scaling === nothing && println("no $scaling_path yet: the runs get load_scaling from workflow/load/load_scaling.jl")
    reference = joinpath(a["acorn"], study["acorn"]["reference_run"])
    reference_scaling = JSON.parsefile(joinpath(reference, "simulation.json"))["load_scaling"]
    genx_case = joinpath(a["genx"], study["genx"]["case"])
    fuel_src = joinpath(a["acorn"], study["acorn"]["fuel_prices"])
    fuel = study["fuel"]["file"]
    fuel_columns = get(nb, "fuel_columns", Dict{String,Any}())
    write_fuel_prices(joinpath(root, "fuel", fuel), fuel_src, genx_case, study["fuel"]["ny_columns"],
                      [c for (_, d) in fuel_columns for (_, c) in d])
    println("wrote fuel/$fuel: [acorn] fuel_prices with the GenX case's gas and coal prices")
    order = table_keys(a["study"], "options")
    load_dir = series_dir(root, nb["climate"], "shared")
    bus_shares = joinpath(REPO, nb["bus_shares"])

    for run in runs
        sol = solution(study, run, a["genx"])
        policy, name = split_run(run)
        cpa = cpa_table(study, policy, a["genx"])
        hydrogen_price = Float64(policy_table(study, policy)["hydrogen_fuel_price"])
        hydrogen_fuel = get(policy_table(study, policy), "hydrogen_fuel", nothing)
        hydrogen_fuel in (nothing, "hydrogen", "rng") ||
            error("policy $policy: hydrogen_fuel must be \"hydrogen\" or \"rng\", not $(repr(hydrogen_fuel))")
        out = joinpath(root, "runs", run)
        log = joinpath(root, "logs", policy, "build_$name.log")
        mkpath(dirname(log))
        built = isfile(joinpath(out, "config", "gen", "capacity_check.csv"))
        if built && !a["force"]
            zones = CSV.read(joinpath(out, "config", "grid", "bus_config.csv"), DataFrame; select=[:zone]).zone
            "PJM" in string.(zones) && error("$run was built before PJM was split (zone PJM in " *
                                             "config/grid/bus_config.csv): rebuild it with --force")
        end
        if a["force"] || !built
            a["force"] && rm(out; recursive=true, force=true)
            open(log, "w") do io
                redirect_stdout(io) do
                    GenXTools.build_run(sol.path, reference, out; cpa_path=cpa, case_id=sol.case_id,
                                        iteration=sol.iteration, mga=sol.mga, fuel_prices=fuel_src,
                                        hydrogen_fuel_price=hydrogen_price, genx_case)
                end
            end
        end
        for c in ("baseline", "resstock", "comstock")
            cp(joinpath(root, "load_config", "load_$(c)_config.csv"),
               joinpath(out, "config", "load", "load_$(c)_config.csv"); force=true)
        end
        sim = joinpath(out, "simulation.json")
        nb_sol = with_fleet(sol, fleet, joinpath(out, "config", "neighbors", "genx_solution.csv"))
        neighbors = current_neighbors(out, bus_shares, nb_sol, restore_retired, firm, settings)
        if a["force"] || !neighbors
            record = joinpath(out, "config", "neighbors", "build_settings.json")
            rm(record; force=true)          # written again once build_neighbors has finished
            # build_neighbors reads the levels for monthly_factors.csv from simulation.json
            set_options!(sim, study["options"], order, fuel, something(scaling, reference_scaling), neighbor_ev,
                         renewables, hydrogen_fuel, acorn_limits)
            open(log, "a") do io
                redirect_stdout(io) do
                    GenXTools.build_neighbors(nb_sol.path, out; mga=nb_sol.mga, iteration=nb_sol.iteration,
                                              case_id=nb_sol.case_id, load_dir, years=factor_years, bus_shares,
                                              genx_case, growth, thermal, storage, restore_retired, firm,
                                              fuel_columns)
                end
            end
            write(record, JSON.json(settings; pretty=true))
        end
        price_neighbor_hydrogen!(out, hydrogen_price)
        set_options!(sim, study["options"], order, fuel, scaling, neighbor_ev, renewables, hydrogen_fuel, acorn_limits)
        open(log, "a") do io
            redirect_stdout(io) do
                GenXTools.add_transmission(joinpath(a["genx"], policy_table(study, policy)["expansion_table"]),
                                           reference, out; network=genx_case, case_id=sol.case_id,
                                           iteration=sol.iteration, mga=sol.mga, interface_limits,
                                           add_genx_builds)
                limits = add_new_england!(out, genx_case, study["hq"])
                isempty(limits) || println("Hydro-Québec to New England: ",
                                           join(["$name $mw MW" for (name, mw) in limits], ", "))
                ontario = add_ontario!(out, genx_case, study["hq"])
                ontario === nothing || println("Hydro-Québec to Ontario: HQ_ON $ontario MW")
            end
        end
        println("$run: $(built && !a["force"] ? "kept" : "built") config/gen; " *
                "$(neighbors && !a["force"] ? "kept" : "wrote") config/neighbors; set the options and the " *
                "transmission limits (log $log)")
    end
end

main(ARGS)
