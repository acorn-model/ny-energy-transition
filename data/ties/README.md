# data/ties

The study models Hydro-Québec's trade with New York and New England as four ties, and with Ontario as a fifth. ACORN,
the study's hourly model of New York's grid, follows a fixed hourly schedule of each (`tie_schedule_<year>.csv`, read
with its option `scheduled_ties: true`). This folder holds the data and the fitted models behind the schedules.
`workflow/ties/hq_schedule.jl` writes them for each weather year, with the settings of `study.toml`'s `[hq]`. Flows are
in MW and positive out of Québec, so a negative flow is an export to Québec.

In the study's main runs, ACORN may cut a scheduled export when that avoids enough unserved load in New York or a
neighboring region (`cut_scheduled_exports`).

| Tie | ACORN's name | Energy by default |
| --- | --- | --- |
| Zone D, at Châteauguay and Cedars | `Source_HQ_D_48` | follows Québec's water: -4.7 TWh in a normal year, and never set below -6.6 TWh |
| Zone J, the Champlain Hudson Power Express (CHPE) | `Source_HQ_J_81` | its contract's 10.4 TWh, less cuts on cold days |
| New England's lines in service before 2026 (Phase II and Highgate) | `Source_HQ_NE_35` | follows Québec's water: 3.7 TWh in a normal year |
| New England Clean Energy Connect (NECEC), opened in January 2026 | `Source_HQ_NECEC_35` | its contract's 9.45 TWh, less cuts on cold days |
| Ontario, all its ties with Québec together | `Source_HQ_ON_103` | follows Québec's water: -1.4 TWh in a normal year |

| File | Holds | Written by |
| --- | --- | --- |
| `quebec_water.csv` | each year's inflow to Québec's hydropower, as a deviation from the mean, 1943-2025 | by hand, from the sources below |
| `quebec_runoff.csv` | TGW's yearly runoff over the basins of Hydro-Québec's large reservoirs, 1980-2019 and four climates of 2020-2059 | `workflow/ties/tgw_runoff.py` |
| `quebec_storage.csv` | the energy stored on 1 January, 2007-2025 | by hand, from the sources below |
| `quebec_trade.csv` | Québec's generation and use, and its net flows to New York and New England, 2016-2025 | `workflow/ties/fit_new_england_schedule.py` |
| `hq_water.toml` | the release rule, the levels at normal water and the energy of TGW's runoff | `workflow/ties/fit_hq_water.jl` |
| `hq_schedule.toml` | the shapes of zone D's flow and CHPE's, and the cuts on cold days | `workflow/ties/fit_hq_schedule.py` |
| `new_england_schedule.toml` | the shapes of the flow on New England's older lines | `workflow/ties/fit_new_england_schedule.py` |
| `ontario_schedule.toml` | the shapes of Ontario's flow and its level at normal water | `workflow/ties/fit_ontario_schedule.py` |

## Wet and dry years

Hydro-Québec sells more in wet years and less in dry ones. From 2016 to 2022, its reservoirs held more than normal
(127-155 TWh on 1 January, against 113.5 TWh), and its net sales to New York and New England averaged 24.5 TWh a year.
Inflow fell well below normal in 2023, and in 2025 the two regions together sent Québec 2.0 TWh. The schedules set each
weather year's exports from its own water, down to a lowest level for zone D.

### The release rule

A year's inflow deviation is its inflow less the long-run mean, in TWh. The energy that Hydro-Québec releases beyond a
normal year's, the release anomaly, is that deviation less the change in storage over the year. Reservoirs spread a dry
year over several, so the anomaly depends on the energy already stored:

```
anomaly = 0.351 deviation + 0.374 (storage on 1 January - 113.5 TWh)
```

`fit_hq_water.jl` fits the rule by least squares to the 18 years with both records, 2007-2024. The coefficients'
standard errors are 0.08 and 0.09, R² is 0.72, and the residuals' standard deviation is 6.6 TWh. Leaving out one year
at a time moves the first coefficient between 0.26 and 0.40, and the second between 0.31 and 0.42.

`hq_schedule.jl` applies the rule from 1943 on, starting at normal storage. In 2007-2025, the simulated storage has a
correlation of 0.93 with the recorded one. Over 1943-2025 it stays between 62 and 171 TWh, within the reservoirs'
capacity (178.9 TWh in January 2022). In 1982-2019, the anomaly ranges from -20 TWh (1989 and 1991) to 17 TWh (1983).

A historical weather year takes its own water. The future climates of TGW, the study's weather dataset, repeat the
weather of 1980-2019 with warming added. Each future year takes the water of the historical year whose weather it
repeats: 2022 takes that of 1982. By default, the schedules leave out any effect of warming on runoff.

### Warming and runoff

