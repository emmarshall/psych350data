# Lincoln Police Department stops: data prep ----
#
# Builds `lpd_data` from the raw CSV files exactly as posted on the Lincoln Open
# Data Portal (https://opendata.lincoln.ne.gov). The portal describes them as
# traffic and pedestrian stop records collected to comply with Nebraska Revised
# Statute 20-504. No field says which kind of stop a record is. The portal
# posts one file per year, except 2020 and 2021, which share a file.
#
# Rules
#   1. A value is kept only if the raw file states it completely. Nothing is
#      repaired, guessed or given a default. Everything else is NA.
#      One exception, for time of day only: when a time has a complete hour
#      (00 to 23) but no usable minute, as in `11: :XX` or `23:0:XX`, `time`
#      stays NA and `time_of_day` is taken from the hour.
#   2. Each file is read against its own spec (section 2): header, date style
#      and time style. A file that does not match its spec stops the build.
#   3. Every raw value that is not blank and still becomes NA is written, with
#      its raw text, to lpd_data_issues.csv. So is every dropped record.
#   4. Every check is written to lpd_data_checks.csv. If a blocking check
#      fails, the build stops and no data are saved.
#
# Files, all under data-raw/lpd_stops/
#   raw-data/          raw CSVs from the portal, never edited
#   lpd-baseline.csv   expected file hashes, counts and fingerprints
#   checks/            written on every run: lpd_data_issues.csv and
#                      lpd_data_checks.csv
# The cleaned table is saved to data/lpd_data.rda with usethis::use_data().
# Run from the package root, on its own or through data-raw/build_all.R.
#
# Columns of lpd_data
#   year, race, sex, reason, outcome, search, fid, date, month, time_of_day,
#   time, time_format
#   `time_format` is new. It records how the raw file wrote the time:
#   "timestamp" (2014-2015), "clock" (13:33) or "masked" (13:33:XX). The 2018
#   file and the files from 2020 on hold both forms, and stops written in the
#   two forms differ sharply in outcome, so the form is kept. Clock and masked
#   times are read the same way: the XX stands in for the seconds, which are
#   never used.
#
# When the raw files change (a new year, a fresh download)
#   Add or edit the file's row in `specs`, run the script, and read the
#   baseline differences it reports. If they are what you expect, set
#   `accept_new_baseline <- TRUE` for one run, then set it back to FALSE.

library(dplyr)
library(purrr)
library(readr)
library(stringr)
library(tibble)
library(here)

# 1. Paths and settings ----

lpd_dir <- here("data-raw", "lpd_stops")
raw_dir <- file.path(lpd_dir, "raw-data")
out_dir <- file.path(lpd_dir, "checks")
baseline_path <- file.path(lpd_dir, "lpd-baseline.csv")

accept_new_baseline <- FALSE

# 2. Codebook and one spec per raw file ----

# Codes and labels are from "Police stops field values" in the LPD code tables
# (LPD_code_tables.pdf), the document the portal links to for decoding these
# files. A code outside these sets becomes NA.
#   race     1 White, 2 Black, 3 Hispanic, 4 Asian, 5 American Indian, 6 Other
#   sex      1 Male, 2 Female (the code tables call this field GENDER)
#   reason   1 Traffic probable cause, 2 Criminal probable cause, 3 Other
#   outcome  1 Traffic warning, 2 Traffic official, 3 Criminal cite & release,
#            4 Lodged in jail, 5 None
#   search   1 None, 2 Incident to arrest, 3 Inventory, 4 Consent,
#            5 Probable cause
# The code tables give these labels and nothing more. They do not define
# "Traffic official", TIC, or how dates and times are written.
codebook <- list(
  race = 1:6,
  sex = 1:2,
  reason = 1:3,
  outcome = 1:5,
  search = 1:5
)

