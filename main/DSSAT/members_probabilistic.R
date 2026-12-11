###############################################################################
# Probabilistic outputs of an ensemble-member run (usecase key ensemble_members)
#
# Every point x option (cultivar x planting date) has one yield per forecast
# member. Runs that don't reach maturity before the weather ends keep their
# harvested yield, as in the ensemble-mean route, and are counted
# (p_unfinished). Two choices per point:
#   risk-neutral: highest mean yield over members
#   risk-averse:  highest 10th-percentile yield (the yield beaten in 9 of 10
#                 members)
# Shortfall: yield below shortfall_fraction x the median yield of the point's
# best option (by median). Tables, figures, README.md and manifest.json go to
# result/DSSAT/AOI/members/probabilistic/.
###############################################################################

CULTIVAR_COLOURS <- c(Short = "#E69F00", Medium = "#009E73", Long = "#0072B2")
PANEL_NEUTRAL <- "Risk-neutral: best average"
PANEL_AVERSE <- "Risk-averse: best bad season (P10)"

### Point x option statistics over members
member_option_stats <- function(df, shortfall_fraction = 0.5) {
  # district inputs carry an aggregated "unfinished" instead of MDAT
  if (!"unfinished" %in% names(df)) df$unfinished <- is.na(df$MDAT)
  df <- df %>%
    dplyr::mutate(week = TRNO - 1L, PDAT = as.Date(PDAT))
  # members where the option has the point's top yield (ties share the win)
  best <- df %>%
    dplyr::group_by(zone, XLAT, LONG, member) %>%
    dplyr::mutate(is_best = (HWAH == max(HWAH)) / sum(HWAH == max(HWAH))) %>%
    dplyr::ungroup()
  stats <- best %>%
    dplyr::group_by(zone, XLAT, LONG, Cultivar, week, PDAT) %>%
    dplyr::summarise(
      n_members = dplyr::n(), mean = mean(HWAH), median = stats::median(HWAH),
      p10 = stats::quantile(HWAH, 0.1, names = FALSE),
      p90 = stats::quantile(HWAH, 0.9, names = FALSE),
      p_unfinished = mean(unfinished), p_best = sum(is_best) / dplyr::n(),
      yields = list(HWAH), .groups = "drop")
  stats <- stats %>%
    dplyr::group_by(zone, XLAT, LONG) %>%
    dplyr::mutate(shortfall_kg_ha = shortfall_fraction * max(median)) %>%
    dplyr::ungroup()
  stats$p_shortfall <- mapply(function(y, t) mean(y < t), stats$yields, stats$shortfall_kg_ha)
  stats$yields <- NULL
  stats
}

### One row per point: risk-neutral and risk-averse choices and their trade-off
member_choices <- function(stats) {
  pick <- function(d, col) d[order(-d[[col]], -d$mean), ][1, ]
  stats %>%
    dplyr::group_by(zone, XLAT, LONG) %>%
    dplyr::group_modify(function(d, k) {
      n <- pick(d, "mean"); a <- pick(d, "p10")
      tibble::tibble(
        neutral_cultivar = n$Cultivar, neutral_week = n$week, neutral_pdat = n$PDAT,
        neutral_mean = n$mean, neutral_p10 = n$p10, neutral_p_shortfall = n$p_shortfall,
        neutral_p_best = n$p_best, neutral_p_unfinished = n$p_unfinished,
        averse_cultivar = a$Cultivar, averse_week = a$week, averse_pdat = a$PDAT,
        averse_mean = a$mean, averse_p10 = a$p10, averse_p_shortfall = a$p_shortfall,
        averse_p_best = a$p_best, averse_p_unfinished = a$p_unfinished,
        choices_differ = n$Cultivar != a$Cultivar || n$week != a$week,
        mean_given_up = n$mean - a$mean, p10_gained = a$p10 - n$p10)
    }) %>%
    dplyr::ungroup()
}

