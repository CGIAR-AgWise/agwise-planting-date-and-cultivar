# Members dashboards and reports

Outputs for the forecast-member runs (`ensemble_members`): every location is
simulated with DSSAT once per seasonal forecast member, for each cultivar and
planting date. Four products read the same data store:

| Product | Script | Output |
|---|---|---|
| Data store | `build_members_dashboard_store.R` | `data/usecases/results/members_dashboard_store/` (+ laptop bundle `members_dashboard_app_bundle.zip`) |
| Shiny app (all runs) | `members_dashboard_app/` | `shiny::runApp("main/dashboard/members_dashboard_app")` |
| Static HTML dashboard (one run, one crop) | `build_members_html_dashboard.R` | `data/usecases/results/dashboards/<usecase>__<crop>_members.html` |
| District PDF report (one run, one crop) | `members_district_report.R` | `data/usecases/results/reports/<usecase>__<crop>_districts.pdf` |

```bash
# 1. Store: rebuilt from scratch from every matching usecase (takes ~15 min)
Rscript main/dashboard/build_members_dashboard_store.R --keep-past-dates-for <usecase,...>
# 2. Static dashboard and report of one run
Rscript main/dashboard/build_members_html_dashboard.R --usecase <usecase dir> --crop Maize
Rscript main/dashboard/members_district_report.R      --usecase <usecase dir> --crop Maize
```

Each script lists its options in its header. The store builder clears the
store before writing it: if it is stopped part-way, the Shiny app, the static
dashboards and the reports have no data until it is run again.

## Which runs the store takes

By default the `_drystart_wt_soilnp` runs, plus Rwanda's `_drystart_wt_soiln`
runs (DSSAT has no phosphorus model for potato and wheat), minus the runs in
`--exclude-usecases` (default: Rwanda's 2-cultivar maize run, replaced by the
3-cultivar one). Planting dates already past are dropped (`--past-days`)
unless the run is listed in `--keep-past-dates-for`.

## Run text

`run_text.R` builds the run text shared by the dashboards and the reports
from the usecase config and the run metadata:

- `run_description` (config field) is shown after "This run:".
- The "Yields limited by ..." line follows the config's N/P and fertilizer settings.
- The wet-day threshold sentence follows `bc_wet_threshold` (one value, a range across regions, or none).
- The government onset band is drawn only when the config's `onset_rule` is not `agwise_default`.

## Districts

District (admin 2, geoBoundaries) results are made in this order:
1. Within each forecast member, combine the district's locations (median by
   default, `--spatial-aggregate-by`).
2. Then work out the statistics and rankings over the members, exactly as for
   a single location.

Locations outside every district polygon take the district of the nearest
location inside one.

### Planting dates in districts

Every location is simulated on a series of planting dates one week apart.
Week 0 is its first date, week 1 the next, and so on. District options are
therefore keyed by cultivar and planting week. A district's date for week k
is the median of its locations' week-k dates, worked out once per district
and week from the locations themselves. The earliest and latest dates are
kept as `PDAT_min` / `PDAT_max` in the district `options` table.

Whether a district's locations share dates depends on where the run's first
planting dates come from (`planting_dates.source` in the run metadata):

- **From a file** (e.g. Malawi's government onset dates): the dates are set
  per district, so all of a district's locations share them and the district
  dates are exact.
- **From the onset rule** (each location's own estimated start of the rains,
  e.g. Rwanda): a district's locations start on different dates. In Rwanda's
  Season A runs they start up to 21 days apart; in 10 of 29 districts the
  spread is 7 days or more. The locations are still compared by planting week
  (each location's first, second, ... date), which is what these runs
  simulate: planting k weeks after each location's own rain onset. The date
  shown is the district median for that week, so the reports and dashboards
  mark district dates as approximate. Point results keep their exact dates.

Grouping by week fixed a bug in the earlier grouping. The median date used to
be taken separately for each cultivar and forecast member. A location missing
one member's run then shifted the median and split an option in two: a fake
extra date backed by only a few members. In Rwanda wheat this affected 8
districts.

The two other ways of getting district dates were rejected:
- **Snapping every location to a shared weekly district calendar.** On a given
  date only some locations have a simulation, so options would be ranked on
  different sets of locations.
- **Re-simulating with one calendar per district.** This needs a new DSSAT run.
