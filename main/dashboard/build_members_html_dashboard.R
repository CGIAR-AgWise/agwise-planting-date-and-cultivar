#!/usr/bin/env Rscript
###############################################################################
# Script: build_members_html_dashboard.R
# Purpose: Self-contained HTML version of the members Shiny dashboard
#          (members_dashboard_app/) for one country, crop and usecase. All the
#          data the app reads from the store (options, member yields, season
#          outlook, district and region tables) is embedded in the page, with
#          Leaflet and Plotly, and the page logic runs in the browser, so the
#          file can be shared and opened offline. Left and right compare two
#          farmer strategies of the run.
#
# Usage:
#   Rscript main/dashboard/build_members_html_dashboard.R --usecase <usecase> --crop <crop> [options]
#
#   --usecase   usecase directory basename in the store (required)
#   --crop      crop in the store (required)
#   --country   only needed if the usecase is in the store for several countries
#   --store     store folder (default data/usecases/results/members_dashboard_store)
#   --out       HTML file (default data/usecases/results/dashboards/<usecase>__<crop>_members.html)
#   --config    usecase config (default: found under usecases/ by usecase name and crop)
###############################################################################

suppressPackageStartupMessages(library(dplyr))
`%||%` <- function(a, b) if (is.null(a)) b else a

cli <- commandArgs(trailingOnly = TRUE)
arg <- function(flag, default = NULL) {
  i <- match(flag, cli)
  if (is.na(i) || i == length(cli)) default else cli[[i + 1]]
}
script_dir <- tryCatch(dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1]))),
                       error = function(e) getwd())
repo_root <- normalizePath(file.path(script_dir, "..", ".."))
usecase <- arg("--usecase"); crop <- arg("--crop")
if (is.null(usecase) || is.null(crop)) stop("--usecase and --crop are required")
store_dir <- arg("--store", file.path(repo_root, "data", "usecases", "results", "members_dashboard_store"))
out_html <- arg("--out", file.path(repo_root, "data", "usecases", "results", "dashboards",
                                   sprintf("%s__%s_members.html", usecase, crop)))
template_dir <- file.path(script_dir, "members_html_dashboard")

read_table <- function(path) {
  if (!dir.exists(path)) return(NULL)
  d <- arrow::open_dataset(path) %>% filter(usecase == !!usecase, crop == !!crop)
  if (!is.null(arg("--country"))) d <- filter(d, country == !!arg("--country"))
  collect(d)
}
opts <- read_table(file.path(store_dir, "options"))
if (is.null(opts) || !nrow(opts)) stop("No options for ", usecase, " / ", crop, " in ", store_dir)
country <- unique(opts$country)
if (length(country) > 1) stop("Usecase in the store for several countries; pass --country")
meta <- jsonlite::fromJSON(file.path(store_dir, "metadata", sprintf("%s__%s.json", usecase, crop)))
ol_def <- {
  f <- file.path(store_dir, "metadata", "outlook_definitions.json")
  if (file.exists(f)) jsonlite::fromJSON(f) else list()
}

# Same cultivar order and colours as the Shiny app (palette over the whole store)
CANONICAL_CULTIVAR_ORDER <- c("Short", "Medium", "AVERAGE", "Long", "Longer")
order_cultivars <- function(x) {
  p <- unique(as.character(x))
  c(intersect(CANONICAL_CULTIVAR_ORDER, p), sort(setdiff(p, CANONICAL_CULTIVAR_ORDER)))
}
all_cultivars <- arrow::open_dataset(file.path(store_dir, "options")) %>% distinct(Cultivar) %>% collect() %>%
  pull(Cultivar) %>% order_cultivars()
pal <- leaflet::colorFactor("Dark2", domain = all_cultivars)
cultivars <- order_cultivars(opts$Cultivar)
zones <- sort(unique(opts$zone))
day <- function(d) as.integer(as.Date(d))

