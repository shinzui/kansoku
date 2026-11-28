module Kansoku.Mcp.Query
  ( McpRange (..),
    overview,
    breakdown,
    sessionRows,
    observationRows,
    sessionSort,
    observationSort,
    scopedCursor,
    maxBreakdownGroups,
  )
where

import ClickHaskell (Connection)
import Crypto.Hash (Digest, SHA256, hashlazy)
import Data.Aeson qualified as A
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Data.Time (Day, addDays)
import Kansoku.ClickHouse (QueryPool, withMetricsQueryConnection)
import Kansoku.Event (AccountId (..), EventName (..), mcpAnalyticsEventNames)
import Kansoku.Mcp.Types
import Kansoku.Prelude hiding (at)
import Kansoku.Users.Query (bounded, fetch, stamp)
import Relay.Pagination qualified as R
import Relay.Pagination.Hasql qualified as R

data McpRange = McpRange !AccountId !Day !Day !(Maybe Text)

maxBreakdownGroups :: Int
maxBreakdownGroups = 1000

type Parameters = [(String, Text)]

query :: QueryPool -> McpRange -> (Connection -> Parameters -> Text -> IO a) -> IO a
query pool (McpRange (AccountId account) lo hi server) run =
  bounded pool $ withMetricsQueryConnection pool $ \conn ->
    run conn parameters selection
  where
    parameters =
      [("mcp_account", account), ("mcp_from", dayBound lo), ("mcp_to", dayBound hi)]
        <> maybe [] (\key -> [("mcp_server", key)]) server
    selection =
      "account_id={mcp_account:String} AND occurred_at>=toDateTime64({mcp_from:String},3,'UTC') AND occurred_at<toDateTime64({mcp_to:String},3,'UTC')"
        <> " AND mcp_analytics_valid AND source='agent' AND schema_version=1 AND event_name IN ("
        <> T.intercalate "," ["'" <> name <> "'" | EventName name <- mcpAnalyticsEventNames]
        <> ")"
        <> if isJust server then " AND source_service={mcp_server:String}" else ""
    dayBound = T.pack . show . max (read "1970-01-01") . min (read "2100-01-01")

strProperty :: Text -> Text
strProperty key = "nullIf(JSONExtractString(properties,'" <> key <> "'),'')"

observations :: Text -> Text
observations selection =
  "SELECT event_id,event_name,source_service,session_id,user_id,occurred_at,properties,"
    <> "event_name='mcp_tool_call' AS is_call,"
    <> "(is_call AND JSONExtractString(properties,'outcome')!='success') AS is_failure,"
    <> "JSONExtractFloat(properties,'durationMs') AS latency "
    <> "FROM analytics.events_canonical WHERE "
    <> selection

type SummaryValues = (Integer, Integer, Maybe Double, Maybe Double, Maybe Double, Integer, Integer, Integer, Integer, Integer, Integer, Integer)

decodeSummary :: SummaryValues -> McpSummary
decodeSummary (calls, failedCalls, failureRate, p50Ms, p95Ms, linkedCalls, observedSessions, identifiedUsers, initializations, listResponses, unknownToolRequests, missingCapabilities) =
  McpSummary {calls, failedCalls, failureRate, p50Ms, p95Ms, linkedCalls, observedSessions, identifiedUsers, initializations, listResponses, unknownToolRequests, missingCapabilities}

emptySummary :: McpSummary
emptySummary = decodeSummary (0, 0, Nothing, Nothing, Nothing, 0, 0, 0, 0, 0, 0, 0)

decodeDay :: Day -> McpSummary -> McpDay
decodeDay day McpSummary {calls, failedCalls, failureRate, p50Ms, p95Ms, linkedCalls, observedSessions, identifiedUsers, initializations, listResponses, unknownToolRequests, missingCapabilities} =
  McpDay {day, calls, failedCalls, failureRate, p50Ms, p95Ms, linkedCalls, observedSessions, identifiedUsers, initializations, listResponses, unknownToolRequests, missingCapabilities}

callStats :: Text -> Text -> [Text]
callStats total condition =
  [ "countIf(is_failure)",
    "if(" <> total <> "=0,NULL,countIf(is_failure)/" <> total <> ")",
    percentile "0.5",
    percentile "0.95"
  ]
  where
    percentile fraction = "if(" <> total <> "=0,NULL,quantileExactInclusiveIf(" <> fraction <> ")(latency," <> condition <> "))"