# Each row describes one raw file as it was posted. The header of a file must
# be exactly: DATE, TIME, RACE, <sex_col>, REASON, <outcome_col>, SEARCH,
# <id_col>.
#   * 2014 calls the sex column GENDER.
#   * 2022 has TIC where the other years have OUTCOME, and it is blank in
#     every record. The code tables do not list TIC. Their nearest name is
#     TICK#, a citation number in the arrests and citations data, so TIC may
#     not be the outcome at all. Check S4 stops the build if it ever holds
#     a value.
#   * The date and time styles are defined just below.
specs <- tribble(
  ~file, ~first_year, ~last_year, ~sex_col, ~outcome_col, ~id_col, ~date_style, ~time_style,
  "LPD_traffic_stops_2014.csv", 2014L, 2014L, "GENDER", "OUTCOME", "FID", "ymd_midnight", "timestamp",
  "LPD_traffic_stops_2015.csv", 2015L, 2015L, "SEX", "OUTCOME", "FID", "ymd_midnight", "timestamp",
  "LPD_traffic_stops_2016.csv", 2016L, 2016L, "SEX", "OUTCOME", "FID", "ymd_midnight", "clock",
  "LPD_traffic_stops_2017.csv", 2017L, 2017L, "SEX", "OUTCOME", "FID", "ymd_midnight", "masked",
  "LPD_Traffic_Stops_2018.csv", 2018L, 2018L, "SEX", "OUTCOME", "ObjectId", "ymd_midnight", "clock or masked",
  "LPD_traffic_stops_2019.csv", 2019L, 2019L, "SEX", "OUTCOME", "FID", "ymd_midnight", "masked",
  "LPD_Traffic_Stops_2020_2021.csv", 2020L, 2021L, "SEX", "OUTCOME", "ObjectId", "ymd_midnight", "clock or masked",
  "LPD_Traffic_Stops_2022.csv", 2022L, 2022L, "SEX", "TIC", "ObjectId", "ymd_midnight", "clock or masked",
  "LPD_Traffic_Stops_2023.csv", 2023L, 2023L, "SEX", "OUTCOME", "ObjectId", "ymd_midnight", "clock or masked",
  "LPD_Traffic_Stops_2024.csv", 2024L, 2024L, "SEX", "OUTCOME", "ObjectId", "mdy", "clock or masked",
  "LPD_Traffic_Stops_2025.csv", 2025L, 2025L, "SEX", "OUTCOME", "ObjectId", "ymd", "clock or masked",
  "LPD_Traffic_Stops_2026.csv", 2026L, 2026L, "SEX", "OUTCOME", "ObjectId", "ymd", "clock or masked"
)

# How each file writes the date of the stop.
#   ymd_midnight  2014/01/02 00:00:00+00
#   ymd           2025/01/01
#   mdy           1/5/2024 (month first, no leading zeros)
date_styles <- list(
  ymd_midnight = list(
    pattern = "^[0-9]{4}/[0-9]{2}/[0-9]{2} 00:00:00\\+00$",
    format = "%Y/%m/%d"
  ),
  ymd = list(
    pattern = "^[0-9]{4}/[0-9]{2}/[0-9]{2}$",
    format = "%Y/%m/%d"
  ),
  mdy = list(
    pattern = "^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$",
    format = "%m/%d/%Y"
  )
)

# How each file writes the time of the stop. Only these complete forms are
# read as times.
#   timestamp  2017/03/30 16:32:00+00 (the date part is a filler, not the
#              date of the stop)
#   clock      0:47 or 13:33
#   masked     13:33:XX (seconds hidden by the source). A few records have
#              other capital letters in the seconds place, as in 15:14:EC.
#              The seconds place is never used, so they are read the same way.
time_patterns <- c(
  timestamp = "^2017/03/30 ([0-9]{2}):([0-9]{2}):00\\+00$",
  clock = "^([0-9]{1,2}):([0-9]{2})$",
  masked = "^([0-9]{2}):([0-9]{2}):[A-Z]{2}$"
)

# A masked time with a complete two-digit hour and no usable minute, such as
# `11: :XX`, `23:0:XX` or `00:92:XX`. The hour alone places the stop in a time
# of day, because every time-of-day boundary falls on the hour. A one-digit
# hour, as in `1: :XX`, is not used: it could be 01 or the start of 10 to 19.
hour_only_pattern <- "^([0-9]{2}):[^:]*:[A-Z]{2}$"

time_styles <- list(
  "timestamp" = "timestamp",
  "clock" = "clock",
  "masked" = "masked",
  "clock or masked" = c("clock", "masked")
)

fields <- c("date", "time", "race", "sex", "reason", "outcome", "search")

# 3. Cleaning functions ----

# Reads every column as text. Blank fields stay "" and are never NA, so that
# "blank in the source" and "set to NA by this script" cannot be confused.
read_raw <- function(path) {
  raw <- read_csv(
    path,
    col_types = cols(.default = col_character()),
    na = character(),
    trim_ws = FALSE,
    name_repair = "minimal",
    progress = FALSE
  )
  parse_problems <- nrow(problems(raw))
  names(raw) <- str_remove(names(raw), "^\\uFEFF")
  raw <- raw |>
    mutate(across(everything(), \(x) str_trim(coalesce(x, ""))))
  list(data = raw, parse_problems = parse_problems)
}

