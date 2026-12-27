# Kansoku developer commands. Run inside `nix develop`.

# Create the `kansoku` PostgreSQL database if it does not already exist.
# process-compose.yaml's `create_schema` process runs this after postgres is healthy.
create-database:
    @if psql -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = 'kansoku'" | grep -q 1; then \
        echo "database 'kansoku' already exists"; \
    else \
        createdb kansoku && echo "created database 'kansoku'"; \
    fi

# Build everything (library, server, tests).
build:
    clickhouse-migrate-embed-build --input kansoku-server migrations/clickhouse/manifest.json --input kansoku-server migrations/clickhouse-replicated/manifest.json -- build all

# Run the unit tests.
test:
    clickhouse-migrate-embed-build --input kansoku-server migrations/clickhouse/manifest.json --input kansoku-server migrations/clickhouse-replicated/manifest.json -- test all

# Regenerate the checked-in OpenAPI document from the served route types.
openapi:
    cabal run kansoku-openapi

# Fail if the checked-in OpenAPI document is stale.
openapi-check:
    python3 scripts/check-generated.py openapi

# Regenerate the committed event contract artifact from the registry.
contracts:
    cabal run kansoku-contracts

# Fail if the committed event contract artifact is stale.
contracts-check:
    python3 scripts/check-generated.py contracts

# Enforce the shared architecture-decision profile and log freshness for docs/adr.
adr-check:
    okf validate docs/adr --profile docs/adr/profile.dhall --profile-enforce --log-enforce

# Enforce the shared review profile and log freshness for docs/reviews.
reviews-check:
    okf validate docs/reviews --strict --profile docs/reviews/profile.dhall --profile-enforce --log-enforce

# Enforce required capability metadata; independent reviews remain recommended.
capabilities-check:
    okf validate docs/capabilities --profile docs/capabilities/profile.dhall --profile-enforce --log-enforce

# Enforce the shared research-document profile and log freshness for docs/research.
research-check:
    okf validate docs/research --strict --profile docs/research/profile.dhall --profile-enforce --log-enforce

# Enforce controlled vocabulary metadata, term references and log freshness.
terminology-check:
    okf validate docs/terminology --strict --profile docs/terminology/profile.dhall --profile-enforce --log-enforce

# Enforce implementation friction metadata and log freshness.
friction-check:
    okf validate docs/friction-log --strict --profile docs/friction-log/profile.dhall --profile-enforce --log-enforce

# Enforce reader-intent metadata, stable document handles and guide log freshness.
guides-check:
    okf validate docs/guides --strict --profile docs/guides/profile.dhall --profile-enforce --log-enforce

# Forward native migration/audit/session arguments without changing their quoting.
[positional-arguments]
ch-migrate *args:
    #!/usr/bin/env bash
    set -euo pipefail
    clickhouse-migrate-embed-build --input kansoku-server migrations/clickhouse/manifest.json --input kansoku-server migrations/clickhouse-replicated/manifest.json -- build kansoku-server:exe:kansoku-ch-migrate >&2
    migration_binary="$(cabal list-bin kansoku-server:exe:kansoku-ch-migrate)"
    exec "$migration_binary" "$@"

# A separate current native ledger makes analytics-only reset unsafe.
ch-reset:
    @echo 'ch-reset is retired. Create a fresh owned stack with new roots and identities; preserve existing data until its owner chooses disposal.' >&2
    @exit 1

# Load the EP-5 ClickHouse verification fixtures.
ch-fixtures-ep5:
    clickhouse-client --port $CLICKHOUSE_TCP_PORT --multiquery < db/clickhouse/fixtures/ep5_fixtures.sql

# Load the EP-6 semantic metrics verification fixtures.
ch-fixtures-ep6:
    clickhouse-client --port $CLICKHOUSE_TCP_PORT --multiquery < db/clickhouse/fixtures/ep6_fixtures.sql

# Load the EP-18 multi-signal identity fixtures.
ch-fixtures-ep18:
    clickhouse-client --port $CLICKHOUSE_TCP_PORT --multiquery < db/clickhouse/fixtures/ep18_fixtures.sql

# Load the EP-18 conflict phase after ch-fixtures-ep18.
ch-fixtures-ep18-conflict:
    clickhouse-client --port $CLICKHOUSE_TCP_PORT --multiquery < db/clickhouse/fixtures/ep18_conflict.sql

# Load the EP-19 experiment analytics verification fixtures.
ch-fixtures-ep19:
    clickhouse-client --port $CLICKHOUSE_TCP_PORT --multiquery < db/clickhouse/fixtures/ep19_fixtures.sql

