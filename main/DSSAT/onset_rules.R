###############################################################################
# Season onset rules
#
# Rules live in onset_rules.csv, one row per tier. A tier is met on day t when
#   - rain over t .. t+rain_days-1 >= rain_mm,
#   - day t itself is wet (>= dry_mm) if first_day_wet,
#   - no run of >= spell_days dry days (< dry_mm) lies wholly inside the
#     horizon_days after the trigger (t+rain_days .. t+rain_days+horizon_days-1);
#     spell_days = 0 skips the check.
# Tiers are tried in order; if none is met in the search window, the onset is
# the window start (tier = number of tiers + 1, label "window_start").
#
# Rules: agwise_default (this pipeline's rule, default) and dccms (Malawi
# DCCMS: 25 mm in 3 days, no 9 dry days in the next 21). onset_dry_mm in the
# usecase replaces dry_mm in every tier (e.g. a larger threshold for CHIRPS).
###############################################################################

if (is.null(getOption("agwise.onset_rules_csv"))) {
  local({
    f <- tryCatch(sys.frame(1)$ofile, error = function(e) NULL)
    if (!is.null(f)) options(agwise.onset_rules_csv = file.path(dirname(normalizePath(f)), "onset_rules.csv"))
  })
}

### Tiers of one rule (data frame ordered by tier)
load_onset_rules <- function(rule = "agwise_default", dry_mm = NULL,
                             path = getOption("agwise.onset_rules_csv")) {
  if (is.null(path) || !file.exists(path)) stop("onset_rules.csv not found (option agwise.onset_rules_csv)")
  tab <- utils::read.csv(path, stringsAsFactors = FALSE)
  tiers <- tab[tab$rule == rule, , drop = FALSE]
  if (nrow(tiers) == 0) {
    stop("Unknown onset_rule '", rule, "'; available: ", paste(unique(tab$rule), collapse = ", "))
  }
  tiers$first_day_wet <- as.logical(tiers$first_day_wet)
  if (!is.null(dry_mm)) tiers$dry_mm <- as.numeric(dry_mm)
  tiers[order(tiers$tier), , drop = FALSE]
}

### Days (1-based) meeting one tier; NA rain counts as 0 mm and not dry
onset_tier_ok <- function(rain, rain_mm, rain_days, first_day_wet, dry_mm, spell_days, horizon_days) {
  n <- length(rain)
  x <- ifelse(is.na(rain), 0, rain)
  cs <- c(0, cumsum(x))
  ok <- rep(FALSE, n)
  if (n >= rain_days) {
    k <- seq_len(n - rain_days + 1)
    ok[k] <- (cs[k + rain_days] - cs[k]) >= rain_mm
  }
  if (first_day_wet) ok <- ok & x >= dry_mm
  if (spell_days > 0 && horizon_days >= spell_days && n >= spell_days) {
    dry <- !is.na(rain) & rain < dry_mm
    cd <- c(0, cumsum(dry))
    full <- rep(FALSE, n)                     # a full dry run starts on day j
    j <- seq_len(n - spell_days + 1)
    full[j] <- (cd[j + spell_days] - cd[j]) == spell_days
    cf <- c(0, cumsum(full))
    t <- seq_len(n)
    a <- t + rain_days                        # first day after the trigger
    b <- pmin(t + rain_days + horizon_days - spell_days, n)  # last start keeping the run inside
    has <- rep(FALSE, n)
    m <- a <= b
    has[m] <- (cf[b[m] + 1] - cf[a[m]]) > 0
    ok <- ok & !has
  }
  ok
}

### Onset date and tier for one rain series
detect_onset <- function(rain, dates, start_date, search_days, tiers) {
  in_window <- dates >= start_date & dates <= start_date + search_days
  for (k in seq_len(nrow(tiers))) {
    p <- tiers[k, ]
    ok <- onset_tier_ok(rain, p$rain_mm, p$rain_days, p$first_day_wet, p$dry_mm, p$spell_days, p$horizon_days)
    hit <- which(ok & in_window)
    if (length(hit) > 0) {
      return(list(date = dates[hit[1]], tier = p$tier, label = p$label))
    }
  }
  list(date = start_date, tier = nrow(tiers) + 1L, label = "window_start")
}

### One-line description of a tier, for messages and metadata
describe_onset_tier <- function(p) {
  paste0(p$rain_mm, " mm in ", p$rain_days, " days",
         if (p$first_day_wet) ", first day wet" else "",
         if (p$spell_days > 0) paste0(", no ", p$spell_days, "-day dry run (< ", p$dry_mm,
                                      " mm) within the next ", p$horizon_days, " days") else "")
}
