#!/usr/bin/env Rscript
###############################################################################
# Script: build_members_dashboard_store.R
# Purpose: Consolidate the recommendation datasets of ensemble-member runs
#          (members_recommendations.R, written to
#          <usecase>/<Crop>/result/DSSAT/AOI/members/recommendations/) into one
#          partitioned Parquet store for members_dashboard_app/, the members
#          counterpart of build_dashboard_store.R. Three datasets, each
#          partitioned by country/crop/usecase:
#            options/          point x option statistics and both ranks
#            recommendations/  point: yield-maximising and careful choices
#            member_yields/    point x option x member yields (drill-downs)
#          plus metadata/<usecase>__<crop>.json, and the Season outlook tables
#          from the members' daily rain (members_rain_outlook.R):
#            outlook_weekly/ outlook_site/ outlook_planting/
#          District versions of all six tables (members_districts.R) go to
#          districts/<median|mean>/<all|crop_mask>/, with the district
#          outlines in districts/boundaries/. Outlook of each region and
#          combination of regions (shown when nothing is selected) in
#          areas/<median|mean>/<all|crop_mask>/outlook_area_{weekly,site}/.
#          Rebuilt from scratch on every run, then the laptop bundle is
#          repackaged (unless --skip-bundle).
#
# Usage:
#   Rscript main/dashboard/build_members_dashboard_store.R [--usecases <dir1,dir2,...>] [--skip-bundle]
#
#   --usecases    usecase directory basenames under data/usecases/ (e.g.
#                 useCase_Malawi_members_nov_govdates_2cult_drystart); default:
#                 every usecase matching --usecase-pattern with a members
#                 recommendations dataset.
#   --usecase-pattern  regex on usecase directory names when --usecases is not
#                 given (default: the _drystart_wt_soilnp runs, plus Rwanda's
#                 _soiln runs for crops without a DSSAT P model; "." takes all)
#   --exclude-usecases  usecase directory basenames (comma-separated) left out
#                 of the --usecase-pattern match (default: Rwanda's 2-cultivar
#                 maize run, superseded by the 3-cultivar one; "" keeps all)
#   --skip-bundle don't repackage data/usecases/results/members_dashboard_app_bundle(.zip)
#   --skip-outlook  don't build the Season outlook tables
#   --keep-past-dates keep planting dates that have passed; by default options
#                 planted before (today - --past-days, default 3) are dropped,
#                 today being the day this script runs
#   --keep-past-dates-for  usecase directory basenames (comma-separated) that
#                 keep all their planting dates, e.g. a past season under review
#   --products-dir  agwise-datasourcing products folder holding the members' weather
#   --build-districts TRUE|FALSE  district (admin 2) tables too (default TRUE)
#   --spatial-aggregate-by  median and/or mean, comma-separated (default median):
#                 how a district's points are combined within each member
#   --boundaries-dir  geoBoundaries cache (default: <products-dir>/../boundaries)
###############################################################################

suppressPackageStartupMessages({
  library(arrow)
  library(dplyr)
})

file_arg <- grep("^--file=", commandArgs(FALSE), value = TRUE)
script_dir <- if (length(file_arg)) dirname(normalizePath(sub("^--file=", "", file_arg[[1]]))) else
  normalizePath("main/dashboard")
repo_root <- normalizePath(file.path(script_dir, "..", ".."))
cli <- commandArgs(trailingOnly = TRUE)
i <- which(cli == "--usecases")
usecases_filter <- if (length(i) == 1 && i < length(cli)) trimws(strsplit(cli[[i + 1]], ",")[[1]]) else NULL
i <- which(cli == "--usecase-pattern")
usecase_pattern <- if (length(i) == 1 && i < length(cli)) cli[[i + 1]] else "_drystart_wt_soilnp$|^useCase_Rwanda_.*_drystart_wt_soiln$"
i <- which(cli == "--exclude-usecases")
exclude_usecases <- if (length(i) == 1 && i < length(cli)) trimws(strsplit(cli[[i + 1]], ",")[[1]]) else
  "useCase_Rwanda_members_sep_onset_2cult_drystart_wt_soilnp"
`%||%` <- function(a, b) if (is.null(a)) b else a
i <- which(cli == "--products-dir")
products_dir <- path.expand(if (length(i) == 1 && i < length(cli)) cli[[i + 1]] else
  "~/agwise-datasourcing/dataops/datasourcing/Data/Global_GeoData/Processed/products")