With `[hq] runoff_change = "tgw"`, the schedules add to a future year's water the change in TGW's runoff since the
historical year whose weather it repeats:

```
deviation = historical year's deviation + 0.364 TWh/mm (runoff - historical year's runoff)
```

The runoff is TGW's surface and underground runoff over the calendar year, averaged over the basins of La Grande, the
Eastmain, the Rupert, the Caniapiscau, the Manicouagan, the Outardes and the Betsiamites. These rivers feed most of
Hydro-Québec's large reservoirs. Churchill Falls lies outside TGW's map. We left out the Saint-Maurice, the Outaouais
and the Romaine, whose runoff follows the recorded inflow less closely.

Over 1980-2019, TGW's runoff and the recorded inflow have a correlation of 0.89. A line fitted to the other years
predicts each year's inflow with a root-mean-square error of 7.7 TWh, against a standard deviation of 16.6 TWh. That
line's slope is 0.197 TWh/mm, not the option's 0.364, because TGW's runoff varies by 12% from year to year and the
recorded inflow by 7.5%.

The table gives the mean change in runoff and inflow over the 38 weather years, and each tie's mean flow with the option
on:

| Climate | More runoff | More inflow | Zone D's mean flow | New England's older lines | Ontario |
| --- | --- | --- | --- | --- | --- |
| 1982-2019 | | | -4.4 TWh | 2.8 TWh | -2.5 TWh |
| `rcp45cooler` | 6.5% | 14.4 TWh | 0.8 TWh | 7.0 TWh | 3.2 TWh |
| `rcp45hotter` | 8.8% | 19.5 TWh | 3.4 TWh | 8.7 TWh | 5.5 TWh |
| `rcp85cooler` | 6.8% | 15.2 TWh | 1.4 TWh | 7.4 TWh | 3.7 TWh |
| `rcp85hotter` | 12.0% | 26.7 TWh | 5.6 TWh | 10.3 TWh | 7.7 TWh |

These gains are upper estimates, for two reasons:

- The option assumes that inflow changes by the same percentage as runoff: 0.364 TWh/mm is the mean inflow (222.4 TWh a
  year) over the mean runoff (612 mm). The fitted slope would give about half the gain. For a single year, the factor
  overstates the change even if the mean gain is right.
- Québec would probably use some of a lasting gain itself, or plan less new supply. The schedules raise these exports by
  slightly more than the gain, because the shares add up to 1.15, and leave out the growth in Québec's demand and
  supply.

The option is therefore off by default. It is for testing how much the results depend on Québec's runoff.

### Each market's share

Over 2016-2025, each region's yearly net flow from Québec follows Québec's generation less its use. The slope is the
region's share of a change in Québec's surplus: 0.47 for New York (standard error 0.03, R² 0.97) and 0.30 for New
England (0.02, R² 0.96). Ontario's share is 0.38 (below). The three add up to more than 1, because trade with Labrador
and New Brunswick moves the other way.

### Levels at normal water

Since 2026, two long-term contracts take energy that Québec used to sell on the older ties: CHPE's 10.4 TWh and NECEC's
9.45 TWh a year. We assume that they displace those sales in the same shares. A region's level at normal water is its
mean flow in 2016-2022, less its share of the contracts and of those years' release anomaly (13.2 TWh by the rule with
the recorded storage, standard error 2.3):

| | Mean, 2016-2022 | Share | Level at normal water | Standard error |
| --- | --- | --- | --- | --- |
| New York, zone D | 11.0 TWh | 0.47 | -4.7 TWh | 1.5 TWh |
| New England, older lines | 13.5 TWh | 0.30 | 3.7 TWh | 1.0 TWh |

The standard errors combine those of the shares and of the release anomaly. They do not cover the assumption about the
contracts.

The table compares the flows of 2023-2025, before the contracts, with those that the rule and the shares give from the
recorded water and storage. It is not an independent test, because the fits include these years:

| TWh | 2023 | 2024 | 2025 |
| --- | --- | --- | --- |
| New York, predicted | 1.2 | -4.0 | -4.7 |
| New York, observed | 2.7 | -1.4 | -4.8 |
| New England, predicted | 7.4 | 4.1 | 3.6 |
| New England, observed | 10.5 | 6.1 | 2.8 |

The first months of the contracts give a first test of the assumption. NECEC opened in January 2026 and CHPE in April.
From March to October, they delivered about 7.4 TWh, and Québec's generation less its use was 3.2 TWh higher than in the
same months of 2025. The table gives the change in the flow on the older ties between the two periods, and what two
assumptions predict. Both start from the region's share of the 3.2 TWh (1.5 TWh for New York, 0.9 for New England). The
first then subtracts the same share of the contracts' 7.4 TWh. The second subtracts all of the region's own contract:
0.9 TWh for CHPE and 6.5 for NECEC.

