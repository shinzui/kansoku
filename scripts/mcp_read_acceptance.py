"""Required MCP read verification using real accepted events and isolated native controls."""
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import subprocess
import urllib.error
import urllib.parse
import urllib.request
import uuid

from enrichment_acceptance import eventually

CONTRACTS = Path(__file__).resolve().parent.parent / 'docs'


def verify_mcp_reads(base, write, token, other_token, *, env, account, erase_user, evidence=None):
    assert env.get('KANSOKU_OWNED_CLICKHOUSE_ROOT') and env.get('KANSOKU_OWNED_POSTGRES_ROOT')
    assert account.replace('_', '').isalnum()
    server = 'mcp-read-' + uuid.uuid4().hex
    user = 'mcp-reader-' + uuid.uuid4().hex
    today = datetime.now(timezone.utc).date()
    first_day, second_day = today - timedelta(days=2), today - timedelta(days=1)
    days = {'from': str(first_day), 'to': str(today)}
    a, b, c = (str(uuid.uuid4()) for _ in range(3))
    late = f'{first_day}T23:59:59Z'
    early = f'{second_day}T00:00:01Z'

    def request(path, *, credential=token, expected=200, body=None, params=None):
        query = '?' + urllib.parse.urlencode(params, doseq=True) if params else ''
        headers = {'Content-Type': 'application/json'} if body is not None else {}
        if credential:
            headers['Authorization'] = 'Bearer ' + credential
        req = urllib.request.Request(base + path + query, headers=headers,
                                     data=None if body is None else json.dumps(body).encode())
        try:
            response = urllib.request.urlopen(req, timeout=20)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            value = json.load(response)
            assert response.status == expected, (path, response.status, value)
            media = response.headers.get_content_type()
            if expected == 400 and path.startswith('/mcp/sessions'):
                assert media in ('application/json', 'application/problem+json'), (path, media)
            elif expected >= 400:
                assert media == 'application/problem+json', (path, media)
            else:
                assert media == 'application/json', (path, media)
            return value

    def report(path, *, credential=token, expected=200, **selection):
        return request('/mcp/' + path, credential=credential, expected=expected,
                       params={**days, 'server': server, **selection})

    def write_batch(events, credential=write):
        assert request('/v1/batch', credential=credential, expected=202, body=events) == dict(accepted=len(events), rejected=[])

    def event(name, at, properties, session=None, identified=False):
        result = dict(eventId=str(uuid.uuid4()), eventName=name, source='agent', sourceService=server,
                      schemaVersion=1, occurredAt=at, receivedAt=at, properties=properties, context={})
        if session:
            result['sessionId'] = session
        if identified:
            result['userId'] = user
        return result

    def call(at, duration, session=None, failed=False, identified=False, **props):
        properties = dict(toolName='search', durationMs=duration, outcome='tool_error' if failed else 'success', **props)
        return event('mcp_tool_call', at, properties, session, identified)

    def native(sql, data=None):
        return subprocess.check_output(['clickhouse-client', '--host', '127.0.0.1', '--port',
                                       env['CLICKHOUSE_TCP_PORT'], '--query', sql],
                                       input=data, env=env, text=True, timeout=15).strip()

    # Prove producer, canonical writer and read route before expanding the fixture.
    first = call(late, 100, a, identified=True, clientName='ClientA', model='model-a')
    write_batch([first])
    eventually(lambda: report('overview')['totals']['calls'] == 1)
    assert report('overview')['totals']['p50Ms'] == 100
    second = call(early, 300, a, failed=True, identified=True, clientName='ClientA', intentTag='lookup')
    third = call(early, 500, b, clientName='ClientB')
    fourth = call(f'{second_day}T01:00:00Z', 700)
    list_a = event('mcp_tools_list', late, dict(toolCount=2), a, True)
    write_batch([second, third, fourth, list_a, event('mcp_unknown_tool', early, {}),
                 event('mcp_missing_capability', early, dict(capabilityTag='export')),
                 event('mcp_initialize', early, {}, c), event('mcp_tools_list', early, {}, c)])
    write_batch([first, second])
    eventually(lambda: report('overview')['totals']['calls'] == 4)

    # Force the production writer to receive the exact accepted first fact again.
    eid = first['eventId']
    stamped = native(f"SELECT concat(substring(formatDateTime(received_at,'%Y-%m-%dT%H:%i:%S.%f','UTC'),1,23),'Z') FROM analytics.events_canonical WHERE event_id='{eid}'")
    queued = dict(queueVersion=3, mcpAnalyticsEligible=True, traitsEligible=False,
                  event={**first, 'receivedAt': stamped, 'accountId': account},
                  enrichment=dict(browserFamily='unknown', osFamily='unknown', deviceClass='unknown',
                                  isBot=False, channel='unknown', countryCode=None, ruleVersion=0))
    queue = env['KANSOKU_QUEUE_NAME']
    assert queue.replace('_', '').isalnum()
    msg = subprocess.check_output(['psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-v', f'queue={queue}',
                                   '-v', 'payload=' + json.dumps(queued)],
                                  input="SELECT pgmq.send(:'queue', :'payload'::jsonb);\n", env=env, text=True, timeout=15)
    msg_id = int(msg.strip())
    eventually(lambda: subprocess.check_output(['psql', '-XAtc', f'SELECT count(*) FROM pgmq.q_{queue} WHERE msg_id={msg_id}'],
                                               env=env, text=True, timeout=10).strip() == '0')
    legacy = dict(event_id=str(uuid.uuid4()), event_name='mcp_tool_call', source='agent', source_service=server,
                  account_id=account, occurred_at=f'{second_day} 03:00:00', received_at=f'{second_day} 03:00:00',
                  properties=first['properties'], context={})
    native('INSERT INTO analytics.events_raw FORMAT JSONEachRow',
           '\n'.join(map(json.dumps, [legacy, {**legacy, 'source': 'web', 'mcp_analytics_valid': True, 'event_id': str(uuid.uuid4())}])))
    other_server = server + '-other'
    write_batch([{**call(early, 10, a), 'sourceService': other_server}])
    write_batch([call(early, 20, a)], other_token)
    eventually(lambda: report('overview', server=other_server)['totals']['calls'] == 1)
    eventually(lambda: report('overview', credential=other_token)['totals']['calls'] == 1)

    result = report('overview')
    assert result['totals'] == dict(calls=4, failedCalls=1, failureRate=.25, p50Ms=400, p95Ms=670,
                                    linkedCalls=3, observedSessions=2, identifiedUsers=1, initializations=1,
                                    listResponses=2, unknownToolRequests=1, missingCapabilities=1), result
    assert [row['day'] for row in result['days']] == [str(first_day), str(second_day)]
    assert [row['calls'] for row in result['days']] == [1, 3]
    assert [row['p50Ms'] for row in result['days']] == [100, 500]
    assert report('overview', credential=None, expected=401)
    assert report('overview', credential=write, expected=403)
    report('overview', expected=400, **{'from': days['to']})
    report('overview', expected=400, **{'from': 'bad-date'})
    report('overview', expected=400, **{'from': str(today - timedelta(days=367))})
    report('overview', expected=400, filter='unknown')
    report('overview', expected=400, server=[server, other_server])
    report('breakdown', expected=400, by='capabilityTag', tool='search')
    empty = report('overview', server=server + '-empty')
    assert empty['totals']['calls'] == 0 and all(empty['totals'][field] is None for field in ('p50Ms', 'p95Ms', 'failureRate'))
    assert all(row['calls'] == 0 and row['p50Ms'] is None for row in empty['days'])
    assert report('breakdown', by='capabilityTag')['groups'] == [dict(label='export', count=1)]
    error = report('breakdown', by='errorKind', tool='search')['groups']
    assert error == [dict(label=None, count=1, failedCalls=1, failureRate=1, p50Ms=300, p95Ms=300)]
    models = report('breakdown', by='model')['groups']
    assert [(item['label'], item['count']) for item in models] == [(None, 3), ('model-a', 1)]
    tools = request('/mcp/breakdown', params={**days, 'by': 'tool', 'tool': 'search'})['groups']
    assert {(item['server'], item['label']): item['count'] for item in tools if item['server'] in (server, other_server)} == {(server, 'search'): 4, (other_server, 'search'): 1}

    directory = report('sessions')
    ordered = [edge['node']['sessionId'] for edge in directory['edges']]
    assert ordered == sorted([a, b])
    page1 = report('sessions', first=1)
    page2 = report('sessions', first=1, after=page1['pageInfo']['endCursor'])
    assert [page1['edges'][0]['node']['sessionId'], page2['edges'][0]['node']['sessionId']] == ordered
    backward = report('sessions', last=1, before=page2['pageInfo']['startCursor'])
    assert backward['edges'] == page1['edges']
    report('sessions', first=1, after=page1['pageInfo']['endCursor'], server=other_server, expected=400)
    report('sessions', first=1, after=page1['pageInfo']['endCursor'], credential=other_token, expected=400)
    report('sessions', first=1, after=page1['pageInfo']['endCursor'], expected=400, **{'from': str(second_day)})
    report('sessions/' + c + '/events', expected=404)
    report('sessions/' + b + '/events', credential=other_token, expected=404)
    report('sessions/' + b + '/events', **{'to': str(second_day)}, expected=404)

    detail = 'sessions/' + a + '/events'
    nodes = report(detail)['edges']
    ids = [edge['node']['eventId'] for edge in nodes]
    assert ids == [value['eventId'] for value in sorted([first, second, list_a], key=lambda v: (v['occurredAt'], v['eventId']))]
    assert all({'userId', 'context', 'properties'}.isdisjoint(edge['node']) for edge in nodes)
    timeline1 = report(detail, first=1)
    timeline2 = report(detail, first=1, after=timeline1['pageInfo']['endCursor'])
    assert [edge['node']['eventId'] for edge in timeline2['edges']] == [ids[1]]
    assert report(detail, last=1, before=timeline2['pageInfo']['startCursor'])['edges'] == timeline1['edges']
    report('sessions/' + b + '/events', first=1, after=timeline1['pageInfo']['endCursor'], expected=400)
    assert len(report(detail, **{'from': str(second_day)})['edges']) == 1

    at = datetime.now(timezone.utc).isoformat(timespec='milliseconds').replace('+00:00', 'Z')
    write_batch([call(at, 1)])
    partial = {'from': str(today), 'to': str(today + timedelta(days=1))}
    eventually(lambda: report('overview', **partial)['totals']['calls'] == 1)
    assert report('overview', **partial)['days'][0]['p95Ms'] == 1

    cap = server + '-cap'
    def seed_groups(start, size):
        native(f"""INSERT INTO analytics.events_raw(event_id,event_name,source,source_service,occurred_at,received_at,account_id,properties,context,mcp_analytics_valid)
            SELECT toString(generateUUIDv4()),'mcp_tool_call','agent','{cap}',toDateTime64('{second_day} 12:00:00',3,'UTC'),
              toDateTime64('{second_day} 12:00:00',3,'UTC'),'{account}',
              concat('{{"toolName":"tool',toString(number),'","outcome":"success","durationMs":1}}'),'{{}}',true
            FROM numbers({start},{size})""")
    seed_groups(0, 1000)
    assert len(report('breakdown', server=cap, by='tool')['groups']) == 1000
    seed_groups(1000, 1)
    assert report('breakdown', server=cap, by='tool', expected=400)['code'] == 'mcp_breakdown_too_large'
    assert len(report('breakdown', server=cap, by='tool', tool='tool1000')['groups']) == 1

    erase_user(user)
    assert report('overview')['totals']['calls'] == 2
    report(detail, expected=404)
    served = request('/openapi.json')
    for path in ('/mcp/overview', '/mcp/breakdown', '/mcp/sessions', '/mcp/sessions/{sessionId}/events'):
        assert served['paths'][path] == json.loads((CONTRACTS / 'api/openapi.json').read_text())['paths'][path]
    if evidence is not None:
        evidence.write_text(json.dumps(dict(overview=result, modelGroups=models, directory=directory,
                                            timeline={'edges': nodes}, errors={'groupLimit': 'mcp_breakdown_too_large'}),
                                       indent=2) + '\n')
    print('MCP reads passed native ranges, sampled totals, grouping limits, scoped cursors, timeline projection and erasure.', flush=True)


if __name__ == '__main__':
    from cohorts_acceptance import main

    def verify(base, write, token, other, *, env, erase_user, **_):
        verify_mcp_reads(base, write, token, other, env=env, account='cohorts', erase_user=erase_user)

    main(verify, pass_environment=True, erase_delete_events=True)
