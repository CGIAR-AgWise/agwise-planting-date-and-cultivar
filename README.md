# AgWISE Planting Date and Cultivar Pipeline

AgWISE pipeline that recommends **planting dates and cultivars** from a
seasonal climate forecast. For every site on a grid covering a country's
zones, it simulates crop yield with the DSSAT crop model across a range of
planting dates and cultivars, driven by a bias-corrected SEAS5 seasonal
forecast, then ranks the options and produces maps, tables and a dashboard.

Each country/crop/season is a **use case**, described by one YAML file under
`usecases/configs/`. You run a use case; you don't edit code.

## How the pipeline works

```text
usecases/configs/<ISO3>/<use_case>.yml
  -> usecases/run_usecase.R                  reads the YAML
  -> main/DSSAT/run_dssat_pipeline.R
       1. agwise-data CLI (data_sourcing)    site grid per zone; SEAS5 forecast
                                             download (CDS); bias correction
                                             against 1993-2016 observations;
                                             soil (SoilGrids) and elevation;
                                             writes DSSAT weather + soil files
       2. import + planting dates            per site: first planting date from
                                             rainfall onset or a table, plus
                                             weekly alternatives
       3. DSSAT experiment files (FILEX)     planting dates x cultivars
       4. DSSAT-CSM 4.8 runs                 one per site (and per forecast
                                             member with ensemble_members)
       5. merge, rank, export                top planting date/cultivar per
                                             site: CSV, NetCDF, maps, dashboard
```

Weather, forecast and soil data all come from the **`agwise-data` CLI**, the
Python package in the sibling `data_sourcing` repository. This repository
calls it as a command-line program (`main/DSSAT/run_datasourcing_export.R`)
and does everything DSSAT-related itself.

Key points:

- **Forecast initialization** = season start minus `lead_months` (e.g. season
  starting 1 October with `lead_months: 1` uses the September forecast).
- **Lead-0 spin-up**: with `lead_months: 0` the forecast starts on the
  planting-season start date, so the previous month's forecast is prepended
  to each site's weather as a spin-up period (taken from an existing export,
  or generated - which also needs that month's hindcasts).
- **Bias correction** uses 1993-2016 as calibration period: SEAS5 hindcasts
  vs. CHIRPS v3 rainfall and AgERA5 temperature/radiation.
- **Ensemble**: DSSAT runs on the ensemble-mean forecast by default, or on
  each of the 51 members (`ensemble_members: true`) with probabilistic
  recommendations.
- **Sites** are a regular grid (default 5 km) over each zone; all zones of a
  use case share one forecast domain, so it is downloaded once.
- Steps are **resumable**: downloaded data are cached and existing
  experiment files are reused, so re-running an interrupted use case picks up
  where it stopped.

Modelling assumptions and hardcoded coefficients are listed in
`docs/ASSUMPTIONS.md`.

## Repository structure

```text
usecases/
  configs/<ISO3>/*.yml      One YAML file per use case (the only thing you edit)
  inputs/                   Input tables used by configs (e.g. planting dates)
  run_usecase.R             Runs one use case: Rscript usecases/run_usecase.R <yml>
  run_multi_country.R       Runs every config under configs/
  00_usecase_helpers.R      YAML reading and dispatch used by the runners

main/
  DSSAT/                    The pipeline: data_sourcing export, FILEX creation,
                            DSSAT runs, merging, ranking, plots
  dashboard/                HTML dashboard template, Shiny apps and the scripts
                            that build their data stores
  Kvuno/                    Convert results to the Kvuno upload format
  azure_blob/               Stage/upload the data cache to Azure Blob

Landing/
  DSSAT/                    DSSAT cultivar/ecotype/species files and FILEX
                            templates, including project-specific cultivars
  crop_masks/               Crop masks used to filter results

docs/ASSUMPTIONS.md         Modelling assumptions and coefficients
```

The previous R forecast workflow (`main/Forecast`), the remote-sensing
helpers (`main/RS`) and the numbered example scripts were moved out of the
repository; they remain in the git history.

Use cases write everything under `data/usecases/useCase_<Country>_<use_case_name>/<Crop>/`:

```text
transform/DSSAT/AOI/<varietyid>/<zone>/EXTE####/   DSSAT inputs/outputs per site
result/DSSAT/AOI/                                  final results
dssat.expfile.log, dssat.exec.log                  per-site progress/skip logs
```

## Use cases

Production use cases (all inputs are commented in the files):