### Country outline as a polygon data frame (GADM cache, else maps::world)
member_country_outline <- function(country_name, repo_root) {
  tryCatch({
    iso3 <- countrycode::countrycode(country_name, "country.name", "iso3c")
    adm0 <- sf::st_as_sf(geodata::gadm(
      country = iso3, level = 0, path = file.path(repo_root, "data", "countries", iso3, "admin")))
    xy <- sf::st_coordinates(adm0)
    data.frame(long = xy[, "X"], lat = xy[, "Y"], group = paste(xy[, "L2"], xy[, "L1"]))
  }, error = function(e) ggplot2::map_data("world", region = country_name))
}

member_map_base <- function(outline) {
  ggplot2::ggplot() +
    ggplot2::geom_polygon(data = outline, ggplot2::aes(long, lat, group = group),
                          fill = "grey95", colour = "grey55", linewidth = 0.3) +
    ggplot2::coord_quickmap() +
    ggplot2::theme_minimal(base_size = 10) +
    ggplot2::theme(axis.title = ggplot2::element_blank(), panel.grid = ggplot2::element_blank(),
                   legend.position = "bottom")
}

### Figures: one function per figure, each returns the ggplot
fig_member_choice_maps <- function(choices, outline) {
  long <- dplyr::bind_rows(
    dplyr::transmute(choices, XLAT, LONG, panel = PANEL_NEUTRAL, Cultivar = neutral_cultivar),
    dplyr::transmute(choices, XLAT, LONG, panel = PANEL_AVERSE, Cultivar = averse_cultivar))
  member_map_base(outline) +
    ggplot2::geom_point(data = long, ggplot2::aes(LONG, XLAT, colour = Cultivar, shape = Cultivar), size = 1.2) +
    ggplot2::scale_colour_manual(values = CULTIVAR_COLOURS) +
    ggplot2::facet_wrap(~factor(panel, c(PANEL_NEUTRAL, PANEL_AVERSE))) +
    ggplot2::labs(title = "Recommended cultivar by attitude to risk")
}

fig_member_date_maps <- function(choices, outline) {
  long <- dplyr::bind_rows(
    dplyr::transmute(choices, XLAT, LONG, panel = PANEL_NEUTRAL, week = neutral_week),
    dplyr::transmute(choices, XLAT, LONG, panel = PANEL_AVERSE, week = averse_week))
  member_map_base(outline) +
    ggplot2::geom_point(data = long, ggplot2::aes(LONG, XLAT, colour = week), size = 1.2) +
    ggplot2::scale_colour_steps(low = "#DEEBF7", high = "#08306B", breaks = 0:7, limits = c(0, 7),
                                name = "Weeks after first planting date") +
    ggplot2::facet_wrap(~factor(panel, c(PANEL_NEUTRAL, PANEL_AVERSE))) +
    ggplot2::labs(title = "Recommended planting date by attitude to risk")
}

fig_member_cost_map <- function(choices, outline) {
  d <- dplyr::mutate(choices, give_up_pct = 100 * mean_given_up / neutral_mean)
  member_map_base(outline) +
    ggplot2::geom_point(data = d[!d$choices_differ, ], ggplot2::aes(LONG, XLAT), colour = "grey70", size = 0.8) +
    ggplot2::geom_point(data = d[d$choices_differ, ], ggplot2::aes(LONG, XLAT, colour = give_up_pct), size = 1.3) +
    ggplot2::scale_colour_steps(low = "#FEE6CE", high = "#A63603", name = "Mean yield given up (%)") +
    ggplot2::labs(title = "Cost of playing safe",
                  subtitle = "Coloured: risk-averse choice differs\nGrey: both attitudes pick the same option")
}

fig_member_confidence_map <- function(choices, outline) {
  member_map_base(outline) +
    ggplot2::geom_point(data = choices, ggplot2::aes(LONG, XLAT, colour = 100 * neutral_p_best), size = 1.2) +
    ggplot2::scale_colour_steps(low = "#EFEDF5", high = "#3F007D", limits = c(0, 100),
                                name = "Members (%)") +
    ggplot2::labs(title = "Confidence in the risk-neutral choice",
                  subtitle = "Share of members in which it is the best option")
}

