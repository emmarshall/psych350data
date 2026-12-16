#' Lincoln Police Department Traffic and Pedestrian Stops
#'
#' Stop records from the Lincoln Police Department, built from the yearly CSV
#' files posted on the Lincoln Open Data Portal. The portal describes them as
#' traffic and pedestrian stop records collected to comply with Nebraska
#' Revised Statute 20-504. No variable says which kind of stop a record is.
#'
#' The data cover 2014 to 2026, and the 2026 file ends on 11 August 2026.
#' `outcome` is missing for every 2022 record because the portal's 2022 file
#' leaves it blank.
#'
#' A value is kept only if the raw file states it completely. Codes that are
#' not in the LPD code tables are `NA`. Records with no usable field were
#' dropped. Every rejected value and dropped record is listed with its raw
#' text in `data-raw/lpd_stops/checks/lpd_data_issues.csv`.
#'
#' Times written `13:33` and `13:33:XX` are read the same way: the `XX` stands
#' in for the seconds. `time` is `NA` for 1,391 stops whose time is blank,
#' incomplete, out of range or unreadable in the raw file. For 359 of them the
#' raw file gives a complete hour but no usable minute, as in `11: :XX`, and
#' `time_of_day` is taken from the hour. `time_of_day` is `NA` for the other
#' 1,032.
#'
#' Categorical variables are stored as integer codes. [export_lpd_sav()] adds
#' the value labels.
#'
#' @format A tibble with the following variables:
#' \describe{
#'   \item{year}{Year of the stop}
#'   \item{race}{Race/ethnicity of the person stopped: White (1), Black (2), Hispanic (3), Asian (4), American Indian (5), Other (6)}
#'   \item{sex}{Sex of the person stopped: Male (1), Female (2)}
#'   \item{reason}{Reason for stop: Traffic probable cause (1), Criminal probable cause (2), Other (3)}
#'   \item{outcome}{Outcome of stop: Traffic warning (1), Traffic official (2), Criminal cite and release (3), Lodged in jail (4), None (5)}
#'   \item{search}{Search conducted: None (1), Incident to arrest (2), Inventory (3), Consent (4), Probable cause (5)}
#'   \item{fid}{Record ID from the raw file. `year` and `fid` together identify a record}
#'   \item{date}{Date of the stop}
#'   \item{month}{Month of the stop (1–12)}
#'   \item{time_of_day}{Time of day: Morning 5am–noon (1), Afternoon noon–5pm (2), Evening 5pm–9pm (3), Night 9pm–5am (4). Taken from `time`, or from the hour alone when the raw file gives a complete hour but no usable minute}
#'   \item{time}{Time of the stop (HH:MM, 24-hour format). `NA` when the raw file does not give a complete time}
#'   \item{time_format}{How the raw file wrote the time: `"timestamp"` (2014 and 2015), `"clock"` (13:33) or `"masked"` (13:33:XX). The 2018 file and the files from 2020 on hold both forms, and outcomes differ sharply between them}
#' }
#'
#' @note Codes and labels are from "Police stops field values" in the LPD code
#'   tables, which do not define "Traffic official". The data are built by
#'   `data-raw/lpd_stops/lpd-dataprep.R`, which stops if a raw file no longer
#'   matches its recorded format or the build no longer matches its baseline.
#'
#' @source Lincoln Police Department, Lincoln Open Data Portal,
#'   \url{https://opendata.lincoln.ne.gov}. One dataset per year, for example
#'   \url{https://opendata.lincoln.ne.gov/datasets/lpd-traffic-stops-2023/about}.
"lpd_data"


# ---- LPD Traffic Stops ------------------------------------------------------
#' @noRd
label_lpd <- function(df, use_sentinel = TRUE) {

  # Step 1: Replace NA with -99
  if (use_sentinel) {
    df <- df |>
      dplyr::mutate(dplyr::across(
        dplyr::where(is.numeric),
        \(x) ifelse(is.na(x), -99, x)
      ))
  }

  # Step 2: Apply value labels
  df <- safe_labelled(df, "time_of_day", c(
    "Morning (5am-noon)"   = 1,
    "Afternoon (noon-5pm)" = 2,
    "Evening (5pm-9pm)"    = 3,
    "Night (9pm-5am)"      = 4
  ))

  df <- safe_labelled(df, "race", c(
    "White"            = 1,
    "Black"            = 2,
    "Hispanic"         = 3,
    "Asian"            = 4,
    "American Indian"  = 5,
    "Other"            = 6
  ))

  df <- safe_labelled(df, "sex", c(
    "Male"   = 1,
    "Female" = 2
  ))

  df <- safe_labelled(df, "reason", c(
    "Traffic probable cause"  = 1,
    "Criminal probable cause" = 2,
    "Other"                   = 3
  ))

  df <- safe_labelled(df, "outcome", c(
    "Traffic warning"          = 1,
    "Traffic official"         = 2,
    "Criminal cite & release"  = 3,
    "Lodged in jail"           = 4,
    "None"                     = 5
  ))

  df <- safe_labelled(df, "search", c(
    "None"               = 1,
    "Incident to arrest" = 2,
    "Inventory"          = 3,
    "Consent"            = 4,
    "Probable cause"     = 5
  ))

  # Step 3: Apply variable labels
  df <- safe_var_labels(df, list(
    year        = "Year of traffic stop",
    fid         = "Feature ID (unique stop identifier)",
    date        = "Date of traffic stop",
    month       = "Month of traffic stop (1-12)",
    time        = "Time of traffic stop (HH:MM, 24-hour)",
    time_of_day = "Time of day (1=Morning, 2=Afternoon, 3=Evening, 4=Night)",
    time_format = "How the raw file wrote the time (timestamp, clock, masked)",
    race        = "Driver race/ethnicity",
    sex         = "Driver sex (1=Male, 2=Female)",
    reason      = "Reason for stop (1=Traffic, 2=Criminal, 3=Other)",
    outcome     = "Stop outcome (1=Warning, 2=Official, 3=Cite, 4=Arrest, 5=None)",
    search      = "Search conducted (1=None, 2=Arrest, 3=Inventory, 4=Consent, 5=Probable cause)"
  ))

  # Step 4: Set SPSS formats
  format_map <- list(
    year        = "F4.0",
    month       = "F2.0",
    time_of_day = "F1.0",
    race        = "F1.0",
    sex         = "F1.0",
    reason      = "F1.0",
    outcome     = "F1.0",
    search      = "F1.0"
  )

  for (var in names(format_map)) {
    if (var %in% names(df)) {
      attr(df[[var]], "format.spss") <- format_map[[var]]
    }
  }

  # Step 5: Set -99 as SPSS missing values
  if (use_sentinel) {
    df <- safe_set_na_values(df)
  }

  df
}
