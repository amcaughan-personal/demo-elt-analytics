# demo-elt-analytics

> **Paused.** The AWS resources are torn down to save cost, so nothing is running and the
> dashboard shows its last data (23 November 2026). The code, infrastructure and CI are all here;
> [Resuming](#resuming) brings it back.

A small payments business's data, from an external API to a dashboard, on AWS. It has two
halves, each self-contained in its own folder:

| | [`elt/`](elt): data engineering | [`analytics/`](analytics): analytics engineering |
|---|---|---|
| **Does** | pulls the API's data into S3 every hour, incrementally | turns that raw data into tested models and a dashboard every day |
| **Built with** | Python, Lambda, EventBridge, S3, Glue | dbt, Athena, Iceberg, Vega-Lite |
| **Worth a look** | [how a source is defined](elt/src/ingest/sources/transactions.json), [why it's built this way](elt/docs/design-decisions.md) | [the models](analytics/dbt/models), [why they're built this way](analytics/docs/design-decisions.md) |

**Dashboard:** https://amcaughan-personal.github.io/demo-elt-analytics/

```
        elt/                                     analytics/
API ─► ingest Lambda ─► S3 raw zone ─► Glue raw tables ─► dbt: bronze ─► silver ─► gold ─► dashboard
           hourly                                            daily
```

The Glue raw tables are the contract between the halves: the ELT lands data as the API sent it
and knows nothing of the models; the models read those tables and nothing else of the ELT's.
Each half has its own code, dependencies, tests and deploy workflow, and shares only the
infrastructure setup and CI described here.

The source is the [data-simulator API](https://github.com/amcaughan-personal/data-simulator-api),
a synthetic data generator, treated as any third-party feed.

## Infrastructure

[`infra/terragrunt/`](infra/terragrunt) has a full copy of the pipeline per environment, `dev`
and `prod`; `env.hcl` holds everything that differs between them.

```
infra/terragrunt/
  modules/elt/         raw-zone, ingest
  modules/analytics/   registry, warehouse, runner
  live/dev/            elt/ and analytics/, one stack per module
  live/prod/           the same
  live/shared/         analytics/registry: one container registry for both environments
```

Each half's README says what its stacks hold. The only link between them is that the dbt runner's
stack takes the raw tables' names from the `raw-zone` stack in the same environment.

It costs about $0.45 a month to run: Athena's 10 MB minimum per query ($0.15), two alarms ($0.20)
and storage. Everything else stays in the free tier.

## CI

| Workflow | Runs | Does |
|---|---|---|
| [python-checks](.github/workflows/python-checks.yml), [format-check](.github/workflows/format-check.yml), [security](.github/workflows/security-scan.yml) | every pull request | lint and tests per half; Terraform formatting; Checkov, Trivy, gitleaks, actionlint |
| [terragrunt-plan](.github/workflows/terragrunt-plan.yml) | pull requests that change infrastructure | comments the plan |
| [terragrunt-apply](.github/workflows/terragrunt-apply.yml) | after merging | applies dev, then prod once approved. It can't delete: a change that would destroy or replace anything stops, and is applied by hand |
| [deploy-elt](.github/workflows/deploy-elt.yml), [deploy-analytics](.github/workflows/deploy-analytics.yml) | after merging a change to that half's code | deploys to dev and does one real run as a smoke test, then the same for prod. To roll back, re-run an earlier deploy |
| [dashboard](.github/workflows/dashboard.yml) | daily, after the dbt run | rebuilds the dashboard from prod's gold tables |
| [drift](.github/workflows/drift.yml) | daily | fails if AWS doesn't match `main` |

Most of these call [shared-workflows](https://github.com/amcaughan-personal/shared-workflows).
GitHub signs in to AWS without stored keys, using one narrow role per job. The roles are defined in
[personal-infra](https://github.com/amcaughan-personal/personal-infra), out of this repo's reach,
along with a permissions boundary that every role created here must carry.

## Resuming

1. Revert the commit that paused it (`git log --grep '^Pause'`), which turns the automatic
   triggers back on: apply, deploys, the daily dashboard and the drift check.
2. Apply everything but the dbt runner: merging that revert starts
   [terragrunt-apply](.github/workflows/terragrunt-apply.yml), which stops at the runner, since CI
   can't create it.
3. Create the runner by hand, dev then prod:
   [Creating the runner from scratch](analytics/README.md#operations).
4. The first hourly ingest lands everything since 1 November 2026, at most 31 days a run. Once it
   has, build every table from all of it:
   `analytics/scripts/dbt.sh prod build --full-refresh --vars '{backfill: true}'` (and `dev`), then
   run the [dashboard workflow](.github/workflows/dashboard.yml).

## Development

Open the repo in its dev container (VS Code: *Reopen in Container*), which has the tools in
`.tool-versions`, then work in either half:

```bash
cd elt        # or: cd analytics
uv sync
uv run pytest
uv run ruff check . && uv run ruff format --check .
```

## History

This repo combines two earlier ones, `data-simulator-elt` and `data-simulator-analytics`, with
their commit history. Older commits refer to those repos' pull requests.

## License

MIT
