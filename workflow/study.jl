# Helpers shared by the workflow's Julia scripts, each of which includes this file: the study file (study.toml), weather
# years, the runs and their GenX solutions, the data root's folders, and simulation.json written as Python's
# json.dumps(x, indent=2) writes it.
#
# The data root holds:
#   runs/<run>/                          config/ and simulation.json (build_runs.jl)
#   fuel/                                the fuel price file (build_runs.jl)
#   load_config/                         NYLoadModel.jl's bus participation factors (build_load.jl)
#   load_scaling.json, load_scaling.csv  ACORN's load_scaling and how it was set (load_scaling.jl)
#   logs/                                each run's build log (build_runs.jl)
#   ieso/                                IESO's hydro terms, derived from IESO's reports (hydro/ieso.jl)
#   time_series/<climate>/shared/        load_{baseline,resstock,comstock,ev}_<year>.csv (build_load.jl),
#                                        hydro_<year>.csv, hydro_regions_<year>.csv (hydro.jl)
#   time_series/<climate>/runs/<run>/    wind_<year>.csv, solar_<year>.csv (cf_runs.jl)
#   time_series/<climate>/ties/          tie_limits_<year>.csv (build_ties.jl), tie_schedule_<year>.csv
#                                        (hq_schedule.jl)
#   time_series/<climate>/ties_<name>/   the same, for each sensitivity of study.toml's [ties] (build_ties.jl)
#   time_series/<climate>/neighbors/     neighbor_load_<year>.csv and, with [load] neighbor_ev_efs,
#                                        neighbor_ev_<year>.csv (build_load.jl), and
#                                        neighbor_{wind,solar,hydro}_<year>.csv (cf_neighbors.jl)
#   time_series/<climate>/hydro_low/     a future climate's hydro_<year>.csv for its low and high hydro sensitivities
#   time_series/<climate>/hydro_high/    (hydro.jl, with [hydro] future_large = "liu")
# <climate> is a key of study.toml's [climates], such as historical. <run> is a run's name, <policy>/<run> (study.toml's
# [policies] and [runs]), such as cp_hh/min7. ties/ and each ties_<name>/ hold a folder per policy, <policy>/, with
# the tie limits from that policy's least-cost flows.

using ArgParse
using TOML

const WORKFLOW = @__DIR__
const REPO = dirname(WORKFLOW)
const STUDY = joinpath(WORKFLOW, "study.toml")
const LOAD_INPUTS = joinpath(REPO, "data", "load")      # build_load.jl's inputs, from load/get_load_inputs.sh

read_study(path::AbstractString=STUDY) = TOML.parsefile(path)

"""Years from "1982-2019", "2012,2013" or "1983,2015-2019", or from a list of years or one year, sorted."""
function parse_years(x)
    x isa Integer && return [Int(x)]
    x isa AbstractVector && return sort!(unique!(reduce(vcat, parse_years.(x); init=Int[])))
    years = Int[]
    for part in split(String(x), ",")
        a, b = occursin("-", part) ? split(part, "-"; limit=2) : (part, part)
        append!(years, parse(Int, strip(a)):parse(Int, strip(b)))
    end
    return sort!(unique!(years))
end

"""Years written as parse_years reads them, with runs of consecutive years as ranges: "1982-1990,1995"."""
function years_string(years)
    ys = sort!(unique(Int.(collect(years))))
    parts = String[]
    i = 1
    while i <= length(ys)
        j = i
        while j < length(ys) && ys[j + 1] == ys[j] + 1
            j += 1
        end
        push!(parts, i == j ? string(ys[i]) : "$(ys[i])-$(ys[j])")
        i = j + 1
    end
    return join(parts, ",")
end

"""The study's policies, the tables of study.toml's [policies], in alphabetical order."""
policy_names(study) = sort!(collect(keys(study["policies"])))

"""A policy's table in study.toml."""
function policy_table(study, policy::AbstractString)
    haskey(study["policies"], policy) ||
        error("no policy $policy in study.toml; it has $(join(policy_names(study), ", "))")
    return study["policies"][policy]
end

