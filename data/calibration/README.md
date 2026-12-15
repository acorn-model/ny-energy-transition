# data/calibration

This folder holds the inputs and results of the calibration of the wind and solar capacity factors that
`workflow/weather/cf_runs.jl` and `cf_neighbors.jl` compute from TGW's hourly weather: the site table, the calibration
terms and the tables of their checks. `workflow/README.md` gives the commands that write these files, and each script's
header describes its inputs and outputs.

| File | Contents | Written by |
| --- | --- | --- |
| `eia860_sites_2019.csv` | the 1,460 EIA-860 wind and solar generators of NYISO, ISO-NE and PJM operable in 2019 or retired from 2015 on (retirements from 2012 on add none) | `workflow/calibration/eia860_sites.jl` |
| `terms_tgw.csv` | the calibration terms by region and kind | `workflow/calibration/calibrate.jl` |
| `checks/` | the tables of the calibration's checks | `workflow/calibration/calibrate.jl` |

The observed generation comes from EIA-923 (monthly, by plant, 2012-2019), NYISO's real-time fuel mix (hourly means,
2016-2019) and EIA-930 (hourly, by balancing authority, from July 2018). The top-level `README.md` lists the sources;
the downloads are not archived (see "Reproducing" below). The weather is TGW's historical experiment (Jones et al.,
2022, https://doi.org/10.57931/1885756) at the extracted cell nearest each generator, 2012-2019.

## Method

For each region (NYIS, ISONE, PJM) and kind, `calibrate.jl` fits the bias epsilon, the observed over the uncalibrated
generation, to EIA-923's annual generation in the plant-years of 2012-2018 in which all of a plant's generators were
online for the whole year and EIA-923's twelve months are not all zero:

