#!/usr/bin/env Rscript
###############################################################################
# Script: members_district_report.R
# Purpose: PDF report of one members run, one page per district, from the
#          members dashboard store (build_members_dashboard_store.R, district
#          tables). No yields are shown, only rankings:
#            page 1    run assumptions (from the usecase config) and maps of
#                      the recommended cultivar and planting date of the
#                      yield-maximising and expected-shortfall strategies
#            district  ranking of every cultivar x planting date for both
#                      strategies, the best cultivar per planting date, and
#                      the season outlook (rains start / stop, weekly rain,
#                      dry spells, first 4 weeks after each planting date)
#
# Usage:
#   Rscript main/dashboard/members_district_report.R --usecase <usecase> --crop <crop> [options]
#
#   --usecase   usecase directory basename in the store (required)
#   --crop      crop in the store (required)
#   --country   only needed if the usecase is in the store for several countries
#   --store     store folder (default data/usecases/results/members_dashboard_store)
#   --spatial-aggregate-by  median or mean (default: the first one in the store)
#   --crop-mask district values from the crop-mask points only
#   --config    usecase config yml (default: found under usecases/ by use_case_name)
#   --top       options listed per strategy (default: all)
#   --out       PDF file (default data/usecases/results/reports/<usecase>__<crop>_districts.pdf)
###############################################################################

suppressPackageStartupMessages({
  library(dplyr)
  library(ggplot2)
  library(patchwork)
})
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
point_set <- if ("--crop-mask" %in% cli) "crop_mask" else "all"
n_top <- as.integer(arg("--top", NA))
out_pdf <- arg("--out", file.path(repo_root, "data", "usecases", "results", "reports",
                                  sprintf("%s__%s_districts.pdf", usecase, crop)))

district_dir <- file.path(store_dir, "districts")
hows <- intersect(c("median", "mean"), list.dirs(district_dir, full.names = FALSE, recursive = FALSE))
if (!length(hows)) stop("No district tables in ", store_dir, " - rebuild it with --build-districts TRUE")
how <- arg("--spatial-aggregate-by", hows[1])
if (!how %in% hows) stop("--spatial-aggregate-by ", how, " not in the store (has: ", paste(hows, collapse = ", "), ")")

read_table <- function(t) {
  d <- arrow::open_dataset(file.path(district_dir, how, point_set, t)) %>%
    filter(usecase == !!usecase, crop == !!crop)
  if (!is.null(arg("--country"))) d <- filter(d, country == !!arg("--country"))
  collect(d)
}
opts <- read_table("options")
if (!nrow(opts)) stop("No district options for ", usecase, " / ", crop, " in ", store_dir)
country <- unique(opts$country)
if (length(country) > 1) stop("Usecase in the store for several countries; pass --country")
weekly <- read_table("outlook_weekly")
site <- read_table("outlook_site")
planting <- read_table("outlook_planting")
meta <- jsonlite::fromJSON(file.path(store_dir, "metadata", sprintf("%s__%s.json", usecase, crop)))
ol_def <- jsonlite::fromJSON(file.path(store_dir, "metadata", "outlook_definitions.json"))
iso3 <- countrycode::countrycode(country, "country.name", "iso3c")
districts <- sf::st_read(file.path(district_dir, "boundaries", paste0(iso3, "_ADM2.geojson")), quiet = TRUE)

STRATEGIES <- c(yield_max = "Yield-maximising", expected_shortfall = "Expected-shortfall")
STRATEGY_NOTE <- c(yield_max = "best average over the forecasts",
                   expected_shortfall = "best average over the worst 10% of forecasts")
CANONICAL_CULTIVAR_ORDER <- c("Short", "Medium", "AVERAGE", "Long", "Longer")
cultivars <- {
  p <- unique(opts$Cultivar)
  c(intersect(CANONICAL_CULTIVAR_ORDER, p), sort(setdiff(p, CANONICAL_CULTIVAR_ORDER)))
}
# Same cultivar colours as the dashboards
pal <- leaflet::colorFactor("Dark2", domain = sort(unique(arrow::open_dataset(file.path(store_dir, "options")) %>%
                                                     distinct(Cultivar) %>% collect() %>% pull(Cultivar))))
CULTIVAR_COLORS <- setNames(pal(cultivars), cultivars)
OL_COLORS <- c(start = "#1baf7a", stop = "#eda100", rain = "#2a78d6", dry = "#eb6834")
fmt_d <- function(d) sub("^0", "", format(as.Date(d), "%d %b"))