| TWh | Observed | Contracts displace sales in the shares above | Each contract displaces sales at its own border |
| --- | --- | --- | --- |
| New York, zone D | -0.3 | -2.0 | 0.6 |
| New England, older lines | -1.6 | -1.2 | -5.5 |

The first assumption, which we use, is much closer in New England. For zone D, the second is closer. Zone D's flow was
already near its lowest on record (below), which may have kept it from falling further. The evidence is weak: eight
months of one dry year.

Over the 12 months to October 2026, against the 12 before, zone D's flow fell by 2.2 TWh, where the two assumptions give
4.7 and 1.7. New England's fell by 5.0 TWh, where they give 2.9 and 7.7. Those months include some from before the
contracts, and New England's flow includes NECEC's until about the middle of February.

CHPE's deliveries come from NYISO's schedules. NECEC's (6.5 TWh, or 1,100 MW on average) are the difference between
Statistics Canada's monthly trade with the United States and EIA's flows, less the mean difference in 2023-2025. EIA's
flow between New England and Québec covers the older lines alone from about the middle of February 2026: it is zero in
two thirds of March's hours, which would not happen with NECEC in the total.

### Zone D's lowest level

In the driest years, the rule and New York's share give up to 14 TWh of exports from zone D to Québec. Its limits allow
8.8 TWh, which would mean 1,000 MW in every hour. Zone D has not done that over any year on record. Even in 2025, a dry
year, Québec sent it about 560 MW on average on hot afternoons (15:00-20:00 EST in July and August, on days of 25 °C or
warmer in Montréal).

We therefore set its yearly level no lower than -6.6 TWh (`[hq] zone_d_lowest_twh`). That is its lowest net flow over
any 12 months since July 2015, reached in the 12 months to 1 August 2026: EIA's flow between New York and Québec, less
NYISO's schedule for CHPE. In 16 of the 38 weather years, the rule gives larger exports than this, and zone D takes the
-6.6 TWh level. No other tie carries the difference.

This limit is an assumption from the record, not a physical limit. In the rule, 2025 was as dry as 1989 and 1991, the
driest of the weather years, but CHPE had barely started. With CHPE in full service, zone D may export up to the 8.8 TWh
that its limits allow, 250 MW more on average.

As a sensitivity, we ran the least-cost portfolios of `cp_hh` and `capnuc_noh2_j` through 1989 and 1996, two dry years,
with the lowest level at -8.8 TWh. The largest change in New York's unserved load was for `capnuc_noh2_j` in 1996, from
439 to 449 GWh, with the increase in zones A-F. The largest change in New York's CO2 was for `cp_hh` in 1989, from 9.5
to 9.8 Mt. The study keeps -6.6 TWh, the lowest on record.

New England's older lines have no lowest level. In the driest year, they send Québec 2.4 TWh.

### Limits of the method

- The rule rests on 18 years, and the shares on ten.
- In the years that both records of inflow cover, they agree to within about 1 TWh, but their reference periods differ:
  1943-2021 in the supply plan and 1943-2025 in HEC Montréal's report, whose value for 2025 is an estimate.
- For 2024, inflow, the change in storage and Québec's generation disagree by about 14 TWh, against 7 TWh or less in
  2021-2023.
- Québec's demand and supply in 2040 will differ from those of 2016-2025. The levels hold them as they were, apart from
  the two contracts.

## Zone D

In each hour, zone D's flow is

```
clamp(L + m[month] + d[season, hour] + f(T), -1000, 1500)
```

where the month, the season (December-February, March-May, June-August, September-November) and the hour of the
day are in Eastern prevailing time, and T is Montréal's mean temperature over the local day. The temperature
response f is piecewise linear, with knots at 10, 0, -10 and -20 °C below which it changes slope (days colder than
-24 °C count as -24 °C) and one at 20 °C above which it changes again.

In the fit, the level L is continuous and piecewise linear in time, with a knot at each 1 January. The model,
clipped at the limits, is fitted by least squares (SciPy's `least_squares`, with zero gradient in the hours at a
limit) to hourly flows, each the mean of at least 9 of the hour's 12 five-minute values. It leaves out periods of 24
hours or more whose flow is under 1 MW in magnitude, taken as outages. There are two shapes, each with its own month,
hour and temperature terms:

| Shape | Years fitted | Hours | R², hourly | R², daily means |
| --- | --- | --- | --- | --- |
| `surplus_2016_2022` | 2016-2022 | 58,707 | 0.33 | 0.40 |
| `recent_2023_2026` | 2023 to 16 December 2026 | 32,237 | 0.61 | 0.70 |

