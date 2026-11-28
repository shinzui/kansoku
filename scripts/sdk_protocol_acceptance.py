"""A dedicated shared credential bucket proves real SDK retries and beacon limits."""
import json
from pathlib import Path
import subprocess
import time
import urllib.request
import uuid
from admin_acceptance import owned_process
from enrichment_acceptance import eventually
from isolated_clickhouse import free_port
from test_support import execute


def verify_sdk_protocol(server,admin,env,root,sdk,tokens=None):
    root=Path(root)
    root.mkdir(mode=0o700,parents=True,exist_ok=True)
    output=subprocess.check_output([admin,'issue-key','--kind','write','--account','protocol-'+uuid.uuid4().hex],env=env,text=True)
    key=output.strip().splitlines()[-2]
    if tokens is not None:tokens.append(key)
    port=free_port()
    base=f'http://127.0.0.1:{port}'
    settings=dict(env,KANSOKU_SERVER_PORT=str(port),KANSOKU_QUEUE_NAME='protocol_'+uuid.uuid4().hex,
        KANSOKU_INGEST_MAX_BATCH_LENGTH='2',KANSOKU_INGEST_RATE_PER_SEC='1',KANSOKU_INGEST_RATE_BURST='2',
        KANSOKU_LIVE_BASE_URL=base,KANSOKU_LIVE_WRITE_KEY=key)
    with (root/'server.private').open('w') as log:
        with owned_process([server],settings,root,'sdk-protocol',stdout=log,stderr=log) as process:
            deadline=time.monotonic()+30
            while time.monotonic()<deadline:
                assert process.poll() is None
                try:
                    urllib.request.urlopen(base+'/health/ready',timeout=2).close()
                    break
                except OSError:time.sleep(.1)
            else:raise RuntimeError('owned SDK protocol server readiness timed out')
            result=execute(['bun','run','scripts/protocol-live.ts'],env=settings,cwd=sdk,timeout=45)
            (root/'consumer.private').write_text(result.stdout+result.stderr)
            result.check_returncode()
            assert json.loads(result.stdout.strip().splitlines()[-1])==dict(cases=3,skipped=0,result='passed')
    print('Required SDK protocol: real beacon 413/shared 429 and Retry-After retry (3 cases, 0 skipped), passed.',flush=True)


def verify_mcp_sdk(base, write, account, env, root, sdk):
    assert env.get('KANSOKU_OWNED_CLICKHOUSE_ROOT')
    source = 'mcp-sdk-' + uuid.uuid4().hex
    # mori://shinzui/kansoku-ts (examples/mcp-server/probe.ts; artifact-level URI pending).
    settings = dict(env, KANSOKU_MCP_ENDPOINT=base, KANSOKU_MCP_WRITE_KEY=write, KANSOKU_MCP_SERVER=source)
    result = execute(['bun', 'run', 'examples/mcp-server/probe.ts'], env=settings, cwd=sdk, timeout=60)
    (root / 'sdk-mcp.private').write_text(result.stdout + result.stderr)
    result.check_returncode()
    assert json.loads(result.stdout.strip().splitlines()[-1]) == dict(cases=3, skipped=0, result='passed')
    assert account.replace('_', '').isalnum()
    query = f"""SELECT source_service AS server,event_name, toUInt32(count()) AS observations,
        toUInt32(countIf(JSONExtractString(properties,'outcome')='tool_error')) AS failures,
        toUInt32(uniqExactIf(session_id,session_id!='')) AS sessions
        FROM analytics.events_canonical
        WHERE account_id='{account}' AND source='agent' AND mcp_analytics_valid
          AND source_service IN ('{source}', '{source}-retry')
        GROUP BY source_service,event_name FORMAT JSONEachRow"""
    expected = {
        (source, 'mcp_tool_call'): (4, 2, 2),
        (source, 'mcp_initialize'): (2, 0, 2),
        (source, 'mcp_tools_list'): (2, 0, 2),
        (source, 'mcp_unknown_tool'): (2, 0, 2),
        (source + '-retry', 'mcp_tool_call'): (1, 0, 0),
    }

    def observe():
        output = subprocess.check_output(['clickhouse-client', '--host', '127.0.0.1',
                                          '--port', env['CLICKHOUSE_TCP_PORT'], '--query', query],
                                         env=env, text=True, timeout=10)
        rows = [json.loads(line) for line in output.splitlines()]
        return {(row['server'], row['event_name']): (row['observations'], row['failures'], row['sessions']) for row in rows}

    eventually(lambda: observe() == expected)
    print('Required MCP SDK proof passed both transports and one canonical fact after ambiguous delivery.', flush=True)