fig_member_yield_range <- function(zone_stats) {
  ggplot2::ggplot(zone_stats, ggplot2::aes(week, colour = Cultivar, fill = Cultivar)) +
    ggplot2::geom_ribbon(ggplot2::aes(ymin = p10 / 1000, ymax = p90 / 1000), alpha = 0.18, colour = NA) +
    ggplot2::geom_line(ggplot2::aes(y = median / 1000), linewidth = 0.8) +
    ggplot2::scale_colour_manual(values = CULTIVAR_COLOURS) +
    ggplot2::scale_fill_manual(values = CULTIVAR_COLOURS) +
    ggplot2::scale_x_continuous(breaks = 0:7) +
    ggplot2::facet_wrap(~zone) +
    ggplot2::labs(x = "Weeks after first planting date", y = "Yield (t/ha)",
                  title = "Yield range across forecast members",
                  subtitle = "Line: median; band: 10th-90th percentile (medians over the zone's points)") +
    ggplot2::theme_minimal(base_size = 10) + ggplot2::theme(legend.position = "bottom")
}

fig_member_shortfall <- function(zone_stats, shortfall_fraction) {
  ggplot2::ggplot(zone_stats, ggplot2::aes(week, factor(Cultivar, names(CULTIVAR_COLOURS)), fill = 100 * p_shortfall)) +
    ggplot2::geom_tile(colour = "white") +
    ggplot2::geom_text(ggplot2::aes(label = sprintf("%.0f", 100 * p_shortfall),
                                    colour = p_shortfall > 0.6), size = 2.8, show.legend = FALSE) +
    ggplot2::scale_colour_manual(values = c(`TRUE` = "white", `FALSE` = "grey15")) +
    ggplot2::scale_fill_steps(low = "#FFF5EB", high = "#D94801", limits = c(0, 100), name = "Chance (%)") +
    ggplot2::scale_x_continuous(breaks = 0:7) +
    ggplot2::facet_wrap(~zone, ncol = 1) +
    ggplot2::labs(x = "Weeks after first planting date", y = NULL,
                  title = sprintf("Chance of a poor season (yield below %.0f%% of the point's best median)",
                                  100 * shortfall_fraction)) +
    ggplot2::theme_minimal(base_size = 10)
}

fig_member_tradeoff <- function(zone_stats) {
  ggplot2::ggplot(zone_stats, ggplot2::aes(mean / 1000, p10 / 1000, colour = Cultivar)) +
    ggplot2::geom_path(ggplot2::aes(group = Cultivar), linewidth = 0.4, alpha = 0.6) +
    ggplot2::geom_point(size = 2) +
    ggrepel::geom_text_repel(ggplot2::aes(label = week), size = 2.5, show.legend = FALSE,
                             min.segment.length = 0.3, max.overlaps = Inf, seed = 1) +
    ggplot2::scale_colour_manual(values = CULTIVAR_COLOURS) +
    ggplot2::facet_wrap(~zone, scales = "free") +
    ggplot2::labs(x = "Mean yield (t/ha)", y = "10th-percentile yield (t/ha)",
                  title = "Average yield vs bad-season yield for each option",
                  subtitle = "Labels: weeks after first planting date. Up = safer, right = higher on average") +
    ggplot2::theme_minimal(base_size = 10) + ggplot2::theme(legend.position = "bottom")
}

