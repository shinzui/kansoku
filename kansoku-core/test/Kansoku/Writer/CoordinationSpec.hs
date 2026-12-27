module Kansoku.Writer.CoordinationSpec (spec) where

import Control.Concurrent.Async (cancel, concurrently_, withAsync)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (bracket)
import Kansoku.ClickHouse.Topology (Topology (..))
import Kansoku.Ingest.Queue (eventsQueueName, provisionQueue)
import Kansoku.Maintenance
import Kansoku.PostgresTestSupport (withMigratedStore)
import System.Timeout (timeout)
import Test.Hspec

spec :: Spec
spec = describe "Kansoku.Writer.Coordination" $ do
  it "provisions concurrently and releases the reservation on cancellation" $
    withMigratedStore $ \settings _ pool -> do
      let provision = provisionQueue pool (eventsQueueName "first_start")
          replicated = Replicated "test" []
      concurrently_ provision provision
      bracket (newMaintenancePool settings) closeMaintenancePool $ \sessions -> do
        entered <- newEmptyMVar
        never <- newEmptyMVar
        let attempt = withWriterTraffic sessions replicated
        withAsync (attempt (\_ -> putMVar entered () >> takeMVar never)) $ \holder -> do
          timeout 3_000_000 (takeMVar entered) `shouldReturn` Just ()
          attempt (const (fail "busy reservation ran insert")) `shouldReturn` WriterBusy
          withWriterTraffic sessions Direct (const (pure ())) `shouldReturn` WriterCompleted
          cancel holder
        attempt (const (pure ())) `shouldReturn` WriterCompleted
        attempt (const (fail "injected")) `shouldThrow` anyIOException
        attempt (const (pure ())) `shouldReturn` WriterCompleted
