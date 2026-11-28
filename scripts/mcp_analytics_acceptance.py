"""Required public MCP ingestion and first-acceptance proof on owned stores."""
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
import subprocess
import urllib.error
import urllib.request
import uuid

from enrichment_acceptance import eventually

CONTRACTS = Path(__file__).resolve().parent.parent / 'docs/contracts'
SCHEMA_QUERY = """SELECT table,name,type,position,default_kind,default_expression
FROM system.columns
WHERE database='analytics' AND table IN ('events_raw','events_canonical')
  AND name='mcp_analytics_valid' ORDER BY table"""


def verify_mcp_columns(rows):
    assert [row['table'] for row in rows] == ['events_canonical', 'events_raw'], rows
    canonical, raw = rows
    assert canonical['type'] == raw['type'] == 'Bool', rows
    assert int(canonical['position']) == 38, rows
    assert raw['default_kind'] == 'DEFAULT' and raw['default_expression'] == 'false', rows


def verify_mcp_contract(base, write, service, *, env, account, erase_user, log):
    assert env.get('KANSOKU_OWNED_POSTGRES_ROOT') and env.get('KANSOKU_OWNED_CLICKHOUSE_ROOT')
    queue = env['KANSOKU_QUEUE_NAME']
    assert re.fullmatch(r'[a-z0-9_]+', queue)
    assert re.fullmatch(r'[a-z0-9_]+', account)
    retained_day = (datetime.now(timezone.utc) - timedelta(days=1)).date().isoformat()
    source = 'mcp-' + uuid.uuid4().hex
    user = 'mcp-user-' + uuid.uuid4().hex
    session = str(uuid.uuid4())
    secret = 'mcp_rejected_' + uuid.uuid4().hex
    historical = 'mcp_legacy_' + uuid.uuid4().hex

    def request(path, status, body=None, credential=None, beacon=False):
        headers = {}
        if credential:
            headers['Authorization'] = 'Bearer ' + credential
        if body is not None:
            headers['Content-Type'] = 'text/plain; charset=utf-8' if beacon else 'application/json'
        req = urllib.request.Request(base + path, data=None if body is None else json.dumps(body).encode(), headers=headers)
        try:
            response = urllib.request.urlopen(req, timeout=10)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            raw = response.read().decode()
            assert secret not in raw, 'forbidden MCP content echoed in response'
            assert response.status == status, (path, response.status, raw)
            return json.loads(raw)

    def psql(sql, **bindings):
        command = ['psql', '-XAtq', '-v', 'ON_ERROR_STOP=1']
        for key, value in bindings.items():
            command += ['-v', f'{key}={value}']
        return subprocess.check_output(command, env=env, input=sql + '\n', text=True, timeout=15).strip()

    def native(sql, payload=None):
        return subprocess.check_output(['clickhouse-client', '--host', '127.0.0.1', '--port',
                                       env['CLICKHOUSE_TCP_PORT'], '--query', sql],
                                       input=payload, env=env, text=True, timeout=15).strip()

    def rows(sql):
        return [json.loads(line) for line in native(sql + ' FORMAT JSONEachRow').splitlines()]

    def post(path, body, status=202):
        return request('/v1/' + path, status, body, write)

    def new_event(template, **changes):
        event = dict(template, eventId=str(uuid.uuid4()))
        event.update(changes)
        return event

    def queued_count(event_id):
        return int(psql(f"SELECT count(*) FROM pgmq.q_{queue} WHERE message->'event'->>'eventId'=:'id';", id=event_id))

    def canonical(event_id):
        return rows(f"""SELECT account_id,mcp_analytics_valid,properties,JSONAllPaths(properties_json) AS paths
            FROM analytics.events_canonical WHERE event_id='{event_id}'""")

    def send_queue(payload):
        psql("SELECT pgmq.send(:'queue', :'payload'::jsonb);", queue=queue, payload=json.dumps(payload))

    verify_mcp_columns(rows(SCHEMA_QUERY))
    assert request('/v1/schemas', 200) == json.loads((CONTRACTS / 'events.json').read_text())
    fixture = json.loads((CONTRACTS / 'fixtures/mcp-observations-v1.json').read_text())
    for event in fixture:
        event.update(eventId=str(uuid.uuid4()), sourceService=source)
        for key in ('occurredAt', 'receivedAt'):
            event[key] = retained_day + event[key][10:]
        if 'sessionId' in event:
            event['sessionId'] = session
    call, discovery, failure = fixture
    call.update(userId=user, accountId='spoofed-account', anonymousId=None)
    original = call['eventId']

    # Save the actual first accepted queue envelope before the writer can
    # acknowledge it. The trigger captures one owned fixture ID and is removed
    # as soon as the transport acknowledgement is checked.
    psql(f"""
CREATE TABLE kansoku.mcp_acceptance_receipt (body jsonb);
CREATE FUNCTION kansoku.capture_mcp_acceptance_receipt() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.message->'event'->>'eventId' = '{original}' THEN
    INSERT INTO kansoku.mcp_acceptance_receipt VALUES(NEW.message);
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER capture_mcp_acceptance_receipt AFTER INSERT ON pgmq.q_{queue}
FOR EACH ROW EXECUTE FUNCTION kansoku.capture_mcp_acceptance_receipt();
""")
    try:
        assert post('events', call) == dict(accepted=1, eventId=original)
        captured = json.loads(psql('SELECT body FROM kansoku.mcp_acceptance_receipt;'))
    finally:
        psql(f"""DROP TRIGGER capture_mcp_acceptance_receipt ON pgmq.q_{queue};
DROP FUNCTION kansoku.capture_mcp_acceptance_receipt();
DROP TABLE kansoku.mcp_acceptance_receipt;""")
    assert captured['queueVersion'] == 3 and captured['mcpAnalyticsEligible'] is True
    assert captured['event']['accountId'] == account and captured['event']['context'] == {}

    bad_duration = new_event(call, properties=dict(call['properties'], durationMs=-1))
    bad_arguments = new_event(call, properties=dict(call['properties'], arguments={secret: secret}))
    bad_context = new_event(call, context={secret: secret})
    spoof = new_event(call, mcpAnalyticsEligible=True)
    bad_envelope = new_event(call, **{secret: secret})
    bad_id = new_event(call, eventId=secret)
    bad = [bad_duration, bad_arguments, bad_context, spoof, bad_envelope, bad_id]
    assert post('events', bad_envelope, 400)['code'] == 'validation_failed'
    assert post('events', new_event(call, source=secret), 400)
    ack = post('batch', [bad_duration, discovery, *bad[1:]])
    assert ack['accepted'] == 1 and [item['index'] for item in ack['rejected']] == [0, 2, 3, 4, 5, 6]
    ack = request('/v1/beacon', 202, dict(writeKey=write, batch=[bad_arguments, failure]), beacon=True)
    assert ack['accepted'] == 1 and [item['index'] for item in ack['rejected']] == [0]

    changed = dict(call, properties=dict(call['properties'], durationMs=101))
    assert post('events', changed, 400)['code'] == 'event_id_conflict'
    assert post('events', call)['accepted'] == 1
    eventually(lambda: bool(canonical(original)) and queued_count(original) == 0)
    send_queue(captured)
    eventually(lambda: queued_count(original) == 0)
    accepted_rows = canonical(original)
    assert len(accepted_rows) == 1
    stored = accepted_rows[0]
    assert stored['account_id'] == account and stored['mcp_analytics_valid'] is True
    assert json.loads(stored['properties']) == call['properties']

    late = new_event(captured['event'])
    send_queue(dict(captured, queueVersion=2, event=late))
    eventually(lambda: bool(canonical(late['eventId'])))
    assert canonical(late['eventId'])[0]['mcp_analytics_valid'] is False
    assert canonical(late['eventId'])[0]['paths'] == []
    legacy_id = str(uuid.uuid4())
    legacy = dict(event_id=legacy_id, event_name='mcp_tool_call', source='agent', source_service=source,
                  occurred_at=retained_day + ' 12:00:02', received_at=retained_day + ' 12:00:02',
                  account_id=account, user_id=user, properties=dict(call['properties'], toolName=historical), context={})
    native('INSERT INTO analytics.events_raw FORMAT JSONEachRow', json.dumps(legacy))
    assert canonical(legacy_id) == [dict(account_id=account, mcp_analytics_valid=False, properties='{}', paths=[])]
    history = request('/users/' + user + '/events', 200, credential=service)
    assert historical not in json.dumps(history), 'historical raw properties disclosed by public user history'
    history_properties = {edge['node']['eventId']: edge['node']['properties'] for edge in history['edges']}
    assert history_properties[legacy_id] == {} and history_properties[original] == call['properties']

    permissive = new_event(call, eventName='mcp_acceptance_control', properties={'extension': {'retained': True}})
    identify = new_event(call, eventName='identify', properties={'plan': 'legacy'})
    web_time = retained_day + 'T12:00:10Z'
    web = new_event(call, eventName='page_view', source='web', occurredAt=web_time, url='https://example.test/',
                    properties={'url': 'https://example.test/'})
    assert post('batch', [permissive, identify, web]) == dict(accepted=3, rejected=[])
    eventually(lambda: all(canonical(event['eventId']) for event in (discovery, failure, permissive, identify, web)))
    assert all(canonical(event['eventId'])[0]['mcp_analytics_valid'] for event in (discovery, failure))
    assert json.loads(canonical(permissive['eventId'])[0]['properties']) == permissive['properties']
    assert native(f"SELECT governed_traits_valid FROM analytics.events_raw WHERE event_id='{identify['eventId']}'") == 'false'
    assert native(f"""SELECT toUnixTimestamp(minMerge(started)) FROM analytics.sessions
        WHERE account_id='{account}' AND source_service='{source}' AND session_id='{session}'""") == str(int(datetime.fromisoformat(web_time).timestamp()))

    assert psql("SELECT count(*) FROM kansoku.ingest_rejections WHERE event_name LIKE 'mcp_%';") == '0'
    for event in bad:
        eid = event['eventId']
        assert psql("SELECT count(*) FROM kansoku.accepted_events WHERE event_id=:'id';", id=eid) == '0'
        assert queued_count(eid) == 0 and canonical(eid) == []
    assert secret not in native(f"SELECT properties FROM analytics.events_raw WHERE source_service='{source}'")
    assert secret not in Path(log).read_text(errors='replace'), 'forbidden MCP content in application logs'

    erase_user(user)
    assert post('events', call)['accepted'] == 1
    send_queue(captured)
    eventually(lambda: queued_count(original) == 0)
    assert canonical(original) == [] and canonical(late['eventId']) == [] and canonical(legacy_id) == []
    print('MCP ingestion: catalog, transport rejections, eligibility, writer redelivery, historical projection, and erasure replay passed.', flush=True)


if __name__ == '__main__':
    from cohorts_acceptance import main

    def verify(base, write, service, _other, *, env, erase_user, **_):
        log = Path(env['KANSOKU_OWNED_POSTGRES_ROOT']).parent / 'cohort-server.log'
        verify_mcp_contract(base, write, service, env=env, account='cohorts', erase_user=erase_user, log=log)

    main(verify, pass_environment=True, erase_delete_events=True,
         server_environment={'KANSOKU_INGEST_QUARANTINE': 'true'})
