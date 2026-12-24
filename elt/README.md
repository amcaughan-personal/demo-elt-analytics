# ELT: from an API to queryable raw data

The data engineering half of [demo-elt-analytics](../README.md). It pulls a small payments
business's data from an external API into a raw zone in S3, incrementally, for querying with
Athena. The source is the [data-simulator API](https://github.com/amcaughan-personal/data-simulator-api),
but nothing here depends on how it's built: to this pipeline it's a third-party feed. The
[analytics half](../analytics) models the raw tables with dbt.

```
EventBridge Scheduler (hourly) ─► ingest Lambda ─► S3 raw zone ─► Glue tables ─► Athena
```

- **Transactions:** an endless stream (`POST /v1/streams/window`), landed one complete hour per
  file. A watermark records the last hour landed, so runs continue from there and catch up after
  an outage, fetching up to a day per request.
- **Merchants:** a full snapshot (`POST /v1/datasets`) once a day. It's checked every hour and
  pulled when today's hasn't landed, so a failed pull is retried an hour later.

Raw data lands as the API returned it, as gzipped JSON lines. Each hour (or day) has one fixed
key, so pulling it again replaces it instead of duplicating it.

Each source is one file in [`src/ingest/sources/`](src/ingest/sources): the spec sent to the API,
how it's loaded, and the columns and types expected back. Every response is checked against
those types before anything lands, so a change in the API stops the pipeline instead of quietly
breaking the tables. The Glue tables and schedules are built from the same files, so adding a
source means adding a file.

Why it's built this way: [design decisions](docs/design-decisions.md).

## AWS

Two Terragrunt stacks per environment ([`modules/elt`](../infra/terragrunt/modules/elt)):

| Stack | What it holds |
|---|---|
| `raw-zone` | the raw S3 bucket and a Glue database with two tables per source (partition projection, so no crawlers): `<source>` covers the last 14 days, `<source>_history` everything since the first day |
| `ingest` | the Lambda (one run at a time, so runs can't race on the watermark), an hourly EventBridge schedule per source (at :05 UTC) and, in prod, an alarm that emails after two failed hours in a row |

The API's URL is looked up from `/services/data-simulator-api/prod/url`, where the API
publishes it. Both environments read the production API, as they would any external feed.

## Operations

**Failures retry themselves.** Every load is safe to re-run, and each hourly run picks up
whatever the last one didn't finish: hours after the watermark, or today's snapshot if it's
missing. A run that's running out of time stops between requests and the next continues.
There are no Lambda retries or dead-letter queues, because the next run is the retry.

**The alarm** (`demo-elt-analytics-ingest-errors`, prod only) emails when runs fail in two
consecutive hours. The Lambda's JSON logs say why: every run logs a `run finished` line with
how many files it landed, and failures log the error. Common causes are the API being down or rate-limiting, or a
contract error (the API changed its columns or types). Fix the cause; the next run catches up
on its own.

**Replaying or backfilling** a range: set the watermark back, and the next run re-pulls from
there, overwriting the same files.

```bash
echo '{"loaded_through": "2026-11-10T00:00:00Z"}' |
  aws s3 cp - s3://<raw-bucket>/_state/transactions.json
```

To re-pull a day's merchants snapshot, delete that day's file.

**Querying the raw data** (Athena, database `<name>_raw`). `transactions` and `merchants`
cover the last 14 days; `transactions_history` and `merchants_history` reach back to the first
day, for full rebuilds. Filter on `dt` (or `snapshot_date`) where you can: Athena lists one S3
prefix per partition it can't rule out.

```sql
select dt, count(*) as transactions
from transactions
where dt >= '2026-11-20'
group by dt
order by dt;
```

## Layout

```
src/ingest/
  sources/         one file per source: the request, how it's loaded, the columns expected
  windows.py       which hours to pull next, and where each lands
  pipeline.py      pull, check against the contract, land, move the watermark
  api.py, store.py the API client (retries with backoff) and the S3 raw zone
  handler.py       Lambda entry point
tests/
scripts/           build, deploy and smoke-test the Lambda (used by the deploy workflow)
docs/              design decisions
```
