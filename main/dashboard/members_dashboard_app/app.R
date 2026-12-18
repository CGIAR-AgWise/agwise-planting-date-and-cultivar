###############################################################################
# Forecast-member recommendations dashboard (Shiny)
#
# Members counterpart of ../dashboard_app/: each point was simulated once per
# seasonal-forecast member, so every cultivar x planting-date option has a
# distribution of yields instead of one value. The page has a left and a right
# side; each side picks a model run (usecase: nutrient scenario, bias
# correction, planting dates) and a farmer strategy, so two strategies, two
# runs, or both can be compared:
#   yield-maximising:   highest mean yield over members
#   careful:            highest 10th-percentile yield (P10)
#   expected shortfall: highest mean of the worst 10% of members
#   safety-first:       lowest chance of a poor season
# A second tab, Season outlook, shows the forecast rain of the left-side run
# in plain terms: when the rains start and stop, rain week by week, the chance
# of a dry spell, and the first weeks after each planting date of the run.
# Data: the partitioned store built by ../build_members_dashboard_store.R
# (options / recommendations / member_yields / outlook_*, by
# country/crop/usecase), so new usecases and countries appear by rebuilding
# the store, with no code change. With districts in the store, every table
# can be shown per district instead of per point (districts/<how>/<set>/:
# spatial aggregate within each member, then member statistics and ranks).
#
# Works as a laptop bundle (data/ next to this file) or in the repo (falls
# back to ../../../data/usecases/results/). Fully offline: no basemap tiles.
#
# Run: shiny::runApp("main/dashboard/members_dashboard_app")
###############################################################################

suppressPackageStartupMessages({
  library(shiny)
  library(arrow)
  library(dplyr)
  library(leaflet)
  library(plotly)
  library(DT)
  library(countrycode)
})

`%||%` <- function(a, b) if (is.null(a)) b else a

resolve_first_existing <- function(candidates, what) {
  for (candidate in candidates) if (dir.exists(candidate)) return(normalizePath(candidate))
  stop("Could not find ", what, ". Looked in:\n  ", paste(candidates, collapse = "\n  "),
       "\nBuild it with: Rscript main/dashboard/build_members_dashboard_store.R")
}

STORE_DIR <- resolve_first_existing(
  c(file.path(getwd(), "data", "members_dashboard_store"),
    file.path(getwd(), "..", "..", "..", "data", "usecases", "results", "members_dashboard_store")),
  "members_dashboard_store")
GADM_ROOT <- Filter(dir.exists, c(file.path(getwd(), "data", "countries"),
                                  file.path(getwd(), "..", "..", "..", "data", "countries")))[1]

TABLES <- c("options", "member_yields", "outlook_weekly", "outlook_site", "outlook_planting")
open_tables <- function(root) setNames(lapply(TABLES, function(t) {
  d <- file.path(root, t)
  if (dir.exists(d)) arrow::open_dataset(d) else NULL
}), TABLES)
# Point tables, and district tables per spatial aggregate and point set
DS <- list(points = open_tables(STORE_DIR))
DISTRICT_DIR <- file.path(STORE_DIR, "districts")
DISTRICT_HOWS <- if (dir.exists(DISTRICT_DIR))
  intersect(c("median", "mean"), list.dirs(DISTRICT_DIR, full.names = FALSE, recursive = FALSE)) else character(0)
for (h in DISTRICT_HOWS) for (set in c("all", "crop_mask")) {
  r <- file.path(DISTRICT_DIR, h, set)
  if (dir.exists(r)) DS[[paste(h, set, sep = "/")]] <- open_tables(r)
}
opt_ds <- DS$points$options
# Season outlook of whole regions (every combination), shown when nothing is selected
AREA_DIR <- file.path(STORE_DIR, "areas")
AREA <- list()
for (h in c("median", "mean")) for (set in c("all", "crop_mask")) for (t in c("weekly", "site")) {
  r <- file.path(AREA_DIR, h, set, paste0("outlook_area_", t))
  if (dir.exists(r)) AREA[[paste(h, set, t, sep = "/")]] <- arrow::open_dataset(r)
}
AREA_HOWS <- intersect(c("median", "mean"), sub("/.*", "", names(AREA)))
OL_DEF <- {
  f <- file.path(STORE_DIR, "metadata", "outlook_definitions.json")
  if (file.exists(f)) jsonlite::fromJSON(f) else NULL
}
OL_COLORS <- c(start = "#1baf7a", stop = "#eda100", rain = "#2a78d6", dry = "#eb6834")

combos <- arrow::open_dataset(file.path(STORE_DIR, "recommendations")) %>%
  dplyr::distinct(country, crop, usecase) %>% dplyr::collect() %>% dplyr::arrange(country, crop, usecase)
if (nrow(combos) == 0) stop("Members dashboard store at ", STORE_DIR, " is empty.")

read_meta <- function(usecase, crop) {
  f <- file.path(STORE_DIR, "metadata", paste0(usecase, "__", crop, ".json"))
  if (file.exists(f)) jsonlite::fromJSON(f) else NULL
}

# What a run simulates, from its metadata (runs built before the nutrient
# options carry no "nitrogen" entry and were water-limited)
scenario_of <- function(m) {
  n <- m$nitrogen %||% "water-limited (nitrogen not limiting)"
  if (grepl("fertilizer treatments", n)) "Fertilizer treatments"
  else if (grepl("soil P", n)) "Soil N + P"
  else if (grepl("soil N", n)) "Soil N"
  else "Water-limited"
}
SCENARIO_NOTE <- c(
  "Water-limited" = "water-limited yields: nitrogen and phosphorus not limiting, no fertilizer simulated",
  "Soil N" = "yields limited by water and soil nitrogen; no fertilizer applied",
  "Soil N + P" = "yields limited by water, soil nitrogen and soil phosphorus; no fertilizer applied",
  "Fertilizer treatments" = "yields with the run's fertilizer treatments")
short_usecase <- function(u) sub("^useCase_[^_]+_", "", u)
run_label <- function(usecase, crop) {
  m <- read_meta(usecase, crop)
  if (is.null(m)) return(short_usecase(usecase))
  wt <- if (is.list(m$forecast$wet_threshold)) "wet-day threshold" else "no wet-day threshold"
  sprintf("%s | %s | %d planting dates | %s", scenario_of(m), wt, m$planting_dates$n_dates, short_usecase(usecase))
}

# Cultivar colours fixed across the whole store (same palette as the ensemble
# dashboard), so a cultivar keeps its colour whatever subset is shown
CANONICAL_CULTIVAR_ORDER <- c("Short", "Medium", "AVERAGE", "Long", "Longer")
order_cultivars <- function(x) {
  present <- unique(as.character(x))
  c(intersect(CANONICAL_CULTIVAR_ORDER, present), sort(setdiff(present, CANONICAL_CULTIVAR_ORDER)))
}
GLOBAL_CULTIVAR_ORDER <- opt_ds %>% dplyr::distinct(Cultivar) %>% dplyr::collect() %>%
  dplyr::pull(Cultivar) %>% order_cultivars()
CULTIVAR_PAL <- leaflet::colorFactor("Dark2", domain = GLOBAL_CULTIVAR_ORDER, na.color = "transparent")
CULTIVAR_COLORS <- setNames(CULTIVAR_PAL(GLOBAL_CULTIVAR_ORDER), GLOBAL_CULTIVAR_ORDER)

MAX_RANK <- 8  # option ranks offered in the sidebar
SIDES <- c(L = "Left", R = "Right")
SIDE_COLORS <- c(L = "#2a78d6", R = "#eb6834")
AGREEMENT <- c("Same option" = "#c8c8c8", "Same cultivar, other date" = "#eda100", "Other cultivar" = "#e34948")

# Farmer strategies over the member yields of each option
STRATEGIES <- list(
  yield_max = list(label = "Yield-maximising farmer", short = "best average yield",
                   metric = "mean", metric_label = "Mean yield (kg/ha)"),
  careful = list(label = "Careful farmer", short = "best yield in a 1-in-10 bad season (P10)",
                 metric = "p10", metric_label = "P10 yield (kg/ha)"),
  expected_shortfall = list(label = "Expected-shortfall farmer", short = "best mean of the worst 10% of seasons",
                            metric = "es10", metric_label = "Mean of worst 10% (kg/ha)"),
  safety_first = list(label = "Safety-first farmer",
                      short = "lowest chance of a poor season (< 50% of the usual best yield)",
                      metric = "p_shortfall", metric_label = "Chance of a poor season (%)"))
