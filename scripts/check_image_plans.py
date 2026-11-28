"""Offline image contracts shared by exported-image and release validation."""
import json

# PostgreSQL migrations after the replicated coordinators, in the current source.
CURRENT_POSTGRES_SUFFIX = [
    'kansoku/0010-saved-analyses',
    'kansoku/0011-maintenance-drain-attempts',
    'kansoku/0012-maintenance-drain-audit',
    'kansoku/0013-clickhouse-entry-audit',
    'kansoku/0014-maintenance-drain-freshness',
    'kansoku/0015-maintenance-recovery-sets',
    'kansoku/0016-clickhouse-server-rebindings',
    'kansoku/0017-clickhouse-repair-observations',
    'kansoku/0018-queue-v3-disposition',
]

CURRENT_NATIVE_SUFFIX = [('0026_diagnostic_session_engagement', 7), ('0027_mcp_analytics', 2)]

SELECTORS = {
    'KANSOKU_CH_MIGRATION_CLUSTER': 'fixture',
    'KANSOKU_CH_MIGRATION_REPLICA_IDS': '11111111-1111-4111-8111-111111111111,22222222-2222-4222-8222-222222222222',
}
PLAN_FIELDS = {'native-direct.json': 'nativePlanSha256',
               'native-replicated.json': 'replicatedNativePlanSha256',
               'postgres.json': 'postgresPlanSha256'}


def validate_plan(name, raw):
    doc = json.loads(raw)
    if name == 'postgres.json':
        if doc.get('ok') is not True:
            raise ValueError('Unsuccessful PostgreSQL plan')
        components = doc['data']['components']
    else:
        if doc.get('status') != 'ok':
            raise ValueError('Unsuccessful plan: ' + name)
        components = doc['result']['components']
    if name.startswith('native-'):
        replicated = name == 'native-replicated.json'
        expected = 'kansoku_replicated' if replicated else 'kansoku'
        if len(components) != 1 or components[0]['name'] != expected:
            raise ValueError('Wrong native history: ' + name)
        migrations = components[0]['migrations']
        suffix = [(migration.get('name'), len(migration['steps'])) for migration in migrations[25:]]
        if (len(migrations) < 25 or
                sum(len(m['steps']) for m in migrations[:25]) != (254 if replicated else 257) or
                suffix != CURRENT_NATIVE_SUFFIX[:len(suffix)]):
            raise ValueError('Unexpected native migration/step count')
        if replicated and 'sha256-v2' not in doc['result']['checksumFormats']:
            raise ValueError('Missing v2 checksums')
    else:
        by_name = {c['name']: c for c in components}
        if set(by_name) != {'pgmq', 'kansoku'}:
            raise ValueError('Unexpected PostgreSQL components')
        # PostgreSQL identifiers are stable migration IDs.
        names = [m['id'] for m in by_name['kansoku']['migrations']]
        required = ['kansoku/0008-clickhouse-replicated-administration', 'kansoku/0009-clickhouse-replicated-jobs']
        if not any(names[index:index+2] == required for index in range(len(names))):
            raise ValueError('Missing replicated coordinator migrations')
        suffix = names[names.index(required[-1])+1:]
        if suffix not in ([], CURRENT_POSTGRES_SUFFIX[:1], CURRENT_POSTGRES_SUFFIX[:-1], CURRENT_POSTGRES_SUFFIX):
            raise ValueError('Unexpected PostgreSQL migration suffix')
    return doc