clean_code <- function(x, allowed) {
  listed <- x %in% as.character(allowed)
  if_else(listed, suppressWarnings(as.integer(x)), NA_integer_)
}

code_status <- function(x, allowed) {
  case_when(
    x == "" ~ "blank",
    x %in% as.character(allowed) ~ "ok",
    .default = "not in codebook"
  )
}

clean_date <- function(x, style, years) {
  rule <- date_styles[[style]]
  shaped <- str_detect(x, rule$pattern)
  text <- if (style == "ymd_midnight") str_sub(x, 1, 10) else x
  date <- as.Date(if_else(shaped, text, NA_character_), format = rule$format)
  in_years <- as.integer(format(date, "%Y")) %in% years
  status <- case_when(
    x == "" ~ "blank",
    !shaped ~ "unexpected format",
    is.na(date) ~ "not a real date",
    !in_years ~ "outside file years",
    .default = "ok"
  )
  kept_date <- if_else(status == "ok", date, as.Date(NA))
  tibble(date = kept_date, date_status = status)
}

clean_time <- function(x, styles) {
  hour <- rep(NA_integer_, length(x))
  minute <- rep(NA_integer_, length(x))
  for (style in styles) {
    parts <- str_match(x, time_patterns[[style]])
    hit <- !is.na(parts[, 1])
    hour[hit] <- as.integer(parts[hit, 2])
    minute[hit] <- as.integer(parts[hit, 3])
  }
  shaped <- !is.na(hour)
  in_range <- shaped & hour <= 23L & minute <= 59L
  lone_hour <- as.integer(str_match(x, hour_only_pattern)[, 2])
  hour_usable <- "masked" %in% styles & !is.na(lone_hour) & lone_hour <= 23L
  status <- case_when(
    x == "" ~ "blank",
    x == ": :XX" ~ "no time recorded",
    startsWith(x, "#") ~ "spreadsheet error",
    in_range ~ "ok",
    hour_usable ~ "hour only",
    shaped ~ "out of range",
    str_detect(x, "^[ 0-9]{0,2}:[ 0-9]{0,2}:XX$") ~ "incomplete",
    .default = "unreadable"
  )
  ok <- status == "ok"
  # The hour feeds time of day. It is kept for a complete time and for an
  # "hour only" time, and for nothing else.
  kept_hour <- case_when(
    ok ~ hour,
    status == "hour only" ~ lone_hour
  )
  kept_time <- if_else(ok, sprintf("%02d:%02d", hour, minute), NA_character_)
  tibble(hour = kept_hour, time = kept_time, time_status = status)
}

# No default category: an hour that is missing gives a missing time of day.
time_of_day_from_hour <- function(hour) {
  case_when(
    hour >= 5L & hour < 12L ~ 1L,
    hour >= 12L & hour < 17L ~ 2L,
    hour >= 17L & hour < 21L ~ 3L,
    hour >= 21L | hour < 5L ~ 4L
  )
}

# The form of the raw time text, whether or not it could be read as a time.
time_format_of <- function(x) {
  stamp <- "^[0-9]{4}/[0-9]{2}/[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\\+00$"
  case_when(
    str_detect(x, stamp) ~ "timestamp",
    str_detect(x, ":[A-Z]{2}$") ~ "masked",
    str_detect(x, "^[0-9]{1,2}:[0-9]{2}$") ~ "clock"
  )
}