### One unit set (points, or districts of a spatial aggregate x point set), as columns
# Countries without a government onset outlook have no such columns
no_govt_as_na <- function(x) {
  for (k in c("govt_onset_start", "govt_onset_end")) if (!k %in% names(x)) x[[k]] <- as.Date(NA)
  x
}

unit_data <- function(root, district = FALSE) {
  o <- read_table(file.path(root, "options"))
  if (is.null(o) || !nrow(o)) return(NULL)
  y <- read_table(file.path(root, "member_yields"))
  key <- function(d) sprintf("%.4f_%.4f", d$XLAT, d$LONG)
  locs <- o %>% distinct(XLAT, LONG, .keep_all = TRUE) %>% arrange(XLAT, LONG)
  lk <- key(locs)
  o <- o %>% mutate(loc = match(key(.), lk) - 1L, cv = match(Cultivar, cultivars) - 1L) %>% arrange(loc, cv, week)
  members <- sort(unique(y$member))
  y <- y %>% mutate(loc = match(key(.), lk) - 1L, cv = match(Cultivar, cultivars) - 1L, m = match(member, members))
  ym <- matrix(NA_integer_, nrow(o), length(members))
  ym[cbind(match(paste(y$loc, y$cv, y$week), paste(o$loc, o$cv, o$week)), y$m)] <- as.integer(round(y$HWAH))
  ym[is.na(ym)] <- -1L  # missing member yield
  wide <- max(ym) > 32767
  yields <- jsonlite::base64_enc(writeBin(as.vector(t(ym)), raw(), size = if (wide) 4 else 2, endian = "little"))
  r3 <- function(x) round(x, 3)
  out <- list(
    locs = list(lat = locs$XLAT, lon = locs$LONG, zone = match(locs$zone, zones) - 1L,
                mask = as.integer(locs$in_crop_mask),
                district = if (district) locs$district, n_points = if (district) locs$n_points),
    # full precision on the ranked statistics, so ties break as in the Shiny app
    opt = list(loc = o$loc, cv = o$cv, week = o$week, pdat = day(o$PDAT), mean = round(o$mean, 2), median = round(o$median),
               p10 = round(o$p10, 2), p90 = round(o$p90), es10 = round(o$es10, 2), p_best = round(o$p_best, 4),
               p_shortfall = round(o$p_shortfall, 6), p_unfinished = r3(o$p_unfinished %||% 0)),
    n_members = length(members), yields = yields, yields_bytes = if (wide) 4L else 2L)
  site <- read_table(file.path(root, "outlook_site"))
  if (!is.null(site) && nrow(site)) {
    site <- site %>% mutate(loc = match(key(.), lk) - 1L) %>% filter(!is.na(loc))
    site <- no_govt_as_na(site)
    out$site <- c(list(loc = site$loc), lapply(site[, c("start_p25", "start_p50", "start_p75", "end_p25", "end_p50",
                                                        "end_p75", "total_to", "last_day", "govt_onset_start",
                                                        "govt_onset_end")], day),
                 list(p_start_first_week = site$p_start_first_week),
                  lapply(site[, c("p_no_start", "p_no_end")], r3), lapply(site[, c("total_p10", "total_p50", "total_p90")], round))
    w <- read_table(file.path(root, "outlook_weekly")) %>% mutate(loc = match(key(.), lk) - 1L) %>%
      filter(!is.na(loc)) %>% arrange(loc, week)
    out$weekly <- list(loc = w$loc, week = w$week, week_start = day(w$week_start), rain_p10 = round(w$rain_p10, 1),
                       rain_p50 = round(w$rain_p50, 1), rain_p90 = round(w$rain_p90, 1), p_start = r3(w$p_start),
                       p_end = r3(w$p_end), p_dry = r3(w$p_dry))
    p <- read_table(file.path(root, "outlook_planting")) %>% mutate(loc = match(key(.), lk) - 1L) %>%
      filter(!is.na(loc)) %>% arrange(loc, PDAT)
    out$planting <- list(loc = p$loc, pdat = day(p$PDAT), rain30_p10 = round(p$rain30_p10), rain30_p50 = round(p$rain30_p50),
                         rain30_p90 = round(p$rain30_p90), p_dry30 = r3(p$p_dry30))
  }
  out
}


