-- | pgmq queue names, message encoding, and bootstrap.
module Kansoku.Ingest.Queue
  ( provisionQueue,
    decodeEvent,
    encodeEvent,
    decodeQueuedEvent,
    encodeQueuedEvent,
    eventsQueueName,
  )
where

import Data.Aeson.Types (Value, parseMaybe)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Statement qualified as Statement
import Hasql.Transaction qualified as T
import Hasql.Transaction.Sessions qualified as T
import Kansoku.Event (AnalyticsEvent)
import Kansoku.Ingest.QueuedEvent (QueuedEvent, enrichedQueuedEvent)
import Kansoku.Ingest.RequestContext (emptyRequestContext)
import Kansoku.Prelude
import Pgmq.Hasql.Statements.QueueManagement qualified as Pgmq
import Pgmq.Types (MessageBody (..), QueueName, parseQueueName)

eventsQueueName :: Text -> QueueName
eventsQueueName raw =
  case parseQueueName raw of
    Right name -> name
    Left err -> error ("invalid pgmq queue name: " <> show err)

encodeEvent :: AnalyticsEvent -> MessageBody
encodeEvent = encodeQueuedEvent . enrichedQueuedEvent emptyRequestContext

decodeEvent :: Value -> Maybe AnalyticsEvent
decodeEvent value = (view #event) <$> decodeQueuedEvent value

encodeQueuedEvent :: QueuedEvent -> MessageBody
encodeQueuedEvent = MessageBody . toJSON

decodeQueuedEvent :: Value -> Maybe QueuedEvent
decodeQueuedEvent = parseMaybe parseJSON

-- | Idempotently create an application queue after schema migration.
provisionQueue :: Pool.Pool -> QueueName -> IO ()
provisionQueue pool queueName = do
  -- Concurrent first starts can both reach PGMQ's CREATE IF NOT EXISTS.
  -- Take a separate transaction lock before the DDL gets its snapshot.
  created <- Pool.use pool $ T.transaction T.ReadCommitted T.Write $ do
    T.statement () (Statement.preparable "SELECT FROM pg_advisory_xact_lock(726401,4)" E.noParams D.noResult)
    T.statement queueName Pgmq.createQueue
  case created of
    Left err -> error ("pgmq create queue error: " <> show err)
    Right () -> pure ()