clean_file <- function(spec) {
  read <- read_raw(file.path(raw_dir, spec$file))
  raw <- read$data

  header <- c(
    "DATE", "TIME", "RACE", spec$sex_col, "REASON", spec$outcome_col,
    "SEARCH", spec$id_col
  )
  if (!identical(names(raw), header)) {
    stop(
      spec$file, " does not have the header in its spec.\n",
      "  Expected: ", paste(header, collapse = ", "), "\n",
      "  Found:    ", paste(names(raw), collapse = ", "),
      call. = FALSE
    )
  }

  years <- spec$first_year:spec$last_year
  dates <- clean_date(raw$DATE, spec$date_style, years)
  times <- clean_time(raw$TIME, time_styles[[spec$time_style]])

  out <- tibble(
    file = spec$file,
    date_style = spec$date_style,
    parse_problems = read$parse_problems,
    id = raw[[spec$id_col]],
    raw_date = raw$DATE,
    raw_time = raw$TIME,
    raw_race = raw$RACE,
    raw_sex = raw[[spec$sex_col]],
    raw_reason = raw$REASON,
    raw_outcome = raw[[spec$outcome_col]],
    raw_search = raw$SEARCH
  ) |>
    bind_cols(dates, times)

  for (field in names(codebook)) {
    raw_text <- out[[paste0("raw_", field)]]
    out[[field]] <- clean_code(raw_text, codebook[[field]])
    out[[paste0(field, "_status")]] <- code_status(raw_text, codebook[[field]])
  }

  out |>
    mutate(
      fid = suppressWarnings(as.integer(id)),
      # A one-year file gives the year. The 2020-2021 file takes it from the
      # date.
      year = if (spec$first_year == spec$last_year) {
        spec$first_year
      } else {
        as.integer(format(date, "%Y"))
      },
      month = as.integer(format(date, "%m")),
      time_of_day = time_of_day_from_hour(hour),
      time_format = time_format_of(raw_time),
      empty_record = is.na(date) & is.na(time) & is.na(race) & is.na(sex) &
        is.na(reason) & is.na(outcome) & is.na(search)
    )
}

# 4. Read and clean every file ----

found <- list.files(raw_dir, pattern = "\\.csv$", ignore.case = TRUE)
unlisted <- setdiff(found, specs$file)
absent <- setdiff(specs$file, found)

if (length(unlisted) > 0) {
  stop(
    "These files in raw-data have no row in `specs`: ",
    paste(unlisted, collapse = ", "), ".\n",
    "  Check each file's header, date format and time format, then add a row.",
    call. = FALSE
  )
}
if (length(absent) > 0) {
  stop(
    "These files are in `specs` but not in raw-data: ",
    paste(absent, collapse = ", "),
    call. = FALSE
  )
}

all_rows <- map(seq_len(nrow(specs)), \(i) clean_file(specs[i, ])) |>
  list_rbind()

# A record with no usable date, time, race, sex, reason, outcome or search
# holds no information about a stop. It is dropped and logged.
lpd_data <- all_rows |>
  filter(!empty_record) |>
  arrange(year, fid) |>
  select(
    year,
    race,
    sex,
    reason,
    outcome,
    search,
    fid,
    date,
    month,
    time_of_day,
    time,
    time_format
  )

# 5. Issues log: every rejected value and every dropped record ----

# The argument is called `name`, not `field`, because tibble() lets later
# columns see earlier ones, and a column called `field` is being built.
rejected_values <- function(name) {
  tibble(
    file = all_rows$file,
    year = all_rows$year,
    fid = all_rows$fid,
    field = name,
    raw = all_rows[[paste0("raw_", name)]],
    problem = all_rows[[paste0(name, "_status")]]
  ) |>
    filter(!problem %in% c("ok", "blank"))
}

dropped <- all_rows |>
  filter(empty_record) |>
  transmute(
    file,
    year,
    fid,
    field = "record",
    raw = "",
    problem = "empty record dropped"
  )

issues <- map(fields, rejected_values) |>
  list_rbind() |>
  bind_rows(dropped) |>
  arrange(file, fid, field)

# 6. Checks ----

all_true <- function(x) isTRUE(all(x))

# `passed` is TRUE, FALSE, or NA for a check that could not run.
check_row <- function(id, group, check, passed, detail = "", blocking = TRUE) {
  tibble(
    id = id,
    group = group,
    check = check,
    status = if (is.na(passed)) "not run" else if (passed) "pass" else "FAIL",
    blocking = blocking,
    detail = detail
  )
}

file_paths <- file.path(raw_dir, specs$file)

file_info <- tibble(
  file = specs$file,
  md5 = unname(tools::md5sum(file_paths)),
  lines = map_int(file_paths, \(path) length(readLines(path, warn = FALSE)))
) |>
  left_join(count(all_rows, file, name = "records"), by = join_by(file))

# 6a. Source checks: is each raw file what its spec says it is? ----

ids_per_file <- all_rows |>
  summarize(
    whole_numbers = all(str_detect(id, "^[0-9]+$")),
    unique_ids = n_distinct(id) == n(),
    .by = file
  )

mdy_parts <- all_rows |>
  filter(date_style == "mdy", raw_date != "") |>
  pull(raw_date) |>
  str_match("^([0-9]+)/([0-9]+)/")