Before the limits apply, the 2023-2026 shape rises as days cool to -10 °C, where it is 530 MW above its value at
10 °C, and falls below that value only on days colder than about -20 °C (640 MW below it at -22 °C). Days below
-20 °C are few in the fitted years: 15 in 2016-2022 and 3 in 2023-2026.

The fit uses NYISO's interface "SCH - HQ - NY", which leaves out Cedars. In five months of 2019 and 2024, EIA's hourly
flow between the two systems equals that interface plus "SCH - HQ_CEDARS", to within 16-24 MW on average, and Cedars
carries 100-180 MW. The levels at normal water come from EIA's flows, which count both ties.

In a schedule, L is a constant for each weather year. `hq_schedule.jl` solves for the L at which the mean flow over the
weather of `[hq] level_years` (1982-2019 of the historical climate) is the year's energy over 8,760 hours. A year's net
flow then also depends on its own weather.

`zone_d = "water"`, the default, takes the water's energy for the year, but no less than `zone_d_lowest_twh`, and the
2023-2026 shape. Zone D can instead have the same level in every year, any annual net import in TWh (with that shape) or
one of three names:

| Level | Net import (TWh a year) | Shape | Basis |
| --- | --- | --- | --- |
| low | -5.0 | `recent_2023_2026` | zone D's net flows of 2025 and of 2026 to 16 December, -4.4 and -5.6 TWh |
| central | 1.0 | `recent_2023_2026` | between two estimates for 2040, 3 and -1.4 TWh |
| high | 9.9 | `surplus_2016_2022` | the mean of 2016-2022 |

These levels leave out Cedars, about 1 TWh a year. The two estimates behind the central level start from years when
Québec's reservoirs were above normal: its sales of 2021, and its mean generation and use in 2016-2022. The central
level is therefore too high for a year of normal water.

## New England

### The older lines

The older lines follow the same model as zone D, fitted by `fit_new_england_schedule.py` to EIA's hourly flows between
ISO New England and Hydro-Québec. 2026 is left out, because EIA's total seems to include NECEC until the middle of
February. The flows of 2016-2025 stayed between -1,244 and 2,238 MW, and the fit is clipped just outside that range. The
two shapes are:

| Shape | Years fitted | Hours | R², hourly | R², daily means |
| --- | --- | --- | --- | --- |
| `surplus_2016_2022` | 2016-2022 | 61,344 | 0.24 | 0.25 |
| `recent_2023_2025` | 2023-2025 | 25,733 | 0.57 | 0.62 |

The default is `surplus_2016_2022`. It fits its own years less well, but it is closer to the flows on the cold days of
the winter of 2025-2026, below. In the schedules, imports are capped at 1,826 MW, the lines' capacity in GenX.

EIA stamps each hour at its end, in UTC, and the script shifts it to the hour's start. With that shift, EIA's flow
between New York and Québec matches NYISO's schedules with no lag, in standard and in daylight time: over five months,
correlations are 0.96-0.99, and at most 0.94 one hour earlier or later.

The two shapes differ most on cold days. With each year's level set by its water, the older lines carry on average, in
the historical climate's winters:

| Montréal's daily mean | `recent_2023_2025` | `surplus_2016_2022` |
| --- | --- | --- |
| -12 to -6 °C | 930 MW | 390 MW |
| -15 to -12 °C | 1,250 MW | 330 MW |
| -18 to -15 °C | 1,470 MW | 330 MW |
| -20.5 to -18 °C | 1,570 MW | 220 MW |
| below -20.5 °C | 190 MW | 160 MW |

The 2023-2025 shape's response to cold rests on few days: 26 with a mean below -12 °C, of which two, 3 and 4 February
2023, were below -20 °C. The last weeks before NECEC opened, 1 December 2025 to 15 January 2026, test it. Eight days had
a mean below -12 °C. New England sent Québec 370 MW on average on those days, and 230 MW on the milder ones. In the
table, from days of -12 to -6 °C to days of -20.5 to -12 °C, the 2016-2022 shape lowers the flow by 60-170 MW, and the
2023-2025 shape raises it by 320-640 MW.

### NECEC

NECEC delivers its contract's 9.45 TWh a year at a constant 1,079 MW, less CHPE's cuts on cold days, below.
Hydro-Québec did cut NECEC's deliveries in the cold of its first winter. `necec = "contract"` leaves out the cuts.
Neither contract is cut in dry years.

### The bus

ACORN models New England with three buses, joined by lines without limits. The older lines end in Vermont and
Massachusetts, and NECEC in Maine. Northfield (bus 29) is the closest, but it also has a line to New York's zone F,
which may carry 800 MW into New York in the main runs. If the Québec lines ended there and displaced New England's
supply in its present shares, an import of 2,905 MW would send about 800 MW through that line, all that it may carry.
We use Southington (bus 35), a 345 kV bus with 66% of New England's modeled load, where the same import lowers the
line's flow by about 140 MW. Millstone (bus 21), the third, is a generator's 24 kV bus.

