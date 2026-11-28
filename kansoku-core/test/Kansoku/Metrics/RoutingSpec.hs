{-# LANGUAGE TypeApplications #-}
{-# LANGUAGE TypeFamilies #-}
{-# OPTIONS_GHC -Wno-orphans #-}

-- | Pins every analytics-contract path to a distinct sentinel handler.
--
-- Six metric routes have exactly the same handler type. The NamedRoutes record
-- cannot detect a same-typed transposition statically, so these runtime assertions
-- are the load-bearing dispatch guard. Deliberately swapping the @users@ and
-- @organizations@ sentinels makes the users assertion observe
-- @"organizations"@ and fail.
module Kansoku.Metrics.RoutingSpec
  ( sentinelIngestServer,
    sentinelKansokuServer,
    sentinelMetricsServer,
    sentinelContext,
    sentinelPrincipal,
    spec,
  )
where

import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy qualified as BSL
import Data.Foldable (traverse_)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (Day, fromGregorian)
import Data.UUID qualified as UUID
import Kansoku.Analysis.Api qualified as Analysis
import Kansoku.Analysis.Types qualified as Analysis
import Kansoku.Api qualified as Api
import Kansoku.Api.Response qualified as Response
import Kansoku.Auth.Api (IngestAuth, MetricsAuth)
import Kansoku.Auth.Handler ()
import Kansoku.Auth.Types
  ( ApiKeyId (..),
    AuthenticatedPrincipal (..),
    CredentialKind (..),
    IngestPrincipal (..),
    MetricsPrincipal (..),
  )
import Kansoku.Cohort.Api qualified as Cohort
import Kansoku.Cohort.Types qualified as Cohort
import Kansoku.Event
  ( AccountId (..),
    AnalyticsEvent,
    EventId (..),
    EventName (..),
    EventSource (..),
    baseEvent,
    defaultRegistry,
    schemaCatalog,
  )
import Kansoku.Ingest.Api qualified as Ingest
import Kansoku.Ingest.RequestContext (emptyRequestContext)
import Kansoku.Mcp.Api qualified as Mcp
import Kansoku.Mcp.Types qualified as Mcp
import Kansoku.Metrics.Api qualified as Metrics
import Kansoku.Metrics.Definition qualified as Definition
import Kansoku.Metrics.DefinitionApi qualified as Definition
import Kansoku.Metrics.Filter (MetricFilter)
import Kansoku.Server (envelopeFormatters)
import Kansoku.Users.Api qualified as Users
import Kansoku.Users.Types qualified as Users
import Network.HTTP.Client qualified as HTTP
import Network.HTTP.Types
  ( hContentType,
    methodPost,
    status200,
    status202,
    status400,
    status404,
  )
import Network.Wai (Application, Request)
import Network.Wai.Handler.Warp qualified as Warp
import Relay.Pagination qualified as Relay
import Servant
  ( Context (..),
    Handler,
    serveWithContext,
  )
import Servant.API.Experimental.Auth (AuthProtect)
import Servant.Client (ClientM, mkClientEnv, parseBaseUrl, runClientM)
import Servant.Client.Core.Auth (AuthClientData, mkAuthenticatedRequest)
import Servant.Client.Generic (genericClient)
import Servant.Server (ErrorFormatters)
import Servant.Server.Experimental.Auth (AuthHandler, mkAuthHandler)
import Servant.Server.Generic (AsServerT)
import Test.Hspec

type instance AuthClientData (AuthProtect "kansoku-ingest") = ()

type instance AuthClientData (AuthProtect "kansoku-metrics") = ()

type instance AuthClientData (AuthProtect "kansoku-beacon") = ()

spec :: Spec
spec = describe "Kansoku analytics route dispatch" $ do
  it "routes all eighteen metrics, both ingest operations, and the public schema catalog" $
    Warp.testWithApplication (pure sentinelApplication) $ \port -> do
      manager <- HTTP.newManager HTTP.defaultManagerSettings
      traverse_ (assertMetricRoute manager port) metricRoutes
      assertIngestRoutes manager port
      schemaRequest <- HTTP.parseRequest (baseUrl port <> "/v1/schemas")
      schemaResponse <- HTTP.httpLbs schemaRequest manager
      HTTP.responseStatus schemaResponse `shouldBe` status200
      decodeBody (HTTP.responseBody schemaResponse) `shouldReturn` schemaCatalog defaultRegistry

  it "forwards session containsEvent independently of parameter order" $ do
    let shouldEqual actual expected = if actual == expected then pure () else fail "session control was not forwarded"
        server =
          sentinelKansokuServer
            { Api.metrics =
                sentinelMetricsServer
                  { Metrics.sessions = \_ _ _ _ _ _ measure names bots -> do
                      measure `shouldEqual` Just Metrics.SessionAverageDuration
                      names `shouldEqual` Just "client_error,page_leave"
                      bots `shouldEqual` Just True
                      pure (Response.KansokuOk (sentinelResult "contains-controls"))
                  }
            }
    Warp.testWithApplication (pure (serveWithContext Api.kansokuAPI sentinelContext server)) $ \port -> do
      manager <- HTTP.newManager HTTP.defaultManagerSettings
      traverse_
        ( \controls -> do
            request <- HTTP.parseRequest (baseUrl port <> "/metrics/sessions?from=2026-07-01&to=2026-07-02&" <> controls)
            response <- HTTP.httpLbs request manager
            HTTP.responseStatus response `shouldBe` status200
            decodeBody (HTTP.responseBody response) `shouldReturn` sentinelResult "contains-controls"
        )
        ["measure=average_duration_seconds&containsEvent=client_error,page_leave&includeBots=true", "includeBots=true&containsEvent=client_error,page_leave&measure=average_duration_seconds"]

  it "forwards acquisition conversion controls independently of query parameter order" $ do
    let shouldEqual actual expected = if actual == expected then pure () else fail "acquisition control was not forwarded"
        server =
          sentinelKansokuServer
            { Api.metrics =
                sentinelMetricsServer
                  { Metrics.acquisition = \_ _ _ _ _ _ measure events bots -> do
                      measure `shouldEqual` Just Metrics.AcquisitionConvertedUsers
                      events `shouldEqual` Just "one, two "
                      bots `shouldEqual` Just True
                      pure (Response.KansokuOk (sentinelResult "conversion-controls"))
                  }
            }
        application = serveWithContext Api.kansokuAPI sentinelContext server
    Warp.testWithApplication (pure application) $ \port -> do
      manager <- HTTP.newManager HTTP.defaultManagerSettings
      traverse_
        ( \controls -> do
            request <- HTTP.parseRequest (baseUrl port <> "/metrics/acquisition?from=2026-07-01&to=2026-07-03&" <> controls)
            response <- HTTP.httpLbs request manager
            HTTP.responseStatus response `shouldBe` status200
            decodeBody (HTTP.responseBody response) `shouldReturn` sentinelResult "conversion-controls"
        )
        ["measure=converted_users&conversionEvents=one,%20two%20&includeBots=true", "includeBots=true&conversionEvents=one,%20two%20&measure=converted_users"]
      url <- parseBaseUrl (baseUrl port)
      let client = genericClient @Api.KansokuAPI @ClientM
          credential = mkAuthenticatedRequest @MetricsAuth () (const id)
      result <- runClientM (Metrics.acquisition (Api.metrics client) credential (fromGregorian 2026 7 1) (fromGregorian 2026 7 3) Nothing Nothing [] (Just Metrics.AcquisitionConvertedUsers) (Just "one, two ") (Just True)) (mkClientEnv manager url)
      result `shouldBe` Right (Response.KansokuOk (sentinelResult "conversion-controls"))

  it "wraps malformed bodies and unknown paths in the shared error envelope" $
    Warp.testWithApplication (pure sentinelApplication) $ \port -> do
      manager <- HTTP.newManager HTTP.defaultManagerSettings
      malformed <- postJson manager port "/v1/events" "{"
      HTTP.responseStatus malformed `shouldBe` status400
      malformedEnvelope <- decodeBody @Response.ProblemDetails (HTTP.responseBody malformed)
      Response.code malformedEnvelope `shouldBe` "malformed_request"

      request <- HTTP.parseRequest (baseUrl port <> "/not-a-route")
      missing <- HTTP.httpLbs request manager
      HTTP.responseStatus missing `shouldBe` status404
      missingEnvelope <- decodeBody @Response.ProblemDetails (HTTP.responseBody missing)
      Response.code missingEnvelope `shouldBe` "not_found"

  it "decodes a typed 400 problem through the actual generated Haskell client" $ do
    let problem = Response.badRequest "validation_failed" "invalid event"
        server =
          sentinelKansokuServer
            { Api.ingest =
                sentinelIngestServer
                  { Ingest.postEvent = \_ _ -> pure (Response.KansokuBadRequest problem)
                  }
            }
        app = serveWithContext Api.kansokuAPI sentinelContext server
    Warp.testWithApplication (pure app) $ \port -> do
      manager <- HTTP.newManager HTTP.defaultManagerSettings
      url <- parseBaseUrl (baseUrl port)
      let client = genericClient @Api.KansokuAPI @ClientM
          credential = mkAuthenticatedRequest @IngestAuth () (const id)
      result <- runClientM (Ingest.postEvent (Api.ingest client) credential (Ingest.ingestEvent sampleEvent)) (mkClientEnv manager url)
      result `shouldBe` Right (Response.KansokuBadRequest problem)
      success <- runClientM (Ingest.postBatch (Api.ingest client) credential []) (mkClientEnv manager url)
      success `shouldBe` Right (Response.KansokuOk Ingest.BatchAck {Ingest.accepted = 2, Ingest.rejected = []})

  -- Generated client exercises the expanded custom signature and the untagged write body.
  it "roundtrips Custom metrics and saved definitions through the generated client" $
    Warp.testWithApplication (pure sentinelApplication) $ \port -> do
      manager <- HTTP.newManager HTTP.defaultManagerSettings
      url <- parseBaseUrl (baseUrl port)
      let client = genericClient @Api.KansokuAPI @ClientM
          credential = mkAuthenticatedRequest @MetricsAuth () (const id)
          environment = mkClientEnv manager url
          definition = Definition.CustomSimple (Definition.MetricDefinition "client" Nothing ["payment_completed"] Definition.Count Nothing Nothing [] [] Nothing)
      result <- runClientM (Metrics.custom (Api.metrics client) credential (fromGregorian 2026 7 1) (fromGregorian 2026 7 2) Nothing Nothing [] Nothing (Just "payment_completed") (Just "count") Nothing Nothing Nothing Nothing) environment
      result `shouldBe` Right (Response.KansokuOk (sentinelResult "custom"))
      saved <- runClientM (Definition.createDefinition (Api.metricDefinitions client) credential definition) environment
      case saved of
        Right (Response.KansokuOk value) -> Definition.definition value `shouldBe` definition
        other -> expectationFailure (show other)

metricRoutes :: [(String, Text)]
metricRoutes =
  [ ("events", "events"),
    ("page-views", "page-views"),
    ("sessions", "sessions"),
    ("funnel", "funnel"),
    ("paths", "paths"),
    ("retention", "retention"),
    ("acquisition", "acquisition"),
    ("feature-adoption", "feature-adoption"),
    ("conversion", "conversion"),
    ("users", "users"),
    ("stickiness", "stickiness"),
    ("lifecycle", "lifecycle"),
    ("revenue", "revenue"),
    ("organizations", "organizations"),
    ("custom", "custom"),
    ("experiments", "experiments"),
    ("experiments/conversion", "experiment-conversion"),
    ("experiments/funnel", "experiment-funnel")
  ]

assertMetricRoute :: HTTP.Manager -> Warp.Port -> (String, Text) -> Expectation
assertMetricRoute manager port (path, expected) = do
  let extraQuery
        | path == "funnel" = "&steps=signup_started,signup_completed"
        | path == "retention" = "&days=1,7"
        | path == "experiments/conversion" = "&experiment=checkout_v2&event=purchase_completed"
        | path == "experiments/funnel" = "&experiment=checkout_v2&steps=checkout_started,purchase_completed"
        | otherwise = ""
      url =
        baseUrl port
          <> "/metrics/"
          <> path
          <> "?from=2026-06-01&to=2026-06-02"
          <> extraQuery
  request <- HTTP.parseRequest url
  response <- HTTP.httpLbs request manager
  if path `elem` stubPaths
    then do
      HTTP.responseStatus response `shouldBe` status404
      envelope <- decodeBody @Response.ProblemDetails (HTTP.responseBody response)
      Response.code envelope `shouldBe` "not_implemented"
      Response.detail envelope `shouldSatisfy` Text.isSuffixOf expected
    else do
      HTTP.responseStatus response `shouldBe` status200
      result <- decodeBody @Metrics.MetricResult (HTTP.responseBody response)
      Metrics.metric result `shouldBe` expected

stubPaths :: [String]
stubPaths = []

assertIngestRoutes :: HTTP.Manager -> Warp.Port -> Expectation
assertIngestRoutes manager port = do
  eventResponse <- postJson manager port "/v1/events" (Aeson.encode sampleEvent)
  HTTP.responseStatus eventResponse `shouldBe` status202
  eventAck <- decodeBody @Ingest.IngestAck (HTTP.responseBody eventResponse)
  let Ingest.IngestAck eventAccepted eventIdentifier = eventAck
  eventAccepted `shouldBe` 1
  eventIdentifier `shouldBe` "events"

  batchResponse <- postJson manager port "/v1/batch" (Aeson.encode [sampleEvent])
  HTTP.responseStatus batchResponse `shouldBe` status202
  batchAck <- decodeBody @Ingest.BatchAck (HTTP.responseBody batchResponse)
  let Ingest.BatchAck batchAccepted batchRejected = batchAck
  batchAccepted `shouldBe` 2
  batchRejected `shouldBe` []

postJson :: HTTP.Manager -> Warp.Port -> String -> BSL.ByteString -> IO (HTTP.Response BSL.ByteString)
postJson manager port path body = do
  initial <- HTTP.parseRequest (baseUrl port <> path)
  HTTP.httpLbs
    initial
      { HTTP.method = methodPost,
        HTTP.requestHeaders = [(hContentType, "application/json")],
        HTTP.requestBody = HTTP.RequestBodyLBS body
      }
    manager

baseUrl :: Warp.Port -> String
baseUrl port = "http://127.0.0.1:" <> show port

decodeBody :: (Aeson.FromJSON a) => BSL.ByteString -> IO a
decodeBody body =
  case Aeson.eitherDecode body of
    Right value -> pure value
    Left err -> expectationFailure ("JSON decode failed: " <> err <> "; body: " <> show body) >> fail err

sampleEvent :: AnalyticsEvent
sampleEvent =
  baseEvent
    (EventId "evt_routing")
    (EventName "page_view")
    Web
    (read "2026-06-01 09:00:00 UTC")
    (read "2026-06-01 09:00:01 UTC")

sentinelApplication :: Application
sentinelApplication =
  serveWithContext
    Api.kansokuAPI
    sentinelContext
    sentinelKansokuServer

sentinelContext :: Context '[ErrorFormatters, AuthHandler Request IngestPrincipal, AuthHandler Request MetricsPrincipal, AuthHandler Request (Text -> Handler IngestPrincipal)]
sentinelContext =
  envelopeFormatters
    :. mkAuthHandler (const (pure (IngestPrincipal sentinelPrincipal emptyRequestContext)))
    :. mkAuthHandler (const (pure (MetricsPrincipal sentinelPrincipal)))
    :. mkAuthHandler (const (pure (const (pure (IngestPrincipal sentinelPrincipal emptyRequestContext)))))
    :. EmptyContext

sentinelPrincipal :: AuthenticatedPrincipal
sentinelPrincipal =
  AuthenticatedPrincipal
    { keyId = ApiKeyId UUID.nil,
      kind = ServiceToken,
      accountId = AccountId "acct_sentinel"
    }

sentinelKansokuServer :: Api.KansokuAPI (AsServerT Handler)
sentinelKansokuServer =
  Api.KansokuAPI
    { Api.ingest = sentinelIngestServer,
      Api.metrics = sentinelMetricsServer,
      Api.mcp = sentinelMcp,
      Api.analyses = sentinelAnalyses,
      Api.metricDefinitions = sentinelDefinitions,
      Api.users = sentinelUsers,
      Api.cohorts = sentinelCohorts,
      Api.schemas = pure (schemaCatalog defaultRegistry)
    }

sentinelIngestServer :: Ingest.IngestRoutes (AsServerT Handler)
sentinelIngestServer =
  Ingest.IngestRoutes
    { Ingest.postEvent = \_principal _event -> pure (Response.KansokuOk Ingest.IngestAck {Ingest.accepted = 1, Ingest.eventId = "events"}),
      Ingest.postBatch = \_principal _events -> pure (Response.KansokuOk Ingest.BatchAck {Ingest.accepted = 2, Ingest.rejected = []}),
      Ingest.postBeacon = \_context _envelope -> pure (Response.KansokuOk Ingest.BatchAck {Ingest.accepted = 3, Ingest.rejected = []})
    }

sentinelMetricsServer :: Metrics.MetricsRoutes (AsServerT Handler)
sentinelMetricsServer =
  Metrics.MetricsRoutes
    { Metrics.events = standardSentinel "events",
      Metrics.pageViews = webSentinel "page-views",
      Metrics.sessions = \principal fromDay toDay groupBy grain filters _measure _contains _bots -> standardSentinel "sessions" principal fromDay toDay groupBy grain filters,
      Metrics.paths = \_ _ _ _ _ _ _ _ _ _ _ _ -> pure (Response.KansokuOk (sentinelResult "paths")),
      Metrics.funnel = funnelSentinel,
      Metrics.retention = retentionSentinel,
      Metrics.acquisition = \principal fromDay toDay groupBy grain filters _measure _conversions _bots -> standardSentinel "acquisition" principal fromDay toDay groupBy grain filters,
      Metrics.featureAdoption = organizationSentinel "feature-adoption",
      Metrics.conversion = organizationSentinel "conversion",
      Metrics.users = \principal fromDay toDay groupBy grain filters _window _bots _aggregate _attribution -> standardSentinel "users" principal fromDay toDay groupBy grain filters,
      Metrics.stickiness = webSentinel "stickiness",
      Metrics.lifecycle = webSentinel "lifecycle",
      Metrics.revenue = standardSentinel "revenue",
      Metrics.organizations = organizationSentinel "organizations",
      Metrics.custom = \p f t g grain fs _ _ _ _ _ _ _ -> standardSentinel "custom" p f t g grain fs,
      Metrics.experiments = \principal fromDay toDay experiment grain _measure _group _filters -> metricSentinel "experiments" principal fromDay toDay experiment grain,
      Metrics.experimentConversion = experimentConversionSentinel,
      Metrics.experimentFunnel = experimentFunnelSentinel
    }
  where
    webSentinel name principal fromDay toDay groupBy grain filters _bots = standardSentinel name principal fromDay toDay groupBy grain filters

    standardSentinel :: Text -> MetricsPrincipal -> Day -> Day -> Maybe Text -> Maybe Metrics.TimeGrain -> [MetricFilter] -> Handler (Response.KansokuResult Metrics.MetricResult)
    standardSentinel name principal fromDay toDay groupBy grain _filters = metricSentinel name principal fromDay toDay groupBy grain

    metricSentinel :: Text -> MetricsPrincipal -> Day -> Day -> Maybe Text -> Maybe Metrics.TimeGrain -> Handler (Response.KansokuResult Metrics.MetricResult)
    metricSentinel name _principal _fromDay _toDay _groupBy _timeGrain = pure (Response.KansokuOk (sentinelResult name))

    organizationSentinel name p f t g grain fs _aggregate _attribution = standardSentinel name p f t g grain fs

    funnelSentinel :: MetricsPrincipal -> Day -> Day -> Text -> Maybe Int -> Maybe Metrics.FunnelMode -> Maybe Metrics.FunnelMeasure -> Maybe Metrics.FunnelCounting -> Maybe Text -> [Text] -> Maybe Text -> [MetricFilter] -> Maybe Metrics.AggregateBy -> Handler (Response.KansokuResult Metrics.MetricResult)
    funnelSentinel _principal _fromDay _toDay _steps _window _mode _measure _counting _attribution _exclude _group _filters _aggregate = pure (Response.KansokuOk (sentinelResult "funnel"))

    retentionSentinel :: MetricsPrincipal -> Day -> Day -> Maybe Text -> Maybe Metrics.TimeGrain -> [MetricFilter] -> Maybe Text -> Maybe Metrics.RetentionMode -> Maybe Metrics.CohortMode -> Maybe Bool -> Maybe Metrics.AggregateBy -> Maybe Metrics.OrganizationAttribution -> Maybe Metrics.RetentionPeriod -> Maybe Text -> Maybe Text -> [MetricFilter] -> [MetricFilter] -> Handler (Response.KansokuResult Metrics.MetricResult)
    retentionSentinel _principal _fromDay _toDay _group _grain _filters _days _mode _cohort _bots _aggregate _attribution _period _startEvent _returnEvent _startFilters _returnFilters = pure (Response.KansokuOk (sentinelResult "retention"))

    experimentConversionSentinel :: MetricsPrincipal -> Text -> Text -> Day -> Day -> Maybe Text -> [MetricFilter] -> Handler (Response.KansokuResult Metrics.MetricResult)
    experimentConversionSentinel _principal _experiment _event _fromDay _toDay _group _filters =
      pure (Response.KansokuOk (sentinelResult "experiment-conversion"))

    experimentFunnelSentinel :: MetricsPrincipal -> Text -> Text -> Day -> Day -> Maybe Int -> Maybe Metrics.FunnelMode -> Maybe Metrics.FunnelMeasure -> Maybe Metrics.FunnelCounting -> Maybe Metrics.FunnelAttribution -> [Text] -> Maybe Text -> [MetricFilter] -> Handler (Response.KansokuResult Metrics.MetricResult)
    experimentFunnelSentinel _principal _experiment _steps _fromDay _toDay _window _mode _measure _counting _attribution _exclude _group _filters =
      pure (Response.KansokuOk (sentinelResult "experiment-funnel"))

sentinelResult :: Text -> Metrics.MetricResult
sentinelResult name = Metrics.MetricResult {Metrics.metric = name, Metrics.points = []}

sentinelCohorts :: Cohort.Cohorts (AsServerT Handler)
sentinelCohorts =
  Cohort.Cohorts
    { Cohort.createCohort = \_ definition -> pure (Response.KansokuOk (sample definition)),
      Cohort.getCohort = \_ _ -> pure (Response.KansokuOk (sample definition)),
      Cohort.listCohorts = \_ _ -> pure (Cohort.PageOk emptyPage),
      Cohort.updateCohort = \_ _ input -> pure (Response.KansokuOk (sample input)),
      Cohort.deleteCohort = \_ _ -> pure (Response.KansokuOk True),
      Cohort.putMembers = \_ _ _ -> pure (Response.KansokuOk (Cohort.CohortSize 0)),
      Cohort.getMembers = \_ _ _ _ _ -> pure (Cohort.PageOk emptyPage),
      Cohort.getSize = \_ _ _ _ -> pure (Response.KansokuOk (Cohort.CohortSize 0))
    }
  where
    definition = Cohort.CohortDefinition "sentinel" "static" [] []
    sample input = Cohort.Cohort UUID.nil input (read "2026-07-01 00:00:00 UTC") (read "2026-07-01 00:00:00 UTC")
    emptyPage = Relay.Connection [] (Relay.PageInfo False False Nothing Nothing)

sentinelDefinitions :: Definition.MetricDefinitions (AsServerT Handler)
sentinelDefinitions =
  Definition.MetricDefinitions
    { Definition.createDefinition = \_ def -> pure (Response.KansokuOk (sample def)),
      Definition.getDefinition = \_ _ -> pure (Response.KansokuOk (sample definition)),
      Definition.listDefinitions = \_ _ -> pure (Cohort.PageOk (Relay.Connection [] (Relay.PageInfo False False Nothing Nothing))),
      Definition.updateDefinition = \_ _ def -> pure (Response.KansokuOk (sample def)),
      Definition.deleteDefinition = \_ _ -> pure (Response.KansokuOk True)
    }
  where
    definition = Definition.CustomSimple (Definition.MetricDefinition "sample" Nothing ["payment_completed"] Definition.Count Nothing Nothing [] [] Nothing)
    sample def = Definition.SavedMetric UUID.nil def (read "2026-07-01 00:00:00 UTC") (read "2026-07-01 00:00:00 UTC")

sentinelMcp :: Mcp.McpRoutes (AsServerT Handler)
sentinelMcp =
  Mcp.McpRoutes
    { Mcp.overview = \_ _ _ _ -> pure (Response.KansokuOk (Mcp.McpOverview totals [])),
      Mcp.breakdown = \_ _ _ _ by _ -> pure (Response.KansokuOk (Mcp.McpBreakdown by [])),
      Mcp.sessions = \_ _ _ _ _ -> pure (Cohort.PageOk emptyPage),
      Mcp.sessionEvents = \_ _ _ _ _ _ -> pure (Cohort.PageOk emptyPage)
    }
  where
    totals = Mcp.McpSummary 0 0 Nothing Nothing Nothing 0 0 0 0 0 0 0
    emptyPage = Relay.Connection [] (Relay.PageInfo False False Nothing Nothing)

sentinelUsers :: Users.Users (AsServerT Handler)
sentinelUsers =
  Users.Users
    { Users.activityCounts = \_ _ _ _ -> pure (Response.KansokuOk (Users.UserActivityCounts 0 0)),
      Users.directory = \_ _ _ _ _ _ _ _ -> pure (Cohort.PageOk (Relay.Connection [] (Relay.PageInfo False False Nothing Nothing))),
      Users.getProfile = \_ ident -> pure (Response.KansokuOk (Users.UserProfile ident Map.empty Nothing Nothing 0 Map.empty 0 Nothing)),
      Users.hosts = \_ _ _ _ _ _ -> pure (Response.KansokuOk (Users.UserHosts [])),
      Users.events = \_ _ _ _ _ _ _ -> pure (Cohort.PageOk (Relay.Connection [] (Relay.PageInfo False False Nothing Nothing)))
    }

sentinelAnalyses :: Analysis.Analyses (AsServerT Handler)
sentinelAnalyses =
  Analysis.Analyses
    { Analysis.createAnalysis = \_ _ -> pure (Analysis.AnalysisOk saved),
      Analysis.getAnalysis = \_ _ -> pure (Analysis.AnalysisOk saved),
      Analysis.listAnalyses = \_ _ _ -> pure (Cohort.PageOk (Relay.Connection [] (Relay.PageInfo False False Nothing Nothing))),
      Analysis.replaceAnalysis = \_ _ _ -> pure (Analysis.AnalysisOk saved),
      Analysis.deleteAnalysis = \_ _ _ -> pure (Analysis.AnalysisOk True)
    }
  where
    saved = Analysis.SavedAnalysis UUID.nil "sentinel" Nothing Analysis.Trends 1 (Aeson.object []) (Analysis.Revision 1) (read "2026-01-01 00:00:00 UTC") (read "2026-01-01 00:00:00 UTC")