mdy_first <- as.integer(mdy_parts[, 2])
mdy_second <- as.integer(mdy_parts[, 3])

stand_in_files <- specs$file[specs$outcome_col != "OUTCOME"]
stand_in_values <- all_rows |>
  filter(file %in% stand_in_files, raw_outcome != "") |>
  nrow()

spec_years <- unlist(map2(specs$first_year, specs$last_year, seq))
expected_years <- min(spec_years):max(spec_years)
years_without_file <- setdiff(expected_years, spec_years)

outcome_by_year <- lpd_data |>
  summarize(recorded = mean(!is.na(outcome)), .by = year)
years_without_outcome <- outcome_by_year$year[outcome_by_year$recorded < 0.99]

source_checks <- bind_rows(
  check_row(
    "S1", "Source",
    "Each file gives one record per data line, with no parsing problems",
    all_true(file_info$lines - 1L == file_info$records) &&
      all_true(all_rows$parse_problems == 0L)
  ),
  check_row(
    "S2", "Source",
    "Record IDs are whole numbers and unique within each file",
    all_true(ids_per_file$whole_numbers) &&
      all_true(ids_per_file$unique_ids) &&
      all_true(!is.na(all_rows$fid))
  ),
  check_row(
    "S3", "Source",
    "Month-first dates cannot be read as day-first",
    length(mdy_first) == 0 ||
      (all_true(mdy_first <= 12L) && isTRUE(any(mdy_second > 12L)))
  ),
  check_row(
    "S4", "Source",
    "A column standing in for OUTCOME (TIC in 2022) is still blank",
    stand_in_values == 0L,
    detail = if (stand_in_values == 0L) {
      ""
    } else {
      paste0(
        stand_in_values, " value(s) found. Confirm the column really is the ",
        "outcome before using it."
      )
    }
  ),
  check_row(
    "S5", "Source",
    "Every year between the first and the last has a raw file",
    length(years_without_file) == 0,
    detail = if (length(years_without_file) == 0) {
      ""
    } else {
      paste("No raw file for", paste(years_without_file, collapse = ", "))
    },
    blocking = FALSE
  ),
  check_row(
    "S6", "Source",
    "Outcome is recorded in every year",
    length(years_without_outcome) == 0,
    detail = if (length(years_without_outcome) == 0) {
      ""
    } else {
      paste(
        "Outcome missing for most records in",
        paste(years_without_outcome, collapse = ", ")
      )
    },
    blocking = FALSE
  )
)

# 6b. Fabrication checks: does every cleaned value trace to raw text? ----

# Second, separate reading of the raw date: digits only, no date parser.
date_parts <- str_match(all_rows$raw_date, "^([0-9]+)/([0-9]+)/([0-9]+)")
part_1 <- as.integer(date_parts[, 2])
part_2 <- as.integer(date_parts[, 3])
part_3 <- as.integer(date_parts[, 4])
date_digits <- if_else(
  all_rows$date_style == "mdy",
  part_3 * 10000L + part_1 * 100L + part_2,
  part_1 * 10000L + part_2 * 100L + part_3
)
has_date <- !is.na(all_rows$date)

# Second, separate reading of the raw time: the raw text must be one of the
# ways of writing the cleaned time, character for character.
has_time <- !is.na(all_rows$time)
time_kept <- all_rows$time[has_time]
time_raw <- all_rows$raw_time[has_time]
time_echoes <- time_raw == time_kept |
  time_raw == str_remove(time_kept, "^0") |
  (str_detect(time_raw, "^[0-9]{2}:[0-9]{2}:[A-Z]{2}$") &
    str_sub(time_raw, 1, 5) == time_kept) |
  time_raw == paste0("2017/03/30 ", time_kept, ":00+00")

midnight_text <- "^(0?0:00|00:00:[A-Z]{2}|2017/03/30 00:00:00\\+00)$"

# Second, separate route from hour to time of day: a lookup, hour 0 to 23.
time_of_day_lookup <- c(
  rep(4L, 5), rep(1L, 7), rep(2L, 5), rep(3L, 4), rep(4L, 3)
)
hour_kept <- as.integer(str_sub(time_kept, 1, 2))

# Stops with a time of day but no time: the hour is read a second time,
# straight from the first two characters of the raw text.
hour_only <- all_rows$time_status == "hour only"
hour_from_raw <- suppressWarnings(
  as.integer(str_sub(all_rows$raw_time[hour_only], 1, 2))
)

