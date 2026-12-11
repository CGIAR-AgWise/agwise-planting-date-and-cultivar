#!/usr/bin/env Rscript
###############################################################################
# Script: members_district_report.R
# Purpose: PDF report of one members run, one page per district, from the
#          members dashboard store (build_members_dashboard_store.R, district
#          tables), typeset with XeLaTeX. No yields are shown, only rankings:
#            cover, contents
#            about     run assumptions (from the usecase config), the two
#                      strategies and how to read a district page
#            national  maps of the recommended cultivar and planting date of
#                      the yield-maximising and expected-shortfall strategies,
#                      and the best option per district
#            district  best option of both strategies, ranking of every
#                      cultivar x planting date, the best cultivar per planting
#                      date, and the season outlook (rains start / stop, weekly
#                      rain, dry spells, first 4 weeks after each planting date)
#          Needs xelatex with the fontspec, tikz, booktabs, tocloft and fancyhdr
#          packages, and the Nimbus Sans and P052 fonts (URW base35) (FONT_UI / FONT_BODY).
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
#   --keep-tex  keep the LaTeX source and figures (path printed)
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
FONT_UI <- "Nimbus Sans" # headings, tables and figures
FONT_BODY <- "P052"      # body text
COL_PRIMARY <- "#1B4D3E"
COL_ACCENT <- "#E8A33D"
theme_set(theme_minimal(base_size = 8, base_family = FONT_UI) +
            theme(plot.title = element_text(size = 9, face = "bold", colour = COL_PRIMARY),
                  plot.title.position = "plot", panel.grid.minor = element_blank(),
                  plot.subtitle = element_text(size = 7, colour = "grey30")))
build_dir <- tempfile("district_report_")
dir.create(build_dir)
save_fig <- function(p, name, w, h) {
  ggsave(file.path(build_dir, name), p, width = w, height = h, units = "mm", device = grDevices::cairo_pdf)
  name
}

### Maps: recommended cultivar and planting date of both strategies
best <- opts %>%
  tidyr::pivot_longer(c(rank_yield_max, rank_expected_shortfall), names_to = "strategy", values_to = "rank") %>%
  filter(rank == 1) %>%
  mutate(strategy = sub("^rank_", "", strategy), PDAT = as.Date(PDAT))
date_levels <- fmt_d(sort(unique(best$PDAT)))  # same colours on both maps
no_pts <- function(x) ifelse(is.na(x), "No locations", x)
summary_map <- function(id, what) {
  g <- left_join(districts, best[best$strategy == id, ], by = "district")
  fill <- if (what == "cultivar") factor(g$Cultivar, cultivars) else factor(ifelse(is.na(g$PDAT), NA, fmt_d(g$PDAT)), date_levels)
  p <- ggplot(g) + geom_sf(aes(fill = fill), colour = "white", linewidth = 0.2, show.legend = TRUE) +
    labs(title = sprintf("%s\nstrategy", STRATEGIES[[id]]), fill = NULL) +
    theme_void(base_size = 8, base_family = FONT_UI) +
    theme(plot.title = element_text(size = 9, face = "bold", colour = COL_PRIMARY, hjust = 0.5, lineheight = 1.1))
  if (what == "cultivar") p + scale_fill_manual(values = CULTIVAR_COLORS, drop = FALSE, na.value = "grey85", labels = no_pts)
  else p + scale_fill_viridis_d(option = "plasma", direction = -1, end = 0.9, drop = FALSE, na.value = "grey85",
                                labels = no_pts)
}
map_row <- function(what) (summary_map("yield_max", what) | summary_map("expected_shortfall", what)) +
  plot_layout(guides = "collect")
cover_map <- ggplot(districts) + geom_sf(fill = "#DCE8E2", colour = COL_PRIMARY, linewidth = 0.25) + theme_void()

### District figures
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
date_x <- function(lims) scale_x_date(limits = lims, date_breaks = "1 month", date_minor_breaks = "1 week",
                                       labels = function(d) format(d, "%b"), expand = c(0, 0))

