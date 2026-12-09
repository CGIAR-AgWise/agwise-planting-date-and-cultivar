# AgWISE use cases

Each `.yml` file under `configs/<ISO3>/` describes one country/crop/season
scenario and is the only thing you edit to run or add a use case. Every input
is commented in the files; defaults for optional fields are in
`main/DSSAT/run_dssat_pipeline.R` (`load_dssat_defaults()`).

Run one use case (check it first with `--dry-run`):

```bash
Rscript usecases/run_usecase.R usecases/configs/RWA/maize_sep_init.yml --dry-run
Rscript usecases/run_usecase.R usecases/configs/RWA/maize_sep_init.yml
```

`run_multi_country.R` runs every config under `configs/` in turn.

## Production configs

```text
KEN/maize_sep_init.yml                                    October season, September init
MOZ/maize_nov_init.yml                                    November init
RWA/maize_sep_init.yml                                    September init
ZMB/maize_nov_init.yml                                    November init
NGA/maize_full_{mar,apr,jun,jul}.yml                      planting-month groups
MWI/maize_members_nov_govdates_2cult_drystart_wt_soilnp.yml   November init, 51 members
MWI/maize_mean_nov_govdates_2cult_drystart_wt_soilnp.yml      same, ensemble mean
```

The Malawi configs take their first planting dates from the government onset
outlook table in `inputs/MWI/`.

Development and experiment configs go in `configs_dev/` (gitignored). The
legacy R forecast workflow (`main/Forecast`, the numbered wrapper scripts and
`create_usecase_config.R`) was moved out of the repository: configs need
`skip_weather_soil_creation: true`.

## Adding a use case

1. Copy a production config, e.g. `configs/RWA/maize_sep_init.yml`, to
   `configs/<ISO3>/<crop>_<name>.yml`.
2. Change `country_code`, `country_name`, `use_case_name`, `crop`, `zones`
   (admin level-1 names), the season dates, `lead_months` and `varietyids`.
   With `lead_months: 0` the previous month's forecast is also needed, as
   spin-up weather (see the main `README.md`).
3. Keep `skip_weather_soil_creation: true` and
   `generate_dssat_via_datasourcing: true`.
4. Run it with `--dry-run`, then for real. For a quick first check, add
   `resolution_km: 10` (about 4x fewer sites).