value_from_blank <- map_int(fields, \(field) {
  sum(!is.na(all_rows[[field]]) & all_rows[[paste0("raw_", field)]] == "")
})

code_echoes <- map_lgl(names(codebook), \(field) {
  kept <- !is.na(all_rows[[field]])
  raw_text <- all_rows[[paste0("raw_", field)]]
  all_true(as.character(all_rows[[field]][kept]) == raw_text[kept])
})

rejected_count <- map_int(fields, \(field) {
  sum(all_rows[[paste0("raw_", field)]] != "" & is.na(all_rows[[field]]))
})
logged_count <- map_int(fields, \(field) sum(issues$field == field))

status_matches_value <- map_lgl(fields, \(field) {
  is_ok <- all_rows[[paste0(field, "_status")]] == "ok"
  all_true(is_ok == !is.na(all_rows[[field]]))
})

fabrication_checks <- bind_rows(
  check_row(
    "F1", "Fabrication",
    "Every raw record is either in lpd_data or logged as dropped",
    sum(file_info$records) == nrow(all_rows) &&
      nrow(all_rows) == nrow(lpd_data) + nrow(dropped)
  ),
  check_row(
    "F2", "Fabrication",
    "No field has a value where the raw field is blank",
    all_true(value_from_blank == 0L)
  ),
  check_row(
    "F3", "Fabrication",
    "Every kept code is the raw text, character for character",
    all_true(code_echoes)
  ),
  check_row(
    "F4", "Fabrication",
    "Every kept date matches the digits of the raw text (second reading)",
    all_true(
      as.integer(format(all_rows$date[has_date], "%Y%m%d")) ==
        date_digits[has_date]
    )
  ),
  check_row(
    "F5", "Fabrication",
    "Every kept time is the raw text, character for character",
    all_true(time_echoes)
  ),
  check_row(
    "F6", "Fabrication",
    "Midnight (00:00) appears only where the raw file says midnight",
    sum(time_kept == "00:00") ==
      sum(str_detect(all_rows$raw_time, midnight_text)),
    detail = paste(sum(time_kept == "00:00"), "midnight stops")
  ),
  check_row(
    "F7", "Fabrication",
    "Time of day matches a lookup by hour and needs a time or a readable hour",
    all_true(
      time_of_day_lookup[hour_kept + 1L] == all_rows$time_of_day[has_time]
    ) &&
      all_true(
        time_of_day_lookup[hour_from_raw + 1L] ==
          all_rows$time_of_day[hour_only]
      ) &&
      all_true(!is.na(all_rows$time_of_day) == (has_time | hour_only)) &&
      all_true(!(has_time & hour_only)) &&
      all_true(!is.na(all_rows$time_format[has_time])),
    detail = paste(sum(hour_only), "stops with time of day from the hour alone")
  ),
  check_row(
    "F8", "Fabrication",
    "Month and year agree with the date, and month is missing when date is",
    all_true(
      all_rows$month[has_date] == (date_digits[has_date] %/% 100L) %% 100L
    ) &&
      all_true(all_rows$year[has_date] == date_digits[has_date] %/% 10000L) &&
      all_true(is.na(all_rows$month) == !has_date)
  ),
  check_row(
    "F9", "Fabrication",
    "Every raw value that became NA is in the issues log",
    identical(rejected_count, logged_count),
    detail = paste(sum(rejected_count), "rejected values")
  ),
  check_row(
    "F10", "Fabrication",
    "A field has a value exactly when its status is ok",
    all_true(status_matches_value)
  )
)

# 6c. Output checks: is the finished table what it claims to be? ----

expected_types <- c(
  year = "integer",
  race = "integer",
  sex = "integer",
  reason = "integer",
  outcome = "integer",
  search = "integer",
  fid = "integer",
  date = "Date",
  month = "integer",
  time_of_day = "integer",
  time = "character",
  time_format = "character"
)
actual_types <- map_chr(lpd_data, \(column) class(column)[1])

codes_in_codebook <- map_lgl(names(codebook), \(field) {
  value <- lpd_data[[field]]
  all_true(is.na(value) | value %in% codebook[[field]])
})

rds_check_path <- tempfile(fileext = ".rds")
saveRDS(lpd_data, rds_check_path)
read_back <- readRDS(rds_check_path)
unlink(rds_check_path)