season_figure <- function(w, s, p, pd) {
  lims <- week_range(w, s, pd)
  marks <- season_marks(s, pd)
  ss <- rbind(data.frame(x = w$week_start + 1.5, v = 100 * w$p_start, what = "Rains start"),
              data.frame(x = w$week_start + 4.5, v = 100 * w$p_end, what = "Rains stop"))
  p_ss <- ggplot(ss, aes(x, v, fill = what)) + marks + geom_col(width = 3) +
    scale_fill_manual(values = c("Rains start" = OL_COLORS[["start"]], "Rains stop" = OL_COLORS[["stop"]]), name = NULL) +
    date_x(lims) + labs(title = "When do the rains start and stop?", subtitle = "Chance in each week",
                        x = NULL, y = "Chance (%)") +
    theme(legend.position = "top", legend.justification = "left", legend.key.size = unit(3, "mm"))
  p_rain <- ggplot(w, aes(mid, rain_p50)) + marks +
    geom_col(width = 6, fill = OL_COLORS[["rain"]]) +
    geom_errorbar(aes(ymin = rain_p10, ymax = rain_p90), width = 0, colour = "grey45", linewidth = 0.3) +
    date_x(lims) + labs(title = "Rain week by week", subtitle = "Median, lines: 80% range", x = NULL, y = "Rain (mm)")
  p_dry <- ggplot(w, aes(mid, 100 * p_dry)) + marks +
    geom_col(width = 6, fill = OL_COLORS[["dry"]]) +
    date_x(lims) + scale_y_continuous(limits = c(0, 100)) +
    labs(title = "Chance of a dry spell", subtitle = ol_def$dry_spell %||% "", x = NULL, y = "Chance (%)")
  p4 <- if (nrow(p)) {
    pl <- p %>% mutate(x = factor(fmt_d(PDAT), fmt_d(PDAT)))
    a <- ggplot(pl, aes(x, rain30_p50)) + geom_col(fill = OL_COLORS[["rain"]], width = 0.7) +
      geom_errorbar(aes(ymin = rain30_p10, ymax = rain30_p90), width = 0, colour = "grey45", linewidth = 0.3) +
      labs(title = "The first 4 weeks after each planting date", subtitle = "Rain (median, lines: 80% range)",
           x = "Planting date", y = "Rain (mm)")
    b <- ggplot(pl, aes(x, 100 * p_dry30)) + geom_col(fill = OL_COLORS[["dry"]], width = 0.7) +
      scale_y_continuous(limits = c(0, 100)) +
      labs(title = " ", subtitle = "Chance of a dry spell", x = "Planting date", y = "Chance (%)")
    (a | b) & theme(axis.text.x = element_text(angle = 45, hjust = 1))
  } else plot_spacer()
  (p_ss | p_rain) / (p_dry | wrap_elements(full = p4))
}

### LaTeX helpers
tex <- function(x) {
  x <- gsub("\\\\", "\\\\textbackslash{}", x)
  x <- gsub("([&%$#_{}])", "\\\\\\1", x)
  x <- gsub("~", "\\\\textasciitilde{}", x)
  gsub("\\^", "\\\\textasciicircum{}", x)
}
tex_table <- function(df, spec, stretch = 1.2) {
  head <- paste(sprintf("\\textbf{%s}", tex(names(df))), collapse = " & ")
  rows <- apply(df, 1, function(r) paste(tex(r), collapse = " & "))
  c(sprintf("{\\uifont\\small\\renewcommand{\\arraystretch}{%s}\\rowcolors{2}{soft}{white}\\begin{tabular}{%s}", stretch, spec), "\\toprule", paste(head, "\\\\"), "\\midrule",
    paste(rows, "\\\\"), "\\bottomrule", "\\end{tabular}}")
}
# fontspec options with the font files R sees: xelatex's fontconfig may not search them
fontspec_files <- function(family) {
  f <- function(w, i) systemfonts::match_fonts(family, weight = w, italic = i)$path
  files <- c(f("normal", FALSE), f("bold", FALSE), f("normal", TRUE), f("bold", TRUE))
  if (!grepl(gsub(" ", "", family), gsub("[ _-]", "", basename(files[1])), ignore.case = TRUE))
    warning("Font ", family, " not found; using ", basename(files[1]))
  sprintf("{%s}[Path=%s/, BoldFont=%s, ItalicFont=%s, BoldItalicFont=%s]",
          basename(files[1]), dirname(files[1]), basename(files[2]), basename(files[3]), basename(files[4]))
}
option <- function(cv, pd) sprintf("%s, %s", cv, fmt_d(pd))

