-- | The private queue contract. Producer JSON cannot choose these derived fields.
module Kansoku.Ingest.QueuedEvent
  ( QueuedEvent (..),
    legacyQueuedEvent,
    enrichedQueuedEvent,
  )
where

import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KM
import Data.Generics.Labels ()
import Kansoku.Event (AnalyticsEvent, governedTraitEligible, isMcpAnalyticsEvent)
import Kansoku.Ingest.Enrichment (Enrichment, enrichEvent, legacyEnrichment)
import Kansoku.Ingest.RequestContext (IngestRequestContext)
import Kansoku.Prelude

data QueuedEvent = QueuedEvent
  { event :: !AnalyticsEvent,
    enrichment :: !Enrichment,
    traitsEligible :: !Bool,
    mcpAnalyticsEligible :: !Bool
  }
  deriving stock (Generic, Eq, Show)

instance ToJSON QueuedEvent where
  toJSON QueuedEvent {event, enrichment, traitsEligible, mcpAnalyticsEligible} =
    Aeson.object
      [ "queueVersion" Aeson..= (3 :: Int),
        "event" Aeson..= event,
        "enrichment" Aeson..= enrichment,
        "traitsEligible" Aeson..= traitsEligible,
        "mcpAnalyticsEligible" Aeson..= mcpAnalyticsEligible
      ]

instance FromJSON QueuedEvent where
  parseJSON value =
    Aeson.withObject
      "queued event"
      ( \object ->
          case KM.lookup "queueVersion" object of
            Nothing -> legacyQueuedEvent <$> parseJSON value
            Just version -> do
              parsedVersion <- parseJSON version
              unless (parsedVersion `elem` [1, 2, 3 :: Int]) (fail "unsupported queue envelope version")
              QueuedEvent
                <$> object Aeson..: "event"
                <*> object Aeson..: "enrichment"
                <*> (if parsedVersion >= 2 then object Aeson..: "traitsEligible" else pure False)
                <*> (if parsedVersion == 3 then object Aeson..: "mcpAnalyticsEligible" else pure False)
      )
      value

legacyQueuedEvent :: AnalyticsEvent -> QueuedEvent
legacyQueuedEvent event = QueuedEvent event legacyEnrichment False False

enrichedQueuedEvent :: IngestRequestContext -> AnalyticsEvent -> QueuedEvent
enrichedQueuedEvent request event
  | isMcpAnalyticsEvent (event ^. #eventName) = legacyQueuedEvent event
  | otherwise = QueuedEvent event (enrichEvent request event) (governedTraitEligible event) False