STRATEGY_CHOICES <- setNames(names(STRATEGIES), vapply(STRATEGIES, `[[`, "", "label"))
rank_col <- function(id) paste0("rank_", id)

# Rank every option within each location for every strategy (ties: higher mean)
rank_options <- function(o) {
  o %>% dplyr::group_by(XLAT, LONG) %>%
    dplyr::mutate(rank_yield_max = order(order(-mean, -p10)),
                  rank_careful = order(order(-p10, -mean)),
                  rank_expected_shortfall = order(order(-es10, -mean)),
                  rank_safety_first = order(order(p_shortfall, -mean))) %>%
    dplyr::ungroup()
}

sf::sf_use_s2(FALSE)
WORLD_OUTLINE <- sf::st_as_sf(maps::map("world", plot = FALSE, fill = TRUE))
WATER_BODIES <- sf::st_as_sf(maps::map("lakes", plot = FALSE, fill = TRUE))

load_country_outline <- function(country_name) {
  iso3 <- suppressWarnings(countrycode::countrycode(country_name, "country.name", "iso3c"))
  if (is.na(iso3) || is.na(GADM_ROOT)) return(NULL)
  f <- file.path(GADM_ROOT, iso3, "admin", "gadm", paste0("gadm41_", iso3, "_0_pk.rds"))
  if (!file.exists(f)) return(NULL)
  tryCatch({
    o <- sf::st_simplify(sf::st_as_sf(terra::vect(f)), dTolerance = 0.02, preserveTopology = TRUE)
    sf::st_make_valid(o)
  }, error = function(e) NULL)
}

load_districts <- function(country_name) {
  iso3 <- suppressWarnings(countrycode::countrycode(country_name, "country.name", "iso3c"))
  f <- file.path(DISTRICT_DIR, "boundaries", paste0(iso3, "_ADM2.geojson"))
  if (is.na(iso3) || !file.exists(f)) return(NULL)
  sf::st_read(f, quiet = TRUE)
}

base_map <- function(id, outline, bounds) {
  m <- leaflet::leaflet(elementId = id, options = leaflet::leafletOptions(preferCanvas = TRUE)) %>%
    leaflet::addPolygons(data = WORLD_OUTLINE, fillColor = "#f0efe9", fillOpacity = 1,
                         color = "#cfcabf", weight = 0.5) %>%
    leaflet::addPolygons(data = WATER_BODIES, fillColor = "#a6cee3", fillOpacity = 1,
                         color = "#a6cee3", weight = 0.5)
  if (!is.null(outline)) m <- leaflet::addPolygons(m, data = outline, fill = FALSE, color = "black",
                                                   weight = 1, opacity = 0.6)
  if (!is.null(bounds)) m <- leaflet::fitBounds(m, bounds$lng1, bounds$lat1, bounds$lng2, bounds$lat2)
  m
}

pixel_key <- function(lat, lon) sprintf("%.4f_%.4f", lat, lon)
date_lab <- function(type, cuts, p) format(as.Date(cuts, origin = "1970-01-01"), "%d %b")
kg <- function(x) format(round(x), big.mark = ",", trim = TRUE)

resolve_crop <- function(country, current, combos) {
  crops <- sort(unique(combos$crop[combos$country == country]))
  list(choices = crops, selected = if (isTRUE(current %in% crops)) current else crops[1])
}

# A left/right pair of maps, each headed by what it shows
map_pair <- function(title, id, note = NULL, height = 380) {
  tagList(
    h4(title), if (!is.null(note)) div(class = "filter-note", note),
    fluidRow(lapply(names(SIDES), function(s)
      column(6, uiOutput(paste0("hdr_", id, "_", s)), leafletOutput(paste0(id, "_", s), height = height)))))
}
plot_pair <- function(id, height = 320) {
  fluidRow(lapply(names(SIDES), function(s)
    column(6, uiOutput(paste0("hdr_", id, "_", s)), plotlyOutput(paste0(id, "_", s), height = height))))
}
side_controls <- function(s) {
  div(class = paste("side-controls", s), style = sprintf("border-left: 5px solid %s;", SIDE_COLORS[[s]]),
      div(class = "side-title", paste(SIDES[[s]], "side")),
      selectInput(paste0("run_", s), "Model run", choices = NULL),
      radioButtons(paste0("strat_", s), "Farmer strategy", choices = STRATEGY_CHOICES,
                   selected = if (s == "L") "yield_max" else "careful"))
}