`workflow/runs/build_runs.jl` adds the two rows to each run's `external_interconnects.csv`. Their limits are the
capacity of GenX's line from Québec to New England: 1,826 MW existing for the older lines, and the capacity that the
run's solution adds, 1,200 MW, for NECEC.

The two New England ties need `neighbors = "modeled"`, which gives New England its own load. With
`neighbors = "fixed_price"`, New York would take all of their power, so those runs need `new_england = "none"`.

## Ontario

Ontario's trade with Québec follows the same model as zone D's. GenX has a line between them with 1,930 MW in each
direction, and the schedule's limits are its capacity.

### The shape

`fit_ontario_schedule.py` fits the model to the sum of the nine ties with Québec in IESO's yearly intertie reports,
with the sign reversed. IESO stamps each hour at its end, in Eastern Standard Time all year, and the script shifts it to
the hour's start. With that shift, IESO's flow to New York matches NYISO's schedules with Ontario with no lag: over five
months of 2019 and 2024, in standard and in daylight time, correlations are 0.74-0.91, and lower one hour earlier or
later in every month. There are two shapes:

| Shape | Years fitted | Hours | R², hourly | R², daily means |
| --- | --- | --- | --- | --- |
| `surplus_2018_2022` | 2018-2022 | 43,800 | 0.38 | 0.35 |
| `recent_2023_2026` | 2023 to 27 December 2026 | 34,848 | 0.54 | 0.62 |

The default is `recent_2023_2026`. Fitted without 2026, the recent shape predicts that year's daily flows better than
the older one: given each period's mean flow, its root-mean-square errors are 324 MW against 365 MW in January and
February, and 409 MW against 452 MW over the year.

### The level

Ontario's level at normal water is its mean flow in 2018-2022, 3.9 TWh, less its share of those years' release anomaly
(13.9 TWh, standard error 2.4). The share is the slope of its yearly flow on Québec's generation less its use in
2018-2025: 0.38 (standard error 0.04, R² 0.95). The level is then -1.4 TWh a year (standard error 1.1 TWh).

Nothing is deducted for CHPE and NECEC, unlike for zone D and New England's older lines, whose levels fall by their
shares of the two contracts. Ontario's full share would put a year of normal water close to its lowest flow since 2018.

The contracts' first months are the only direct evidence on this choice. From March to October 2026 they delivered about
7.4 TWh, and Québec's generation less its use was 3.2 TWh higher than in the same months of 2025. Ontario's share of
that increase alone would have raised its flow by 1.2 TWh. With its share of the contracts deducted as well, the flow
would have fallen by 1.6 TWh. It fell by less than half a TWh, which lies between the two, so the contracts may displace
some of Québec's sales to Ontario, but less than Ontario's full share. The evidence is weak: eight months of one dry
year.

The full share would lower Ontario's level by 7.6 TWh, to -9.0 TWh in a year of normal water. In the driest years, the
level would be about -17 TWh, or nearly 1,930 MW of exports in every hour, far more than any year on record.

In 1982-2019 the schedules range from -9.2 TWh (1989) to 5.4 TWh (1983), and with the weather of `rcp45hotter`, without
the change in runoff, from -8.6 to 5.9 TWh. The recorded years, 2018-2026, range from about -9 to 5 TWh. Predicted from
the water and storage alone, the flows of 2023-2025 have a root-mean-square error of 2.2 TWh, and each prediction is
lower than the flow. This isn't an independent test, because the share's fit includes these years.

### The bus

ACORN models Ontario with three buses: 100, near Cornwall, and 102 and 103, near Niagara. Most of Québec's lines land in
eastern Ontario, but bus 100 has its own line to New York's zone D, limited to 300 MW. Power that enters Ontario at one
bus and serves load at the others flows partly through New York. If 1,930 MW enters at one bus and displaces Ontario's
supply at each bus in proportion to its load, the flows into New York (MW) are:

| Bus | 100 to 48 (limit 300 MW) | 102 to 54 | 103 to 54 |
| --- | --- | --- | --- |
| 100 | 572 | -316 | -255 |
| 102 | -201 | 520 | -319 |
| 103 | -195 | -301 | 496 |

We use bus 103, which puts the least on the line to zone D. The two lines at Niagara share a limit of 1,450 to 1,800
MW, which depends on the season and the direction, and their flows mostly cancel. `workflow/runs/build_runs.jl` adds the
tie's row to each run's `external_interconnects.csv`.

Like New England's ties, Ontario's needs `neighbors = "modeled"`; runs with `neighbors = "fixed_price"` need
`ontario = "none"`.

### Limits of the schedule