build_outlook <- !("--skip-outlook" %in% cli)
i <- which(cli == "--build-districts")
build_districts <- if (length(i) == 1 && i < length(cli)) as.logical(cli[[i + 1]]) else TRUE
i <- which(cli == "--spatial-aggregate-by")
spatial_aggregate_by <- if (length(i) == 1 && i < length(cli)) trimws(strsplit(cli[[i + 1]], ",")[[1]]) else "median"
if (!all(spatial_aggregate_by %in% c("median", "mean"))) stop("--spatial-aggregate-by takes median and/or mean")
i <- which(cli == "--boundaries-dir")
boundaries_dir <- path.expand(if (length(i) == 1 && i < length(cli)) cli[[i + 1]] else
  file.path(dirname(products_dir), "boundaries"))
i <- which(cli == "--past-days")
past_days <- if (length(i) == 1 && i < length(cli)) as.integer(cli[[i + 1]]) else 3L
pdat_cutoff <- if ("--keep-past-dates" %in% cli) NA else Sys.Date() - past_days
if (!is.na(pdat_cutoff)) message("Dropping planting dates before ", pdat_cutoff, " (today - ", past_days, " days)")
i <- which(cli == "--keep-past-dates-for")
keep_past_for <- if (length(i) == 1 && i < length(cli)) strsplit(cli[[i + 1]], ",")[[1]] else character(0)
# Rains-start rule for the outlook; the members are bias-corrected to CHIRPS,
# so the dry-day threshold is the CHIRPS-calibrated one
OUTLOOK_ONSET_RULE <- "dccms"
OUTLOOK_DRY_MM <- 3
source(file.path(repo_root, "main/DSSAT/onset_rules.R"))
options(agwise.onset_rules_csv = file.path(repo_root, "main/DSSAT/onset_rules.csv"))
source(file.path(script_dir, "members_rain_outlook.R"))
source(file.path(repo_root, "main/DSSAT/members_probabilistic.R"))
source(file.path(repo_root, "main/DSSAT/members_recommendations.R"))
source(file.path(script_dir, "members_districts.R"))
POINT_SETS <- c("all", "crop_mask")

# Government onset window per site from the run's planting-dates table (the
# date column and its "_end" twin when the table has one); NULL when the
# planting dates were not read from a table
govt_onset_of <- function(meta, sites) {
  src <- meta$planting_dates$source %||% ""
  m <- regmatches(src, regexec("^(.+\\.csv) \\(column ([^)]+)\\)$", src))[[1]]
  if (length(m) != 3) return(NULL)
  f <- if (grepl("^(/|~)", m[2])) path.expand(m[2]) else file.path(repo_root, m[2])
  if (!file.exists(f)) {
    alt <- list.files(file.path(repo_root, "usecases", "inputs"), basename(f), recursive = TRUE, full.names = TRUE)
    if (!length(alt)) { warning("Planting-dates table not found: ", m[2]); return(NULL) }
    f <- alt[1]
  }
  tab <- utils::read.csv(f, stringsAsFactors = FALSE)
  end_col <- sub("start", "end", m[3])
  start <- as.Date(tab[[m[3]]])
  end <- if (end_col != m[3] && end_col %in% names(tab)) as.Date(tab[[end_col]]) else start
  k <- vapply(seq_len(nrow(sites)), function(i)
    which.min((tab$lat - sites$XLAT[i])^2 + (tab$lon - sites$LONG[i])^2), 1L)
  near <- sqrt((tab$lat[k] - sites$XLAT)^2 + (tab$lon[k] - sites$LONG)^2) <= 0.01
  data.frame(XLAT = sites$XLAT, LONG = sites$LONG,
             govt_onset_start = dplyr::if_else(near, start[k], as.Date(NA)),
             govt_onset_end = dplyr::if_else(near, end[k], as.Date(NA)))
}

usecases_dir <- file.path(repo_root, "data", "usecases")
results_dir <- file.path(usecases_dir, "results")
store_dir <- file.path(results_dir, "members_dashboard_store")

