module Kansoku.Mcp.Api (McpRoutes (..)) where

import Data.Time (Day)
import Kansoku.Api.Response
import Kansoku.Auth.Api (MetricsAuth)
import Kansoku.Cohort.Api (PageReply)
import Kansoku.Mcp.Types
import Kansoku.Prelude
import Relay.Pagination.Servant (RelayPage)
import Servant.API
import Servant.API.MultiVerb

type Range sub = QueryParam' '[Required, Strict] "from" Day :> QueryParam' '[Required, Strict] "to" Day :> sub

type ServerSelection sub = QueryParam "server" Text :> sub

type McpReply a = MultiVerb 'GET '[JSON, ProblemJSON] (OkResponses "MCP analytics" a) (KansokuResult a)

data McpRoutes mode = McpRoutes
  { overview :: mode :- "mcp" :> "overview" :> MetricsAuth :> Description "Exact tool-quality totals and zero-filled ascending UTC days over [from,to), 1..366 days. The current UTC day may be partial and can change. All completed calls contribute to call counts and exact inclusive p50/p95. Rate and latency are null without calls. Linked calls have a session; distinct sessions and explicit users are counted among calls. Discovery, unknown-tool requests and capability gaps have independent counters. Optional exact server. Complete response or a storage error." :> Range (ServerSelection (McpReply McpOverview)),
    breakdown :: mode :- "mcp" :> "breakdown" :> MetricsAuth :> Description "Complete range groups over [from,to), 1..366 UTC days. The current UTC day may be partial. Tool groups are server/tool pairs. Null labels are unreported. Error kind selects failed calls. Capability tag selects explicit gaps and returns counts only. Optional exact server and tool; tool is supported on call-based groups. Count descending, stable label order for ties, null last. A response exceeding 1000 groups returns mcp_breakdown_too_large." :> Range (ServerSelection (QueryParam' '[Required, Strict] "by" McpBreakdownBy :> QueryParam "tool" Text :> McpReply McpBreakdown)),
    sessions :: mode :- "mcp" :> "sessions" :> MetricsAuth :> Description "Windowed directory of server/session pairs with a completed call in [from,to), 1..366 UTC days. The current UTC day may be partial. First and last times include discovery and other eligible observations within the window. Last observation descending, server and session ID ascending. Optional exact server. Current reads with scoped Relay cursors, default 20 and maximum 100." :> Range (ServerSelection (RelayPage 20 100 :> PageReply McpSession)),
    sessionEvents :: mode :- "mcp" :> "sessions" :> Capture "sessionId" Text :> "events" :> MetricsAuth :> Description "Chronological safe MCP metadata by occurrence and event ID. Requires exact server and [from,to), 1..366 UTC days. The current UTC day may be partial. Includes the five eligible event types inside the selected window. Unknown, foreign, expired and discovery-only sessions return mcp_session_not_found. Current reads with scoped Relay cursors, default 20 and maximum 100." :> Range (QueryParam' '[Required, Strict] "server" Text :> RelayPage 20 100 :> PageReply McpObservation)
  }
  deriving stock (Generic)