# Verify native TLS and trust failures against an owned disposable server.
native-tls:
    python3 scripts/native-tls.py

# Run the HTTP server.
run: migrate
    cabal run kansoku-server:exe:kansoku-server

# Apply Kansoku's explicit PostgreSQL migration plan.
migrate:
    cabal run kansoku-migrate -- up

# Issue an API key after applying the explicit PostgreSQL migration plan.
issue-key kind account description="": migrate
    cabal run kansoku-server:exe:kansoku-server -- issue-key --kind {{kind}} --account {{account}} --description "{{description}}"

# Bootstrap one browser write key and one service token for local development.
dev-keys: migrate
    cabal run kansoku-server:exe:kansoku-server -- issue-key --kind write --account dev --description "local dev write key"
    cabal run kansoku-server:exe:kansoku-server -- issue-key --kind service --account dev --description "local dev service token"

# Start the local services (postgres, clickhouse, create_schema) via process-compose.
up:
    process-compose --port "${PC_PORT_NUM:-8081}" up

# Build every local component, including test executables.
build-with-tests:
    clickhouse-migrate-embed-build --input kansoku-server migrations/clickhouse/manifest.json --input kansoku-server migrations/clickhouse-replicated/manifest.json -- build all --enable-tests

# Non-mutating source formatting gate.
format-check:
    nix fmt -- --fail-on-change

# Deterministic subsets explicitly exclude native/live families and fail pending cases.
deterministic-test:
    python3 scripts/deterministic-tests.py

# Validate OpenAPI 3.1 with the linter pinned by flake.lock.
openapi-lint:
    vacuum lint --no-update-check --fail-severity error docs/api/openapi.json

# Developer/CI gate without ambient database dependencies.
check: build-with-tests format-check deterministic-test openapi-check contracts-check openapi-lint capabilities-check terminology-check guides-check friction-check
    okf validate docs/adr --strict --profile docs/adr/profile.dhall --profile-enforce --log-enforce
    python3 scripts/http-telemetry.py
    python3 -m unittest discover -s scripts -p test_check_tan_release.py
    python3 -m unittest discover -s scripts -p test_rollout_traffic.py

# Safe, read-only resource families against an already-running loopback service.
hurl:
    bash kansoku-api/test/hurl/run.sh

# Own private databases and exercise the Nix-packaged executable.
acceptance:
    bash scripts/acceptance.sh

# Required EP-30 duration proof: owned stores, packaged server, 600s at 200 events/s.
outage-acceptance:
    python3 scripts/outage-acceptance.py

# Shorter native outage/restart proof for recovery-code changes.
outage-smoke:
    python3 scripts/outage-acceptance.py --smoke

# Exercise the Mori-registered browser SDK against the 429 transport contract.
sdk-rate-limit:
    python3 scripts/sdk-rate-limit.py

# Own a scratch ClickHouse and verify conservative identity semantics and rebuilds.
identity-acceptance: build-with-tests
    python3 scripts/identity_acceptance.py

# Required EP-32 cost gate: ten million events and five measured runs per case.
identity-bench:
    python3 scripts/identity-bench.py

# Own disposable stores and verify public cohort management and metric selection.
cohorts-acceptance: build-with-tests
    python3 scripts/cohorts_acceptance.py

# Own a scratch ClickHouse and verify bounded paths, page flows and reverse traversal.
paths-acceptance: build-with-tests
    python3 scripts/paths-acceptance.py

# Own disposable stores and verify custom metrics and saved definitions.
custom-metrics-acceptance: build-with-tests
    python3 scripts/custom_metrics_acceptance.py

# Own disposable stores and verify organisation metrics, traits and membership.
organizations-acceptance: build-with-tests
    python3 scripts/organizations_acceptance.py

# Own disposable stores and verify pre-acceptance JSON/native storage parity.
json-storage-acceptance: build-with-tests
    python3 scripts/json_storage_acceptance.py

# Prove saved acceptance fixtures release only resources they own.
fixture-isolation-acceptance: build-with-tests
    python3 scripts/acceptance_fixture_isolation.py

# Public-library integration proof on a digest-qualified owned native server.
ch-migrations-component:
    python3 scripts/check_clickhouse_conversion.py
    clickhouse-migrate-embed-build --input kansoku-server migrations/clickhouse/manifest.json --input kansoku-server migrations/clickhouse-replicated/manifest.json -- test kansoku-server:clickhouse-migrations -fnative-migration-tests --test-show-details=direct