- If the contracts do displace some sales to Ontario, its level is too high, and it would send Québec more than the
  schedules say.
- The real trade follows Ontario's price within the day and the month, and a fixed schedule cannot. In a cold spell,
  Ontario exports to Québec even when its own supply is tight. ACORN cuts the export only to avoid shedding load, in
  Ontario, New York or another region (`cut_scheduled_exports`).

## CHPE

CHPE's terms come from Agreement No. 177015 of 29 November 2021, its Tier 4 agreement between NYSERDA and H.Q.
Energy Services (U.S.):

- "The Bid Quantity for all purposes under this Agreement shall be 10,402,500 MWh." (Article I)
- The minimum delivery in each capability measurement period "shall not exceed the product of 40% and the Bid
  Quantity" (section 4.08(a)).
- The Winter Capability Period runs from 1 November to 30 April (Article I), and the summer from 1 May to 31
  October.

The cap is the line's rating: Hydro-Québec's Form 18-K describes "the 1,250-MW CHPE line". The diurnal shape is CHPE's
mean flow by hour of the day from 1 August to 16 December 2026, divided by its mean. CHPE first flowed on 28 April
2026, but from May to July it carried no flow in about 90% of hours; from August it ran most days. Flows peak at
18:00-19:00 and are lowest overnight. Under the contract level, the shape is scaled until summer (May-October) and
winter (November-April) each average the Bid Quantity over 8,760 hours (1,187.5 MW), and capped at 1,250 MW, so CHPE
runs at 1,250 MW except from midnight to 06:00. The floor option assumes that Hydro-Québec withholds CHPE's deliveries
on the coldest days: it holds summer to 40% of the Bid Quantity and cuts whole winter days, coldest first, until
winter's energy falls to 40% of the Bid Quantity as well. The agreement averages the minimum over three periods of the
same season, while the option applies it to each period separately.

### Cuts on cold days

With `chpe = "temperature"`, the default, each day's flow under the contract level is multiplied by the share that
Québec still delivers at Montréal's mean temperature that day. The share is 1 at -15 °C and above, 0.44 at -20.5 °C
and below, and linear between them. We assume that the energy withheld is not made up on other days.

The share is fitted to zone D's flows, because CHPE has not yet been through a full winter. In 2016-2022 Québec had a
surplus: from December to February, zone D imported more than 1,000 MW on 85% of the days between -15 and 5 °C. The
fall on colder days shows how much less Québec sent when its own demand was high. The fit (`cold_ramp` in
`fit_hq_schedule.py`) takes the 612 days of December to February of those years with a mean temperature below 5 °C and
at least 20 hours of flow outside outages. It chooses the two temperatures, the share left and a level for each winter
that minimize the squared error of the daily mean flows (R² 0.25 within winters). The intervals come from resampling
calendar weeks 1,000 times:

| Montréal's daily mean | Share delivered | 95% interval |
| --- | --- | --- |
| -12 °C | 1.00 | 1.00-1.00 |
| -15 °C | 1.00 | 0.82-1.00 |
| -18 °C | 0.69 | 0.44-0.80 |
| -21 °C | 0.44 | 0.30-0.58 |

Three other sources support cuts on cold days:

- Québec's daily peak demand rises by about 480 MW for each degree colder, in a regression on Montréal's daily mean
  temperature with a level for each winter (weekdays below -5 °C from December to February of 2019-2023; R² 0.77).
- Hydro-Québec cut deliveries on the New England Clean Energy Connect (NECEC), a 1,200 MW line that opened on 16
  January 2026, during that winter's cold: flows largely stopped on 24-26 January, and the lawsuits concern 12 days in
  January and February.
- In its capacity price formula, CHPE's agreement credits the line with 0 MW in winter, against 1,250 MW in summer.
  Its minimum delivery is an average over three capability periods of the same season, so it sets no daily
  requirement.

The limits of the fit are:

- Few days are very cold: 26 of the 612 were below -18 °C.
- The flows were market sales, while CHPE's deliveries are under contract, so Hydro-Québec may cut CHPE less, or only on
  colder days.
- Québec's demand and supply in 2040 will differ from those of 2016-2022.

CHPE's first full winter will allow a fit to its own flows.

## Temperature

The schedules use Montréal's daily mean temperature. In the workflow it comes from TGW's hourly 2 m temperature at the
grid cell nearest Montréal-Trudeau airport, corrected to ERA5 (`data/load/montreal_temperatures/`, which
`workflow/load/get_load_inputs.sh` downloads). `hq_schedule.jl --temperature` takes a table of daily means instead, such
as one built from the airport's observations.