"""A policy's runs, without the policy: the least-cost run, then min<i> and max<i> for each of its MGA iterations."""
function policy_runs(study, policy::AbstractString)
    r = study["runs"]
    iterations = parse_years(policy_table(study, policy)["iterations"])
    return [r["least_cost"]; ["$(lowercase(m))$i" for m in r["mga"] for i in iterations]]
end

"""The study's runs, each named <policy>/<run>: every policy's least-cost run, then its min<i> and max<i>."""
study_runs(study) = ["$p/$r" for p in policy_names(study) for r in policy_runs(study, p)]

"""A run's policy and its name within the policy: split_run("cp_hh/min7") is ("cp_hh", "min7")."""
function split_run(run::AbstractString)
    parts = split(run, "/")
    length(parts) == 2 || error("run $run is not named <policy>/<run>, such as cp_hh/min7")
    return String(parts[1]), String(parts[2])
end

"""A policy's least-cost run, <policy>/<least_cost>."""
least_cost_run(study, policy::AbstractString) = "$policy/$(study["runs"]["least_cost"])"

"""The least-cost run of [runs] reference_policy, which stands for every run where a script needs one run's units."""
reference_lc(study) = least_cost_run(study, study["runs"]["reference_policy"])

"""
    select_runs(study, arg)

The runs named in `arg`, or every run of the study when `arg` is `nothing`. `arg` is comma-separated, each part a run
(<policy>/<run>, such as cp_hh/min7) or a policy, which stands for all of its runs.
"""
function select_runs(study, arg)
    arg === nothing && return study_runs(study)
    all_runs = study_runs(study)
    runs = String[]
    for x in String.(strip.(split(arg, ",")))
        if haskey(study["policies"], x)
            append!(runs, ["$x/$r" for r in policy_runs(study, x)])
        elseif x in all_runs
            push!(runs, x)
        else
            error("$x is neither a run of the study (<policy>/<run>, such as cp_hh/min7) nor a policy " *
                  "($(join(policy_names(study), ", ")))")
        end
    end
    return unique!(runs)
end

"""
    solution(study, run, genx_dir)

A run's GenX solution: its `policy`, `path` (the policy's MGA table) and the keywords `case_id`, `iteration` and `mga`
that pick its rows of the table. The least-cost run takes the rows whose MGA is Results.
"""
function solution(study, run::AbstractString, genx_dir::AbstractString)
    policy, name = split_run(run)
    p, r = policy_table(study, policy), study["runs"]
    table = joinpath(genx_dir, p["mga_table"])
    name == r["least_cost"] && return (policy=policy, path=table, case_id=nothing, iteration=nothing, mga="Results")
    m = match(r"^(min|max)(\d+)$", name)
    m === nothing && error("run $run is neither $policy/$(r["least_cost"]) nor $policy/min<i> or $policy/max<i>")
    mga, i = uppercasefirst(m[1]), parse(Int, m[2])
    (mga in r["mga"] && i in parse_years(p["iterations"])) || error("run $run is not in the study")
    return (policy=policy, path=table, case_id=replace(r["mga_case_id"], "{i}" => string(i)), iteration=i, mga=mga)
end

"""A policy's CPA table under `genx_dir`, or `nothing` when the policy has none (study.toml's cpa_table)."""
function cpa_table(study, policy::AbstractString, genx_dir::AbstractString)
    p = policy_table(study, policy)
    return haskey(p, "cpa_table") ? joinpath(genx_dir, p["cpa_table"]) : nothing
end

"""A climate's table in study.toml."""
function climate_table(study, climate::AbstractString)
    haskey(study["climates"], climate) ||
        error("no climate $climate in study.toml; it has $(join(sort(collect(keys(study["climates"]))), ", "))")
    return study["climates"][climate]
end

"""The years given on the command line (`arg`), or else the climate's years."""
climate_years(study, climate, arg=nothing) =
    parse_years(arg === nothing ? climate_table(study, climate)["years"] : arg)

"""The TGW experiment of a climate whose years (the _<first>_<last> ending of its name) include `year`."""
function experiment(study, climate::AbstractString, year::Integer)
    for e in climate_table(study, climate)["experiments"]
        m = match(r"_(\d{4})_(\d{4})$", e)
        m !== nothing && parse(Int, m[1]) <= year <= parse(Int, m[2]) && return e
    end
    error("no TGW experiment of climate $climate covers $year")
