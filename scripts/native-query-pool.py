#!/usr/bin/env python3
"""Required native query-pool faults on an owned disposable ClickHouse instance."""
import argparse
import subprocess
from isolated_clickhouse import isolated_clickhouse, apply_migrations
from test_support import binary, hspec

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--test-binary', help='Prebuilt kansoku-core-test from the calling acceptance gate')
args = parser.parse_args()
target = 'kansoku-core:test:kansoku-core-test'
if args.test_binary is None:
    subprocess.run(['cabal', 'build', target], check=True)
test_binary = args.test_binary or binary(target)
with isolated_clickhouse() as env:
    apply_migrations(env)
    hspec([test_binary, '--match', 'Kansoku.QueryPool'], env=env, timeout=120)