### Write tables, figures, README and manifest
write_members_probabilistic <- function(
    complete_usecase, repo_root, all_members, shortfall_fraction = 0.5) {
  out_dir <- file.path(
    project_usecase_dir(repo_root, complete_usecase$country_name, complete_usecase$use_case_name),
    complete_usecase$crop, "result", "DSSAT", "AOI", "members", "probabilistic")
  dir.create(file.path(out_dir, "figures"), recursive = TRUE, showWarnings = FALSE)

  stats <- member_option_stats(all_members, shortfall_fraction)
  mask_file <- find_crop_mask_file(complete_usecase$crop, file.path(repo_root, "Landing", "crop_masks"),
                                   must_exist = FALSE, country = complete_usecase$country_name)
  pts <- dplyr::distinct(stats, XLAT, LONG)
  pts$in_crop_mask <- if (is.na(mask_file)) TRUE else
    !is.na(terra::extract(terra::rast(mask_file), pts[, c("LONG", "XLAT")])[[2]])
  stats <- dplyr::left_join(stats, pts, by = c("XLAT", "LONG"))
  choices <- dplyr::left_join(member_choices(stats), pts, by = c("XLAT", "LONG"))

  in_mask <- stats[stats$in_crop_mask, ]
  zone_stats <- in_mask %>%
    dplyr::group_by(zone, Cultivar, week) %>%
    dplyr::summarise(n_points = dplyr::n(), mean = stats::median(mean), median = stats::median(median),
                     p10 = stats::median(p10), p90 = stats::median(p90),
                     p_shortfall = mean(p_shortfall), p_unfinished = mean(p_unfinished),
                     .groups = "drop")
  counts <- choices[choices$in_crop_mask, ] %>%
    dplyr::count(zone, neutral_cultivar, averse_cultivar, name = "n_points")

  utils::write.csv(stats, gzfile(file.path(out_dir, "option_stats_by_point.csv.gz")), row.names = FALSE)
  utils::write.csv(choices, file.path(out_dir, "choices_by_point.csv"), row.names = FALSE)
  utils::write.csv(zone_stats, file.path(out_dir, "option_stats_by_zone.csv"), row.names = FALSE)
  utils::write.csv(counts, file.path(out_dir, "choice_counts_by_zone.csv"), row.names = FALSE)

  outline <- member_country_outline(complete_usecase$country_name, repo_root)
  cm <- choices[choices$in_crop_mask, ]
  figs <- list(
    "01_cultivar_by_risk_attitude.png" = list(fig_member_choice_maps(cm, outline), 7, 6.5),
    "02_planting_date_by_risk_attitude.png" = list(fig_member_date_maps(cm, outline), 7, 6.5),
    "03_cost_of_playing_safe.png" = list(fig_member_cost_map(cm, outline), 5, 6.5),
    "04_confidence_in_choice.png" = list(fig_member_confidence_map(cm, outline), 5, 6.5),
    "05_yield_range_by_date.png" = list(fig_member_yield_range(zone_stats), 10, 4.5),
    "06_chance_of_poor_season.png" = list(fig_member_shortfall(zone_stats, shortfall_fraction), 7, 6),
    "07_mean_vs_bad_season_yield.png" = list(fig_member_tradeoff(zone_stats), 10, 4.5))
  for (f in names(figs)) {
    ggplot2::ggsave(file.path(out_dir, "figures", f), figs[[f]][[1]],
                    width = figs[[f]][[2]], height = figs[[f]][[3]], dpi = 200, bg = "white")
  }

  members <- sort(unique(all_members$member))
  jsonlite::write_json(list(
    usecase = complete_usecase$use_case_name, country = complete_usecase$country_name,
    crop = complete_usecase$crop, members = members, n_members = length(members),
    n_points = nrow(pts), n_points_crop_mask = sum(pts$in_crop_mask),
    shortfall_fraction = shortfall_fraction,
    git_commit = tryCatch(system2("git", c("-C", repo_root, "rev-parse", "HEAD"), stdout = TRUE),
                          error = function(e) NA),
    config = complete_usecase[c("season_year", "season_start_month", "lead_months", "varietyids",
                                "zones", "planting_dates_file", "planting_dates_column",
                                "bc_obs_window")]),
    file.path(out_dir, "manifest.json"), auto_unbox = TRUE, pretty = TRUE, null = "null")
  writeLines(members_readme(shortfall_fraction,
                              if (exists("nitrogen_note")) nitrogen_note(complete_usecase) else "water-limited (nitrogen not limiting)"), file.path(out_dir, "README.md"))
  message("Probabilistic outputs written to: ", out_dir)
  invisible(out_dir)
}

