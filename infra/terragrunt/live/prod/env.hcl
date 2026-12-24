# Everything that differs between environments. Each stack under live/prod reads this.
locals {
  name = "demo-elt-analytics" # every resource's name starts with this

  # Email when ingest fails two hours running, or the daily dbt run fails (the topic is from
  # personal-infra).
  alert_topic_name = "security-alerts"

  # Well past the 31 days an ingest run can catch up, so a failure's logs are still there when
  # someone looks into it.
  log_retention_days = 90
}