### Region order (north to south) and district order within regions
dist_info <- opts %>% group_by(district) %>%
  summarise(region = first(zone), lat = mean(XLAT), n_points = first(n_points), .groups = "drop")
region_order <- dist_info %>% group_by(region) %>% summarise(lat = mean(lat)) %>% arrange(desc(lat)) %>% pull(region)
dist_info <- dist_info %>% mutate(region = factor(region, region_order)) %>% arrange(region, district)

### Figures
message("Drawing figures in ", build_dir)
invisible(save_fig(cover_map, "cover_map.pdf", 100, 130))
invisible(save_fig(map_row("cultivar"), "map_cultivar.pdf", 170, 105))
invisible(save_fig(map_row("date"), "map_date.pdf", 170, 105))

district_tex <- function(i) {
  dn <- dist_info$district[i]
  o <- opts[opts$district == dn, ] %>% mutate(PDAT = as.Date(PDAT))
  w <- weekly[weekly$district == dn, ] %>% mutate(week_start = as.Date(week_start), mid = week_start + 3)
  s <- site[site$district == dn, ]
  p <- planting[planting$district == dn, ] %>% mutate(PDAT = as.Date(PDAT)) %>% arrange(PDAT)
  pd <- sort(unique(o$PDAT))
  message("  ", dn)
  fig <- save_fig(season_figure(w, s, p, pd), sprintf("season_%03d.pdf", i), 170, 104)

  n_rank <- min(n_top, nrow(o), na.rm = TRUE)
  ranked <- lapply(names(STRATEGIES), function(id) {
    x <- o[order(o[[paste0("rank_", id)]]), ][seq_len(n_rank), ]
    option(x$Cultivar, x$PDAT)
  })
  tab_rank <- data.frame(Rank = seq_len(n_rank), ranked[[1]], ranked[[2]], check.names = FALSE)
  names(tab_rank)[2:3] <- STRATEGIES
  by_date <- lapply(names(STRATEGIES), function(id) {
    r <- paste0("rank_", id)
    vapply(pd, function(d) { x <- o[o$PDAT == d, ]; x$Cultivar[which.min(x[[r]])] }, "")
  })
  tab_date <- data.frame(`Planting date` = fmt_d(pd), by_date[[1]], by_date[[2]], check.names = FALSE)
  names(tab_date)[2:3] <- STRATEGIES
  top <- vapply(names(STRATEGIES), function(id) tex(ranked[[match(id, names(STRATEGIES))]][1]), "")
  onset <- if (nrow(s) && !is.na(s$govt_onset_start %||% NA))
    sprintf(" Grey band: government onset outlook (%s to %s).", fmt_d(s$govt_onset_start), fmt_d(s$govt_onset_end)) else ""

  c(sprintf("\\districtpage{%s}{%s}{%d %s}", tex(dn), tex(as.character(dist_info$region[i])), dist_info$n_points[i],
            if (point_set == "crop_mask") "cropland locations" else "locations"),
    sprintf("\\keybox{%s}{%s}{%s}{%s}", STRATEGIES[[1]], top[[1]], STRATEGIES[[2]], top[[2]]),
    "\\begin{minipage}[t]{0.49\\textwidth}", "\\tabletitle{Ranking of cultivar and planting date}{1 = best}",
    tex_table(tab_rank, "@{}rll@{}", 1.1), "\\end{minipage}\\hfill",
    "\\begin{minipage}[t]{0.49\\textwidth}", "\\tabletitle{Best cultivar for each planting date}{If planting on that date}",
    tex_table(tab_date, "@{}lll@{}", 1.1), "\\end{minipage}",
    "", "\\vspace{3mm}\\noindent\\includegraphics[width=\\textwidth]{", fig, "}",
    sprintf("\\figurenote{Dashed lines: the planting dates simulated.%s Chances are the share of the forecasts.}", onset),
    "")
}

