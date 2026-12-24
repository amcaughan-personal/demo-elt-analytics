# Analytics: from raw data to a dashboard

The analytics engineering half of [demo-elt-analytics](../README.md). It turns the raw payments data
that the [ELT half](../elt) lands in S3 into tested models and a dashboard: dbt on Athena, in three
layers.

**Dashboard:** https://amcaughan-personal.github.io/demo-elt-analytics/ (rebuilt daily)

```
EventBridge Scheduler (daily) ─► dbt runner (container Lambda) ─► Athena
     ELT raw tables (Glue) ─► bronze ─► silver ─► gold ─► dashboard
```

Why it's built this way: [design decisions](docs/design-decisions.md).

| Layer | What it holds |
|---|---|
| bronze | raw rows with proper types and names, one row per source row |
| silver | cleaned, deduplicated and joined: one row per transaction, merchants as a dimension |
| gold | metrics for the dashboard |

## Models

| Model | Layer | What it is |
|---|---|---|
| `bronze_transactions`, `bronze_merchants` | bronze (views) | the raw tables with proper types and names |
| `silver_transactions` | silver | one row per transaction, deduplicated, amounts in cents. **Incremental**: each run merges the days since the last one, reading only those raw partitions |
| `silver_merchants` | silver | the merchants as of the latest daily snapshot |
| `gold_daily_category_metrics` | gold | per complete day and category: volume, declines, decline rate, money approved |
| `gold_hourly_pattern` | gold | an average day's shape per category: transactions and average amount by hour |
| `gold_merchant_performance` | gold | each merchant over the last 30 complete days, with city and risk tier |
| `gold_card_testing` | gold | daily precision and recall of a simple card-testing rule (flag charges of $1.00 or less) against the API's labels |

**Tests** run with every build:
- **Data tests:** unique and not-null keys, accepted values, every transaction's merchant
  exists, amounts are positive.
- **dbt unit tests:** the decline-rate and precision/recall logic, on hand-written rows.
- **Source freshness:** warns after 3 hours without new transactions, fails after 6.

CI also parses the project on every pull request (`tests/`), which catches broken refs, YAML
and Jinja without a warehouse.

## Dashboard

[`dashboard/`](dashboard) is one static page: `build.py` turns the gold tables (exported as CSV
by `scripts/export-gold.sh`) into `data.json`, and `index.html` draws the charts with
[Vega-Lite](https://vega.github.io/vega-lite/), loaded from a CDN at pinned versions with
integrity hashes. [The dashboard workflow](../.github/workflows/dashboard.yml) rebuilds it every day
at 08:00 UTC, after the dbt run, and publishes it to GitHub Pages. Its AWS role can only query
production's gold tables.

To build it locally from your machine:

```bash
scripts/export-gold.sh demo-elt-analytics demo_elt_analytics_gold build/gold
uv run python dashboard/build.py build/gold build/site
python3 -m http.server -d build/site   # http://localhost:8000
```

## Run it locally

```bash
uv sync
uv run pytest                                   # parse the project
scripts/dbt.sh dev build                        # build and test everything in dev
scripts/dbt.sh dev source freshness
scripts/dbt.sh dev show --select gold_card_testing
```

`scripts/dbt.sh` uses your AWS credentials and points dbt at the environment's workgroup and
bucket. uv uses the Python version in `.python-version`.

## AWS

Terragrunt stacks ([`modules/analytics`](../infra/terragrunt/modules/analytics)); each environment's
models read that environment's raw tables.

| Stack | What it holds |
|---|---|
| `warehouse` | an S3 bucket for the models' tables and Athena's query results (kept a week), a Glue database per layer, and an Athena workgroup that caps how much one query may scan (1 GiB) |
| `runner` | the dbt runner: a container Lambda (one run at a time) that runs `dbt source freshness` and `dbt build` daily at 07:30 UTC, allowed to read the ELT's raw zone and write this environment's layers; in prod, an alarm that emails when a run fails |
| `shared/analytics/registry` | one ECR repository for the runner's image, used by both environments (immutable tags, the last two images kept) |

## Operations

**The alarm** (`demo-elt-analytics-runner-errors`, prod only) emails when the daily run
fails: stale sources, a failing test, or a model error. The Lambda's logs (dbt's own output)
name the failing nodes. dbt skips the models downstream of a failing test, so they keep their
previous data until it's fixed; everything else is rebuilt as usual.

**Running dbt by hand** in an environment: pass dbt arguments to the Lambda, e.g. one model and
everything downstream of it:

```bash
aws lambda invoke --function-name demo-elt-analytics-dev-runner \
  --payload '{"args": ["build", "--select", "silver_transactions+"]}' \
  --cli-binary-format raw-in-base64-out --cli-read-timeout 900 /dev/stdout
```

or from your machine: `scripts/dbt.sh dev build --select silver_transactions+`.

**Backfills.** The ELT's raw tables (`transactions`, `merchants`) reach back only 14 days, so a
query on them lists a bounded number of S3 prefixes however old the data gets. Its
`<table>_history` tables reach back to the first day; `--vars '{backfill: true}'` makes the
bronze models read those instead:

- **Catch up after a long gap.** If silver is older than the 14-day window, the daily build
  fails rather than skip days, and says so. Catch up from the history tables:
  `scripts/dbt.sh prod build --select silver_transactions+ --vars '{backfill: true}'`.
- **Rebuild everything**, e.g. after changing how silver is computed:
  `scripts/dbt.sh prod build --full-refresh --vars '{backfill: true}'`. Without `backfill`, a
  full refresh would rebuild only the last 14 days.

In a Lambda payload: `{"args": ["build", "--full-refresh", "--vars", "{backfill: true}"]}`.
A backfill lists every raw prefix since the first day once per query, a few cents at most.
If the raw files themselves are gone, the ELT re-pulls them from the API first (see [its README](../elt/README.md)).

**Creating the runner from scratch** needs an image before the function can exist: apply
`shared/analytics/registry`, push a first image tagged `initial`, then apply each environment's `runner`
(by hand: creating the function needs to read the image, which CI's apply role can't).

```bash
repo=$(aws ecr describe-repositories --repository-names demo-elt-analytics-runner \
  --query 'repositories[0].repositoryUri' --output text)
scripts/build-image.sh "$repo:initial"
aws ecr get-login-password | docker login --username AWS --password-stdin "${repo%%/*}"
docker push "$repo:initial"
```

## Layout

```
dbt/               the dbt project: models/ (sources.yml, bronze/, silver/, gold/, each with its
                   tests), data-tests/ (tests that span a model), profiles.yml
runner/            the Lambda that runs dbt, and its image (Dockerfile)
dashboard/         the dashboard page and its build script
tests/             Python tests (the project parses; the runner's behaviour)
scripts/           run dbt locally; build, deploy and smoke-test the runner
docs/              design decisions
```