output_checks <- bind_rows(
  check_row(
    "O1", "Output",
    "Columns, their order and their types are as documented",
    identical(actual_types, expected_types)
  ),
  check_row(
    "O2", "Output",
    "One row per year and fid, and neither is ever missing",
    nrow(distinct(lpd_data, year, fid)) == nrow(lpd_data) &&
      all_true(!is.na(lpd_data$year)) &&
      all_true(!is.na(lpd_data$fid))
  ),
  check_row(
    "O3", "Output",
    "Every value is in its allowed range",
    all_true(codes_in_codebook) &&
      all_true(is.na(lpd_data$month) | lpd_data$month %in% 1:12) &&
      all_true(is.na(lpd_data$time_of_day) | lpd_data$time_of_day %in% 1:4) &&
      all_true(
        is.na(lpd_data$time) |
          str_detect(lpd_data$time, "^([01][0-9]|2[0-3]):[0-5][0-9]$")
      ) &&
      all_true(
        is.na(lpd_data$time_format) |
          lpd_data$time_format %in% c("timestamp", "clock", "masked")
      ) &&
      all_true(
        is.na(lpd_data$date) |
          as.integer(format(lpd_data$date, "%Y")) == lpd_data$year
      )
  ),
  check_row(
    "O4", "Output",
    "The table survives being saved and read back unchanged",
    identical(read_back, lpd_data)
  )
)

# 7. Baseline: has anything moved since the last accepted build? ----
#
# The baseline holds, for the last accepted build: each raw file's hash and
# record count, the count of raw values by status, the count of every level
# by year, and one fingerprint per year of the whole cleaned table. The first
# baseline came from a separate Python build of the same raw files, so a match
# on the fingerprints means two separate programs agree on every cell.

int_text <- function(x) {
  out <- sprintf("%d", x)
  out[is.na(x)] <- ""
  out
}

chr_text <- function(x) {
  out <- as.character(x)
  out[is.na(out)] <- ""
  out
}

row_text <- function(data) {
  paste(
    int_text(data$year),
    int_text(data$race),
    int_text(data$sex),
    int_text(data$reason),
    int_text(data$outcome),
    int_text(data$search),
    int_text(data$fid),
    chr_text(format(data$date, "%Y-%m-%d")),
    int_text(data$month),
    int_text(data$time_of_day),
    chr_text(data$time),
    chr_text(data$time_format),
    sep = ","
  )
}

md5_of_lines <- function(lines) {
  path <- tempfile()
  on.exit(unlink(path))
  connection <- file(path, open = "wb")
  writeLines(lines, connection, sep = "\n")
  close(connection)
  unname(tools::md5sum(path))
}

count_status <- function(name) {
  tibble(
    file = all_rows$file,
    field = name,
    key = all_rows[[paste0(name, "_status")]]
  ) |>
    count(file, field, key)
}

count_levels <- function(name) {
  tibble(
    year = as.character(lpd_data$year),
    field = name,
    key = coalesce(as.character(lpd_data[[name]]), "(missing)")
  ) |>
    count(year, field, key)
}

count_present <- function(name) {
  tibble(
    year = as.character(lpd_data$year),
    field = name,
    key = if_else(is.na(lpd_data[[name]]), "(missing)", "present")
  ) |>
    count(year, field, key)
}

level_fields <- c(
  "race", "sex", "reason", "outcome", "search", "month", "time_of_day",
  "time_format"
)

midnights <- lpd_data |>
  filter(time == "00:00") |>
  count(year) |>
  transmute(year = as.character(year), field = "time", key = "00:00", n)

lines_by_year <- split(row_text(lpd_data), lpd_data$year)

baseline_now <- bind_rows(
  tibble(
    section = "file",
    file = file_info$file,
    year = "-",
    field = "md5",
    key = file_info$md5,
    n = file_info$records
  ),
  map(fields, count_status) |>
    list_rbind() |>
    mutate(section = "census", year = "-"),
  bind_rows(
    map(level_fields, count_levels) |> list_rbind(),
    map(c("date", "time"), count_present) |> list_rbind(),
    midnights
  ) |>
    mutate(section = "levels", file = "-"),
  tibble(
    section = "fingerprint",
    file = "-",
    year = names(lines_by_year),
    field = "md5",
    key = unname(map_chr(lines_by_year, md5_of_lines)),
    n = unname(lengths(lines_by_year))
  )
) |>
  select(section, file, year, field, key, n) |>
  arrange(section, file, year, field, key)

