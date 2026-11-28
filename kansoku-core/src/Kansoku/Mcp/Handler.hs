module Kansoku.Mcp.Handler (mcpServer) where

import Data.Bifunctor (first)
import Data.Generics.Labels ()
import Kansoku.Api.Response hiding (problem)
import Kansoku.Auth.Handler ()
import Kansoku.Auth.Types (MetricsPrincipal (..))
import Kansoku.ClickHouse (QueryPool)
import Kansoku.Cohort.Api (PageResult (..))
import Kansoku.Exception (trySynchronous)
import Kansoku.Mcp.Api
import Kansoku.Mcp.Query qualified as Q
import Kansoku.Mcp.Validation
import Kansoku.Metrics.Query.Validate (QueryLimitError (..))
import Kansoku.Prelude hiding (at)
import Relay.Pagination qualified as R
import Relay.Pagination.Hasql qualified as R
import Relay.Pagination.Servant (RelayPageError (..))
import Servant (Handler)
import Servant.Server.Generic (AsServerT)

mcpServer :: QueryPool -> McpRoutes (AsServerT Handler)
mcpServer pool =
  McpRoutes
    { overview = \(MetricsPrincipal p) lo hi server ->
        queryResult (validateRange lo hi server) $ KansokuOk <$> Q.overview pool (Q.McpRange (p ^. #accountId) lo hi server),
      breakdown = \(MetricsPrincipal p) lo hi server by tool ->
        queryResult (validateRange lo hi server >> validateTool by tool) $ do
          result <- Q.breakdown pool (Q.McpRange (p ^. #accountId) lo hi server) by tool
          pure $ maybe (KansokuBadRequest (badRequest "mcp_breakdown_too_large" "MCP breakdown exceeds 1000 groups; narrow the range, server or tool")) KansokuOk result,
      sessions = \(MetricsPrincipal p) lo hi server page -> do
        let range = Q.McpRange (p ^. #accountId) lo hi server
            sort = Q.sessionSort range
            validated = first queryPageError (validateRange lo hi server)
            boundary = do
              keys <- validatePage range Nothing sort page
              case keys of
                Nothing -> Right Nothing
                Just [at, key, session] -> Right (Just (at, key, session))
                _ -> Left invalidCursor
        pageResult (validated >> boundary) $ \cursor ->
          PageOk . R.mkConnection sort page <$> Q.sessionRows pool range page cursor,
      sessionEvents = \session (MetricsPrincipal p) lo hi server page -> do
        let range = Q.McpRange (p ^. #accountId) lo hi (Just server)
            sort = Q.observationSort range session
            validated = first queryPageError (validateRange lo hi (Just server) >> validateSession session)
            boundary = do
              keys <- validatePage range (Just session) sort page
              case keys of
                Nothing -> Right Nothing
                Just [at, key] -> Right (Just (at, key))
                _ -> Left invalidCursor
        pageResult (validated >> boundary) $ \cursor -> do
          rows <- Q.observationRows pool range session page cursor
          pure $ maybe (PageMissing (notFound "mcp_session_not_found" "MCP session was not observed in this selection")) (PageOk . R.mkConnection sort page) rows
    }

validatePage :: Q.McpRange -> Maybe Text -> R.SortSpec a -> R.PageRequest -> Either RelayPageError (Maybe [Text])
validatePage range session sort page
  | R.pageSize page < 1 = Left (RelayPageError "invalid_page_size" "page size must be in 1..100" False Nothing)
  | otherwise = first (const invalidCursor) (Q.scopedCursor range session sort page)

invalidCursor :: RelayPageError
invalidCursor = RelayPageError "invalid_cursor" "cursor does not match the MCP query selection" False Nothing

queryPageError :: QueryLimitError -> RelayPageError
queryPageError (QueryLimitError code message) = RelayPageError code message False Nothing

queryResult :: Either QueryLimitError () -> IO (KansokuResult a) -> Handler (KansokuResult a)
queryResult requirement action = case requirement of
  Left (QueryLimitError code message) -> pure (KansokuBadRequest (badRequest code message))
  Right () -> liftIO (either (const (KansokuUnavailable unavailableProblem)) id <$> trySynchronous action)

pageResult :: Either RelayPageError key -> (key -> IO (PageResult a)) -> Handler (PageResult a)
pageResult requirement query = case requirement of
  Left problem -> pure (PageBad problem)
  Right key -> liftIO (either (const (PageUnavailable unavailableProblem)) id <$> trySynchronous (query key))

unavailableProblem :: ProblemDetails
unavailableProblem = unavailable "clickhouse_unavailable" "MCP query unavailable or resource limit exceeded"
