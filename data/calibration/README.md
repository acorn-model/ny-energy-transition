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
losses. It includes TGW's bias in global horizontal irradiance (GHI), which "TGW's irradiance at ground stations" puts
at 19-26%.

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

## Epsilon against an irradiance scale for PV

RenewableCF's `fit_pv` offers a second calibration for PV (the one used until 14 December 2026): one scale for each
region on TGW's GHI, applied before the PV model and chosen so that the simulated generation matches EIA-923's summed
over the fit years. Fitted to the same plant-years as epsilon, it is 0.770 for ISONE and 0.794 for PJM; NYIS has no
EIA-930 solar to compare with, so it was not fitted there. The first check below compares the two methods' hourly shapes
with EIA-930's; the second compares TGW's GHI with ground measurements. The workflow runs neither check. Their scripts
are in `workflow/calibration/checks/`. `eia930_demand.jl` writes EIA-930's hourly demand of ISNE and PJM.
`pv_methods.jl` writes the two tables of "Hourly shape", the fleets' highest capacity factors, and the hourly series
from which the winter-to-summer ratios and the dates and daylight means of ISONE's winter peak hours are taken.
`ground_ghi.jl` writes the station table of "TGW's irradiance at ground stations" and the section's other station
numbers, except the precipitation and temperatures of January 2019, which come from the same USCRN files.
`figures/calibration/plot_pv_methods.jl` draws `figures/calibration/pv_shape.png` from `pv_methods.jl`'s diurnal table.
Each script's header gives its command, inputs and outputs.

The irradiance scale matches EIA-930's hourly solar slightly better on most measures. Both methods share larger errors,
which follow the pattern of TGW's irradiance error at ground stations: 19-26% above the measurements, more in cloudy
hours and in winter.

### Hourly shape

For ISONE and PJM, the simulated output of every modeled utility PV generator online (the fleet of `solar_lag.csv`) is
compared with EIA-930's hourly solar from July 2018 to December 2019 (13,171 and 11,463 hours; EIA-930 has no solar for
NYIS). Each simulated hour is the mean of TGW's values at the hour's two ends. PJM's values are taken as the hour that
starts at their time stamp, following the one-hour offset of PJM's solar in "Timing". EIA-930's solar is only part of
each fleet: in 2019 it was 14% of EIA-923's utility PV in ISONE and 51% in PJM. Each series is therefore divided by its
own mean over these hours, and only shapes are compared. Divided by its mean, the epsilon series is the uncalibrated
series. The ISONE comparison rests on a small part of the fleet, whose plants may differ from the rest in location,
tracking or size.

Correlation and root-mean-square error with EIA-930, and quantiles, of the hourly output over its mean:

| Region | Series | Correlation | RMSE | 50% | 90% | 95% | 99% | 99.9% |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| ISONE | EIA-930 | | | 0.14 | 3.56 | 4.48 | 5.80 | 6.62 |
| ISONE | epsilon | 0.911 | 0.631 | 0.05 | 3.54 | 4.04 | 4.61 | 4.75 |
| ISONE | irradiance scale | 0.915 | 0.620 | 0.04 | 3.51 | 4.12 | 4.92 | 5.37 |
| PJM | EIA-930 | | | 0.10 | 3.50 | 4.06 | 4.62 | 4.92 |
| PJM | epsilon | 0.959 | 0.402 | 0.06 | 3.22 | 3.61 | 3.99 | 4.14 |
| PJM | irradiance scale | 0.962 | 0.385 | 0.05 | 3.29 | 3.77 | 4.30 | 4.62 |

The irradiance scale correlates slightly better with EIA-930, has a 2-4% smaller root-mean-square error, and its
quantiles from 95% up are closer. In the brightest hours it lowers the output less: the fleet's highest hourly capacity
factor is 0.87 (ISONE) and 0.88 (PJM) with the irradiance scale, against 0.75 and 0.76 with epsilon, which multiplies
output that the inverters already limit. EIA-930 gives no capacity behind its solar, so these capacity factors cannot be
checked. Both methods share larger errors (`figures/calibration/pv_shape.png`): their upper tail is too low, and their
winter output is too high against their summer output. Mean output in December-February over mean output in June-August
is 0.40 for ISONE and 0.41 for PJM in EIA-930, against 0.63 and 0.53 with epsilon and 0.56 and 0.49 with the irradiance
scale. In winter the overestimate, relative to EIA-930, is largest in the morning and late afternoon. EIA-930 also
reports small values at night (1-6% of its mean), which raise its median (0.14 and 0.10) above the simulated ones
(0.04-0.06).