overview :: QueryPool -> McpRange -> IO McpOverview
overview pool range@(McpRange _ lo hi _) = query pool range $ \conn params selection -> do
  let total = "countIf(is_call)"
      fields =
        [total]
          <> callStats total "is_call"
          <> [ "countIf(is_call AND session_id!='')",
               "uniqExactIf(tuple(source_service,session_id),is_call AND session_id!='')",
               "uniqExactIf(user_id,is_call AND user_id!='')",
               "countIf(event_name='mcp_initialize')",
               "countIf(event_name='mcp_tools_list')",
               "countIf(event_name='mcp_unknown_tool')",
               "countIf(event_name='mcp_missing_capability')"
             ]
      sql =
        "SELECT toJSONString(tuple(if(grouping(utc_day)=1,NULL,toString(utc_day)),tuple("
          <> T.intercalate "," fields
          <> "))) AS json FROM (SELECT *,toDate32(occurred_at,'UTC') AS utc_day FROM ("
          <> observations selection
          <> ")) GROUP BY GROUPING SETS ((utc_day),())"
  result <- fetch conn params sql :: IO [(Maybe Day, SummaryValues)]
  let totals = fromMaybe emptySummary (lookup Nothing (map (fmap decodeSummary) result))
      daily = Map.fromList [(day, decodeSummary row) | (Just day, row) <- result]
      days = [decodeDay day (Map.findWithDefault emptySummary day daily) | day <- takeWhile (< hi) (iterate (addDays 1) lo)]
  pure McpOverview {totals, days}

breakdown :: QueryPool -> McpRange -> McpBreakdownBy -> Maybe Text -> IO (Maybe McpBreakdown)
breakdown pool range by tool = query pool range $ \conn params selection -> do
  let (groupServer, groupLabel, population) = case by of
        ByServer -> (missingLabel, "nullIf(source_service,'')", "is_call")
        ByTool -> ("source_service", strProperty "toolName", "is_call")
        ByClient -> (missingLabel, strProperty "clientName", "is_call")
        ByModel -> (missingLabel, strProperty "model", "is_call")
        ByOutcome -> (missingLabel, strProperty "outcome", "is_call")
        ByErrorKind -> (missingLabel, strProperty "errorKind", "is_failure")
        ByIntentTag -> (missingLabel, strProperty "intentTag", "is_call")
        ByCapabilityTag -> (missingLabel, strProperty "capabilityTag", "event_name='mcp_missing_capability'")
      fields = if by == ByCapabilityTag then replicate 4 "NULL" else callStats "count()" "is_call"
      sql =
        "SELECT toJSONString(tuple(group_label,group_server,count(),"
          <> T.intercalate "," fields
          <> ")) AS json FROM (SELECT *,"
          <> groupLabel
          <> " AS group_label,"
          <> groupServer
          <> " AS group_server FROM ("
          <> observations selection
          <> "))"
          <> " WHERE "
          <> population
          <> (if isJust tool then " AND " <> strProperty "toolName" <> "={mcp_tool:String}" else "")
          <> " GROUP BY group_label,group_server ORDER BY count() DESC,isNull(group_label),group_server,group_label"
          <> " LIMIT "
          <> T.pack (show (maxBreakdownGroups + 1))
      bound = params <> maybe [] (\label -> [("mcp_tool", label)]) tool
  rows <- fetch conn bound sql
  let groups = [McpGroup label server count failed rate p50 p95 | (label, server, count, failed, rate, p50, p95) <- rows]
  pure $ if length groups <= maxBreakdownGroups then Just McpBreakdown {by, groups} else Nothing
  where
    missingLabel = "CAST(NULL AS Nullable(String))"

sessionSort :: McpRange -> R.SortSpec McpSession
sessionSort range =
  R.SortSpec
    ( R.KeyColumn "lastObservedAt" R.Desc (\McpSession {lastObservedAt} -> lastObservedAt) R.textKey
        :| [ R.KeyColumn "server" R.Asc (\McpSession {server} -> server) R.textKey,
             R.KeyColumn "sessionId" R.Asc (\McpSession {sessionId} -> sessionId) R.textKey,
             scopeKey range Nothing
           ]
    )

observationSort :: McpRange -> Text -> R.SortSpec McpObservation
observationSort range session =
  R.SortSpec
    ( R.KeyColumn "occurredAt" R.Asc (\McpObservation {occurredAt} -> occurredAt) R.textKey
        :| [R.KeyColumn "eventId" R.Asc (\McpObservation {eventId} -> eventId) R.textKey, scopeKey range (Just session)]
    )

scopeKey :: McpRange -> Maybe Text -> R.KeyColumn a
scopeKey range session = R.KeyColumn "scope" R.Asc (const (scopeDigest range session)) R.textKey

scopeDigest :: McpRange -> Maybe Text -> Text
scopeDigest (McpRange (AccountId account) lo hi server) session =
  T.pack (show (hashlazy (A.encode (account, lo, hi, server, session)) :: Digest SHA256))