# Fixed-depth lookup (no recursive walk through the per-point transform/ trees)
usecase_dirs <- if (is.null(usecases_filter)) {
  d <- list.dirs(usecases_dir, recursive = FALSE)
  d[grepl(usecase_pattern, basename(d)) & !basename(d) %in% exclude_usecases]
} else file.path(usecases_dir, usecases_filter)
missing <- usecase_dirs[!dir.exists(usecase_dirs)]
if (length(missing)) stop("Usecase director(ies) not found: ", paste(basename(missing), collapse = ", "))
rec_dirs <- unlist(lapply(usecase_dirs, function(u) {
  d <- file.path(list.dirs(u, recursive = FALSE), "result", "DSSAT", "AOI", "members", "recommendations")
  d[file.exists(file.path(d, "options.parquet"))]
}))
if (length(rec_dirs) == 0) stop("No members recommendation datasets found - run members_recommendations.R first.")

if (dir.exists(store_dir)) unlink(store_dir, recursive = TRUE)
dir.create(file.path(store_dir, "metadata"), recursive = TRUE)

tables <- c("options", "recommendations", "member_yields")
outlook <- c("outlook_weekly", "outlook_site", "outlook_planting")
parts <- setNames(vector("list", length(c(tables, outlook))), c(tables, outlook))
export_cache <- list()
aparts <- list()         # "<how>/<set>/outlook_area_<table>" -> list of data frames
dparts <- list()         # "<how>/<set>/<table>" -> list of data frames
district_cache <- list() # ISO3 -> geoBoundaries ADM2 polygons
add_dpart <- function(how, set, t, x) {
  k <- paste(how, set, t, sep = "/"); dparts[[k]] <<- c(dparts[[k]], list(x))
}
tiers <- load_onset_rules(OUTLOOK_ONSET_RULE, OUTLOOK_DRY_MM)
for (d in rec_dirs) {
  meta <- jsonlite::fromJSON(file.path(d, "metadata.json"))
  usecase_dir <- dirname(dirname(dirname(dirname(dirname(dirname(d))))))
  usecase <- basename(usecase_dir)
  message(sprintf("  %-12s %-8s %s (%d points, %d members)", meta$country, meta$crop, usecase,
                  meta$n_points, meta$forecast$n_members))
  iso3 <- countrycode::countrycode(meta$country, "country.name", "iso3c")
  cutoff <- if (usecase %in% keep_past_for) NA else pdat_cutoff
  if (usecase %in% keep_past_for) message("    keeping all planting dates")
  cur <- list()
  for (t in tables) {
    x <- arrow::read_parquet(file.path(d, paste0(t, ".parquet")))
    if (!is.na(cutoff) && t == "options") {
      x <- x[as.Date(x$PDAT) >= cutoff, ]
      kept <- unique(x[, c("XLAT", "LONG", "Cultivar", "week")])
    }
    if (!is.na(cutoff) && t == "member_yields") {
      x <- dplyr::semi_join(x, kept, by = c("XLAT", "LONG", "Cultivar", "week"))
    }
    cur[[t]] <- x
    x$country <- meta$country; x$crop <- meta$crop; x$usecase <- usecase
    parts[[t]] <- c(parts[[t]], list(x))
  }
  if (build_districts) {
    if (is.null(district_cache[[iso3]])) district_cache[[iso3]] <- read_districts(iso3, boundaries_dir)
    dlook <- district_lookup(cur$options, district_cache[[iso3]])
    anchors <- district_anchor(district_cache[[iso3]])
    go <- govt_onset_of(meta, unique(dlook[, c("XLAT", "LONG")]))
    dsets <- list(all = dlook, crop_mask = dlook[dlook$in_crop_mask, ])
    for (how in spatial_aggregate_by) for (set in POINT_SETS) {
      if (nrow(dsets[[set]]) == 0) next
      yt <- district_yield_tables(cur$member_yields, cur$options, dsets[[set]], anchors, how)
      for (t in names(yt)) {
        x <- yt[[t]]; x$country <- meta$country; x$crop <- meta$crop; x$usecase <- usecase
        add_dpart(how, set, t, x)
      }
    }
    message(sprintf("    districts: %d, spatial aggregate %s", length(unique(dlook$district)),
                    paste(spatial_aggregate_by, collapse = "/")))
  }
  if (build_outlook) {
    opts <- as.data.frame(arrow::read_parquet(file.path(d, "options.parquet")))
    zones <- sort(unique(opts$zone))
    yr <- meta$forecast$season_year
    export <- outlook_export_name(usecase_dir, repo_root, products_dir, iso3, zones[1], yr)
    if (is.na(export)) {
      warning("No members weather export found for ", usecase, " - no Season outlook for it")
    } else {
      key <- paste(iso3, yr, export)
      if (is.null(export_cache[[key]])) {
        d0 <- as.Date(sprintf("%d-%02d-01", yr, meta$forecast$season_start_month))
        ex <- read_export_rain(products_dir, iso3, zones, yr, export, d0)
        export_cache[[key]] <- list(ex = ex, tabs = outlook_tables(ex, tiers))
      }
      ol <- build_rain_outlook(export_cache[[key]]$ex, export_cache[[key]]$tabs, opts)
      if (!is.na(cutoff)) ol$planting <- ol$planting[as.Date(ol$planting$PDAT) >= cutoff, ]
      go <- govt_onset_of(meta, unique(ol$site[, c("XLAT", "LONG")]))
      if (!is.null(go)) ol$site <- dplyr::left_join(ol$site, go, by = c("XLAT", "LONG"))
      for (t in names(ol)) {
        x <- ol[[t]]; x$country <- meta$country; x$crop <- meta$crop; x$usecase <- usecase; x$weather_export <- export
        parts[[paste0("outlook_", t)]] <- c(parts[[paste0("outlook_", t)]], list(x))
      }
      # Regions / country when nothing is selected: same order as the districts
      apts <- dplyr::distinct(opts, zone, XLAT, LONG, in_crop_mask)
      for (how in spatial_aggregate_by) for (set in POINT_SETS) {
        p_set <- if (set == "crop_mask") apts[apts$in_crop_mask, ] else apts
        if (nrow(p_set) == 0) next
        oa <- area_outlook_tables(export_cache[[key]]$ex, export_cache[[key]]$tabs, p_set, how)
        if (!is.null(go)) {
          ga <- dplyr::inner_join(go, p_set[, c("XLAT", "LONG", "zone")], by = c("XLAT", "LONG"))
          med <- function(x) as.Date(stats::median(as.numeric(x), na.rm = TRUE))
          zs <- strsplit(oa$site$area, "|", fixed = TRUE)
          oa$site$govt_onset_start <- do.call(c, lapply(zs, function(z) med(ga$govt_onset_start[ga$zone %in% z])))
          oa$site$govt_onset_end <- do.call(c, lapply(zs, function(z) med(ga$govt_onset_end[ga$zone %in% z])))
        }
        for (t in names(oa)) {
          x <- oa[[t]]; x$country <- meta$country; x$crop <- meta$crop; x$usecase <- usecase; x$weather_export <- export
          k <- paste(how, set, paste0("outlook_area_", t), sep = "/"); aparts[[k]] <- c(aparts[[k]], list(x))
        }
      }
      if (build_districts) {
        dopts <- if (is.na(cutoff)) opts else opts[as.Date(opts$PDAT) >= cutoff, ]
        for (how in spatial_aggregate_by) for (set in POINT_SETS) {
          if (nrow(dsets[[set]]) == 0) next
          od <- district_outlook_tables(export_cache[[key]]$ex, export_cache[[key]]$tabs, dopts,
                                        dsets[[set]], anchors, how)
          if (!is.null(go)) {
            gd <- dplyr::inner_join(go, dsets[[set]][, c("XLAT", "LONG", "district")], by = c("XLAT", "LONG")) %>%
              dplyr::group_by(district) %>%
              dplyr::summarise(dplyr::across(c(govt_onset_start, govt_onset_end),
                                             ~ as.Date(stats::median(as.numeric(.x), na.rm = TRUE))), .groups = "drop")
            od$site <- dplyr::left_join(od$site, gd, by = "district")
          }
          for (t in names(od)) {
            x <- od[[t]]; x$country <- meta$country; x$crop <- meta$crop; x$usecase <- usecase; x$weather_export <- export
            add_dpart(how, set, paste0("outlook_", t), x)
          }
        }
      }
    }
  }
  file.copy(file.path(d, "metadata.json"),
            file.path(store_dir, "metadata", paste0(usecase, "__", meta$crop, ".json")))
}
for (t in c(tables, outlook)) {
  if (length(parts[[t]]) == 0) next
  arrow::write_dataset(dplyr::bind_rows(parts[[t]]), file.path(store_dir, t), format = "parquet",
                       partitioning = c("country", "crop", "usecase"))
}
for (k in names(dparts)) {
  arrow::write_dataset(dplyr::bind_rows(dparts[[k]]), file.path(store_dir, "districts", k), format = "parquet",
                       partitioning = c("country", "crop", "usecase"))
}
for (k in names(aparts)) {
  arrow::write_dataset(dplyr::bind_rows(aparts[[k]]), file.path(store_dir, "areas", k), format = "parquet",
                       partitioning = c("country", "crop", "usecase"))
}
if (build_districts && length(district_cache)) {
  bdir <- file.path(store_dir, "districts", "boundaries")
  dir.create(bdir, recursive = TRUE, showWarnings = FALSE)
  old_s2 <- sf::sf_use_s2(FALSE)
  for (iso3 in names(district_cache)) {
    g <- sf::st_simplify(district_cache[[iso3]], dTolerance = 0.005, preserveTopology = TRUE)  # degrees
    sf::st_write(g, file.path(bdir, paste0(iso3, "_ADM2.geojson")), quiet = TRUE, delete_dsn = TRUE)
  }
  sf::sf_use_s2(old_s2)
}
if (build_outlook) {
  jsonlite::write_json(list(
    rains_start = sprintf("%s rule of main/DSSAT/onset_rules.csv (%s), dry day < %g mm, searched over the first %d days",
                          OUTLOOK_ONSET_RULE, describe_onset_tier(tiers[1, ]), OUTLOOK_DRY_MM, OUTLOOK_SEARCH_DAYS),
    rains_end = sprintf("first day from day %d with < %g mm over %d days", OUTLOOK_END$from, OUTLOOK_END$mm, OUTLOOK_END$days),
    dry_spell = sprintf("%d or more days in a row with < %g mm", OUTLOOK_SPELL$days, OUTLOOK_SPELL$mm),
    after_planting_days = OUTLOOK_AFTER_PLANTING),
    file.path(store_dir, "metadata", "outlook_definitions.json"), auto_unbox = TRUE, pretty = TRUE)
}
jsonlite::write_json(list(built = as.character(Sys.Date()),
                          planting_date_cutoff = if (is.na(pdat_cutoff)) NULL else as.character(pdat_cutoff),
                          past_days = past_days,
                          keep_past_dates_for = keep_past_for,
                          districts = if (build_districts) list(
                            source = "geoBoundaries ADM2 (points outside every polygon: district of the nearest point inside one)",
                            spatial_aggregate_by = spatial_aggregate_by, point_sets = POINT_SETS,
                            order = "spatial aggregate within each member, then statistics over members, then ranks")),
                     file.path(store_dir, "metadata", "store_info.json"), auto_unbox = TRUE, pretty = TRUE, null = "null")