# Usecase config: the run assumptions on page 1 come from it
find_config <- function() {
  if (!is.null(arg("--config"))) return(yaml::read_yaml(arg("--config")))
  fs <- list.files(file.path(repo_root, "usecases"), "\\.ya?ml$", recursive = TRUE, full.names = TRUE)
  fs <- fs[!grepl("ipynb_checkpoints|legacy", fs)]
  for (f in fs[order(!grepl("/configs/", fs))]) {
    y <- tryCatch(yaml::read_yaml(f), error = function(e) NULL)
    if (is.list(y) && identical(paste0("useCase_", y$country_name, "_", y$use_case_name), usecase) &&
        identical(tolower(y$crop %||% ""), tolower(crop))) return(y)
  }
  warning("No config found for ", usecase, " under usecases/; assumptions taken from the store metadata")
  NULL
}
cfg <- find_config()
usecase_name <- cfg$use_case_name %||% sub("^useCase_[^_]+_", "", usecase)
scenario <- if (!is.null(cfg)) {
  fert <- isTRUE(cfg$fert_grid_search) || length(cfg$fert_N_rates)
  lim <- c("Water", if (isTRUE(cfg$simulate_N) || fert) "nitrogen", if (isTRUE(cfg$simulate_P)) "phosphorus")
  sprintf("%s limited scenario%s", sub(", ([a-z]+)$", " and \\1", paste(lim, collapse = ", ")),
          if (fert) ", several fertilizer rates compared" else if (length(lim) > 1) ", no fertilizer" else "")
} else meta$nitrogen %||% "Water limited scenario"
init_month <- {
  m <- (cfg$season_start_month %||% meta$forecast$season_start_month) - (cfg$lead_months %||% meta$forecast$lead_months %||% 0)
  y <- cfg$season_year %||% meta$forecast$season_year
  as.Date(sprintf("%d-%02d-01", y + (m - 1) %/% 12, (m - 1) %% 12 + 1))
}
n_dates <- meta$planting_dates$n_dates %||% max(tapply(opts$PDAT, opts$district, function(x) length(unique(x))))
assumptions <- c(
  scenario,
  sprintf("Forecast of %s", format(init_month, "%B %Y")),
  if (isFALSE(cfg$ensemble_members)) "Simulations from the average of the forecast members"
  else sprintf("Simulations from %d forecast members", meta$forecast$n_members),
  sprintf("Cultivars: %s", paste(cultivars, collapse = ", ")),
  sprintf("%d planting dates per location, one week apart%s", n_dates,
          if (!is.null(cfg$planting_dates_file)) ", from a start date set for each location" else ""),
  switch(as.character(cfg$index_soilwat %||% meta$initial_soil_water_index %||% ""),
         "0" = "Soil starts dry", "1" = "Soil starts at full water capacity", NULL),
  sprintf("District result: the %s over the district's %s", how,
          if (point_set == "crop_mask") "cropland locations" else "locations"),
  sprintf("Yield-maximising strategy: %s", STRATEGY_NOTE[["yield_max"]]),
  sprintf("Expected-shortfall strategy: %s", STRATEGY_NOTE[["expected_shortfall"]])
)
theme_set(theme_minimal(base_size = 8) + theme(plot.title = element_text(size = 9, face = "bold"),
                                               panel.grid.minor = element_blank()))

### Page 1: recommended cultivar and planting date of both strategies
best <- opts %>%
  tidyr::pivot_longer(c(rank_yield_max, rank_expected_shortfall), names_to = "strategy", values_to = "rank") %>%
  filter(rank == 1) %>%
  mutate(strategy = sub("^rank_", "", strategy), PDAT = as.Date(PDAT))
date_levels <- fmt_d(sort(unique(best$PDAT)))  # same colours on both maps
no_pts <- function(x) ifelse(is.na(x), "No points", x)
summary_map <- function(id, what) {
  b <- best[best$strategy == id, ]
  g <- left_join(districts, b, by = "district")
  fill <- if (what == "cultivar") factor(g$Cultivar, cultivars) else factor(ifelse(is.na(g$PDAT), NA, fmt_d(g$PDAT)), date_levels)
  p <- ggplot(g) + geom_sf(aes(fill = fill), colour = "white", linewidth = 0.2, show.legend = TRUE) +
    labs(title = sprintf("%s strategy", STRATEGIES[[id]]), fill = NULL) +
    theme_void(base_size = 8) + theme(plot.title = element_text(size = 9, face = "bold"))
  if (what == "cultivar") p + scale_fill_manual(values = CULTIVAR_COLORS, drop = FALSE, na.value = "grey85", labels = no_pts)
  else p + scale_fill_viridis_d(option = "plasma", direction = -1, end = 0.9, drop = FALSE, na.value = "grey85",
                                labels = no_pts)
}
summary_text <- paste(c("Assumptions", paste("\u2022", assumptions), "", paste("usecasename:", usecase_name)),
                      collapse = "\n")