```text
KEN  maize_sep_init
MOZ  maize_nov_init
RWA  maize_sep_init
ZMB  maize_nov_init
NGA  maize_full_mar, maize_full_apr, maize_full_jun, maize_full_jul
MWI  maize_members_nov_govdates_2cult_drystart_wt_soilnp   (51 members)
     maize_mean_nov_govdates_2cult_drystart_wt_soilnp      (ensemble mean)
```

Development configs can be kept in `usecases/configs_dev/` (gitignored).

### YAML configuration

Required fields:

```text
name                              Human-readable description
country_code / country_name       ISO3 code / name (name is used to find admin
                                  boundaries and in output folder names)
use_case_name                     Short scenario name, used in folder names
crop                              Maize, Soybean, Potato, Wheat or Cassava
zones                             Admin level-1 units to simulate
season_start_month/_day           Start of the planting season
season_year                       Year of the season
lead_months                       Forecast initialization = season start - this
varietyids                        DSSAT cultivar IDs (from Landing/DSSAT/*.CUL)
skip_weather_soil_creation        Must be true (agwise-data path)
generate_dssat_via_datasourcing   true = run agwise-data to create the DSSAT
                                  weather/soil files if not already present
```

Optional fields (defaults in `main/DSSAT/run_dssat_pipeline.R`,
`load_dssat_defaults()`):

```text
resolution_km          Site grid spacing, km (default 5; 10 = ~4x fewer sites)
build_dashboard        Render the HTML dashboard at the end (default true)
reuse_existing_filex   Reuse existing experiment files on re-runs (default true;
                       set false after a newer forecast is released)
use_crop_mask          Restrict results to cropland (default false)
ensemble_members       Run DSSAT on each forecast member (default false)
planting_dates_file    CSV with a first planting date per point, used instead
                       of onset detection (with planting_dates_column)
onset_rule             Onset rule from main/DSSAT/onset_rules.csv
                       (agwise_default or dccms)
bc_obs_window          season = calibrate the bias correction on season months
bc_wet_threshold       Per-zone wet-day threshold (mm) before bias correction
index_soilwat          Initial soil water: 0 = wilting point (default),
                       1 = field capacity
simulate_N, simulate_P Soil N / P balance without fertilizer
dssat_model            DSSAT model code when it differs from the cultivar
                       file prefix (e.g. CSCER for Wheat)
```

Fertilizer (at most one mode on):

```text
simple_fertilizer       Use the FILEX template's own preset fertilizer
fert_grid_search        NPK rate factorial: fert_N_rates, fert_P_rates,
                        fert_K_rates, fert_application_dap (days after planting)
fert_factorial_preset   Run every treatment in fert_treatments_file (CSV, see
                        Landing/DSSAT/fertilizer/)
crop_price              Optional; ranks treatments by net return
soil_p_raster           Soil P raster added to the FILEX when a fertilizer mode
                        or simulate_P is on (default: CGLabs path)
```

The YAML reader in this repo is minimal: use only `key: value` lines,
`  - item` lists as above and `# comments`.

To add a use case, see `usecases/README.md`. New cultivars must exist in the
cultivar file under `Landing/DSSAT/` (e.g. `MZCER048.CUL`).

## New to running R scripts from a terminal?

Everything in this README is run from a **terminal** (a command-line window),
not by clicking "Run" in RStudio's script editor. If you're an RStudio user
and haven't done this before:

1. In RStudio, open the **Terminal** tab (next to the Console tab), or open
   any terminal application and `cd` into this repository's folder.
2. Every gray code block below starting with `Rscript ...` is a single
   command you type (or copy-paste) into that terminal and press Enter.
   `Rscript` is R's own command-line tool for running a `.R` file outside of
   RStudio - it's the same R engine, just started from the terminal instead
   of by clicking a "Run" button.
3. Words starting with `--` (e.g. `--dry-run`) are called
   **flags** or **options** - they're extra instructions you can add after
   the script name to change how it behaves.
4. A **YAML file** (`.yml`) is a plain-text settings file - every use case's
   country, crop, zones, season dates, etc. live in one, and you can open and
   edit it in any text editor (including RStudio).

If a command below fails with something like `command not found`, it usually
means the terminal isn't in the repository folder yet - `cd` into it first.

## Running

Requirements:

- **R** (4.5) with the packages in `main/DSSAT/00_load_packages.R` (DSSAT,
  tidyverse, terra, sf, future/furrr, geodata, ... plus rmarkdown, plotly,
  leaflet, DT for the dashboard).