message("Members dashboard store written to: ", store_dir)
message("Run the app with: shiny::runApp('main/dashboard/members_dashboard_app')")

### Laptop bundle: app + store + level-0 GADM outlines of the countries in it
if (!("--skip-bundle" %in% cli)) {
  bundle <- file.path(results_dir, "members_dashboard_app_bundle")
  if (dir.exists(bundle)) unlink(bundle, recursive = TRUE)
  dir.create(file.path(bundle, "data"), recursive = TRUE)
  file.copy(file.path(script_dir, "members_dashboard_app", "app.R"), bundle)
  file.copy(store_dir, file.path(bundle, "data"), recursive = TRUE)
  countries <- unique(unlist(lapply(parts$recommendations, function(x) unique(x$country))))
  for (cn in countries) {
    iso3 <- suppressWarnings(countrycode::countrycode(cn, "country.name", "iso3c"))
    src <- file.path(repo_root, "data", "countries", iso3, "admin", "gadm", paste0("gadm41_", iso3, "_0_pk.rds"))
    if (is.na(iso3) || !file.exists(src)) { warning("No cached boundary for ", cn); next }
    dst <- file.path(bundle, "data", "countries", iso3, "admin", "gadm")
    dir.create(dst, recursive = TRUE)
    file.copy(src, dst)
  }
  writeLines(c(
    "Members dashboard: planting-date and cultivar recommendations from forecast members. Each side of",
    "the page picks a model run (nutrient scenario, bias correction, planting dates) and a farmer strategy.",
    "", "Run in R from this folder:", "  shiny::runApp('.')", "",
    "Packages: shiny, arrow, dplyr, leaflet, plotly, DT, countrycode, sf, terra, maps."),
    file.path(bundle, "README.txt"))
  zip_file <- paste0(bundle, ".zip")
  if (file.exists(zip_file)) file.remove(zip_file)
  old <- setwd(results_dir)
  utils::zip(basename(zip_file), basename(bundle), flags = "-rq")
  setwd(old)
  message("Bundle: ", bundle, " and ", zip_file,
          sprintf(" (%.1f MB)", file.info(zip_file)$size / 1e6))
}