describe_drift <- function(rows) {
  if (nrow(rows) == 0) {
    return("")
  }
  shown <- head(rows, 5)
  text <- paste0(
    shown$file, " ", shown$year, " ", shown$field, " '", shown$key, "': ",
    shown$n_baseline, " -> ", shown$n_now
  )
  paste0(nrow(rows), " difference(s). ", paste(text, collapse = "; "))
}

baseline_exists <- file.exists(baseline_path)

if (baseline_exists) {
  baseline <- read_csv(
    baseline_path,
    col_types = cols(.default = col_character(), n = col_integer()),
    na = character(),
    progress = FALSE
  )
  drift <- full_join(
    baseline,
    baseline_now,
    by = join_by(section, file, year, field, key),
    suffix = c("_baseline", "_now")
  ) |>
    filter(is.na(n_baseline) | is.na(n_now) | n_baseline != n_now) |>
    arrange(section, file, year, field, key)
} else {
  drift <- NULL
}

baseline_check <- function(id, check, section_name) {
  if (!baseline_exists) {
    return(check_row(
      id, "Baseline", check, NA,
      detail = "No baseline file was found, so nothing was compared."
    ))
  }
  rows <- filter(drift, section == section_name)
  check_row(
    id, "Baseline", check, nrow(rows) == 0,
    detail = describe_drift(rows),
    blocking = !accept_new_baseline
  )
}

baseline_checks <- bind_rows(
  baseline_check(
    "B1",
    "Raw files are byte-for-byte the baseline files",
    "file"
  ),
  baseline_check(
    "B2",
    "Raw values by status match the baseline",
    "census"
  ),
  baseline_check(
    "B3",
    "Counts of every level by year match the baseline",
    "levels"
  ),
  baseline_check(
    "B4",
    "Every cell of lpd_data matches the baseline fingerprint for its year",
    "fingerprint"
  )
)

# 8. Report, then save only if no blocking check failed ----

checks <- bind_rows(
  source_checks,
  fabrication_checks,
  output_checks,
  baseline_checks
)

by_year <- lpd_data |>
  summarize(
    records = n(),
    first_date = min(date, na.rm = TRUE),
    last_date = max(date, na.rm = TRUE),
    time_missing = sum(is.na(time)),
    time_of_day_missing = sum(is.na(time_of_day)),
    outcome_missing = sum(is.na(outcome)),
    .by = year
  ) |>
  arrange(year)

dir.create(out_dir, showWarnings = FALSE, recursive = TRUE)
write_csv(checks, file.path(out_dir, "lpd_data_checks.csv"), na = "")
write_csv(issues, file.path(out_dir, "lpd_data_issues.csv"), na = "")
if (baseline_exists && nrow(drift) > 0) {
  write_csv(drift, file.path(out_dir, "lpd_baseline_differences.csv"), na = "")
}

cat("\nRecords by year\n")
print(by_year, n = Inf, width = Inf)
cat("\nRejected raw values and dropped records\n")
print(count(issues, field, problem), n = Inf)
cat("\nChecks\n")
print(select(checks, id, status, blocking, check), n = Inf, width = Inf)

needs_attention <- filter(checks, status != "pass")
if (nrow(needs_attention) > 0) {
  cat("\nNeeds attention\n")
  cat(
    paste0(
      "  ", needs_attention$id, " [", needs_attention$status, "] ",
      needs_attention$check, ". ", needs_attention$detail
    ),
    sep = "\n"
  )
}

blocking_failures <- filter(checks, status == "FAIL", blocking)
if (nrow(blocking_failures) > 0) {
  stop(
    "Blocking checks failed: ",
    paste(blocking_failures$id, collapse = ", "),
    ". No data were saved. See ",
    file.path(out_dir, "lpd_data_checks.csv"),
    call. = FALSE
  )
}

if (!baseline_exists || accept_new_baseline) {
  write_csv(baseline_now, baseline_path)
  cat("\nBaseline written to", baseline_path, "\n")
}

usethis::use_data(lpd_data, overwrite = TRUE)

# Last check, on the file the package will ship.
shipped <- new.env()
load(here("data", "lpd_data.rda"), envir = shipped)
if (!identical(shipped$lpd_data, lpd_data)) {
  stop(
    "data/lpd_data.rda does not match the table that passed the checks.",
    call. = FALSE
  )
}
cat(
  "\nSaved", format(nrow(lpd_data), big.mark = ","),
  "records to data/lpd_data.rda\n"
)