# One row per recommendation, both strategies side by side with a shared legend
map_row <- function(what) wrap_elements(full = (summary_map("yield_max", what) | summary_map("expected_shortfall", what)) +
  plot_layout(guides = "collect") +
  plot_annotation(title = if (what == "cultivar") "Recommended cultivar" else "Recommended planting date",
                  theme = theme(plot.title = element_text(size = 11, face = "bold"))))
page1 <- map_row("cultivar") / map_row("date") +
  plot_annotation(title = sprintf("Planting date and cultivar advice by district: %s %s", country, tolower(crop)),
                  subtitle = summary_text,
                  theme = theme(plot.title = element_text(size = 13, face = "bold"),
                                plot.subtitle = element_text(size = 8, lineheight = 1.2)))

### District page
week_range <- function(w, s, pd) {
  last <- max(c(as.Date(s$end_p75) + 7, if (length(pd)) max(pd) + 35), na.rm = TRUE)
  c(min(as.Date(w$week_start)) - 3, min(last, max(as.Date(w$week_start)) + 7))
}
season_marks <- function(s, pd) {
  l <- list()
  if (!is.na(s$govt_onset_start %||% NA))
    l <- c(l, list(annotate("rect", xmin = as.Date(s$govt_onset_start), xmax = as.Date(s$govt_onset_end) + 1,
                            ymin = -Inf, ymax = Inf, fill = "grey60", alpha = 0.25)))
  if (length(pd)) l <- c(l, list(geom_vline(xintercept = pd, linetype = "dashed", colour = "grey35", linewidth = 0.3)))
  l
}
date_x <- function(lims) scale_x_date(limits = lims, date_breaks = "2 weeks", labels = fmt_d, expand = c(0, 0))

