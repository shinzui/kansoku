module Kansoku.Mcp.Validation (validateRange, validateTool, validateSession) where

import Data.Time (Day)
import Kansoku.Event (mcpAnalyticsIdValid, mcpAnalyticsLabelValid)
import Kansoku.Mcp.Types (McpBreakdownBy (ByCapabilityTag))
import Kansoku.Metrics.Query.Validate (QueryLimitError (..), validateDateRange)
import Kansoku.Prelude

validateRange :: Day -> Day -> Maybe Text -> Either QueryLimitError ()
validateRange lo hi server =
  validateDateRange lo hi >> maybe (Right ()) (validateLabel "server") server

validateTool :: McpBreakdownBy -> Maybe Text -> Either QueryLimitError ()
validateTool _ Nothing = Right ()
validateTool ByCapabilityTag (Just _) = Left (QueryLimitError "invalid_mcp_query" "tool selection requires a call-based breakdown")
validateTool _ (Just tool) = validateLabel "tool" tool

validateSession :: Text -> Either QueryLimitError ()
validateSession ident =
  unless (mcpAnalyticsIdValid ident) (Left (QueryLimitError "invalid_mcp_query" "sessionId must be a UUID"))

validateLabel :: Text -> Text -> Either QueryLimitError ()
validateLabel field label =
  unless (mcpAnalyticsLabelValid label) (Left (QueryLimitError "invalid_mcp_query" (field <> " must be a bounded MCP label")))
