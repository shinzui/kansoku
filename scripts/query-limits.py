#!/usr/bin/env python3
"""Required query-boundary proofs against private, migrated native instances."""
import argparse
import subprocess
import re
from isolated_clickhouse import apply_migrations, isolated_clickhouse
from test_support import binary

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--test-binary', help='Prebuilt kansoku-core-test from the calling acceptance gate')
args = parser.parse_args()
target = 'kansoku-core:test:kansoku-core-test'
if args.test_binary is None:
    subprocess.run(['cabal', 'build', target], check=True)
test_binary = args.test_binary or binary(target)
for block_size, group in ((65536, "Kansoku.Metrics.Limits"), (2048, "Kansoku.Metrics.Limits"), (3, "numeric aggregate ordering")):
    with isolated_clickhouse(block_size) as env:
        env['KANSOKU_QUERY_LIMIT_FIXTURES'] = '1'
        apply_migrations(env)
        print(f'Required native metric bounds, max_block_size={block_size}', flush=True)
        result = subprocess.run([test_binary, '--match', group], env=env, capture_output=True, text=True, timeout=120)
        print(result.stdout, end='')
        print(result.stderr, end='')
        result.check_returncode()
        summary = re.search(r'(\d+) examples?, (\d+) failures(?:, (\d+) pending)?', result.stdout)
        assert summary and int(summary[1]) > 0 and summary[2] == '0' and not summary[3], result.stdout

with isolated_clickhouse() as env:
    apply_migrations(env)
    result = subprocess.run([test_binary, '--match', 'Kansoku.Query integration'], env=env, capture_output=True, text=True, timeout=120)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    summary = re.search(r'(\d+) examples?, (\d+) failures(?:, (\d+) pending)?', result.stdout)
    assert summary and int(summary[1]) > 0 and summary[2] == '0' and not summary[3], result.stdout
