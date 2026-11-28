-- Keep previously governed and ordinary properties on the canonical reader.
-- Reserved MCP names may already exist from before this contract.
CREATE OR REPLACE VIEW analytics.events_canonical AS
WITH NOT raw.mcp_analytics_valid AND raw.event_name IN
    ('mcp_tool_call','mcp_initialize','mcp_tools_list','mcp_unknown_tool','mcp_missing_capability') AS historical_mcp
SELECT raw.event_id, raw.event_name, raw.source, raw.source_service, raw.occurred_at,
       raw.received_at, raw.anonymous_id, raw.user_id, raw.organization_id, raw.account_id,
       raw.session_id, raw.url, raw.referrer, raw.utm_source, raw.utm_medium, raw.utm_campaign,
       raw.utm_content, raw.utm_term, raw.correlation_id, raw.causation_id, raw.source_event_id,
       raw.source_global_position, if(historical_mcp,'{}',raw.properties) AS properties,
       raw.context, raw.identifiers, raw.schema_version, raw.browser_family, raw.os_family,
       raw.device_class, raw.is_bot, raw.channel, raw.country_code, raw.enrichment_version,
       raw.governed_traits_valid,
       if(historical_mcp,CAST('{}','JSON'),raw.properties_json) AS properties_json,
       raw.identity_context_key, raw.context_json, raw.mcp_analytics_valid
FROM analytics.events_raw AS raw FINAL
WHERE occurred_at >= (SELECT argMax(cutoff,revision) FROM analytics.retention_policy);