The model was fitted to the airport's observations. Without the correction, TGW is 4.4 °C colder there from December to
February. The correction doesn't use the airport's observations, so they test it. The comparison uses the 12,146 days of
1980-2019, in all months, with at least 20 hours of both records (34 years; the observations of 2000-2005 are missing).
The mean number of days per winter (December to February) at or below each temperature is:

| | -12 °C | -15 °C | -18 °C | -21 °C |
| --- | --- | --- | --- | --- |
| Observed | 23.0 | 12.5 | 6.1 | 2.2 |
| TGW | 42.0 | 30.3 | 19.5 | 10.8 |
| TGW, corrected | 23.1 | 13.6 | 6.8 | 2.6 |
| ERA5 | 23.6 | 13.6 | 6.7 | 2.8 |

The corrected winters are 0.2 °C colder than the observed ones on average.

## Refitting

The fit needs NYISO's monthly files from January 2016 on and the airport's hourly observations: NOAA ISD's for
2016-2024 and GHCNh's from 2025 on. From the repository root, with each download in a folder of its own:

```
for y in $(seq 2016 2026); do for m in 01 02 03 04 05 06 07 08 09 10 11 12; do
    curl -sf -o <NYISO folder>/${y}${m}01ExternalLimitsFlows_csv.zip \
        http://mis.nyiso.com/public/csv/ExternalLimitsFlows/${y}${m}01ExternalLimitsFlows_csv.zip
done; done
for y in $(seq 2016 2024); do
    curl -sf -o <ISD folder>/71627094792_$y.csv https://noaa-global-hourly-pds.s3.amazonaws.com/$y/71627094792.csv
done
for y in 2025 2026; do
    curl -sf -o <GHCNh folder>/GHCNh_CAN07025251_$y.psv \
        https://www.ncei.noaa.gov/oa/global-historical-climatology-network/hourly/access/by-year/$y/psv/GHCNh_CAN07025251_$y.psv
done
uv run --script workflow/ties/fit_hq_schedule.py <NYISO folder> <ISD folder> <GHCNh folder> \
    data/ties/hq_schedule.toml
```

The limits, the temperature knots, the levels, CHPE's terms and the fitted years are constants at the top of
`fit_hq_schedule.py`.

New England's fit needs EIA's six-month files, Statistics Canada's table and the same temperatures. EIA limits how fast
files can be downloaded, so the loop waits between them. `fit_hq_water.jl` then needs only this folder's tables:

```
for y in $(seq 2016 2025); do for h in Jan_Jun Jul_Dec; do
    curl -sf -o <EIA folder>/EIA930_INTERCHANGE_${y}_$h.csv \
        https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/EIA930_INTERCHANGE_${y}_$h.csv; sleep 10
done; done
curl -sf -o 25100021-eng.zip https://www150.statcan.gc.ca/n1/tbl/csv/25100021-eng.zip
unzip 25100021-eng.zip 25100021.csv
uv run --script workflow/ties/fit_new_england_schedule.py <EIA folder> 25100021.csv \
    <ISD folder> <GHCNh folder> data/ties
julia +1.12 --project=workflow workflow/ties/fit_hq_water.jl
```

`quebec_runoff.csv`, which `fit_hq_water.jl` also reads, needs TGW's hourly files and HydroBASINS' level 7 for North
America:

```
julia +1.12 --project=workflow workflow/ties/extract_runoff.jl <TGW folder> <extraction folder> historical_1980_2019 \
    rcp45cooler_2020_2059 rcp45hotter_2020_2059 rcp85cooler_2020_2059 rcp85hotter_2020_2059
uv run --script workflow/ties/tgw_runoff.py <HydroBASINS folder>/hybas_na_lev07_v1c.shp <extraction folder> \
    data/ties/quebec_runoff.csv
```

Ontario's fit needs IESO's yearly reports and the same temperatures, and it reads this folder's tables and
`hq_water.toml`, so it runs last:

```
for y in $(seq 2018 2026); do
    curl -sf -o <IESO folder>/PUB_IntertieScheduleFlowYear_$y.csv \
        https://reports-public.ieso.ca/public/IntertieScheduleFlowYear/PUB_IntertieScheduleFlowYear_$y.csv
done
uv run --script workflow/ties/fit_ontario_schedule.py <IESO folder> <ISD folder> <GHCNh folder> data/ties
```

IESO's Terms of Use grant a non-sublicensable license to use and reproduce its reports, so this folder holds the fitted
parameters and none of IESO's hourly or yearly flows. The script prints the yearly flows.

## Sources

All accessed in December 2026.