scopedCursor :: McpRange -> Maybe Text -> R.SortSpec a -> R.PageRequest -> Either Text (Maybe [Text])
scopedCursor range session sort R.PageRequest {cursor} = traverse decode cursor
  where
    decode cursorValue = do
      payload <- either (const (Left "invalid MCP cursor")) Right (R.decodeCursor (R.sortSpecFingerprint sort) cursorValue)
      case reverse (R.keys payload) of
        R.KvText digest : fields | digest == scopeDigest range session -> traverse textKey (reverse fields)
        _ -> Left "cursor does not match the MCP query selection"
    textKey (R.KvText text) = Right text
    textKey _ = Left "invalid MCP cursor key"

sessionRows :: QueryPool -> McpRange -> R.PageRequest -> Maybe (Text, Text, Text) -> IO [McpSession]
sessionRows pool range page boundary = query pool range $ \conn params selection -> do
  let forward = R.direction page == R.Forward
      descending = if forward then " DESC" else " ASC"
      ascending = if forward then " ASC" else " DESC"
      older = if forward then "<" else ">"
      next = if forward then ">" else "<"
      lastKey = stamp "last_seen"
      cursorWhere =
        " WHERE ("
          <> lastKey
          <> older
          <> "{mcp_at:String} OR ("
          <> lastKey
          <> "={mcp_at:String} AND tuple(source_service,session_id)"
          <> next
          <> "tuple({mcp_key:String},{mcp_session:String})))"
      sql =
        "SELECT toJSONString(tuple(source_service,session_id,"
          <> stamp "first_seen"
          <> ","
          <> lastKey
          <> ",calls,failures)) AS json FROM ("
          <> "SELECT source_service,session_id,min(occurred_at) AS first_seen,max(occurred_at) AS last_seen,countIf(is_call) AS calls,countIf(is_failure) AS failures"
          <> " FROM ("
          <> observations selection
          <> ") WHERE session_id!='' GROUP BY source_service,session_id HAVING calls>0)"
          <> (if isJust boundary then cursorWhere else "")
          <> " ORDER BY last_seen"
          <> descending
          <> ",source_service"
          <> ascending
          <> ",session_id"
          <> ascending
          <> pageLimit
      bound = params <> pageParameters page <> maybe [] (\(at, key, session) -> [("mcp_at", at), ("mcp_key", key), ("mcp_session", session)]) boundary
  rows <- fetch conn bound sql
  pure [McpSession server session firstSeen lastSeen calls failures | (server, session, firstSeen, lastSeen, calls, failures) <- rows]

observationRows :: QueryPool -> McpRange -> Text -> R.PageRequest -> Maybe (Text, Text) -> IO (Maybe [McpObservation])
observationRows pool range session page boundary = query pool range $ \conn params selection -> do
  let selected = observations (selection <> " AND session_id={mcp_session:String}")
      bound = params <> [("mcp_session", session)]
  calls <- fetch conn bound ("SELECT toJSONString(countIf(is_call)) AS json FROM (" <> selected <> ")") :: IO [Integer]
  case calls of
    [0] -> pure Nothing
    [_] -> do
      let forward = R.direction page == R.Forward
          cmp = if forward then ">" else "<"
          order = if forward then " ASC" else " DESC"
          cursorWhere = " WHERE tuple(" <> stamp "occurred_at" <> ",event_id)" <> cmp <> "tuple({mcp_at:String},{mcp_key:String})"
          fields =
            ["event_id", "event_name", stamp "occurred_at", strProperty "toolName", "if(is_call,latency,NULL)"]
              <> map strProperty ["outcome", "errorKind", "clientName", "clientVersion", "serverVersion", "protocolVersion", "model", "intentTag", "capabilityTag"]
              <> ["JSONExtract(properties,'toolCount','Nullable(UInt64)')"]
          sql =
            "SELECT toJSONString(tuple("
              <> T.intercalate "," fields
              <> ")) AS json FROM ("
              <> selected
              <> ")"
              <> (if isJust boundary then cursorWhere else "")
              <> " ORDER BY occurred_at"
              <> order
              <> ",event_id"
              <> order
              <> pageLimit
          queryParameters = bound <> pageParameters page <> maybe [] (\(at, key) -> [("mcp_at", at), ("mcp_key", key)]) boundary
      rows <- fetch conn queryParameters sql
      pure $ Just [McpObservation ident kind at tool duration outcome category client clientVersion serverVersion protocol model intent gap count | (ident, kind, at, tool, duration, outcome, category, client, clientVersion, serverVersion, protocol, model, intent, gap, count) <- rows]
    _ -> fail "invalid MCP session count"

pageLimit :: Text
pageLimit = " LIMIT {mcp_limit:UInt64}"

pageParameters :: R.PageRequest -> Parameters
pageParameters page = [("mcp_limit", T.pack (show (R.pageSize page + 1)))]
