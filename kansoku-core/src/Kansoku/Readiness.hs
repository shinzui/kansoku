-- | Pure queue and flush threshold evaluation for delivery health.
-- Admission readiness depends only on PostgreSQL/PGMQ reachability.
module Kansoku.Readiness
  ( ReadyThresholds (..),
    ReadyCheckFailure (..),
    checkName,
    evaluatePipelineReadiness,
  )
where

import Data.Int (Int64)
import Data.Time.Clock (diffUTCTime)
import Kansoku.Observability (QueueDepthSample (..))
import Kansoku.Prelude

data ReadyThresholds = ReadyThresholds
  { maxQueueDepth :: !Int64,
    maxFlushAgeSec :: !Int,
    sampleMaxAgeSec :: !Int
  }
  deriving stock (Generic, Eq, Show)

data ReadyCheckFailure
  = QueueDepthExceeded
      { observed :: !Int64,
        limit :: !Int64
      }
  | WriterFlushStale
      { waitingSince :: !UTCTime,
        ageSeconds :: !Int,
        limitSeconds :: !Int,
        backlog :: !Int64
      }
  deriving stock (Generic, Eq, Show)

checkName :: ReadyCheckFailure -> Text
checkName = \case
  QueueDepthExceeded {} -> "queue_depth"
  WriterFlushStale {} -> "writer_flush_stale"

-- | Evaluate pipeline checks against the latest fresh queue sample. Missing or
-- stale samples disable these checks; EP-10's pgmq check owns that dependency.
evaluatePipelineReadiness ::
  ReadyThresholds ->
  Maybe QueueDepthSample ->
  Maybe UTCTime ->
  UTCTime ->
  [ReadyCheckFailure]
evaluatePipelineReadiness thresholds maybeSample busySince now =
  case freshSample of
    Nothing -> []
    Just sample -> depthFailure sample <> flushFailure sample
  where
    freshSample = do
      sample <- maybeSample
      guard (ageSec (sample ^. #sampledAt) <= thresholds ^. #sampleMaxAgeSec)
      pure sample

    depthFailure sample =
      [ QueueDepthExceeded
          { observed = sample ^. #sampleQueueLength,
            limit = thresholds ^. #maxQueueDepth
          }
      | sample ^. #sampleQueueLength > thresholds ^. #maxQueueDepth
      ]

    flushFailure sample =
      [ WriterFlushStale
          { waitingSince = baseline,
            ageSeconds = age,
            limitSeconds = thresholds ^. #maxFlushAgeSec,
            backlog = sample ^. #sampleQueueLength
          }
      | Just baseline <- [busySince],
        let age = ageSec baseline,
        age > thresholds ^. #maxFlushAgeSec
      ]

    ageSec timestamp = floor (diffUTCTime now timestamp)