Mean output over its mean for July 2018 to December 2019, in each season's hours of highest demand (the balancing
authority's EIA-930 demand, as `eia930_demand.jl` writes it, paired with its solar by the same time stamp):

| Region | Season | Demand hours | Hours | EIA-930 | Epsilon | Irradiance scale |
| --- | --- | --- | --- | --- | --- | --- |
| ISONE | June-August | top 1% | 37 | 1.81 | 1.79 | 1.82 |
| ISONE | June-August | top 10% | 370 | 2.04 | 1.96 | 2.03 |
| ISONE | December-February | top 1% | 29 | 0.21 | 0.99 | 0.91 |
| ISONE | December-February | top 10% | 290 | 0.17 | 0.53 | 0.49 |
| PJM | June-August | top 1% | 25 | 2.52 | 2.10 | 2.13 |
| PJM | June-August | top 10% | 243 | 2.28 | 1.99 | 2.03 |
| PJM | December-February | top 1% | 29 | 0.97 | 1.09 | 1.05 |
| PJM | December-February | top 10% | 290 | 0.88 | 1.02 | 0.97 |

The irradiance scale is closer in all eight rows, by 0.02-0.08. In PJM's summer peaks both give about 2.1 where EIA-930
gives 2.5. In ISONE's winter peaks both give about 1 where EIA-930 gives 0.21. Eighteen of those 29 hours fall on 21 and
22 January 2019 (EST). On 20 January (UTC), the USCRN stations below at Durham, Kingston and Millbrook had 20-65 mm of
precipitation (all of it below 0 °C at Durham and Millbrook, nearly all above at Kingston), and on 21-22 January their
temperatures were near -15 °C. In the 12 of the 29 hours with the sun up (10 on 21-22 January, 2 on 31 January),
EIA-930's solar averages 0.52, against 2.2 with the irradiance scale and 2.4 with epsilon, consistent with snow or ice
on the panels, which neither method models. The top 1% rows rest on 25-37 hours from five to nine days each. PJM's rows
also depend on the pairing of demand and solar: if PJM stamps its demand at the end of the hour but its solar at the
start, as "Timing" suggests for the solar, each solar hour goes with the demand stamped an hour later, and PJM's top 1%
rows become 3.05 (EIA-930), 2.56 (epsilon) and 2.64 (irradiance scale) in summer and 0.61, 0.78 and 0.73 in winter. The
methods then compare as before.

### TGW's irradiance at ground stations

TGW's GHI (WRF's SWDOWN) at the extracted cell nearest each of seven ground stations is compared with the station's
measurements over 2012-2019. Six stations are in NOAA's US Climate Reference Network (USCRN; Diamond et al. 2013,
https://doi.org/10.1175/BAMS-D-12-00170.1), whose hourly means are used where USCRN's quality flag is 0. The seventh is
NOAA's SURFRAD station at Penn State (Augustine et al. 2000,
https://doi.org/10.1175/1520-0477(2000)081<2341:SANSRB>2.3.CO;2), whose broadband pyranometer, run to the Baseline
Surface Radiation Network's standards, is a check on USCRN's silicon pyranometers; only its monthly means are used (95
of 96 months, those with at least 90% of their minutes). SURFRAD's hourly data, and those of NOAA's SOLRAD station at
Sterling, Virginia, come as one file a day and were not downloaded. TGW's value for an hour is the mean of its
instantaneous values at the hour's two ends: at every USCRN station this mean correlates better with the measured hourly
mean (0.916-0.934) than either end alone. An hour is clear if its GHI is at least 0.8 of Haurwitz's (1945,
https://doi.org/10.1175/1520-0469(1945)002<0154:IIRTCA>2.0.CO;2) clear-sky GHI at the middle of the hour, with the sun
at least 8.6° above the horizon.