units <- list(points = unit_data(store_dir))
district_dir <- file.path(store_dir, "districts")
hows <- if (dir.exists(district_dir)) intersect(c("median", "mean"), list.dirs(district_dir, FALSE, FALSE)) else character(0)
for (h in hows) for (set in c("all", "crop_mask")) {
  u <- unit_data(file.path(district_dir, h, set), district = TRUE)
  if (!is.null(u)) units[[paste(h, set, sep = "/")]] <- u
}
message("Unit sets: ", paste(names(units), collapse = ", "))

### Season outlook of whole regions (every combination of zones)
areas <- list()
for (h in c("median", "mean")) for (set in c("all", "crop_mask")) {
  s <- read_table(file.path(store_dir, "areas", h, set, "outlook_area_site"))
  w <- read_table(file.path(store_dir, "areas", h, set, "outlook_area_weekly"))
  if (is.null(s) || !nrow(s)) next
  areas[[paste(h, set, sep = "/")]] <- setNames(lapply(s$area, function(a) {
    si <- no_govt_as_na(s[s$area == a, ]); wi <- w[w$area == a, ] %>% arrange(week)
    list(site = c(lapply(si[, c("start_p25", "start_p50", "start_p75", "end_p25", "end_p50", "end_p75", "total_to",
                                "last_day", "govt_onset_start", "govt_onset_end")], day),
                  as.list(si[, c("p_no_start", "p_start_first_week", "p_no_end", "total_p10", "total_p50", "total_p90", "n_points")])),
         weekly = list(week = wi$week, week_start = day(wi$week_start), rain_p10 = wi$rain_p10, rain_p50 = wi$rain_p50,
                       rain_p90 = wi$rain_p90, p_start = wi$p_start, p_end = wi$p_end, p_dry = wi$p_dry))
  }), s$area)
}

### Map layers: neighbours and lakes for an offline basemap, country outline, districts
sf::sf_use_s2(FALSE)
bb <- c(range(opts$LONG) + c(-4, 4), range(opts$XLAT) + c(-4, 4))
clip <- function(g) {
  g <- suppressMessages(suppressWarnings(sf::st_crop(sf::st_make_valid(g), xmin = bb[1], xmax = bb[2], ymin = bb[3], ymax = bb[4])))
  g[!sf::st_is_empty(g), ]
}
geojson <- function(g, tol = 0.01) {
  if (is.null(g) || !nrow(g)) return(NULL)
  g <- suppressWarnings(sf::st_simplify(sf::st_make_valid(g), dTolerance = tol, preserveTopology = TRUE))
  f <- tempfile(fileext = ".geojson")
  sf::st_write(g, f, quiet = TRUE, layer_options = "COORDINATE_PRECISION=3")
  on.exit(unlink(f))
  jsonlite::fromJSON(f, simplifyVector = FALSE)
}
iso3 <- countrycode::countrycode(country, "country.name", "iso3c")
outline <- {
  f <- file.path(repo_root, "data", "countries", iso3, "admin", "gadm", paste0("gadm41_", iso3, "_0_pk.rds"))
  if (file.exists(f)) sf::st_as_sf(terra::vect(f))[0] else NULL
}
district_f <- file.path(district_dir, "boundaries", paste0(iso3, "_ADM2.geojson"))
geo <- list(
  world = geojson(clip(sf::st_as_sf(maps::map("world", plot = FALSE, fill = TRUE))[0]), 0.02),
  lakes = geojson(clip(sf::st_as_sf(maps::map("lakes", plot = FALSE, fill = TRUE))[0]), 0.005),
  outline = geojson(outline, 0.01),
  districts = if (file.exists(district_f)) geojson(sf::st_read(district_f, quiet = TRUE)["district"], 0.005))