end

"""The data root's folder of IESO's hydro terms, which hydro/ieso.jl writes and weather/cf_neighbors.jl reads."""
ieso_dir(root::AbstractString) = joinpath(root, "ieso")

"""A folder of the data root's series for a climate, such as series_dir(root, "historical", "shared")."""
series_dir(root::AbstractString, climate::AbstractString, parts::AbstractString...) =
    joinpath(root, "time_series", climate, parts...)

"""
    check_genx(study, genx_dir, parts=("case", "mga_table", "cpa_table", "expansion_table");
               policies=policy_names(study))

Stop with a message unless the GenX folder holds the entries of study.toml named in `parts`: "case", [genx]'s case
folder, and for each policy of `policies`, "mga_table", its MGA table, "cpa_table", its CPA table (when it has one),
"expansion_table", its table of new transmission, and "least_cost", the results/ folder of its least-cost solution.
"""
function check_genx(study, genx_dir::AbstractString, parts=("case", "mga_table", "cpa_table", "expansion_table");
                    policies=policy_names(study))
    paths = "case" in parts ? [joinpath(genx_dir, study["genx"]["case"])] : String[]
    for policy in policies, part in ("mga_table", "cpa_table", "expansion_table", "least_cost")
        p = policy_table(study, policy)
        (part in parts && haskey(p, part)) || continue
        push!(paths, part == "least_cost" ? joinpath(genx_dir, p[part], "results") : joinpath(genx_dir, p[part]))
    end
    absent = [p for p in paths if !ispath(p)]
    isempty(absent) && return nothing
    error("no $(join(absent, ", ")). The GenX case and MGA tables come from the GenX team's shared Google Drive " *
          "folders: run workflow/get_genx.sh on a machine with rclone and read access to them, or copy data/genx/ " *
          "from a machine that has run it (rsync -a data/genx/ <cluster>:<repository>/data/genx/), or give --genx")
end

"""
    efs_files(electrification, technology, dir; state="NY")

EFS's profiles of a scenario for `state` (a postal code, or a vector of them) in `dir`, from NYLoadModel.download_efs,
which extracts the states that `dir` lacks from the scenario's zip and downloads the zip when it is absent. The calling
script loads NYLoadModel.
"""
function efs_files(electrification, technology, dir; state="NY")
    try
        return NYLoadModel.download_efs(electrification, technology, dir; state)
    catch e
        e isa Union{InterruptException, ArgumentError} && rethrow()     # stopped, or a scenario EFS doesn't have
        error("could not get EFS's $electrification/$technology profiles of $(join(vcat(state), ", ")) " *
              "($(sprint(showerror, e))). NYLoadModel.download_efs downloads them from the data site of NLR " *
              "(formerly NREL), data.nlr.gov, which may be down. Copies of the files that NYLoadModel.download_efs " *
              "wrote on another machine (efs_$(lowercase(electrification))_$(lowercase(technology))_<state>.csv) " *
              "can be put in $dir instead")
    end
end

"""
    neighbor_efs(study)

The EFS scenario of the neighbors' growth and EV load: [neighbors]' efs_electrification, efs_technology and efs_year,
each [load.levels]' when [neighbors] does not set it. A NamedTuple (electrification, technology, year).
"""
function neighbor_efs(study)
    nb, lv = study["neighbors"], study["load"]["levels"]
    key(k) = get(nb, k, lv[k])
    return (electrification=key("efs_electrification"), technology=key("efs_technology"), year=key("efs_year"))
end

"""
    neighbor_efs_files(study, efs_dir)

EFS's profiles of New York and of the neighbor regions' states (GenXTools.EFS_STATES) for neighbor_efs(study), a Dict
of state => path. The calling script loads GenXTools and NYLoadModel.
"""
function neighbor_efs_files(study, efs_dir)
    efs_dir === nothing && error("the neighbors' EFS growth and EV load need --efs-dir, the folder of EFS's profiles")
    s = neighbor_efs(study)
    states = ["NY"; reduce(vcat, last.(GenXTools.EFS_STATES))]
    return efs_files(s.electrification, s.technology, efs_dir; state=states)