# Required non-skipping acceptance of the actual packaged CLI/coordinator.
ch-migrations-acceptance:
    python3 scripts/clickhouse_migrations_acceptance.py --packaged

# Required joined packaged shared-server ceremony; also included once in acceptance.
ch-shared-maintenance-acceptance:
    python3 scripts/shared_clickhouse_maintenance_acceptance.py

# Actual Nagare gate on a newly prepared, explicitly owned local fixture.
ch-nagare-maintenance-acceptance root:
    python3 scripts/nagare_shared_clickhouse_maintenance_acceptance.py --root '{{root}}'

# Independent archive packaging and content-qualified rebuild guarantees.
ch-migrations-source:
    python3 scripts/check_clickhouse_embedding.py
    python3 scripts/check_clickhouse_sdist.py

# Required first-touch conversion proof at normal and tiny native block sizes.
acquisition-acceptance: build-with-tests
    python3 scripts/acquisition-acceptance.py

# Session-scoped event metrics and adjacent native population proofs.
session-attributes-acceptance: build-with-tests
    python3 scripts/session-attributes-acceptance.py

# Required owned two-replica CLI proof on the exact Linux Altinity candidate.
ch-migrations-replicated:
    #!/usr/bin/env bash
    set -euo pipefail
    clickhouse-migrate-embed-build --input kansoku-server migrations/clickhouse/manifest.json --input kansoku-server migrations/clickhouse-replicated/manifest.json -- build kansoku-server:exe:kansoku-ch-migrate kansoku-server:exe:kansoku-ch-migrate-upgrade-proof kansoku-server:exe:kansoku-migrate kansoku-server:test:clickhouse-replicated-migrations kansoku-core:test:kansoku-core-test -fmigration-acceptance-probe -fnative-migration-tests
    export KANSOKU_CH_MIGRATION_BINARY="$(cabal list-bin kansoku-server:exe:kansoku-ch-migrate)"
    export KANSOKU_CH_MIGRATION_PROOF_BINARY="$(cabal list-bin kansoku-server:exe:kansoku-ch-migrate-upgrade-proof -fmigration-acceptance-probe)"
    export KANSOKU_PG_MIGRATION_BINARY="$(cabal list-bin kansoku-server:exe:kansoku-migrate)"
    "$(cabal list-bin kansoku-server:test:clickhouse-replicated-migrations -fnative-migration-tests)"
    packaged_json="$(mktemp .dev/acceptance/replicated-package.XXXXXX)"
    nix build .#kansoku-ch-migrate --no-link --no-write-lock-file --json > "$packaged_json"
    export KANSOKU_CH_MIGRATION_BINARY="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["outputs"]["out"] + "/bin/kansoku-ch-migrate")' "$packaged_json")"
    "$(cabal list-bin kansoku-server:test:clickhouse-replicated-migrations -fnative-migration-tests)" full
    "$(cabal list-bin kansoku-server:test:clickhouse-replicated-migrations -fnative-migration-tests)" hyphen

# Required native runtime/maintenance proof on an owned exact two-replica cluster.
ch-runtime-replicated:
    #!/usr/bin/env bash
    set -euo pipefail
    clickhouse-migrate-embed-build --input kansoku-server migrations/clickhouse/manifest.json --input kansoku-server migrations/clickhouse-replicated/manifest.json -- build kansoku-server:exe:kansoku-server kansoku-server:exe:kansoku-admin kansoku-server:exe:kansoku-migrate kansoku-server:exe:kansoku-ch-migrate kansoku-server:test:clickhouse-replicated-runtime -fnative-migration-tests
    python3 scripts/clickhouse_replicated_runtime_acceptance.py

# Own disposable stores and verify identified user reads and lifecycle.
users-acceptance: build-with-tests
    python3 scripts/users_acceptance.py

# Own disposable stores and verify saved analyses, conflicts, pages and quota.
analyses-acceptance: build-with-tests
    python3 scripts/analyses_acceptance.py

# Fast Nix-native buffering loop; add --production-fixture for major Altinity qualification.
[positional-arguments]
ch-buffering-acceptance *args:
    python3 scripts/clickhouse_buffering_acceptance.py --packaged "$@"

# Two or more packaged processes against disposable PostgreSQL and ClickHouse.
[positional-arguments]
multi-pod-acceptance *args:
    python3 scripts/multi_pod_acceptance.py "$@"

# Observe an explicitly owned operator qualification, with no fallback to ambient targets.
[positional-arguments]
rolling-deployment-acceptance *args:
    python3 scripts/rolling_deployment_acceptance.py "$@"