### Document
season_label <- format(as.Date(sprintf("%d-%02d-01", cfg$season_year %||% meta$forecast$season_year,
                                       cfg$season_start_month %||% meta$forecast$season_start_month)), "%B %Y")
title <- "Planting date and cultivar advice"
subtitle <- sprintf("%s \\textbullet{} %s", tex(country), tex(crop))
summary_tab <- dist_info %>% rowwise() %>% mutate(
  ym = { x <- best[best$district == district & best$strategy == "yield_max", ]; option(x$Cultivar, x$PDAT) },
  es = { x <- best[best$district == district & best$strategy == "expected_shortfall", ]; option(x$Cultivar, x$PDAT) }) %>%
  ungroup() %>% transmute(District = district, Region = as.character(region), ym, es)
names(summary_tab)[3:4] <- STRATEGIES
items <- function(x) c("\\begin{itemize}", paste("\\item", x), "\\end{itemize}")

preamble <- c(r"(\documentclass[11pt,a4paper]{article})",
  r"(\usepackage[top=24mm,bottom=22mm,left=20mm,right=20mm,headheight=14pt,headsep=8mm]{geometry})",
  r"(\usepackage{fontspec}\usepackage[table]{xcolor}\usepackage{graphicx,booktabs,array,tikz,fancyhdr,enumitem,tocloft})",
  r"(\usepackage[hidelinks]{hyperref})",
  paste0(r"(\setmainfont)", fontspec_files(FONT_BODY), r"(\newfontfamily\uifont)", fontspec_files(FONT_UI)),
  sprintf(r"(\definecolor{primary}{HTML}{%s}\definecolor{accent}{HTML}{%s}\definecolor{soft}{HTML}{EEF4F1})",
          sub("#", "", COL_PRIMARY), sub("#", "", COL_ACCENT)),
  sprintf(r"(\hypersetup{pdftitle={%s: %s %s}})", title, tex(country), tex(crop)),
  r"(\setlength{\parindent}{0pt}\setlength{\parskip}{5pt}\linespread{1.08})",
  r"(\setlist[itemize]{leftmargin=5mm,itemsep=1pt,topsep=2pt,label={\color{accent}\textbullet}})",
  r"(\setcounter{secnumdepth}{0}\setcounter{tocdepth}{2})",
  r"(\renewcommand{\arraystretch}{1.25}\setlength{\tabcolsep}{5pt})",
  r"(\pagestyle{fancy}\fancyhf{}\renewcommand{\headrulewidth}{0.4pt}\renewcommand{\headrule}{\color{primary!40}\hrule height 0.4pt})",
  sprintf(r"(\fancyhead[L]{\uifont\footnotesize\color{primary}%s \textbullet{} %s %s})", title, tex(country), tex(tolower(crop))),
  r"(\fancyhead[R]{\uifont\footnotesize\color{gray}\rightmark}\fancyfoot[C]{\uifont\footnotesize\color{gray}\thepage})",
  r"(\makeatletter\renewcommand{\section}{\@startsection{section}{1}{0pt}{0pt}{4mm}{\uifont\bfseries\LARGE\color{primary}}})",
  r"(\renewcommand{\subsection}{\@startsection{subsection}{2}{0pt}{4mm}{1.5mm}{\uifont\bfseries\large\color{primary}}}\makeatother)",
  r"(\newcommand{\mysection}[1]{\clearpage\section{#1}\markright{#1}})",
  r"(\renewcommand{\cfttoctitlefont}{\uifont\bfseries\LARGE\color{primary}}\renewcommand{\cftsecfont}{\uifont\bfseries})",
  r"(\renewcommand{\cftsecpagefont}{\uifont\bfseries}\renewcommand{\cftsubsecfont}{\uifont}\renewcommand{\cftsubsecpagefont}{\uifont})",
  r"(\renewcommand{\cftsecleader}{\cftdotfill{\cftdotsep}}\setlength{\cftsubsecindent}{6mm}\setlength{\cftbeforesecskip}{4pt})",
  r"(\newcommand{\tocregion}[1]{\par\vspace{3pt}\hspace*{3mm}{\uifont\small\color{accent!80!black}\MakeUppercase{#1}}\par})",
  r"(\newcommand{\districtpage}[3]{\clearpage\phantomsection\addcontentsline{toc}{subsection}{#1}\markright{#1}
  {\uifont\bfseries\fontsize{24}{28}\selectfont\color{primary}#1}\par\vspace{-1mm}
  {\uifont\color{gray}#2 \textbullet{} #3}\par\vspace{2mm}})",
  r"(\newcommand{\keybox}[4]{\noindent\colorbox{soft}{\begin{minipage}{\dimexpr\textwidth-2\fboxsep}\uifont\vspace{2mm}
  \hspace{2mm}\begin{tabular}{@{}p{0.47\textwidth}p{0.47\textwidth}@{}}
  {\small\color{gray}#1 strategy} & {\small\color{gray}#3 strategy}\\[-1pt]
  {\Large\bfseries\color{primary}#2} & {\Large\bfseries\color{primary}#4}\end{tabular}\vspace{2mm}\end{minipage}}\par\vspace{3mm}})",
  r"(\newcommand{\tabletitle}[2]{{\uifont\bfseries\color{primary}#1}\\[-1pt]{\uifont\footnotesize\color{gray}#2}\par\vspace{1mm}})",
  r"(\newcommand{\figurenote}[1]{\par{\uifont\scriptsize\color{gray}#1}\par})",
  NULL)

cover <- c(r"(\begin{titlepage}\thispagestyle{empty})",
  r"(\begin{tikzpicture}[remember picture,overlay])",
  r"(\fill[primary] (current page.north west) rectangle ([yshift=-118mm]current page.north east);)",
  r"(\fill[accent] ([yshift=-118mm]current page.north west) rectangle ([yshift=-121mm]current page.north east);)",
  sprintf(r"(\node[anchor=north west,text width=150mm,align=left] at ([xshift=22mm,yshift=-38mm]current page.north west)
  {\uifont\color{white}{\fontsize{34}{40}\selectfont\bfseries\spaceskip=0.27em %s}\\[6mm]{\LARGE %s}\\[3mm]{\large\color{white!80!primary} Season starting %s \textbullet{} forecast of %s}};)",
          title, subtitle, season_label, format(init_month, "%B %Y")),
  r"(\node[anchor=north] at ([yshift=-132mm]current page.north) {\includegraphics[height=115mm]{cover_map.pdf}};)",
  sprintf(r"(\node[anchor=south west,text width=150mm,align=left] at ([xshift=22mm,yshift=18mm]current page.south west)
  {\uifont\small\color{gray}Recommendations by district from crop simulations with %s.\\ Prepared %s\\[2mm]\footnotesize usecasename: %s};)",
          if (isFALSE(cfg$ensemble_members)) "the average seasonal forecast" else sprintf("%d seasonal forecasts", meta$forecast$n_members),
          format(Sys.Date(), "%d %B %Y"), tex(usecase_name)),
  r"(\end{tikzpicture}\end{titlepage})")

about <- c(r"(\mysection{About this report})",
  sprintf("This report gives, for each district of %s, the %s cultivar and planting date expected to do best this season. It is based on computer simulations of the crop at every location in the district, run with each seasonal weather forecast. Yields are not shown: the options are only ranked.",
          tex(country), tex(tolower(crop))),
  r"(\subsection{Assumptions})", items(tex(head(assumptions, -2))),
  r"(\subsection{Two farmer strategies})",
  "Every option (a cultivar planted on a given date) is ranked for two kinds of farmer:",
  items(c(sprintf("\\textbf{%s}: %s. Suited to farmers who can accept some risk to aim for the best harvest.",
                  STRATEGIES[[1]], tex(STRATEGY_NOTE[["yield_max"]])),
          sprintf("\\textbf{%s}: %s, that is, the poorest seasons. Suited to farmers who most need to avoid a bad harvest.",
                  STRATEGIES[[2]], tex(STRATEGY_NOTE[["expected_shortfall"]])))),
  r"(\subsection{Reading a district page})",
  items(c("\\textbf{Top box}: the best option for each strategy.",
          "\\textbf{Ranking}: every cultivar and planting date, best first.",
          "\\textbf{Best cultivar for each planting date}: the cultivar to choose if planting has to happen on a given date.",
          "\\textbf{When do the rains start and stop?}: the chance that the rains start, or stop, in each week.",
          "\\textbf{Rain week by week}: the expected rain in each week; the thin lines show the range of 8 in 10 forecasts.",
          sprintf("\\textbf{Chance of a dry spell}: the chance of a dry spell (%s) in each week.", tex(tolower(ol_def$dry_spell %||% "dry spell"))),
          "\\textbf{The first 4 weeks after each planting date}: rain and dry-spell chance right after planting, when the crop is most fragile.")),
  sprintf("\\vfill{\\uifont\\footnotesize\\color{gray}Reference: usecasename: %s. District results are the %s over the district's %s for each forecast, then ranked over the forecasts.}",
          tex(usecase_name), how, if (point_set == "crop_mask") "cropland locations" else "locations"))

national <- c(r"(\mysection{National summary})",
  r"(\subsection{Recommended cultivar})", r"(\includegraphics[width=\textwidth]{map_cultivar.pdf})",
  r"(\subsection{Recommended planting date})", r"(\includegraphics[width=\textwidth]{map_date.pdf})",
  r"(\clearpage\subsection{Best option by district})", "{\\centering",
  tex_table(summary_tab, "@{}llll@{}"), "\\par}")

districts_tex <- unlist(lapply(seq_len(nrow(dist_info)), function(i) {
  c(if (i == 1) "\\clearpage\\phantomsection\\addcontentsline{toc}{section}{Districts}",
    if (i == 1 || dist_info$region[i] != dist_info$region[i - 1])
      sprintf("\\addtocontents{toc}{\\protect\\tocregion{%s}}", tex(as.character(dist_info$region[i]))),
    district_tex(i))
}))

doc <- c(preamble, "\\begin{document}", cover,
         "\\tableofcontents\\thispagestyle{fancy}\\markright{Contents}",
         about, national, districts_tex, "\\end{document}")
writeLines(doc, file.path(build_dir, "report.tex"))

message("Typesetting")
owd <- setwd(build_dir)
for (k in 1:2) {
  rc <- system2("xelatex", c("-interaction=nonstopmode", "-halt-on-error", "report.tex"),
                stdout = TRUE, stderr = TRUE, env = character())
  if (!file.exists(file.path(build_dir, "report.pdf")) || !is.null(attr(rc, "status")))
    stop("xelatex failed:\n", paste(tail(rc, 30), collapse = "\n"), "\nBuild folder: ", build_dir)
}
setwd(owd)
dir.create(dirname(out_pdf), recursive = TRUE, showWarnings = FALSE)
file.copy(file.path(build_dir, "report.pdf"), out_pdf, overwrite = TRUE)
if ("--keep-tex" %in% cli) message("LaTeX source and figures kept in: ", build_dir) else unlink(build_dir, recursive = TRUE)
message("Report written to: ", out_pdf)
