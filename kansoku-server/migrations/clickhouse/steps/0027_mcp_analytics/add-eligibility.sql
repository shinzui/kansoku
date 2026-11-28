ALTER TABLE analytics.events_raw ADD COLUMN IF NOT EXISTS mcp_analytics_valid Bool DEFAULT false;