- **DSSAT-CSM 4.8.1.40** installed at `/opt/DSSAT/v4.8.1.40/` (path set in
  `main/DSSAT/dssat_exec.R`), with the project cultivars from
  `Landing/DSSAT/*.CUL/.ECO/.SPE` appended to its `Genotype/` files.
- **The `agwise-data` CLI** from the `data_sourcing` repository, installed in
  its own Python environment.
- **A CDS API key** for the forecast download (`~/.cdsapirc`, or the
  `CDSAPI_URL`/`CDSAPI_KEY` environment variables).

Environment variables (defaults point to the CGLabs installation):

```text
AGWISE_DATA_BIN            Path to the agwise-data executable
AGWISE_DATA_REPO_DIR       data_sourcing checkout (its r/agwise_data.R is sourced)
AGWISE_DATA_PRODUCTS_DIR   Folder for the DSSAT exports agwise-data writes
AGWISE_N_CORES             Max parallel workers for DSSAT steps
AGWISE_MEM_LIMIT_GB        Memory available, if it can't be detected
AGWISE_TMPDIR              Scratch folder for temporary files
AGWISE_DATA_ROOT           agwise-data cache root (read by agwise-data)
AGWISE_LOCAL_ROOT          Local raw-data tree, if available (read by agwise-data)
```

Run a use case (check the configuration first with `--dry-run`):

```bash
Rscript usecases/run_usecase.R usecases/configs/RWA/maize_sep_init.yml --dry-run
Rscript usecases/run_usecase.R usecases/configs/RWA/maize_sep_init.yml
```

### With Docker (and on Azure Batch)

`Dockerfile` builds the pipeline with R, DSSAT and the `agwise-data` CLI
(build steps at the top of the file). `docker-entrypoint.sh` runs one use
case: it mounts the Azure Blob cache (`Processed/` and `Landing/`) with
blobfuse2, runs the config, and copies `result/`, the logs and a
`manifest.json` (code versions, exit code) to
`<OUTPUT_CONTAINER>/<ISO3>/<crop>/<use_case_name>/<YYYY-MM>/`. The
environment variables are listed at the top of the entrypoint.

```bash
docker run --rm --cap-add SYS_ADMIN --security-opt apparmor:unconfined --device /dev/fuse \
  -e BLOB_NAME=<account> -e BLOB_STRING="<connection string>" \
  -e OUTPUT_CONTAINER=forecasting-simulations -e CDSAPI_KEY=<key> \
  agwise-planting-date-and-cultivar:<tag> usecases/configs/RWA/maize_sep_init.yml
```

On Azure Batch the pool's managed identity replaces `BLOB_STRING`.

## Results and dashboards

- **Per use case**: `result/DSSAT/AOI/` holds the ranked recommendations
  (CSV and NetCDF), per-planting-date statistics, maps and a self-contained
  HTML dashboard (`build_dashboard: true`). Member runs add
  `result/DSSAT/AOI/members/` (probabilistic outputs and recommendations).
- **All use cases together**: a Shiny app that browses the results of many
  countries/crops at once - see `README_shiny_dashboard.md`.
- **Member runs**: a Shiny app for the 51-member results, plus a static HTML
  dashboard and a district PDF report per run; see `main/dashboard/README.md`.
- **Kvuno upload**: `main/Kvuno/prepare_kvuno_upload.R` converts a result
  file to the Kvuno (kvuno.agwise.org) upload format;
  `merge_kvuno_uploads_by_crop.R` combines countries per crop.

## Troubleshooting

- **A province shows sites "skipped"** in the `DSSAT-run summary`: DSSAT
  rejected those sites' inputs (see `ERROR.OUT`/`WARNING.OUT` in the site's
  `EXTE####` folder and `dssat.exec.log`). A few per province is normal.
- **CDS errors** (licence, authentication): accept the SEAS5 dataset licence
  on the CDS website and check the API key.
- **Wrong or missing cultivar**: the `varietyids` must exist in
  `Landing/DSSAT/<model>048.CUL` and in the DSSAT `Genotype/` files.
- **A run was interrupted**: re-run the same command; downloads and finished
  experiment files are reused.

## Author

```text
Authors: Álvaro Carmona-Cabrero, Jemal S. Ahmed
Email: acarmonacabrero@gmail.com, jemal.ahmed@cgiar.org
Institution: CGIAR
```