- Onshore wind follows Staffell and Pfenninger (2016, https://doi.org/10.1016/j.energy.2016.08.068), with RenewableCF's
  `fit_wind` and `calibrate_wind`. Each generator gets the IEC class composite power curve of its design wind speed
  (EIA-860's average annual wind speed at the site). The 100 m wind comes from acorn-julia's shear profile
  (`workflow/weather/tgw.jl`), with the exponents of the NYISO zone of the least-cost run's nearest New York wind or
  utility PV unit, and RenewableCF's 1/7 power law extrapolates it to the generator's hub height. `fit_wind` with
  `method = :energy` gives epsilon. `calibrate_wind` then gives each wind site the speed scale 0.6 epsilon + 0.2
  (Staffell and Pfenninger's eq. 6) and its own speed offset: the one for which the site's generation over 2012-2019 is
  epsilon times its uncalibrated generation.
- Utility PV follows Pfenninger and Staffell (2016, https://doi.org/10.1016/j.energy.2016.08.060, section 3.4), who
  multiply simulated PV output by one correction factor: the calibrated generation is epsilon times the uncalibrated.
  Their factor is one for Europe, from the mean bias of individual sites' capacity factors; here it is fitted for each
  region. Each generator keeps its tracking, tilt, azimuth and DC-to-AC ratio from EIA-860, with the replacements that
  `calibrate.jl`'s header lists (for example, every single-axis tracker gets a north-south axis).

2019 is held out: the fits use none of its observed generation, and its simulated generation is compared with EIA-923's.
Its weather is part of the 2012-2019 record over which each site's offset is found. The hourly checks compare the
simulated generation of each region's wind fleet with NYISO's statewide wind for NYIS (2016-2019) and with EIA-930's for
ISONE and PJM (July 2018 to December 2019). They keep the NYISO hours with at least twelve values and drop the EIA-930
hours that EIA imputed. In 2,069 of the 35,059 NYISO hours there are 13-23 values: the extra ones fall between the
five-minute marks (for example at 04:53 and 04:54) and are not repeated time stamps. In 87 of these hours only eleven
values fall on the marks. Leaving the extra values out would change those hours' means by a median of 2 MW (at most 54
MW), against NYISO's mean wind of 474 MW over 2016-2019, so they are kept.

`cf_runs.jl` and `cf_neighbors.jl` apply the terms with `--terms data/calibration/terms_tgw.csv`. Each wind series gets
its region's speed scale and its own offset, found once over the 2012-2019 historical weather at its cell and held fixed
for every climate and weather year. Each PV series, utility or distributed, is its region's epsilon times its
uncalibrated series.

## Terms

`terms_tgw.csv`, fitted on 2012-2018:

| Region | Kind | epsilon | eq6_speed_scale | Plants | Plant-years |
| --- | --- | --- | --- | --- | --- |
| NYIS | onshore_wind | 0.629 | 0.577 | 24 | 148 |
| ISONE | onshore_wind | 0.704 | 0.622 | 54 | 257 |
| PJM | onshore_wind | 0.754 | 0.652 | 88 | 502 |
| NYIS | utility_pv | 0.769 | | 56 | 150 |
| ISONE | utility_pv | 0.752 | | 313 | 956 |
| PJM | utility_pv | 0.775 | | 398 | 1,555 |

The file's other rows (offshore wind, distributed PV and IESO) copy these (see "Assumptions"). `eq6_speed_scale` is for
information: `tgw.jl` doesn't read it, and `calibrate_wind` computes the same scale from epsilon and pairs it with each
site's own offset.

RenewableCF's default wind sites have no losses (`losses = 0`: no availability, wake or curtailment losses), so epsilon
includes them. Its PV model has PVWatts' 14% system losses, so the PV epsilon of 0.75-0.78 is the bias left after those
losses. It includes any bias in TGW's surface shortwave, which no check here compares with measured irradiance.

## Checks

### Verification targets

These three targets were set before the fits were run:

| Target | Result | Met |
| --- | --- | --- |
| Fitted epsilon within 0.5-1.5 | wind 0.629-0.754, PV 0.752-0.775 | yes |
| 2019 (held out) within about 5% of EIA-923 in each region | wind: NYIS -0.6%, ISONE -2.7%, PJM -3.5%; PV: NYIS +2.1%, ISONE +1.8%, PJM +1.0% | yes |
| Hourly correlation with NYISO's wind no lower than before calibration | 0.884 uncalibrated, 0.890 calibrated (2016-2019, 34,514 hours) | yes; 2019 alone fell, from 0.892 to 0.886 |

Without calibration, the simulated 2019 generation was 27-56% above EIA-923's for wind and 30-35% above for PV.

The yearly epsilon (`annual.csv`) varies around the fitted value: 0.60-0.66 for NYIS wind, 0.57-0.75 for ISONE wind,
0.71-0.79 for PJM wind and 0.73-0.83 for PV. ISONE's wind epsilon rose from 0.57 in 2012 to 0.75 in 2015, and PJM's from
0.71 in 2012 to 0.79 in 2016. PJM's yearly epsilon since 2016 (0.767-0.785, and 0.785 in 2019) is above the fitted
0.754, so its 2019 wind comes out 3.5% low.

### Hourly wind

| Region | Observed | Hours | Correlation, uncalibrated | Correlation, calibrated | RMSE, uncalibrated (MW) | RMSE, calibrated (MW) |
| --- | --- | --- | --- | --- | --- | --- |
| NYIS | NYISO, 2016-2019 | 34,514 | 0.884 | 0.890 | 349 | 180 |
| ISONE | EIA-930, 2018-07 to 2019-12 | 13,171 | 0.853 | 0.836 | 225 | 153 |
| PJM | EIA-930, 2018-07 to 2019-12 | 11,464 | 0.812 | 0.815 | 1,389 | 1,040 |

By year, NYIS's correlation rose with calibration in 2016-2018 and fell in 2019. ISONE's fell in both of its years.

Calibration brings the mean capacity factor close to the observed in all three regions, and the seasonal cycle and most
quantiles closer (`wind_shape.png`, `wind_quantiles.png`). In ISONE they remain well apart: the calibrated January
capacity factor is 0.41 against 0.33 observed, and the 99th percentile 0.84 against 0.71.

The calibration (one speed scale and one offset per site, the same in every hour) leaves the diurnal cycle out of phase.
In all three regions the observed wind is lowest in the hour ending 10:00 or 11:00 EST and highest in the hour ending
22:00 or 23:00. The calibrated wind in NYIS is highest at 01:00 and lowest at 13:00, two to three hours after the
observed. In ISONE and PJM it stays high from midnight through 09:00 (within 0.02 of its maximum in ISONE and 0.006 in
PJM), through the hours in which the observed wind is lowest, and is lowest at 20:00.

### Timing

`lag.csv` and `solar_lag.csv` give the correlation of the observed hour ending at t with TGW at t + k, for shifts k from
-6 to 6 h (`lag.png`). An hourly mean over the hour ending at t is centered on t - 0.5 h, and TGW's values are
instantaneous at their time stamps, so for a simulation with the right timing the correlation peaks at k of about -0.5
h. The peaks below are the vertices of a parabola through the three highest correlations of the uncalibrated series.

- Solar generation tests the time stamps, since its timing follows the sun. The correlation with ISONE's EIA-930 solar
  peaks at k = -0.6 h (0.901 at k = -1), so TGW's UTC time stamps are correct. With PJM's it peaks at k = +0.5 h (0.947
  at k = 0), about an hour later, as if PJM's EIA-930 values were stamped at the start of their hour rather than the
  end.
- The correlation with the wind peaks at k = +0.7 h in NYIS (0.887 at k = +1, against 0.884 at 0), +0.4 h in ISONE
  (0.853 at k = 0) and +2.4 h in PJM (0.841 at k = +2, against 0.812 at 0); the calibrated series peak at +0.8, +0.2 and
  +2.4 h. Against -0.5 h, or +0.5 h for PJM's time stamps, TGW's wind is about 1.2 h late in NYIS, 0.9 h in ISONE and
  1.9 h in PJM. The lagged correlation does not separate weather that arrives late from a diurnal cycle that is out of
  phase (see "Hourly wind"). `cf_runs.jl` and `cf_neighbors.jl` do not shift the series.

### Least squares against eq. 6

`least_squares.csv` compares two fits to the same hourly generation: one speed scale a and offset b for each region's
fleet by least squares, and eq. 6's a = 0.6 epsilon + 0.2 with an offset for each site. Eq. 6's a here comes from the
epsilon of the hourly series (0.636 NYIS, 0.719 ISONE, 0.767 PJM), not from the annual fit.

| Region | a, least squares | b, least squares (m/s) | a, eq. 6 | RMSE, least squares (MW) | RMSE, eq. 6 (MW) | Correlation, least squares | Correlation, eq. 6 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| NYIS | 0.627 | 1.07 | 0.581 | 178.7 | 179.3 | 0.892 | 0.891 |
| ISONE | 0.475 | 2.56 | 0.632 | 147.4 | 153.6 | 0.832 | 0.837 |
| PJM | 0.596 | 1.82 | 0.660 | 1,034 | 1,039 | 0.815 | 0.816 |

In NYIS and PJM the two fits give nearly the same RMSE. In ISONE, least squares pairs a much lower scale with a higher
offset (a = 0.475 and b = 2.56 m/s, against eq. 6's 0.632 and a mean offset of 1.23 m/s); it lowers the RMSE by 4% but
also lowers the correlation, from 0.837 to 0.832. Eq. 6, which Staffell and Pfenninger defined for European countries'
wind fleets, may not hold for TGW's wind in ISONE.

### The series of `cf_runs.jl` and `cf_neighbors.jl`

With the least-cost run's sites and the 2019 weather, `cf_runs.jl`'s calibrated wind series were 0.63-0.65 times the
uncalibrated ones (0.63 offshore), and `cf_neighbors.jl`'s regional means 0.64 (IESO), 0.71 (ISONE) and 0.76 (PJM)
times, close to each region's epsilon. Each PV series, utility or distributed, was its region's epsilon times the
uncalibrated series.

### Files and figures

In `checks/`, capacity factors are generation over the EIA-860 capacity online, and MWh are annual totals:

- `plant_years.csv`: each fitted (2012-2018) or held-out (2019) plant-year's observed, uncalibrated and calibrated MWh.
- `annual.csv`: the same summed by region, kind and year, with each year's epsilon and calibrated over observed.
- `hourly.csv`: by region and year (year 0 for all years), hours, mean capacity factors, epsilon, correlation and
  root-mean-square error (MW), uncalibrated and calibrated.
- `diurnal.csv`, `seasonal.csv`: mean capacity factor by hour of the day (Eastern Standard Time, hour ending) and by
  month (UTC).
- `quantiles.csv`: quantiles of the hourly capacity factor.
- `lag.csv`, `solar_lag.csv`: correlation of the observed wind or solar at t with the simulated at t + k, for k from -6
  to 6 hours.
- `least_squares.csv`: the least-squares fit against eq. 6, as above.

`figures/calibration/plot_checks.jl` draws these into `figures/calibration/`: `epsilon_by_year.png` (each year's
epsilon), `holdout.png` (2019, simulated over observed), `wind_shape.png` (by hour and by month), `wind_quantiles.png`
and `lag.png`.

## Assumptions

- IESO takes NYIS's terms for every kind: EIA-860 and EIA-923 cover no Ontario plants.
- Offshore wind takes its region's onshore wind terms. Block Island (30 MW) is the only offshore plant observed.
  Staffell and Pfenninger's offshore bias, 1.16 times the onshore (their eq. 3), is not applied; with it, offshore
  epsilon would be 0.73 (NYIS), 0.82 (ISONE) and 0.87 (PJM). The site table lists Block Island as onshore_wind
  (`eia860_sites.jl` doesn't tell offshore wind apart); `calibrate.jl` finds it by its EIA-923 prime mover, WS, leaves
  it out of the fits and keeps it in the hourly fleet.
- Distributed PV takes its region's utility PV epsilon: EIA-923 has no plant-level generation for it, so its bias is
  assumed to equal that of the region's utility plants.
- Every generator, in ISONE and PJM as well, takes the shear exponents of a NYISO zone (that of the least-cost run's
  nearest New York wind or utility PV unit): acorn-julia's exponents cover only NYISO's zones.
- The fits use IEC class composite power curves at EIA-860's hub heights, while `cf_runs.jl` and `cf_neighbors.jl` use
  RenewableCF's default turbines (NREL's 2020 ATB 5.5 MW reference turbine onshore, 15 MW offshore). We assume that the
  bias fitted with the IEC curves holds for the default turbines.
- Each wind generator's IEC class comes from its design wind speed (class III up to 7.5 m/s, II up to 8.5 m/s, I above).
  EIA-860 also reports a wind quality class, which is not used. Holiday Hill Community Wind (ISONE, 5 MW) has neither a
  hub height nor a design wind speed and is left out.
- A plant-year is used only if EIA-923 has all twelve months and every one of the plant's generators was online for the
  whole year by EIA-860's operating and retirement months. EIA-923's months are local; the simulated years are UTC
  years.
- A plant-year whose twelve months are all zero is taken as a missing report and left out of the fit and the hold-out.
  In PV it leaves out 17 fitted plant-years (10 in ISONE, 7 in PJM) and 3 held-out ones (PJM); in wind, 3 fitted (PJM)
  and 3 held-out (2 in PJM, 1 in ISONE). Without the rule, ISONE's PV epsilon would be 0.745 and PJM's 0.774; the other
  terms are the same to three figures. No plant-year is screened by its ratio of observed to simulated generation.
- The terms are those fitted on 2012-2018. They were not refitted on 2012-2019 after the hold-out check.

## Reproducing

`calibrate.jl` with its defaults wrote `terms_tgw.csv` and `checks/` in about 5 minutes, with a peak memory of 3.6 GB,
on a laptop. Its three observed inputs, written by the downloaders in December 2026, had these SHA-256 sums:

| Input | SHA-256 |
| --- | --- |
| `eia923.jl`'s 2012-2019 table | `6002a915e43dac530619f226dce5fa2aaab022be1d89ef5cc2f2653759915376` |
| `nyiso_fuel_mix.jl`'s 2016-2019 table | `cb0dab0fc5662e57eaa8f4ca1a69a939f0ad245df2f07a7b11ddaa0705ad4152` |
| `eia930.jl`'s July 2018 to December 2019 table | `19be699a5d617b84aab57ff02021ceb75b2a5c5ce6dc00df6eceaa53c4d4f2ec` |

EIA revises its files, so a later download can differ.