end

"""
    neighbor_ev_efs(study)

Whether the runs add the neighbors' EV load: [load] neighbor_ev_efs, false when absent. Setting it to true with
[neighbors] growth = "genx" is an error: those factors scale the neighbors' load to the GenX case's demand, which
already includes their EV charging.
"""
function neighbor_ev_efs(study)
    ev = get(study["load"], "neighbor_ev_efs", false)
    ev && get(study["neighbors"], "growth", "ny") == "genx" &&
        error("study.toml's [load] neighbor_ev_efs is true, but [neighbors] growth = \"genx\" scales the neighbors' " *
              "load to the GenX case's demand, which already includes their EV charging: set neighbor_ev_efs = false")
    return ev
end

"""
    neighbor_growth(study, efs_dir; genx_dir, root)

The neighbors' growth for GenXTools.monthly_factors and build_neighbors, from [neighbors] growth: `nothing` for "ny"
(the default when growth is absent), so that every region takes New York's monthly factors; GenXTools.efs_growth's
table for "efs"; and for "genx", a GenXTools.GenXGrowth, whose factors scale each region's load to the demand of
the GenX case ([genx] case, under `genx_dir`) month by month. "genx" reads the neighbors' load in [load.levels]'
climate and weather year (2012, the weather year of GenX's demand) from `root`,
time_series/<climate>/neighbors/neighbor_load_<year>.csv, and is an error when [load] neighbor_ev_efs is true
(`neighbor_ev_efs`). With "genx", the regions of [neighbors] additive_growth have their growth added to their load as
a constant MW in each month rather than scaling it (GenXTools.genx_factors); additive_growth needs "genx".
"""
function neighbor_growth(study, efs_dir; genx_dir, root)
    isdefined(GenXTools, :efs_growth) ||
        error("GenXTools $(pkgversion(GenXTools)) has no growth option for the neighbors' monthly factors " *
              "(GenXTools.efs_growth): update the workflow environment")
    growth = get(study["neighbors"], "growth", "ny")
    additive = String.(get(study["neighbors"], "additive_growth", String[]))
    isempty(additive) || growth == "genx" ||
        error("study.toml's [neighbors] additive_growth needs growth = \"genx\", not $(repr(growth))")
    growth == "ny" && return nothing
    if growth == "genx"
        isdefined(GenXTools, :GenXGrowth) ||
            error("GenXTools $(pkgversion(GenXTools)) has no \"genx\" growth for the neighbors' monthly factors " *
                  "(GenXTools.GenXGrowth): update the workflow environment")
        neighbor_ev_efs(study)
        check_genx(study, genx_dir, ("case",))
        lv = study["load"]["levels"]
        load = joinpath(series_dir(root, lv["climate"], "neighbors"), "neighbor_load_$(lv["weather_year"]).csv")
        isfile(load) || error("no $load, the neighbors' load in the weather year of GenX's demand, for [neighbors] " *
                              "growth = \"genx\": run workflow/load/build_load.jl --data-root $root --climate " *
                              "$(lv["climate"]) --years $(lv["weather_year"]) first")
        isempty(additive) || hasfield(GenXTools.GenXGrowth, :additive) ||
            error("GenXTools $(pkgversion(GenXTools)) cannot add the neighbors' growth to their load ([neighbors] " *
                  "additive_growth): update the workflow environment")
        isempty(additive) && return GenXTools.GenXGrowth(joinpath(genx_dir, study["genx"]["case"]), load)
        return GenXTools.GenXGrowth(joinpath(genx_dir, study["genx"]["case"]), load; additive)
    end
    growth == "efs" ||
        error("study.toml's [neighbors] growth is \"ny\", \"efs\" or \"genx\", not $(repr(growth))")
    neighbor_efs_files(study, efs_dir)
    s = neighbor_efs(study)
    return GenXTools.efs_growth(efs_dir, s.electrification, s.technology, s.year)
end

