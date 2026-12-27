module Kansoku.ReadinessSpec (spec) where

import Data.Int (Int64)
import Data.Time.Clock (addUTCTime)
import Kansoku.Observability (QueueDepthSample (..))
import Kansoku.Prelude
import Kansoku.Readiness
import Test.Hspec

spec :: Spec
spec = describe "Kansoku.Readiness.evaluatePipelineReadiness" $ do
  it "returns no pipeline failures without a queue sample" $
    evaluatePipelineReadiness thresholds Nothing Nothing now
      `shouldBe` []

  it "ignores stale samples even when the backlog is large" $
    evaluatePipelineReadiness thresholds (Just (sampleAt 1000 (addUTCTime (-31) now))) Nothing now
      `shouldBe` []

  it "fires queue depth only above the configured limit" $ do
    evaluatePipelineReadiness thresholds (Just (sampleAt 100 now)) (Just now) now
      `shouldBe` []
    evaluatePipelineReadiness thresholds (Just (sampleAt 101 now)) (Just now) now
      `shouldBe` [QueueDepthExceeded {observed = 101, limit = 100}]

  it "does not report flush staleness for an empty queue" $
    evaluatePipelineReadiness thresholds (Just (sampleAt 0 now)) Nothing now
      `shouldBe` []

  it "ignores peer backlog and times only the local outstanding batch" $ do
    evaluatePipelineReadiness thresholds (Just (sampleAt 1 now)) Nothing now
      `shouldBe` []
    evaluatePipelineReadiness thresholds (Just (sampleAt 1 now)) (Just startedAt) now
      `shouldBe` [blockedFailure 1]

  it "allows a newly started batch" $
    evaluatePipelineReadiness thresholds (Just (sampleAt 1 now)) (Just (addUTCTime (-10) now)) now
      `shouldBe` []

  it "returns depth and stale-flush failures together" $
    evaluatePipelineReadiness thresholds (Just (sampleAt 101 now)) (Just startedAt) now
      `shouldBe` [ QueueDepthExceeded {observed = 101, limit = 100},
                   blockedFailure 101
                 ]

thresholds :: ReadyThresholds
thresholds =
  ReadyThresholds
    { maxQueueDepth = 100,
      maxFlushAgeSec = 60,
      sampleMaxAgeSec = 30
    }

now :: UTCTime
now = read "2026-07-19 12:02:00 UTC"

startedAt :: UTCTime
startedAt = addUTCTime (-120) now

sampleAt :: Int64 -> UTCTime -> QueueDepthSample
sampleAt depth timestamp =
  QueueDepthSample
    { sampleQueueLength = depth,
      sampleOldestAgeSec = Nothing,
      sampledAt = timestamp
    }

blockedFailure :: Int64 -> ReadyCheckFailure
blockedFailure depth =
  WriterFlushStale
    { waitingSince = startedAt,
      ageSeconds = 120,
      limitSeconds = 60,
      backlog = depth
    }