### Run description: from the usecase config (see run_text.R)
source(file.path(script_dir, "run_text.R"))
cfg <- find_usecase_config(repo_root, usecase, crop, arg("--config"))
init_m <- meta$forecast$season_start_month - (meta$forecast$lead_months %||% 0)
init_y <- meta$forecast$season_year + (init_m - 1) %/% 12
init_m <- (init_m - 1) %% 12 + 1
info <- list(
  country = country, crop = crop, usecase = usecase, run = cfg$use_case_name %||% sub("^useCase_[^_]+_", "", usecase),
  run_description = run_description(cfg, meta), yields = yields_limited_by(cfg, meta),
  n_members = meta$forecast$n_members,
  init = sprintf("%s %d", month.abb[init_m], init_y), init_long = sprintf("%s %d", month.name[init_m], init_y),
  lead = meta$forecast$lead_months %||% NA, pd_source = meta$planting_dates$source %||% "",
  pd_n = meta$planting_dates$n_dates %||% NA, pd_spacing = meta$planting_dates$spacing_days %||% NA,
  cultivars = paste(vapply(meta$cultivars$cul_line, function(l) strsplit(trimws(l), "\\s+")[[1]][2], ""), collapse = ", "),
  soil_water = meta$initial_soil_water_index %||% NA, wet_threshold = wet_threshold_range(meta) %||% "none",
  wet_sentence = wet_threshold_sentence(meta), rel_weeks = weeks_after_onset(meta), dry_spell_note = dry_spell_threshold_note(meta), govt_band = govt_band_relevant(cfg),
  built = format(Sys.Date(), "%d %B %Y"))

payload <- list(info = info, zones = zones, cultivars = cultivars,
                cultivar_colors = as.list(setNames(pal(cultivars), cultivars)),
                ol_def = ol_def, units = units, areas = areas, geo = geo)
json <- jsonlite::toJSON(payload, auto_unbox = TRUE, null = "null", na = "null", digits = NA)

### Page: template with the libraries, styles, data and script inlined
lib <- function(pkg, path) paste(readLines(system.file(path, package = pkg), warn = FALSE), collapse = "\n")
fill <- function(html, key, value) {
  parts <- strsplit(html, key, fixed = TRUE)[[1]]
  if (length(parts) != 2) stop("Placeholder ", key, " must appear once in the template")
  paste0(parts[1], value, parts[2])
}
html <- paste(readLines(file.path(template_dir, "dashboard.html"), warn = FALSE), collapse = "\n")
html <- fill(html, "{{TITLE}}", sprintf("%s %s: planting date and cultivar recommendations", country, tolower(crop)))
html <- fill(html, "{{LEAFLET_CSS}}", lib("leaflet", "htmlwidgets/lib/leaflet/leaflet.css"))
html <- fill(html, "{{STYLE}}", paste(readLines(file.path(template_dir, "dashboard.css")), collapse = "\n"))
html <- fill(html, "{{LEAFLET_JS}}", lib("leaflet", "htmlwidgets/lib/leaflet/leaflet.js"))
html <- fill(html, "{{PLOTLY_JS}}", lib("plotly", "htmlwidgets/lib/plotlyjs/plotly-latest.min.js"))
html <- fill(html, "{{DATA}}", gsub("</", "<\\/", json, fixed = TRUE))
html <- fill(html, "{{SCRIPT}}", paste(readLines(file.path(template_dir, "dashboard.js")), collapse = "\n"))
dir.create(dirname(out_html), recursive = TRUE, showWarnings = FALSE)
writeLines(html, out_html, useBytes = TRUE)
message(sprintf("Dashboard written to: %s (%.1f MB)", out_html, file.size(out_html) / 1e6))