district_page <- function(dn) {
  o <- opts[opts$district == dn, ] %>% mutate(PDAT = as.Date(PDAT))
  w <- weekly[weekly$district == dn, ] %>% mutate(week_start = as.Date(week_start), mid = week_start + 3)
  s <- site[site$district == dn, ]
  p <- planting[planting$district == dn, ] %>% mutate(PDAT = as.Date(PDAT)) %>% arrange(PDAT)
  pd <- sort(unique(o$PDAT))

  # Ranking of every option, then the best cultivar for each planting date
  n_rank <- min(n_top, nrow(o), na.rm = TRUE)
  ranked <- lapply(names(STRATEGIES), function(id) {
    x <- o[order(o[[paste0("rank_", id)]]), ][seq_len(n_rank), ]
    sprintf("%s, %s", x$Cultivar, fmt_d(x$PDAT))
  })
  tab_rank <- data.frame(Rank = seq_len(n_rank), ranked[[1]], ranked[[2]], check.names = FALSE)
  names(tab_rank)[2:3] <- STRATEGIES
  by_date <- lapply(names(STRATEGIES), function(id) {
    r <- paste0("rank_", id)
    vapply(pd, function(d) { x <- o[o$PDAT == d, ]; x$Cultivar[which.min(x[[r]])] }, "")
  })
  tab_date <- data.frame(`Planting date` = fmt_d(pd), by_date[[1]], by_date[[2]], check.names = FALSE)
  names(tab_date)[2:3] <- STRATEGIES
  table_block <- function(tab, title, subtitle) {
    g <- gridExtra::tableGrob(tab, rows = NULL, theme = gridExtra::ttheme_minimal(
      base_size = 8, padding = unit(c(4, 2.2), "mm"),
      core = list(fg_params = list(hjust = 0, x = 0.05), bg_params = list(fill = c("grey95", "white"))),
      colhead = list(fg_params = list(hjust = 0, x = 0.05))))
    g$vp <- grid::viewport(y = 1, height = sum(g$heights), just = "top")
    wrap_elements(panel = g) + labs(title = title, subtitle = subtitle) +
      theme(plot.subtitle = element_text(size = 7, colour = "grey30"))
  }
  rank_block <- table_block(tab_rank, "Ranking of cultivar and planting date", "1 = best")
  date_block <- table_block(tab_date, "Best cultivar for each planting date", "If planting on that date")

  lims <- week_range(w, s, pd)
  marks <- season_marks(s, pd)
  ss <- rbind(data.frame(x = w$week_start + 1.5, v = 100 * w$p_start, what = "Rains start"),
              data.frame(x = w$week_start + 4.5, v = 100 * w$p_end, what = "Rains stop"))
  p_ss <- ggplot(ss, aes(x, v, fill = what)) + marks + geom_col(width = 3) +
    scale_fill_manual(values = c("Rains start" = OL_COLORS[["start"]], "Rains stop" = OL_COLORS[["stop"]]), name = NULL) +
    date_x(lims) + labs(title = "When do the rains start and stop?", x = NULL, y = "Chance (%)") +
    theme(legend.position = "top", legend.key.size = unit(3, "mm"))
  p_rain <- ggplot(w, aes(mid, rain_p50)) + marks +
    geom_col(width = 6, fill = OL_COLORS[["rain"]]) +
    geom_errorbar(aes(ymin = rain_p10, ymax = rain_p90), width = 0, colour = "grey45", linewidth = 0.3) +
    date_x(lims) + labs(title = "Rain week by week", subtitle = "Median, bars: 80% range", x = NULL, y = "Rain (mm)")
  p_dry <- ggplot(w, aes(mid, 100 * p_dry)) + marks +
    geom_col(width = 6, fill = OL_COLORS[["dry"]]) +
    date_x(lims) + scale_y_continuous(limits = c(0, 100)) +
    labs(title = "Chance of a dry spell", subtitle = ol_def$dry_spell %||% "", x = NULL, y = "Chance (%)")
  p4 <- if (nrow(p)) {
    pl <- p %>% mutate(x = factor(fmt_d(PDAT), fmt_d(PDAT)))
    a <- ggplot(pl, aes(x, rain30_p50)) + geom_col(fill = OL_COLORS[["rain"]], width = 0.7) +
      geom_errorbar(aes(ymin = rain30_p10, ymax = rain30_p90), width = 0, colour = "grey45", linewidth = 0.3) +
      labs(x = "Planting date", y = "Rain (mm)", subtitle = "Rain (median, bars: 80% range)")
    b <- ggplot(pl, aes(x, 100 * p_dry30)) + geom_col(fill = OL_COLORS[["dry"]], width = 0.7) +
      scale_y_continuous(limits = c(0, 100)) + labs(x = "Planting date", y = "Chance (%)", subtitle = "Chance of a dry spell")
    ((a | b) & theme(axis.text.x = element_text(angle = 45, hjust = 1))) + plot_annotation(title = "The first 4 weeks after each planting date")
  } else plot_spacer()
  p4 <- wrap_elements(full = p4 & theme(plot.title = element_text(size = 9, face = "bold"),
                                        plot.subtitle = element_text(size = 7.5)))

  where <- sprintf("%s, %d locations%s", s$zone[1] %||% o$zone[1], o$n_points[1],
                   if (point_set == "crop_mask") " on cropland" else "")
  onset <- if (nrow(s) && !is.na(s$govt_onset_start)) sprintf(" Grey band: government onset outlook (%s to %s).",
                                                               fmt_d(s$govt_onset_start), fmt_d(s$govt_onset_end)) else ""
  (rank_block | date_block) / (p_ss | p_rain) / (p_dry | p4) +
    plot_layout(heights = c(0.75, 1, 1)) +
    plot_annotation(title = sprintf("%s district", dn), subtitle = paste0(where, ". usecasename: ", usecase_name),
                    caption = paste0("Dashed lines: the planting dates simulated.", onset,
                                     " Chances are the share of forecast members."),
                    theme = theme(plot.title = element_text(size = 14, face = "bold"),
                                  plot.subtitle = element_text(size = 8), plot.caption = element_text(size = 7, hjust = 0)))
}

dir.create(dirname(out_pdf), recursive = TRUE, showWarnings = FALSE)
grDevices::cairo_pdf(out_pdf, width = 8.27, height = 11.69, onefile = TRUE)  # cairo for the bullet glyphs
print(page1)
for (dn in sort(unique(opts$district))) {
  message("  ", dn)
  print(district_page(dn))
}
invisible(grDevices::dev.off())
message("Report written to: ", out_pdf)