| Station | Region | Distance to cell (km) | TGW / measured | Yearly range | June-August | December-February | Clear in both | Clear hours, measured | Clear hours, TGW |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Durham, NH | ISONE | 32.8 | 1.19 | 1.16-1.23 | 1.14 | 1.32 | 1.06 | 46% | 66% |
| Kingston, RI | ISONE | 3.5 | 1.19 | 1.15-1.22 | 1.15 | 1.30 | 1.07 | 47% | 66% |
| Ithaca, NY | NYIS | 5.8 | 1.26 | 1.21-1.31 | 1.19 | 1.50 | 1.07 | 35% | 60% |
| Millbrook, NY | NYIS | 11.2 | 1.24 | 1.17-1.34 | 1.16 | 1.41 | 1.07 | 42% | 67% |
| Avondale, PA | PJM | 5.6 | 1.22 | 1.19-1.26 | 1.17 | 1.35 | 1.07 | 44% | 68% |
| Charlottesville, VA | PJM | 27.2 | 1.20 | 1.17-1.25 | 1.19 | 1.27 | 1.07 | 46% | 67% |
| Penn State, PA (SURFRAD) | PJM | 12.4 | 1.22 | 1.19-1.24 | 1.17 | 1.38 | | | |

TGW / measured is TGW's sum over the station's, over all hours with a measurement (months at Penn State), and then by
year and by season. Clear in both is the same ratio over the hours clear at the station and in TGW. The last two columns
are the shares of daytime hours that are clear.

Over 2012-2019, TGW's GHI is 19-26% above the measured at the six USCRN stations and 22% above at Penn State, and it is
above the measured in every year at every station (by 15-34%). The bias in TGW's irradiance thus accounts for most of
the PV bias: over 2012-2018 the uncalibrated PV is 1.30 (NYIS), 1.33 (ISONE) and 1.29 (PJM) times EIA-923's generation,
and the irradiance scale's 0.770 and 0.794 correspond to TGW's GHI being 30% and 26% too high. Divided by the stations'
GHI ratios in its region, the uncalibrated PV is still 3-12% above EIA-923's. That remainder can come from plant losses
beyond PVWatts' 14%; from TGW's excess of clear hours, which raises the irradiance on tilted and tracking panels by more
than it raises GHI; or from a GHI bias at the plants that differs from the stations'. These checks do not separate them.

TGW's bias differs between clear and cloudy hours and between seasons. In the hours clear at the station and in TGW, TGW
is 6-7% high; in the hours that are cloudy at a station, it is 52-60% high. TGW is clear in 60-68% of daytime hours,
against 35-47% at the stations, and its excess is larger in winter (27-50%) than in summer (14-19%). A single factor of
0.75-0.79, on the irradiance or on the output, lowers TGW's clear hours by 21-25% when they are only 6-7% high, and
leaves its winter output too high against its summer output: the two errors that both methods show in "Hourly shape".

USCRN's hourly files (https://www.ncei.noaa.gov/pub/data/uscrn/products/hourly02/) and SURFRAD's monthly means
(https://gml.noaa.gov/aftp/data/radiation/surfrad/averages/) were downloaded on 15 December 2026. SHA-256 of each
station's eight yearly files (2012-2019), concatenated in order:

| Station | Files | SHA-256 |
| --- | --- | --- |
| Durham, NH | `CRNH0203-<year>-NH_Durham_2_N.txt` | `9d84a712d8ff50885c2188082ab2e5833d3f434fd2f034df3a05a208474c807d` |
| Kingston, RI | `CRNH0203-<year>-RI_Kingston_1_W.txt` | `d61005c04d6b96985d001a81399963f99cee830566d9ccd2c10a251c4b2a199f` |
| Ithaca, NY | `CRNH0203-<year>-NY_Ithaca_13_E.txt` | `6e2e941dc9de227bbe33fed8bfae1ed66d9bfa59e6da5283a1f76a4d3f92719a` |
| Millbrook, NY | `CRNH0203-<year>-NY_Millbrook_3_W.txt` | `6b6b955936710c86264524084bdf2859a454de677ba3dd7d709dc26561afeb5a` |
| Avondale, PA | `CRNH0203-<year>-PA_Avondale_2_N.txt` | `c3d2f14335ced7d82bbba16224118bd84535e06df7689163c4dcee8e6b21fe13` |
| Charlottesville, VA | `CRNH0203-<year>-VA_Charlottesville_2_SSE.txt` | `4c721eeb3fc3fc792863e2e6904337c25e10a6c465752f7de3cffff9ecb689d1` |
| Penn State, PA | `psu<yy>ave.dat` | `bb49172723fbd57d6c5c2c27e7d169e1043208671ab932dc356f5aeea885eaed` |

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
