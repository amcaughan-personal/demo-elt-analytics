# Everything that differs between environments. Each stack under live/dev reads this.
#
# dev is a full copy of the whole pipeline, ELT and analytics, that infrastructure and code
# changes go through before prod, and a place to experiment. It ingests from the same
# production API as prod.
locals {
  name = "demo-elt-analytics-dev" # every resource's name starts with this

  # dev failures don't email, so dev has no alarms; its logs show failures.
  alert_topic_name = null

  # Nobody looks back far at dev logs.
  log_retention_days = 7
}