ui <- fluidPage(
  title = "Forecast-member recommendations",
  tags$head(tags$style(HTML("
    .sub { color: #777; font-weight: normal; font-size: 0.85em; }
    .status-line { font-weight: bold; margin: 8px 0; }
    .filter-note { color: #666; font-size: 0.85em; margin-top: -6px; margin-bottom: 6px; }
    .about-note { color: #31708f; background: #f0f7fa; border: 1px solid #bce8f1;
                  border-radius: 4px; padding: 8px 12px; font-size: 0.9em; margin: 6px 0 14px 0; }
    .about-note summary { cursor: pointer; font-weight: bold; }
    .about-note p { margin: 6px 0 0 0; }
    .about-note ul { margin: 4px 0 0 0; padding-left: 1.2em; }
    .side-controls { padding: 4px 0 2px 10px; margin: 8px 0; }
    .side-title { font-weight: bold; margin-bottom: 4px; }
    .side-card { background: #fafaf8; border: 1px solid #e4e3df; border-radius: 4px; padding: 8px 12px;
                 margin-bottom: 10px; font-size: 0.9em; min-height: 120px; }
    .side-card .sub { display: block; margin-top: 4px; }
    .side-tag { color: white; border-radius: 3px; padding: 1px 6px; font-size: 0.8em; font-weight: bold;
                margin-right: 4px; }
    .outlook-summary { background: #f4f8fc; border: 1px solid #d6e4f2; border-radius: 4px; padding: 10px 14px;
                       font-size: 1.05em; margin: 8px 0 14px 0; }
    .outlook-summary li { margin: 3px 0; }
    .recalculating { opacity: 0.4; transition: opacity 0.15s linear; }
  "))),
  titlePanel("Planting-date and cultivar recommendations from forecast members"),
  tags$details(class = "about-note", open = NA,
    tags$summary("About this data and how to read the page"),
    tags$p("Each location was simulated with the DSSAT crop model once for every member of the seasonal ",
           "forecast ensemble, for each candidate cultivar and planting date. Each option (cultivar x planting ",
           "date) therefore has a range of possible yields, one per forecast member, instead of a single value."),
    tags$p(tags$b("Model runs. "), "A run is one complete simulation set for a crop. Runs differ in what the ",
           "model is allowed to limit yield with (the nutrient scenario), how the forecast rain was bias-corrected ",
           "and which planting dates were simulated:"),
    tags$ul(
      tags$li(tags$b("Water-limited: "), "only water limits yield (nitrogen and phosphorus not limiting). An ",
              "upper bound, useful for comparing options, far above farm yields."),
      tags$li(tags$b("Soil N: "), "the soil nitrogen balance is simulated with no fertilizer applied."),
      tags$li(tags$b("Soil N + P: "), "nitrogen and phosphorus balances, no fertilizer; soil P comes from a ",
              "coarse soil map, so treat it as indicative. Closest to an unfertilised farm."),
      tags$li("Runs on the same points, forecast and planting dates can be compared location by location.")),
    tags$p(tags$b("Farmer strategies. "), "Each strategy ranks the options of a location by a different measure:"),
    tags$ul(
      tags$li(tags$b("Yield-maximising: "), "highest average yield over members."),
      tags$li(tags$b("Careful: "), "highest yield in a 1-in-10 bad season, the 10th percentile (P10)."),
      tags$li(tags$b("Expected-shortfall: "), "highest average yield over the worst 10% of members (worst 6 of ",
              "51); like P10 but using all the bad seasons."),
      tags$li(tags$b("Safety-first: "), "lowest chance of a poor season, a yield below half of the location's ",
              "usual best yield; ties go to the higher average.")),
    tags$p(tags$b("Left and right. "), "Each side of the page has its own run and strategy (sidebar). Same run, ",
           "two strategies: how farmers with different attitudes to risk would choose. Same strategy, two runs: ",
           "how the advice changes with the scenario. Every panel is labelled with its side, run and strategy; ",
           "yield colours use one scale for both sides."),
    tags$p(tags$b("Limits. "), "Members give realistic weather sequences but little information on exactly when ",
           "dry spells will fall, and long dry spells are under-represented, so bad-season risk is understated.")),
  sidebarLayout(
    sidebarPanel(width = 3,
      selectInput("country", "Country", choices = sort(unique(combos$country))),
      selectInput("crop", "Crop", choices = NULL),
      side_controls("L"),
      side_controls("R"),
      hr(),
      if (length(DISTRICT_HOWS)) tagList(
        radioButtons("unit", "Show results for", choices = c("Points" = "points", "Districts" = "districts"),
                     selected = "points", inline = TRUE),
        conditionalPanel("input.unit == 'districts'",
          if (length(DISTRICT_HOWS) > 1) selectInput("spatial_how", "District value", choices = DISTRICT_HOWS),
          div(class = "filter-note",
              "District values: for each forecast member, the ", DISTRICT_HOWS[1], " over the district's points ",
              "(crop-mask points only when the crop mask is ticked); every statistic, chance and ranking is then ",
              "worked out from those district values, as for a single point."))),
      checkboxGroupInput("zone", "Region", choices = NULL),
      checkboxInput("mask_only", "Crop mask only", value = FALSE),
      radioButtons("date_mode", "Planting date",
                   choices = c("Best over all dates" = "all", "Calendar week" = "calendar",
                               "Weeks after first date" = "week"), selected = "all"),
      conditionalPanel("input.date_mode == 'calendar'",
        sliderInput("pdate", "Week starting", min = as.Date("2026-11-01"), max = as.Date("2027-02-28"),
                    value = as.Date("2026-12-01"), step = 1, timeFormat = "%d %b")),
      conditionalPanel("input.date_mode == 'week'",
        sliderInput("pweek", "Weeks after each location's first planting date", min = 0, max = 7,
                    value = 0, step = 1)),
      div(class = "filter-note",
          "With a planting date fixed, each location has one date and the choice is the cultivar: ",
          "'Calendar week' shows locations with a planting date in that week (date to date + 6 days); ",
          "'Weeks after first date' shows every location at the same step after its own first date."),
      radioButtons("rank", "Option shown (rank)", choices = 1:MAX_RANK, selected = 1, inline = TRUE),
      div(class = "filter-note",
          "Rank 1 is each side's recommendation; higher ranks are the next-best alternatives. ",
          "Click a point or district on any map to see its full range of options below.")),
    mainPanel(width = 9,
      tabsetPanel(id = "tab",
      tabPanel("Recommendations",
      fluidRow(column(6, uiOutput("card_L")), column(6, uiOutput("card_R"))),
      div(class = "status-line", textOutput("status_line")),
      map_pair("Recommended cultivar", "map_cv"),
      map_pair("Recommended planting date", "map_pd"),
      map_pair("Yield of the recommended option", "map_y",
               "Each side in its strategy's own measure; same colour scale on both sides."),
      h4("Yield distribution by cultivar"),
      div(class = "filter-note", "One dot per location, for the option shown, in each side's strategy measure."),
      plot_pair("box"),
      h4("Planting dates of the options shown"),
      div(class = "filter-note", "Locations per 7-day bin, stacked by cultivar, for the option shown."),
      plot_pair("pdat", 300),
      fluidRow(
        column(6, h4("Where the two sides agree"),
               div(class = "filter-note", "Same option, same cultivar on another date, or another cultivar."),
               leafletOutput("map_diff", height = 380)),
        column(6, h4("Confidence in the left-side choice"),
               uiOutput("hdr_conf"),
               leafletOutput("map_conf", height = 380))),
      h4("Recommendations by region"),
      fluidRow(column(6, plotlyOutput("bar_cultivar", height = 330)),
               column(6, plotlyOutput("bar_week", height = 330))),
      h4("Selected location: all options"),
      uiOutput("point_note"),
      plot_pair("point_ribbon", 360),
      plot_pair("point_box", 330),
      h4("Recommendations table"),
      uiOutput("table_note"),
      DTOutput("table")),
      tabPanel("Season outlook",
      uiOutput("ol_intro"),
      fluidRow(
        column(5, h4("Choose a location"),
               div(class = "filter-note", "Colour: the date the rains most likely start. Click a location; ",
                   "the regions and crop-mask filters of the sidebar apply."),
               leafletOutput("map_ol", height = 420),
               actionButton("clear_point", "Show all locations again", class = "btn-sm")),
        column(7, h4(textOutput("ol_where")), uiOutput("ol_summary"))),
      h4("When do the rains start and stop?"),
      div(class = "filter-note", "Chance (% of forecasts) that the rains start (green) or stop (yellow) in each ",
          "week. Grey band: the government onset outlook. With a location selected, dashed lines mark its ",
          "planting dates."),
      plotlyOutput("ol_startstop", height = 300),
      h4("Rain week by week"),
      div(class = "filter-note", "Bars: the expected rain in each week. Thin lines: the range holding the middle ",
          "80% of the forecasts."),
      plotlyOutput("ol_rain", height = 300),
      h4("Chance of a dry spell"),
      div(class = "filter-note", "Chance (% of forecasts) of 7 or more days in a row without rain in each week, ",
          "after the rains have started."),
      plotlyOutput("ol_dry", height = 280),
      h4("The first 4 weeks after each planting date"),
      uiOutput("ol_plant_note"),
      fluidRow(column(6, plotlyOutput("ol_plant_rain", height = 300)),
               column(6, plotlyOutput("ol_plant_dry", height = 300))))))))

server <- function(input, output, session) {

  run_of <- function(s) input[[paste0("run_", s)]]
  strat_id <- function(s) input[[paste0("strat_", s)]] %||% (if (s == "L") "yield_max" else "careful")
  strat <- function(s) STRATEGIES[[strat_id(s)]]

  observeEvent(input$country, {
    cr <- resolve_crop(input$country, input$crop, combos)
    updateSelectInput(session, "crop", choices = cr$choices, selected = cr$selected)
  })
  observeEvent(list(input$country, input$crop), {
    req(input$country, input$crop)
    u <- sort(unique(combos$usecase[combos$country == input$country & combos$crop == input$crop]))
    req(length(u) > 0)
    ch <- setNames(u, vapply(u, run_label, "", crop = input$crop))
    for (s in names(SIDES)) {
      cur <- run_of(s)
      updateSelectInput(session, paste0("run_", s), choices = ch, selected = if (isTRUE(cur %in% u)) cur else u[1])
    }
  })

  # Tables of the unit shown: points, or districts (spatial aggregate x point set)
  district_mode <- reactive(identical(input$unit, "districts") && length(DISTRICT_HOWS) > 0)
  ds <- function(t) {
    if (!district_mode()) return(DS$points[[t]])
    DS[[paste(input$spatial_how %||% DISTRICT_HOWS[1], if (isTRUE(input$mask_only)) "crop_mask" else "all",
              sep = "/")]][[t]]
  }
  unit_word <- reactive(if (district_mode()) "districts" else "locations")
  districts_sf <- reactive(if (district_mode()) load_districts(input$country) else NULL)

  sides <- setNames(nm = names(SIDES))
  meta <- lapply(sides, function(s) reactive({ req(run_of(s)); read_meta(run_of(s), input$crop) }))
  scen <- function(s) scenario_of(meta[[s]]())
  scope_opt <- lapply(sides, function(s) reactive({
    req(input$country, input$crop, run_of(s))
    cn <- input$country; cr <- input$crop; u <- run_of(s)
    ds("options") %>% dplyr::filter(country == cn, crop == cr, usecase == u) %>% dplyr::collect()
  }))
  scope_yld <- lapply(sides, function(s) reactive({
    cn <- input$country; cr <- input$crop; u <- run_of(s)
    ds("member_yields") %>% dplyr::filter(country == cn, crop == cr, usecase == u) %>%
      dplyr::select(XLAT, LONG, Cultivar, week, member, HWAH) %>% dplyr::collect()
  }))
  both_opt <- reactive(dplyr::bind_rows(scope_opt$L(), scope_opt$R()))

  # Coloured tag naming a side, its run scenario and strategy, used on every panel
  side_tag <- function(s) span(class = "side-tag", style = sprintf("background: %s;", SIDE_COLORS[[s]]), SIDES[[s]])
  side_text <- function(s) sprintf("%s: %s, %s", SIDES[[s]], scen(s), strat(s)$label)
  side_header <- function(s, what = NULL) {
    h5(side_tag(s), scen(s), " · ", strat(s)$label,
       span(class = "sub", if (is.null(what)) paste0("(", strat(s)$short, ")") else what))
  }

  for (s in sides) local({
    sd <- s
    output[[paste0("card_", sd)]] <- renderUI({
      m <- meta[[sd]](); req(m)
      cv <- paste(vapply(m$cultivars$cul_line, function(l) strsplit(trimws(l), "\\s+")[[1]][2], ""), collapse = ", ")
      wt <- if (is.list(m$forecast$wet_threshold))
        paste0(names(m$forecast$wet_threshold), " ", unlist(m$forecast$wet_threshold), " mm", collapse = ", ") else "none"
      div(class = "side-card", style = sprintf("border-left: 6px solid %s;", SIDE_COLORS[[sd]]),
          div(side_tag(sd), tags$b(scen(sd)), " · ", strat(sd)$label),
          div(tags$b("Run: "), short_usecase(run_of(sd))),
          div(tags$b("Yields: "), SCENARIO_NOTE[[scen(sd)]]),
          div(tags$b("Strategy: "), strat(sd)$short),
          span(class = "sub", sprintf(
            "%d forecast members, init %s %s (lead %s); planting dates: %s, %d dates %d days apart; cultivars: %s; initial soil water index %s; wet-day threshold before bias correction: %s.",
            m$forecast$n_members, month.abb[m$forecast$season_start_month - (m$forecast$lead_months %||% 0)],
            m$forecast$season_year, m$forecast$lead_months %||% "-", m$planting_dates$source,
            m$planting_dates$n_dates, m$planting_dates$spacing_days, cv, m$initial_soil_water_index %||% "-", wt)))
    })
  })

  observeEvent(both_opt(), {
    z <- sort(unique(both_opt()$zone))
    keep <- intersect(input$zone, z)
    updateCheckboxGroupInput(session, "zone", choices = z, selected = if (length(keep)) keep else z)
    pd <- range(both_opt()$PDAT)
    # last window start that still reaches the latest planting date
    updateSliderInput(session, "pdate", min = pd[1], max = max(pd[1], pd[2] - 6), value = pd[1])
    updateSliderInput(session, "pweek", min = 0, max = max(both_opt()$week), value = 0)
  })

  # Colour domains shared by both sides and fixed per selection, so colours
  # compare across sides and don't shift as filters change
  domains <- reactive({
    o <- both_opt()
    # empty while switching country (run selectors not updated yet)
    req(nrow(o) > 0)
    list(pdat = range(as.numeric(o$PDAT)), yield = range(c(o$mean, o$p10, o$es10), na.rm = TRUE),
         has_mask = !all(o$in_crop_mask))
  })

  # Options in view (region, mask, planting-date filter), ranked within each
  # location; with a date fixed the ranks compare cultivars
  view_opt <- lapply(sides, function(s) reactive({
    o <- scope_opt[[s]]()
    o <- o[o$zone %in% input$zone, ]
    if (isTRUE(input$mask_only)) o <- o[o$in_crop_mask, ]
    if (identical(input$date_mode, "calendar")) {
      d <- as.Date(input$pdate)
      o <- o[o$PDAT >= d & o$PDAT <= d + 6, ]
    } else if (identical(input$date_mode, "week")) {
      o <- o[o$week == as.integer(input$pweek), ]
    }
    rank_options(o)
  }))

  observe({
    n <- max(c(1, vapply(sides, function(s) {
      v <- view_opt[[s]](); if (nrow(v)) as.numeric(max(v$rank_yield_max)) else 1
    }, 1)))
    n <- min(MAX_RANK, n)
    sel <- if (isTRUE(as.integer(isolate(input$rank)) %in% seq_len(n))) isolate(input$rank) else 1
    updateRadioButtons(session, "rank", choices = seq_len(n), selected = sel, inline = TRUE)
  })

  shown <- lapply(sides, function(s) reactive({
    o <- view_opt[[s]]()
    o[o[[rank_col(strat_id(s))]] == as.integer(input$rank), ]
  }))

  # Share of members in which each option in view is the location's best (ties split)
  pbest_in_view <- function(s, o) {
    scope_yld[[s]]() %>% dplyr::semi_join(o, by = c("XLAT", "LONG", "Cultivar", "week")) %>%
      dplyr::group_by(XLAT, LONG, member) %>%
      dplyr::mutate(win = (HWAH == max(HWAH)) / sum(HWAH == max(HWAH))) %>% dplyr::ungroup() %>%
      dplyr::group_by(XLAT, LONG, Cultivar, week) %>% dplyr::summarise(pb = mean(win), .groups = "drop")
  }

  # One row per location: the rank-1 option of each side within the view
  recs <- reactive({
    keep <- intersect(c("zone", "XLAT", "LONG", "in_crop_mask", "district", "n_points"), names(view_opt$L()))
    vars <- c("Cultivar", "week", "PDAT", "mean", "p10", "es10", "median", "p90", "p_best", "p_shortfall", "p_unfinished")
    side <- function(s) {
      o <- view_opt[[s]]()
      d <- o[o[[rank_col(strat_id(s))]] == 1L, c(keep, vars)]
      if (s == "L" && !identical(input$date_mode, "all") && nrow(d)) {
        d <- dplyr::left_join(d, pbest_in_view(s, o), by = c("XLAT", "LONG", "Cultivar", "week"))
        d$p_best <- d$pb; d$pb <- NULL
      }
      names(d)[-seq_along(keep)] <- paste0(s, "_", vars)
      d
    }
    r <- dplyr::inner_join(side("L"), side("R"), by = keep)
    r$same_cultivar <- r$L_Cultivar == r$R_Cultivar
    r$same_choice <- r$same_cultivar & r$L_PDAT == r$R_PDAT
    r$agreement <- factor(ifelse(r$same_choice, names(AGREEMENT)[1],
                                 ifelse(r$same_cultivar, names(AGREEMENT)[2], names(AGREEMENT)[3])),
                          names(AGREEMENT))
    r
  })

  output$status_line <- renderText({
    r <- recs()
    when <- switch(input$date_mode %||% "all",
      all = "best option over all planting dates",
      calendar = sprintf("planting %s - %s", format(as.Date(input$pdate), "%d %b"),
                         format(as.Date(input$pdate) + 6, "%d %b")),
      week = sprintf("planting %s week(s) after each location's first date", input$pweek))
    pct <- function(x) if (length(x)) 100 * mean(x) else 0
    paste(sprintf("%s, %s, %s: %s %s on both sides. The two sides pick the same option at %s (%.0f%%) and the same cultivar at %s (%.0f%%).",
                  input$crop, input$country, when, kg(nrow(r)), unit_word(), kg(sum(r$same_choice)), pct(r$same_choice),
                  kg(sum(r$same_cultivar)), pct(r$same_cultivar)))
  })

  bounds <- reactive({
    o <- both_opt()
    lr <- range(o$LONG); ar <- range(o$XLAT)
    list(lng1 = lr[1] - .2, lat1 = ar[1] - .2, lng2 = lr[2] + .2, lat2 = ar[2] + .2)
  })
  outline <- reactive(load_country_outline(input$country))
  map_ids <- c(paste0(rep(c("map_cv", "map_pd", "map_y"), each = 2), "_", names(SIDES)), "map_diff", "map_conf")
  for (id in map_ids) local({
    i <- id
    output[[i]] <- renderLeaflet(base_map(i, outline(), bounds()))
  })

  metric_values <- function(d, st) if (st$metric == "p_shortfall") 100 * d$p_shortfall else d[[st$metric]]
  for (id in c("map_cv", "map_pd", "map_y", "box", "pdat", "point_ribbon", "point_box")) for (s in sides) local({
    i <- id; sd <- s
    output[[paste0("hdr_", i, "_", sd)]] <- renderUI({
      req(meta[[sd]]())
      if (i %in% c("point_ribbon", "point_box")) side_header(sd, "(all options of the run; markers: every strategy's choice)")
      else side_header(sd)
    })
  })
  output$hdr_conf <- renderUI({ req(meta$L()); side_header("L", "(share of members in which that option is the location's best)") })

  # Hover text: cultivar, date and the value the side's strategy ranks on
  metric_text <- function(st, x) if (st$metric == "p_shortfall") sprintf("%.0f%% chance of a poor season", 100 * x)
                                 else sprintf("%s kg/ha", kg(x))
  hover <- function(d, txt) if (district_mode()) paste0(d$district, ": ", txt) else txt
  option_text <- function(cv, pd, st, x) sprintf("%s, %s, %s", cv, sub("^0", "", format(pd, "%d %b")), metric_text(st, x))
  label_of <- function(d, s) {
    if (nrow(d) == 0) return(NULL)
    st <- strat(s)
    hover(d, option_text(d$Cultivar, d$PDAT, st, d[[st$metric]]))
  }
  # Locations as dots, or districts as filled polygons; layer ids are the
  # location key either way, so clicks work the same
  draw_units <- function(m, d, colour, label) {
    m <- leaflet::clearGroup(m, "units")
    if (nrow(d) == 0) return(m)
    g <- districts_sf()
    if (district_mode() && !is.null(g)) {
      g <- g[match(d$district, g$district), ]
      leaflet::addPolygons(m, data = g, fillColor = colour, fillOpacity = 0.85, color = "white", weight = 1,
                           label = label, layerId = pixel_key(d$XLAT, d$LONG), group = "units",
                           highlightOptions = leaflet::highlightOptions(weight = 3, color = "#333333"))
    } else {
      leaflet::addCircleMarkers(m, data = d, lng = ~LONG, lat = ~XLAT, radius = 5, stroke = FALSE,
                                fillOpacity = 0.85, color = colour, label = label,
                                layerId = pixel_key(d$XLAT, d$LONG), group = "units")
    }
  }
  add_points <- function(id, d, colour, pal, values, title, label, fmt = leaflet::labelFormat()) {
    leaflet::leafletProxy(id) %>% leaflet::clearControls() %>% draw_units(d, colour, label) %>%
      leaflet::addLegend("bottomright", pal = pal, values = values, title = title, labFormat = fmt)
  }

  observe({
    dm <- domains()
    pal_pd <- leaflet::colorNumeric("RdYlBu", dm$pdat, reverse = TRUE, na.color = "transparent")
    pal_y <- leaflet::colorNumeric("YlOrRd", dm$yield, na.color = "transparent")
    for (s in sides) {
      d <- shown[[s]](); lab <- label_of(d, s)
      add_points(paste0("map_cv_", s), d, CULTIVAR_PAL(d$Cultivar), CULTIVAR_PAL, GLOBAL_CULTIVAR_ORDER, "Cultivar", lab)
      add_points(paste0("map_pd_", s), d, pal_pd(as.numeric(d$PDAT)), pal_pd, dm$pdat, "Planting date", lab, date_lab)
      st <- strat(s)
      if (st$metric == "p_shortfall") {
        pal_s <- leaflet::colorNumeric("Reds", c(0, 100), na.color = "transparent")
        add_points(paste0("map_y_", s), d, pal_s(metric_values(d, st)), pal_s, c(0, 100), st$metric_label, lab)
      } else {
        add_points(paste0("map_y_", s), d, pal_y(metric_values(d, st)), pal_y, dm$yield, st$metric_label, lab)
      }
    }
  })

  observe({
    r <- recs()
    pal_a <- leaflet::colorFactor(unname(AGREEMENT), levels = names(AGREEMENT))
    side_opt <- function(s) { st <- strat(s); p <- paste0(s, "_")
      option_text(r[[paste0(p, "Cultivar")]], r[[paste0(p, "PDAT")]], st, r[[paste0(p, st$metric)]]) }
    lab <- if (nrow(r)) hover(r, sprintf("Left: %s<br>Right: %s", side_opt("L"), side_opt("R"))) else NULL
    if (!is.null(lab)) lab <- lapply(lab, htmltools::HTML)
    leaflet::leafletProxy("map_diff") %>% leaflet::clearControls() %>%
      draw_units(r, pal_a(r$agreement), lab) %>%
      leaflet::addLegend("bottomright", colors = unname(AGREEMENT), labels = names(AGREEMENT), title = "Left vs right")
    pal_c <- leaflet::colorNumeric("Purples", c(0, 100))
    leaflet::leafletProxy("map_conf") %>% leaflet::clearControls() %>%
      draw_units(r, pal_c(100 * r$L_p_best),
                 if (nrow(r)) hover(r, sprintf("%s, %s, best in %.0f%% of forecasts", r$L_Cultivar,
                                               format(r$L_PDAT, "%d %b"), 100 * r$L_p_best)) else NULL) %>%
      leaflet::addLegend("bottomright", pal = pal_c, values = c(0, 100), title = "Members (%)")
  })

  # Yield of the shown option at every location, by cultivar
  box_plot <- function(d, y, ylab, yrange) {
    if (nrow(d) == 0) return(plotly::plotly_empty())
    d$Cultivar <- factor(d$Cultivar, order_cultivars(d$Cultivar))
    plotly::plot_ly(
      d, x = ~Cultivar, y = d[[y]], color = ~Cultivar, colors = CULTIVAR_COLORS, type = "box",
      boxpoints = "all", jitter = 0.4, pointpos = 0, fillcolor = "rgba(0,0,0,0)",
      line = list(color = "rgba(0,0,0,0)"), showlegend = FALSE,
      text = hover(d, sprintf("%s, %s", format(d$PDAT, "%d %b"), kg(d[[y]]))), hoverinfo = "text") %>%
      plotly::layout(xaxis = list(title = "Cultivar"), yaxis = list(title = ylab, range = yrange))
  }
  for (s in sides) local({
    sd <- s
    output[[paste0("box_", sd)]] <- renderPlotly({
      d <- shown[[sd]](); st <- strat(sd)
      if (nrow(d)) d$value <- metric_values(d, st)
      # one y range for both sides when they use the same measure
      other <- if (sd == "L") "R" else "L"
      yr <- if (strat(other)$metric == st$metric) {
        v <- c(metric_values(shown$L(), strat("L")), metric_values(shown$R(), strat("R")))
        if (length(v)) range(v, na.rm = TRUE) + c(-1, 1) * 0.05 * diff(range(v, na.rm = TRUE)) else NULL
      } else NULL
      box_plot(d, "value", st$metric_label, yr)
    })
    # Planting dates of the shown options, stacked by cultivar in 7-day bins
    output[[paste0("pdat_", sd)]] <- renderPlotly({
      d <- shown[[sd]]()
      if (nrow(d) == 0) return(plotly::plotly_empty())
      d$Cultivar <- factor(d$Cultivar, order_cultivars(d$Cultivar))
      bin_start <- min(both_opt()$PDAT)
      plotly::plot_ly(
        d, x = ~PDAT, color = ~Cultivar, colors = CULTIVAR_COLORS, type = "histogram",
        xbins = list(start = format(as.POSIXct(bin_start) - 43200, "%Y-%m-%d %H:%M:%S"), size = 7 * 86400000)) %>%
        plotly::layout(barmode = "stack", xaxis = list(title = "Planting date", range = range(both_opt()$PDAT) + c(-4, 4)),
                       yaxis = list(title = tools::toTitleCase(unit_word())))
    })
  })

  # Regional summaries of the rank-1 choices of each side
  long_recs <- reactive({
    r <- recs()
    lab <- function(s) sprintf("%s<br>%s<br>%s", SIDES[[s]], scen(s), sub(" farmer", "", strat(s)$label))
    dplyr::bind_rows(
      dplyr::transmute(r, zone, side = lab("L"), Cultivar = L_Cultivar, week = L_week),
      dplyr::transmute(r, zone, side = lab("R"), Cultivar = R_Cultivar, week = R_week))
  })
  output$bar_cultivar <- renderPlotly({
    d <- long_recs() %>% dplyr::count(side, zone, Cultivar) %>%
      dplyr::mutate(x = paste0(side, "<br><i>", sub(" Region", "", zone), "</i>"))
    if (nrow(d) == 0) return(plotly::plotly_empty())
    plotly::plot_ly(d, x = ~x, y = ~n, color = ~Cultivar, colors = CULTIVAR_COLORS, type = "bar") %>%
      plotly::layout(barmode = "stack", title = list(text = "Recommended cultivar", font = list(size = 13)),
                     xaxis = list(title = "", tickfont = list(size = 9)), yaxis = list(title = tools::toTitleCase(unit_word())))
  })
  output$bar_week <- renderPlotly({
    d <- long_recs() %>% dplyr::count(side, week) %>% dplyr::mutate(side = gsub("<br>", " · ", side))
    if (nrow(d) == 0) return(plotly::plotly_empty())
    lv <- unique(d$side)
    plotly::plot_ly(d, x = ~week, y = ~n, color = ~factor(side, lv), colors = unname(SIDE_COLORS[seq_along(lv)]),
                    type = "bar") %>%
      plotly::layout(barmode = "group", title = list(text = "Recommended planting date", font = list(size = 13)),
                     xaxis = list(title = "Weeks after the first planting date", dtick = 1),
                     yaxis = list(title = tools::toTitleCase(unit_word())), legend = list(orientation = "h", y = -0.3))
  })

  # Point drill-down: last clicked point on any map, shown for both runs
  clicked <- reactiveVal(NULL)
  for (id in map_ids) local({
    i <- id
    observeEvent(input[[paste0(i, "_marker_click")]], clicked(input[[paste0(i, "_marker_click")]]$id))
    observeEvent(input[[paste0(i, "_shape_click")]], {
      id <- input[[paste0(i, "_shape_click")]]$id
      if (!is.null(id)) clicked(id)
    })
  })
  observeEvent(list(input$country, input$crop, input$unit), clicked(NULL))
  point_opts <- lapply(sides, function(s) reactive({
    req(clicked())
    o <- scope_opt[[s]]()
    rank_options(o[pixel_key(o$XLAT, o$LONG) == clicked(), ])
  }))
  point_yrange <- reactive({
    v <- c(point_opts$L()$p10, point_opts$L()$p90, point_opts$R()$p10, point_opts$R()$p90)
    if (length(v)) c(0, max(v, na.rm = TRUE) * 1.05) else NULL
  })
  output$point_note <- renderUI({
    if (is.null(clicked())) return(div(class = "filter-note", "Click a point or district on any map."))
    o <- point_opts$L(); req(nrow(o) > 0)
    line <- function(s) {
      p <- point_opts[[s]](); if (nrow(p) == 0) return(NULL)
      txt <- vapply(names(STRATEGIES), function(id) {
        b <- p[p[[rank_col(id)]] == 1, ][1, ]
        sprintf("%s: %s on %s", sub(" farmer", "", STRATEGIES[[id]]$label), b$Cultivar, format(b$PDAT, "%d %b"))
      }, "")
      div(class = "filter-note", side_tag(s), sprintf("%s run: %s.", scen(s), paste(txt, collapse = "; ")))
    }
    where <- if (district_mode()) sprintf("%s district (%s, %d points)", o$district[1], o$zone[1], o$n_points[1])
             else sprintf("%s (%.3f, %.3f)", o$zone[1], o$XLAT[1], o$LONG[1])
    tagList(div(class = "filter-note", sprintf("%s. Choices of every strategy in each side's run:", where)),
            line("L"), line("R"))
  })
  marks <- list(yield_max = c("star", "#2a78d6", "mean"), careful = c("diamond", "#eb6834", "p10"),
                expected_shortfall = c("square", "#1baf7a", "es10"), safety_first = c("triangle-up", "#6250d6", "mean"))
  for (s in sides) local({
    sd <- s
    output[[paste0("point_ribbon_", sd)]] <- renderPlotly({
      o <- point_opts[[sd]](); req(nrow(o) > 0)
      p <- plotly::plot_ly(type = "scatter", mode = "lines")
      for (cv in order_cultivars(o$Cultivar)) {
        d <- o[o$Cultivar == cv, ]; d <- d[order(d$PDAT), ]; col <- CULTIVAR_COLORS[[cv]]
        p <- p %>%
          plotly::add_ribbons(data = d, x = ~PDAT, ymin = ~p10, ymax = ~p90, name = paste(cv, "P10-P90"),
                              fillcolor = grDevices::adjustcolor(col, 0.18), line = list(width = 0), legendgroup = cv) %>%
          plotly::add_lines(data = d, x = ~PDAT, y = ~mean, name = paste(cv, "mean"),
                            line = list(color = col, width = 2), legendgroup = cv) %>%
          plotly::add_lines(data = d, x = ~PDAT, y = ~p10, name = paste(cv, "P10"),
                            line = list(color = col, width = 1, dash = "dot"), legendgroup = cv)
      }
      for (id in names(marks)) {
        b <- o[o[[rank_col(id)]] == 1, ][1, ]
        p <- plotly::add_markers(p, x = b$PDAT, y = b[[marks[[id]][3]]], name = paste(STRATEGIES[[id]]$label, "choice"),
                                 marker = list(symbol = marks[[id]][1], size = 13, color = marks[[id]][2]))
      }
      p %>% plotly::layout(xaxis = list(title = "Planting date"),
                           yaxis = list(title = "Yield (kg/ha)", range = point_yrange()),
                           legend = list(orientation = "h", y = -0.25, font = list(size = 9)))
    })
    output[[paste0("point_box_", sd)]] <- renderPlotly({
      o <- point_opts[[sd]](); req(nrow(o) > 0)
      cn <- input$country; cr <- input$crop; u <- run_of(sd); la <- o$XLAT[1]; lo <- o$LONG[1]
      y <- ds("member_yields") %>% dplyr::filter(country == cn, crop == cr, usecase == u, XLAT == la, LONG == lo) %>%
        dplyr::collect()
      y$date <- format(o$PDAT[match(y$week, o$week)], "%d %b")
      y$date <- factor(y$date, unique(y$date[order(y$week)]))
      plotly::plot_ly(y, x = ~date, y = ~HWAH, color = ~Cultivar, colors = CULTIVAR_COLORS, type = "box") %>%
        plotly::layout(boxmode = "group", xaxis = list(title = "Planting date"),
                       yaxis = list(title = "Yield per member (kg/ha)", range = point_yrange()),
                       legend = list(orientation = "h", y = -0.25))
    })
  })

  output$table_note <- renderUI(div(class = "filter-note",
    "Columns starting with L are the ", side_tag("L"), side_text("L"), "; R are the ", side_tag("R"),
    side_text("R"), "."))
  output$table <- DT::renderDT({
    r <- recs()
    d <- if (district_mode()) data.frame(Region = r$zone, District = r$district, Points = r$n_points, check.names = FALSE)
         else data.frame(Region = r$zone, Latitude = r$XLAT, Longitude = r$LONG, check.names = FALSE)
    for (s in sides) {
      d[[paste(s, "cultivar")]] <- r[[paste0(s, "_Cultivar")]]
      d[[paste(s, "date")]] <- r[[paste0(s, "_PDAT")]]
      d[[paste(s, "mean")]] <- r[[paste0(s, "_mean")]]
      d[[paste(s, "P10")]] <- r[[paste0(s, "_p10")]]
      d[[paste(s, "worst-10% mean")]] <- r[[paste0(s, "_es10")]]
      d[[paste(s, "poor-season chance (%)")]] <- 100 * r[[paste0(s, "_p_shortfall")]]
    }
    d[["Agreement"]] <- as.character(r$agreement)
    num <- grep("mean|P10|chance", names(d), value = TRUE)
    DT::datatable(d, rownames = FALSE, extensions = "Buttons",
                  options = list(dom = "Blfrtip", buttons = c("csv", "excel"), pageLength = 15)) %>%
      DT::formatRound(num, digits = 0) %>%
      DT::formatRound(intersect(c("Latitude", "Longitude"), names(d)), digits = 3)
  })

  # ---------------------------------------------------------------- Season outlook
  # Forecast rain of the left-side run: all locations in view (typical values)
  # or the clicked location with the planting dates it was simulated with
  fmt_d <- function(d) sub("^0", "", format(as.Date(d), "%d %b"))
  med_date <- function(x) as.Date(stats::median(as.numeric(as.Date(x)), na.rm = TRUE), origin = "1970-01-01")
  ol_scope <- function(t) reactive({
    req(!is.null(ds(t)), input$country, input$crop, run_of("L"))
    cn <- input$country; cr <- input$crop; u <- run_of("L")
    ds(t) %>% dplyr::filter(country == cn, crop == cr, usecase == u) %>% dplyr::collect()
  })
  ol_site <- ol_scope("outlook_site")
  ol_week <- ol_scope("outlook_weekly")
  ol_plant <- ol_scope("outlook_planting")
  ol_keys <- reactive({
    o <- scope_opt$L(); o <- o[o$zone %in% input$zone, ]
    if (isTRUE(input$mask_only)) o <- o[o$in_crop_mask, ]
    unique(pixel_key(o$XLAT, o$LONG))
  })
  ol_sel <- reactive({
    k <- clicked()
    if (!is.null(k) && k %in% pixel_key(ol_site()$XLAT, ol_site()$LONG)) k else NULL
  })
  # Nothing selected: the regions in view, aggregated within each member in the
  # store (district mode: the chosen district value; points: the first built)
  ol_area <- function(t) reactive({
    how <- if (district_mode()) input$spatial_how %||% AREA_HOWS[1] else AREA_HOWS[1]
    d <- AREA[[paste(how, if (isTRUE(input$mask_only)) "crop_mask" else "all", t, sep = "/")]]
    req(!is.null(d), input$country, input$crop, run_of("L"), length(input$zone) > 0)
    cn <- input$country; cr <- input$crop; u <- run_of("L")
    zs <- intersect(sort(input$zone), unique(scope_opt$L()$zone))
    a <- paste(zs, collapse = "|")
    d %>% dplyr::filter(country == cn, crop == cr, usecase == u, area == a) %>% dplyr::collect()
  })
  ol_area_site <- ol_area("site")
  ol_area_week <- ol_area("weekly")
  ol_site_view <- reactive({
    if (is.null(ol_sel())) return(ol_area_site())
    s <- ol_site(); s[pixel_key(s$XLAT, s$LONG) == ol_sel(), ]
  })
  ol_week_view <- reactive({
    w <- if (is.null(ol_sel())) ol_area_week() else { w <- ol_week(); w[pixel_key(w$XLAT, w$LONG) == ol_sel(), ] }
    w %>% dplyr::arrange(week) %>% dplyr::mutate(mid = as.Date(week_start) + 3)
  })
  ol_pdates <- reactive({
    if (is.null(ol_sel())) return(NULL)
    p <- ol_plant(); p <- p[pixel_key(p$XLAT, p$LONG) == ol_sel(), ]
    p[order(p$PDAT), ]
  })
  observeEvent(input$map_ol_marker_click, clicked(input$map_ol_marker_click$id))
  observeEvent(input$map_ol_shape_click, { id <- input$map_ol_shape_click$id; if (!is.null(id)) clicked(id) })
  observeEvent(input$clear_point, clicked(NULL))

  output$ol_intro <- renderUI({
    if (is.null(DS$points$outlook_site)) return(div(class = "about-note",
      "No season outlook in this store yet: rebuild it with build_members_dashboard_store.R."))
    req(meta$L())
    div(class = "about-note",
        tags$p("The rain forecast behind the ", side_tag("L"), "left-side run (", short_usecase(run_of("L")), "), ",
               "in plain terms. It comes from the ", meta$L()$forecast$n_members, " forecasts of the season ",
               "(ensemble members); percentages are the share of those forecasts that show it. The rain is the ",
               "same for every run that uses the same forecast; it does not depend on the nutrient scenario or ",
               "the farmer strategy."),
        tags$p("Without a selection, the page shows the regions in view as one area: for each forecast, the ",
               if (district_mode()) input$spatial_how %||% AREA_HOWS[1] else AREA_HOWS[1],
               " over all their points, then the chances over the forecasts. ",
               sprintf("Click one of the %s to see its own outlook and the planting dates used for it.", unit_word())))
  })
  output$ol_where <- renderText({
    if (is.null(ol_sel())) {
      sprintf("%s (%s %s in view)", paste(sub(" Region", "", sort(input$zone)), collapse = ", "),
              kg(length(ol_keys())), unit_word())
    } else {
      s <- ol_site_view(); req(nrow(s) > 0)
      if (district_mode()) sprintf("%s district (%s, %d points)", s$district[1], s$zone[1], s$n_points[1])
      else sprintf("Location near %.3f, %.3f (%s)", s$XLAT[1], s$LONG[1], s$zone[1])
    }
  })
  output$ol_summary <- renderUI({
    s <- ol_site_view(); w <- ol_week_view(); req(nrow(s) > 0, nrow(w) > 0)
    no_start <- mean(s$p_no_start); no_stop <- mean(s$p_no_end)
    search_end <- as.Date(w$week_start[1]) + 91
    top <- w %>% dplyr::filter(p_dry >= 0.2) %>% dplyr::arrange(dplyr::desc(p_dry)) %>% utils::head(3) %>%
      dplyr::arrange(week)
    items <- list(
      tags$li(tags$b("Rains start: "),
              # searched from the forecast start: mostly in its first week = likely already under way
              if (isTRUE(mean(s$p_start_first_week %||% NA) >= 0.5))
                sprintf("likely already under way when the forecast begins on %s: %d%% of forecasts start them in its first week (by %s).",
                        fmt_d(w$week_start[1]), round(100 * mean(s$p_start_first_week)), fmt_d(as.Date(w$week_start[1]) + 6))
              else sprintf("most likely around %s; 50%% chance between %s and %s.",
                      fmt_d(med_date(s$start_p50)), fmt_d(med_date(s$start_p25)), fmt_d(med_date(s$start_p75))),
              if (no_start >= 0.1) sprintf(" %d%% chance they have not started by %s.",
                                           round(100 * no_start), fmt_d(search_end))),
      if (any(!is.na(s$govt_onset_start)))
        tags$li(tags$b("Government onset outlook: "),
                sprintf("%s to %s.", fmt_d(med_date(s$govt_onset_start)), fmt_d(med_date(s$govt_onset_end)))),
      tags$li(tags$b(sprintf("Rain from %s to %s: ", fmt_d(w$week_start[1]), fmt_d(s$total_to[1]))),
              sprintf("about %s mm; 80%% chance between %s and %s mm.",
                      kg(stats::median(s$total_p50)), kg(stats::median(s$total_p10)), kg(stats::median(s$total_p90)))),
      tags$li(tags$b("Rains stop: "),
              if (no_stop >= 0.5) sprintf("%d%% chance the rains are still going on %s.", round(100 * no_stop),
                                          fmt_d(s$last_day[1]))
              else sprintf("most likely around %s; 50%% chance between %s and %s.",
                           fmt_d(med_date(s$end_p50)), fmt_d(med_date(s$end_p25)), fmt_d(med_date(s$end_p75)))),
      tags$li(tags$b("Dry spells: "),
              if (nrow(top) == 0) "7 or more days without rain is unlikely in any week (below 20% chance)."
              else sprintf("most likely in the week%s of %s (up to %d%% chance).", if (nrow(top) > 1) "s" else "",
                           paste(fmt_d(top$week_start), collapse = ", "), round(100 * max(top$p_dry)))))
    if (!is.null(ol_pdates()) && nrow(ol_pdates()))
      items <- c(items, list(tags$li(tags$b("Planting dates used: "),
                                     paste(fmt_d(ol_pdates()$PDAT), collapse = ", "), ".")))
    div(class = "outlook-summary", tags$ul(items))
  })

  output$map_ol <- renderLeaflet({
    m <- base_map("map_ol", outline(), bounds())
    s <- ol_site(); s <- s[pixel_key(s$XLAT, s$LONG) %in% ol_keys(), ]
    if (!nrow(s)) return(m)
    v <- as.numeric(as.Date(s$start_p50))
    pal <- leaflet::colorNumeric("viridis", range(v, na.rm = TRUE), reverse = TRUE, na.color = "#bbbbbb")
    m <- m %>%
      draw_units(s, pal(v), hover(s, sprintf("Rains start %s, stop %s", fmt_d(s$start_p50), fmt_d(s$end_p50)))) %>%
      leaflet::addLegend("bottomright", pal = pal, values = v, title = "Rains start", labFormat = date_lab)
    mark_selected(m, isolate(ol_sel()))
  })
  # Ring round the selected location, or outline of the selected district
  mark_selected <- function(m, k) {
    m <- leaflet::clearGroup(m, "selected")
    if (is.null(k)) return(m)
    s <- ol_site(); x <- s[pixel_key(s$XLAT, s$LONG) == k, ]
    g <- districts_sf()
    if (district_mode() && !is.null(g) && nrow(x))
      leaflet::addPolygons(m, data = g[g$district == x$district[1], ], fill = FALSE, color = "black",
                           weight = 3, group = "selected")
    else leaflet::addCircleMarkers(m, data = x, lng = ~LONG, lat = ~XLAT, radius = 10, color = "black",
                                   weight = 2, fill = FALSE, group = "selected")
  }
  observeEvent(ol_sel(), ignoreNULL = FALSE, mark_selected(leaflet::leafletProxy("map_ol"), ol_sel()))

  # Government onset outlook as a grey band and, for a selected location, its
  # planting dates as dashed lines numbered 1, 2, ...
  plant_marks <- function() {
    shapes <- list(); ann <- list()
    s <- ol_site_view()
    if (any(!is.na(s$govt_onset_start))) {
      g0 <- med_date(s$govt_onset_start); g1 <- med_date(s$govt_onset_end) + 1
      shapes <- list(list(type = "rect", x0 = g0, x1 = g1, yref = "paper", y0 = 0, y1 = 1, layer = "below",
                          fillcolor = "rgba(120,120,120,0.18)", line = list(width = 0)))
      ann <- list(list(x = g0 + as.numeric(g1 - g0) / 2, y = -0.12, yref = "paper", text = "Govt onset",
                       showarrow = FALSE, font = list(size = 9, color = "#555555")))
    }
    p <- ol_pdates()
    if (!is.null(p) && nrow(p)) {
      shapes <- c(shapes, lapply(seq_len(nrow(p)), function(i)
        list(type = "line", x0 = p$PDAT[i], x1 = p$PDAT[i], yref = "paper", y0 = 0, y1 = 1,
             line = list(dash = "dash", color = "#555555", width = 1))))
      ann <- c(ann, lapply(seq_len(nrow(p)), function(i)
        list(x = p$PDAT[i], y = 1.04, yref = "paper", text = paste("Plant", i), showarrow = FALSE,
             font = list(size = 9, color = "#555555"))))
    }
    list(shapes = shapes, annotations = ann)
  }
  # From the first week to a week after the rains usually stop (or the last
  # planting date + 5 weeks), with a tick every 2 weeks
  week_axis <- function(w) {
    s <- ol_site_view(); p <- ol_pdates()
    stop_by <- suppressWarnings(as.Date(stats::quantile(as.numeric(as.Date(s$end_p75)), 0.9, na.rm = TRUE),
                                        origin = "1970-01-01"))
    last <- max(c(stop_by, if (!is.null(p) && nrow(p)) max(p$PDAT) + 35), na.rm = TRUE) + 7
    last <- min(last, as.Date(max(w$week_start)) + 9)
    list(title = "", type = "date", tickformat = "%d %b", dtick = 14 * DAY_MS,
         tick0 = as.Date(min(w$week_start)), range = c(as.Date(min(w$week_start)) - 2, last))
  }
  DAY_MS <- 86400000

  output$ol_startstop <- renderPlotly({
    w <- ol_week_view(); req(nrow(w) > 0); pm <- plant_marks()
    plotly::plot_ly() %>%
      plotly::add_bars(data = w, x = ~as.Date(week_start) + 1.5, y = ~100 * p_start, width = 3 * DAY_MS,
                       name = "Rains start", marker = list(color = OL_COLORS[["start"]]),
                       text = sprintf("Week of %s: %d%% chance the rains start", fmt_d(w$week_start),
                                      round(100 * w$p_start)), hoverinfo = "text", textposition = "none") %>%
      plotly::add_bars(data = w, x = ~as.Date(week_start) + 4.5, y = ~100 * p_end, width = 3 * DAY_MS,
                       name = "Rains stop", marker = list(color = OL_COLORS[["stop"]]),
                       text = sprintf("Week of %s: %d%% chance the rains stop", fmt_d(w$week_start),
                                      round(100 * w$p_end)), hoverinfo = "text", textposition = "none") %>%
      plotly::layout(barmode = "overlay", xaxis = week_axis(w), yaxis = list(title = "Chance (%)"),
                     legend = list(orientation = "h", y = 1.15), shapes = pm$shapes, annotations = pm$annotations)
  })
  output$ol_rain <- renderPlotly({
    w <- ol_week_view(); req(nrow(w) > 0); pm <- plant_marks()
    plotly::plot_ly() %>%
      plotly::add_bars(data = w, x = ~mid, y = ~rain_p50, width = 6 * DAY_MS, name = "Rain",
                       marker = list(color = OL_COLORS[["rain"]]),
                       error_y = list(type = "data", symmetric = FALSE, array = w$rain_p90 - w$rain_p50,
                                      arrayminus = w$rain_p50 - w$rain_p10, color = "#8a8984", thickness = 1, width = 0),
                       text = sprintf("Week of %s: about %s mm (80%% chance between %s and %s mm)", fmt_d(w$week_start),
                                      kg(w$rain_p50), kg(w$rain_p10), kg(w$rain_p90)),
                       hoverinfo = "text", textposition = "none") %>%
      plotly::layout(xaxis = week_axis(w), yaxis = list(title = "Rain in the week (mm)"), showlegend = FALSE,
                     shapes = pm$shapes, annotations = pm$annotations)
  })
  output$ol_dry <- renderPlotly({
    w <- ol_week_view(); req(nrow(w) > 0); pm <- plant_marks()
    plotly::plot_ly() %>%
      plotly::add_bars(data = w, x = ~mid, y = ~100 * p_dry, width = 6 * DAY_MS, name = "Dry spell",
                       marker = list(color = OL_COLORS[["dry"]]),
                       text = sprintf("Week of %s: %d%% chance of a dry spell", fmt_d(w$week_start),
                                      round(100 * w$p_dry)), hoverinfo = "text", textposition = "none") %>%
      plotly::layout(xaxis = week_axis(w), yaxis = list(title = "Chance (%)", range = c(0, 100)), showlegend = FALSE,
                     shapes = pm$shapes, annotations = pm$annotations)
  })

  output$ol_plant_note <- renderUI({
    if (is.null(ol_pdates())) return(div(class = "filter-note",
                                         sprintf("Click one of the %s to see its planting dates.", unit_word())))
    div(class = "filter-note", sprintf("For each planting date used here: the rain in the %d days after ",
                                       OL_DEF$after_planting_days %||% 30),
        "planting, and the chance (% of forecasts) of 7 or more days in a row without rain at any point in those ",
        "4 weeks (so it is higher than the chance in any single week above).")
  })
  plant_x <- function(p) factor(fmt_d(p$PDAT), fmt_d(p$PDAT))
  output$ol_plant_rain <- renderPlotly({
    p <- ol_pdates(); req(!is.null(p), nrow(p) > 0)
    plotly::plot_ly(p, x = ~plant_x(p), y = ~rain30_p50, type = "bar", marker = list(color = OL_COLORS[["rain"]]),
                    error_y = list(type = "data", symmetric = FALSE, array = p$rain30_p90 - p$rain30_p50,
                                   arrayminus = p$rain30_p50 - p$rain30_p10, color = "#8a8984", thickness = 1, width = 0),
                    text = sprintf("Planted %s: about %s mm in the first 4 weeks (80%% chance between %s and %s mm)",
                                   fmt_d(p$PDAT), kg(p$rain30_p50), kg(p$rain30_p10), kg(p$rain30_p90)),
                    hoverinfo = "text", textposition = "none") %>%
      plotly::layout(title = list(text = "Rain in the first 4 weeks", font = list(size = 13)),
                     xaxis = list(title = "Planting date"), yaxis = list(title = "Rain (mm)"))
  })
  output$ol_plant_dry <- renderPlotly({
    p <- ol_pdates(); req(!is.null(p), nrow(p) > 0)
    plotly::plot_ly(p, x = ~plant_x(p), y = ~100 * p_dry30, type = "bar", marker = list(color = OL_COLORS[["dry"]]),
                    text = sprintf("Planted %s: %d%% chance of a dry spell in the first 4 weeks",
                                   fmt_d(p$PDAT), round(100 * p$p_dry30)), hoverinfo = "text", textposition = "none") %>%
      plotly::layout(title = list(text = "Chance of a dry spell in the first 4 weeks", font = list(size = 13)),
                     xaxis = list(title = "Planting date"), yaxis = list(title = "Chance (%)", range = c(0, 100)))
  })
}

shinyApp(ui, server)