members_readme <- function(shortfall_fraction, nitrogen = "water-limited (nitrogen not limiting)") {
  c(
    "# Probabilistic results from the forecast ensemble members",
    "",
    "Written by `write_members_probabilistic()` (`main/DSSAT/members_probabilistic.R`).",
    "Each point x option (cultivar x planting date) was simulated once per member.",
    "Runs that didn't mature before the weather ended keep their harvested yield (lower bound).",
    "",
    "## Definitions",
    "- **Option:** cultivar x planting date; `week` = weeks after the first planting date (0-7).",
    "- **Risk-neutral choice:** the option with the highest mean yield over members.",
    "- **Risk-averse choice:** the option with the highest 10th-percentile yield (`p10`), i.e. the",
    "  yield reached in 9 of 10 members. Ties go to the higher mean.",
    sprintf("- **Poor season (shortfall):** yield below %.0f%% of the median yield of the point's best", 100 * shortfall_fraction),
    "  option (by median); `p_shortfall` is the share of members with one.",
    "- **p_best:** share of members in which the option has the point's top yield.",
    "- **p_unfinished:** share of members in which the crop didn't mature before the weather ended.",
    "- Zone summaries and figures use points inside the crop mask only.",
    "",
    "## Tables",
    "| File | Contents |",
    "|---|---|",
    "| `option_stats_by_point.csv.gz` | Every point x option: mean, median, p10, p90, p_shortfall, p_best, p_unfinished, in_crop_mask |",
    "| `choices_by_point.csv` | Risk-neutral and risk-averse choice per point, their statistics, `choices_differ`, `mean_given_up`, `p10_gained` |",
    "| `option_stats_by_zone.csv` | Per zone x option: medians over points of mean/median/p10/p90; mean p_shortfall and p_unfinished |",
    "| `choice_counts_by_zone.csv` | Points per zone by (risk-neutral cultivar, risk-averse cultivar) |",
    "",
    "## Figures (`figures/`)",
    "| Figure | Question | Source (columns) | Function |",
    "|---|---|---|---|",
    "| `01_cultivar_by_risk_attitude.png` | Which cultivar if I want the best average, or the best bad season? | `choices_by_point.csv` (`neutral_cultivar`, `averse_cultivar`) | `fig_member_choice_maps()` |",
    "| `02_planting_date_by_risk_attitude.png` | When to plant under each attitude? | `choices_by_point.csv` (`neutral_week`, `averse_week`) | `fig_member_date_maps()` |",
    "| `03_cost_of_playing_safe.png` | Where does playing safe change the advice, and how much average yield does it cost? | `choices_by_point.csv` (`choices_differ`, `mean_given_up`, `neutral_mean`) | `fig_member_cost_map()` |",
    "| `04_confidence_in_choice.png` | How often is the risk-neutral choice actually the best? | `choices_by_point.csv` (`neutral_p_best`) | `fig_member_confidence_map()` |",
    "| `05_yield_range_by_date.png` | How much can yield vary for each cultivar and date? | `option_stats_by_zone.csv` (`median`, `p10`, `p90`) | `fig_member_yield_range()` |",
    "| `06_chance_of_poor_season.png` | What is the chance of a poor season for each option? | `option_stats_by_zone.csv` (`p_shortfall`) | `fig_member_shortfall()` |",
    "| `07_mean_vs_bad_season_yield.png` | Which options trade average yield for safety? | `option_stats_by_zone.csv` (`mean`, `p10`) | `fig_member_tradeoff()` |",
    "",
    paste0("Yields are for comparing options only (", nitrogen, "), not expected farm yields."))
}
