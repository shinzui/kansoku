module Kansoku.Mcp.Types
  ( McpOverview (..),
    McpSummary (..),
    McpDay (..),
    McpBreakdownBy (..),
    breakdownName,
    McpBreakdown (..),
    McpGroup (..),
    McpSession (..),
    McpObservation (..),
  )
where

import Data.Aeson (Value (String), withObject, withText, (.:), (.:?), (.=))
import Data.Aeson qualified as A
import Data.Aeson.Types (Options (..))
import Data.Time (Day)
import Kansoku.Prelude hiding ((.=))
import Servant.API (FromHttpApiData (..), ToHttpApiData (..))

data McpSummary = McpSummary
  { calls :: !Integer,
    failedCalls :: !Integer,
    failureRate :: !(Maybe Double),
    p50Ms :: !(Maybe Double),
    p95Ms :: !(Maybe Double),
    linkedCalls :: !Integer,
    observedSessions :: !Integer,
    identifiedUsers :: !Integer,
    initializations :: !Integer,
    listResponses :: !Integer,
    unknownToolRequests :: !Integer,
    missingCapabilities :: !Integer
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (FromJSON, ToJSON)

data McpDay = McpDay
  { day :: !Day,
    calls :: !Integer,
    failedCalls :: !Integer,
    failureRate :: !(Maybe Double),
    p50Ms :: !(Maybe Double),
    p95Ms :: !(Maybe Double),
    linkedCalls :: !Integer,
    observedSessions :: !Integer,
    identifiedUsers :: !Integer,
    initializations :: !Integer,
    listResponses :: !Integer,
    unknownToolRequests :: !Integer,
    missingCapabilities :: !Integer
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (FromJSON, ToJSON)

data McpOverview = McpOverview
  { totals :: !McpSummary,
    days :: ![McpDay]
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (FromJSON, ToJSON)

data McpBreakdownBy = ByServer | ByTool | ByClient | ByModel | ByOutcome | ByErrorKind | ByIntentTag | ByCapabilityTag
  deriving stock (Generic, Eq, Show, Enum, Bounded)

breakdownName :: McpBreakdownBy -> Text
breakdownName = \case
  ByServer -> "server"
  ByTool -> "tool"
  ByClient -> "client"
  ByModel -> "model"
  ByOutcome -> "outcome"
  ByErrorKind -> "errorKind"
  ByIntentTag -> "intentTag"
  ByCapabilityTag -> "capabilityTag"

instance FromHttpApiData McpBreakdownBy where
  parseUrlPiece name = case filter ((== name) . breakdownName) [minBound .. maxBound] of
    [dimension] -> Right dimension
    _ -> Left "unsupported MCP breakdown dimension"

instance ToHttpApiData McpBreakdownBy where
  toUrlPiece = breakdownName

instance FromJSON McpBreakdownBy where
  parseJSON = withText "McpBreakdownBy" (either (const (fail "unsupported MCP breakdown dimension")) pure . parseUrlPiece)

instance ToJSON McpBreakdownBy where
  toJSON = String . breakdownName

data McpGroup = McpGroup
  { label :: !(Maybe Text),
    server :: !(Maybe Text),
    count :: !Integer,
    failedCalls :: !(Maybe Integer),
    failureRate :: !(Maybe Double),
    p50Ms :: !(Maybe Double),
    p95Ms :: !(Maybe Double)
  }
  deriving stock (Generic, Eq, Show)

instance FromJSON McpGroup where
  parseJSON = withObject "McpGroup" $ \value ->
    McpGroup
      <$> value .: "label"
      <*> value .:? "server"
      <*> value .: "count"
      <*> value .:? "failedCalls"
      <*> value .:? "failureRate"
      <*> value .:? "p50Ms"
      <*> value .:? "p95Ms"

instance ToJSON McpGroup where
  toJSON McpGroup {label, server, count, failedCalls, failureRate, p50Ms, p95Ms} =
    A.object $
      ["label" .= label, "count" .= count]
        <> maybe [] (\x -> ["server" .= x]) server
        <> maybe [] (\x -> ["failedCalls" .= x]) failedCalls
        <> maybe [] (\x -> ["failureRate" .= x]) failureRate
        <> maybe [] (\x -> ["p50Ms" .= x]) p50Ms
        <> maybe [] (\x -> ["p95Ms" .= x]) p95Ms

data McpBreakdown = McpBreakdown
  { by :: !McpBreakdownBy,
    groups :: ![McpGroup]
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (FromJSON, ToJSON)

data McpSession = McpSession
  { server :: !Text,
    sessionId :: !Text,
    firstObservedAt :: !Text,
    lastObservedAt :: !Text,
    calls :: !Integer,
    failedCalls :: !Integer
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (FromJSON, ToJSON)

data McpObservation = McpObservation
  { eventId :: !Text,
    eventName :: !Text,
    occurredAt :: !Text,
    toolName :: !(Maybe Text),
    durationMs :: !(Maybe Double),
    outcome :: !(Maybe Text),
    errorKind :: !(Maybe Text),
    clientName :: !(Maybe Text),
    clientVersion :: !(Maybe Text),
    serverVersion :: !(Maybe Text),
    protocolVersion :: !(Maybe Text),
    model :: !(Maybe Text),
    intentTag :: !(Maybe Text),
    capabilityTag :: !(Maybe Text),
    toolCount :: !(Maybe Integer)
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (FromJSON)

instance ToJSON McpObservation where
  toJSON = A.genericToJSON A.defaultOptions {omitNothingFields = True}