| Data | From | Used |
| --- | --- | --- |
| NYISO, external limits and flows (five-minute scheduled interchange by interface) | http://mis.nyiso.com/public/csv/ExternalLimitsFlows/ | January 2016 to 16 December 2026; CHPE to late December |
| NOAA, Integrated Surface Database (global hourly), Montréal-Trudeau airport, station 71627094792 | https://noaa-global-hourly-pds.s3.amazonaws.com/ | 2016-2024 |
| NOAA, Global Historical Climatology Network hourly (GHCNh), the same airport, CAN07025251 | https://www.ncei.noaa.gov/oa/global-historical-climatology-network/hourly/access/by-year/ | 2025-2026 |
| Hydro-Québec, history of electricity demand in Québec (hourly) | https://www.hydroquebec.com/documents-data/open-data/history-electricity-demand-quebec/ | 2019-2023, the response of peak demand to temperature |
| U.S. Energy Information Administration, Today in Energy, on NECEC | https://www.eia.gov/todayinenergy/detail.php?id=67105 | NECEC's stop of 24-26 January 2026 |
| Canary Media, on the lawsuits over NECEC's cuts | https://www.canarymedia.com/articles/hydropower/massachusetts-utilities-hydro-quebec-sue-each-other | the 12 days in dispute |
| CHPE's Tier 4 agreement (Agreement No. 177015), as Hydro-Québec filed it with the Canada Energy Regulator | https://docs2.cer-rec.gc.ca/ll-eng/llisapi.dll/fetch/2000/90464/90548/624963/4236464/4297002/C22582-3_annexe_A_reponse_1.2_a_HQUS-NYSERDA_Contract_-_A8J3C5.pdf?nodeid=4297670&vernum=-2 | CHPE's terms |
| Gouvernement du Québec, integrated energy resource management plan 2026-2050 | https://cdn-contenu.quebec.ca/cdn-contenu/adm/min/economie/publications-adm/politique/202607-Quebec-integrated-energy-resource-management-plan.pdf | 60 TWh of new supply by 2040 |
| Hydro-Québec, Annual Report 2025 | https://pannes.hydroquebec.com/data/documents-donnees/pdf/hq-rapport-annuel-2025-anglais.pdf | sales outside Québec in 2021; low runoff |
| Hydro-Québec, Form 18-K for 2025 | https://pannes.hydroquebec.com/relations-investisseurs/pdf/18-K-2025.pdf | firm export contracts; CHPE's rating |
| Statistics Canada, table 25-10-0021 (electric power, electricity supply and disposition) | https://www150.statcan.gc.ca/n1/tbl/csv/25100021-eng.zip | Québec's generation and use, 2005-2025 |
| Statistics Canada, table 25-10-0016 (the same, monthly) | https://www150.statcan.gc.ca/n1/tbl/csv/25100016-eng.zip | the test of the contracts' assumption, to October 2026 |
| IESO, yearly intertie schedule and flow reports (hourly, by tie), under its [Terms of Use](https://www.ieso.ca/Terms-of-Use) | https://reports-public.ieso.ca/public/IntertieScheduleFlowYear/ | Ontario's flows with Québec, 2018 to 27 December 2026 |
| TGW, historical and 2020-2059 experiments | https://doi.org/10.57931/1885756 | runoff over Québec, 1980-2059 |
| HydroBASINS, level 7 for North America (Lehner and Grill, 2013, Hydrological Processes 27(15), 2171-2186) | https://data.hydrosheds.org/file/hydrobasins/standard/hybas_na_lev07_v1c.zip | the rivers' basins |
| U.S. Energy Information Administration, Form EIA-930, hourly interchange | https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/ | Québec's flows to New York and New England, 2016-2026 |
| Hydro-Québec, supply plan 2023-2032 (R-4210-2022, HQD-2, document 3), table 4.6 | https://www.regie-energie.qc.ca/fr/participants/dossiers/R-4210-2022/doc/R-4210-2022-B-0011-Demande-Piece-2022_11_01.pdf | `supply_plan_2022` in `quebec_water.csv`: inflow deviations of 1943-2021; the reservoirs' capacity (table 4.5) |
| HEC Montréal, État de l'énergie au Québec 2026, graph 13 | https://energie.hec.ca/wp-content/uploads/2026/02/EEQ2026_web.pdf | `hec_2026`: inflow deviations of 2022-2025 |
| Hydro-Québec, follow-up to decision D-2022-062, May 2023 | https://www.regie-energie.qc.ca/storage/app/media/Suivis/Suivi%20HQD_PlanAppro2020-2029/Suivi%20D-2022-062-AnnexeA-02062023.pdf | `filing_2023` in `quebec_storage.csv`: storage on 1 January of 2007-2023 |
| Hydro-Québec, press release of 2025 on its reservoirs | https://nouvelles.hydroquebec.com/nouvelles/communiques/tout-quebec/hydro-quebec-dispose-toute-eau-necessaire-grands-reservoirs-prevoit-progression-stock-energetique-2025.html | `release_2025`: storage on 1 January of 2024 and 2025 |