"""
    check_ny_load(root, climate, years, what; components=("baseline", "resstock", "comstock"))

Stop with a message unless the data root holds New York's load_<component>_<year>.csv of `climate` for every year of
`years`; `what` names what they are needed for.
"""
function check_ny_load(root, climate, years, what; components=("baseline", "resstock", "comstock"))
    shared = series_dir(root, climate, "shared")
    absent = [y for y in years if !all(isfile(joinpath(shared, "load_$(c)_$y.csv")) for c in components)]
    isempty(absent) && return nothing
    error("New York's load series of $climate for $(years_string(years)) are needed for $what, and $shared lacks " *
          "those of $(years_string(absent)): run workflow/load/build_load.jl --data-root $root --climate $climate " *
          "--years $(years_string(absent)) first")
end

"""The arguments every script takes: --data-root and --study."""
function add_common_args!(s::ArgParseSettings; data_root=true)
    @add_arg_table! s begin
        "--data-root"
            required = data_root
            help = "the data root (folders as in workflow/study.jl)"
        "--study"
            default = STUDY
            help = "study file"
    end
    return s
end

"""The keys of a flat table of a TOML file in the order the file gives them (TOML.parsefile's Dict has none)."""
function table_keys(path::AbstractString, table::AbstractString)
    keys_, inside = String[], false
    for line in eachline(path)
        if startswith(line, "[")
            inside = strip(line) == "[$table]"
        elseif inside
            m = match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*=", line)
            m === nothing || push!(keys_, m[1])
        end
    end
    return keys_
end

# simulation.json in the format of Python's json.dumps(x, indent=2), so that a run's simulation.json has the same text
# whether a Python script or these scripts write it.
function pyjson(io::IO, x::AbstractDict, level::Integer=0)
    isempty(x) && return print(io, "{}")
    println(io, "{")
    for (i, (k, v)) in enumerate(x)
        print(io, " "^(2 * (level + 1)))
        pyjson(io, string(k), level + 1)
        print(io, ": ")
        pyjson(io, v, level + 1)
        println(io, i < length(x) ? "," : "")
    end
    print(io, " "^(2 * level), "}")
end
function pyjson(io::IO, x::AbstractVector, level::Integer=0)
    isempty(x) && return print(io, "[]")
    println(io, "[")
    for (i, v) in enumerate(x)
        print(io, " "^(2 * (level + 1)))
        pyjson(io, v, level + 1)
        println(io, i < length(x) ? "," : "")
    end
    print(io, " "^(2 * level), "]")
end
pyjson(io::IO, x::Bool, level::Integer=0) = print(io, x ? "true" : "false")
pyjson(io::IO, x::Integer, level::Integer=0) = print(io, x)
pyjson(io::IO, ::Nothing, level::Integer=0) = print(io, "null")
function pyjson(io::IO, x::AbstractFloat, level::Integer=0)
    isfinite(x) || error("simulation.json cannot hold $x")
    s = string(Float64(x))                      # shortest repr, as Python's; exponents differ in form
    m = match(r"^(-?\d+(?:\.\d+)?)e(-?)(\d+)$", s)
    if m !== nothing                            # 1.0e-5 -> 1e-05
        mant = endswith(m[1], ".0") ? m[1][1:end-2] : m[1]
        s = "$(mant)e$(m[2] == "-" ? "-" : "+")$(lpad(m[3], 2, '0'))"
    end
    print(io, s)
end
function pyjson(io::IO, x::AbstractString, level::Integer=0)
    print(io, '"')
    for c in x
        if c == '"' || c == '\\'
            print(io, '\\', c)
        elseif c == '\n'
            print(io, "\\n")
        elseif c == '\t'
            print(io, "\\t")
        elseif c < ' ' || c > '~'               # ensure_ascii, as Python's default
            for u in transcode(UInt16, string(c))
                print(io, "\\u", string(u; base=16, pad=4))
            end
        else
            print(io, c)
        end
    end
    print(io, '"')
end

"""Write `x` to `path` as Python's json.dumps(x, indent=2) does (with no newline at the end)."""
write_pyjson(path::AbstractString, x) = open(io -> pyjson(io, x), path, "w")
