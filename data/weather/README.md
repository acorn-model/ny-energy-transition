# data/weather

`alpha_2007_2013.csv` holds the wind-shear exponents with which `workflow/weather/tgw.jl` estimates the 100 m wind
from TGW's 10 m wind: the 100 m wind is the 10 m wind times 10^alpha. Its columns are month (1-12), hour (0-23, the
hour of TGW's time stamps, which are in UTC), zone (a NYISO zone) and alpha.

The file is acorn-julia's `data/wind/models/tgw_stability_coefficients_2007-2013_every5.csv`
(https://github.com/srikrishnan-lab/acorn-julia, at commit 5276057), copied unchanged. acorn-julia's notebook
`scripts/03_gen_modeling/wind.ipynb` fits it with `get_stability_coefficients` (in `src/python/wind_utils.py`): for
each month, hour and zone, the exponent between 0.01 and 1 that minimizes the root-mean-square difference between
TGW's 10 m wind times 10^alpha and the 100 m wind of NREL's WIND Toolkit, over 2007-2013, at every fifth WIND Toolkit
site that acorn-julia had downloaded. The table has no exponents for zones H and I; `tgw.jl` gives them zone G's.

acorn-julia is licensed under GPL-3.0. The table is released here under this repository's MIT license, as decided on
13 December 2026 for the Srikrishnan lab, which maintains acorn-julia; David Lafferty added the table to acorn-julia.
