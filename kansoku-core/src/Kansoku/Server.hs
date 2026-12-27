{-# LANGUAGE TypeApplications #-}

-- | HTTP application assembly, operational probes, and analytics routes.
module Kansoku.Server
  ( ReadyProbe (..),
    bodySizeLimit,
    requestBodyLimits,
    problemBoundary,
    envelopeFormatters,
    ingestCors,
    internalMetrics,
    kansokuApp,
    kansokuAppWithChecks,
    newProbeChecks,
    newPipelineProbeChecks,
    kansokuAppWithPipelineChecks,
    kansokuServer,
    pgmqReady,
    startServer,
    waiWrapper,
  )
where

import Control.Concurrent.Async (withAsync)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (fromException, throwIO)
import Data.Aeson qualified as Aeson
import Data.ByteString.Builder (toLazyByteString)
import Data.ByteString.Lazy qualified as LBS
import Data.Either (isRight)
import Data.Generics.Labels ()
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Effectful (Eff, IOE, runEff, type (:>))
import Effectful.Error.Static qualified as Error
import Effectful.Reader.Static (Reader, asks)
import Hasql.Pool qualified as Pool
import Kansoku.Analysis.Handler (analysesServer)
import Kansoku.Api (KansokuAPI (..), kansokuAPI)
import Kansoku.Api.OpenApi (kansokuOpenApi)
import Kansoku.Api.Response (ProblemDetails, badRequest, tooLarge)
import Kansoku.Api.Response qualified as Response
import Kansoku.Auth.Handler (beaconAuthHandlerWithContext, ingestAuthHandlerWithContext, metricsAuthHandler)
import Kansoku.Auth.Store (lookupApiKey)
import Kansoku.ClickHouse (QueryPool)
import Kansoku.Cohort.Handler (cohortsServer)
import Kansoku.Config (Config)
import Kansoku.Event.Contract (schemaCatalog)
import Kansoku.Event.Registry (defaultRegistry)
import Kansoku.Exception (catchSynchronous, trySynchronous)
import Kansoku.Health (pipelineProbeApplication)
import Kansoku.Ingest.Handler (ingestServer)
import Kansoku.Ingest.Service (IngestService, ingestRequestContext, newIngestService)
import Kansoku.Logging (Log, logError, logInfo, runLogStderr)
import Kansoku.Maintenance (MaintenancePool, MaintenanceUnavailable (..), withTraffic)
import Kansoku.Mcp.Handler (mcpServer)
import Kansoku.Metrics.DefinitionHandler (definitionsServer)
import Kansoku.Metrics.Handler (metricsServerWithCohorts)
import Kansoku.Observability (PipelineMetrics)
import Kansoku.Prelude
import Kansoku.Readiness (ReadyCheckFailure, checkName)
import Kansoku.Users.Handler (usersServer)
import Kansoku.Writer.Recovery (BreakerState (..))
import Network.HTTP.Types (status200, status404, status413, status500, status503, statusCode)
import Network.HTTP.Types.Header (hContentType)
import Network.Wai (Application, Middleware, Response, pathInfo, responseLBS)
import Network.Wai.Handler.Warp qualified as Warp
import Network.Wai.Internal qualified as Wai
import Network.Wai.Middleware.Cors qualified as Cors
import Network.Wai.Middleware.RequestSizeLimit qualified as SizeLimit
import Pgmq.Effectful (QueueName, queueMetrics, runPgmq)
import Pgmq.Effectful.Interpreter (PgmqRuntimeError)
import Prometheus qualified
import Servant
  ( Context (..),
    Handler,
    ServerError (..),
    err400,
    err404,
    serveWithContext,
  )
import Servant.Health (ProbeCheck, ProbeVerdict (..))
import Servant.Health.Check (boolCheck, newFailureTracker, safeCheck, sequenceChecks, withProbeTimeout)
import Servant.Server (ErrorFormatter, ErrorFormatters (..), defaultErrorFormatters)
import Servant.Server.Generic (AsServerT)

-- | Independent admission dependencies and delivery diagnostics.
data ReadyProbe = ReadyProbe
  { writerAlive :: !(IO Bool),
    acceptingTraffic :: !(IO Bool),
    pgmqReachable :: !(IO (Either Text ())),
    clickhouseReachable :: !(IO Bool),
    topologyReady :: !(IO (Maybe Text)),
    storageState :: !(IO BreakerState),
    pipelineReady :: !(IO [ReadyCheckFailure])
  }
  deriving stock (Generic)

kansokuServer :: Pool.Pool -> Text -> Int -> IngestService -> QueryPool -> KansokuAPI (AsServerT Handler)
kansokuServer pgPool settings analysisLimit service queryPool =
  KansokuAPI
    { ingest = ingestServer service,
      metrics = metricsServerWithCohorts pgPool queryPool,
      analyses = analysesServer settings analysisLimit pgPool,
      metricDefinitions = definitionsServer pgPool,
      users = usersServer pgPool queryPool,
      mcp = mcpServer queryPool,
      cohorts = cohortsServer settings pgPool queryPool,
      schemas = pure (schemaCatalog defaultRegistry)
    }

kansokuApp :: MaintenancePool -> PipelineMetrics -> Config -> ReadyProbe -> Pool.Pool -> QueueName -> QueryPool -> IO Application
kansokuApp maintenance pipelineMetrics config probe pool queueName queryPool = do
  service <- newIngestService config pipelineMetrics pool queueName
  (liveCheck, readyCheck, pipelineCheck) <- newPipelineProbeChecks probe
  pure (appWithGate (maintenanceTraffic maintenance) liveCheck readyCheck pipelineCheck pipelineMetrics config pool service queryPool)

maintenanceTraffic :: MaintenancePool -> Middleware
maintenanceTraffic pool app request respond
  | protected = do
      admitted <- trySynchronous (withTraffic pool (\_ -> app request respond))
      case admitted of
        Right result -> pure result
        Left err -> case fromException err of
          Just MaintenanceUnavailable -> respond (responseLBS status503 [(hContentType, "application/problem+json")] (Aeson.encode (Response.unavailable "maintenance_unavailable" "analytics maintenance is active or its coordination store is unavailable")))
          Nothing -> throwIO err
  | otherwise = app request respond
  where
    protected = case pathInfo request of
      "v1" : name : _ -> name `elem` ["events", "batch", "beacon"]
      "metrics" : _ : _ -> True
      "users" : _ -> True
      "mcp" : _ -> True
      "cohorts" : _ -> True
      "metric-definitions" : _ -> True
      "analyses" : _ -> True
      _ -> False

-- | Production assembly with independently injectable checks. The conformance kit
-- uses this same builder; analytics dependencies stay unevaluated for probes.
kansokuAppWithChecks :: ProbeCheck -> ProbeCheck -> PipelineMetrics -> Config -> Pool.Pool -> IngestService -> QueryPool -> Application
kansokuAppWithChecks live ready = appWithGate id live ready ready

kansokuAppWithPipelineChecks :: ProbeCheck -> ProbeCheck -> ProbeCheck -> PipelineMetrics -> Config -> Pool.Pool -> IngestService -> QueryPool -> Application
kansokuAppWithPipelineChecks = appWithGate id

appWithGate :: Middleware -> ProbeCheck -> ProbeCheck -> ProbeCheck -> PipelineMetrics -> Config -> Pool.Pool -> IngestService -> QueryPool -> Application
appWithGate maintenanceGate liveCheck readyCheck pipelineCheck _pipelineMetrics config pool service queryPool =
  operational liveCheck readyCheck pipelineCheck $
    waiWrapper
      ( internalMetrics
          (config ^. #internalMetricsEnabled)
          ( ingestCors
              (config ^. #corsAllowedOrigins)
              ( problemBoundary $
                  maintenanceGate $
                    requestBodyLimits
                      (config ^. #ingestMaxBodyBytes)
                      ( serveWithContext
                          kansokuAPI
                          ( envelopeFormatters
                              :. ingestAuthHandlerWithContext (lookupApiKey pool) (ingestRequestContext service)
                              :. beaconAuthHandlerWithContext (lookupApiKey pool) (ingestRequestContext service)
                              :. metricsAuthHandler pool
                              :. EmptyContext
                          )
                          (kansokuServer pool (config ^. #pgConnectionString) (config ^. #analysesMaxPerAccount) service queryPool)
                      )
              )
          )
      )

-- | Allocate independent failure-onset state once, at application startup.
-- The shared fleet conformance adapter retains its two-probe interface.
newProbeChecks :: ReadyProbe -> IO (ProbeCheck, ProbeCheck)
newProbeChecks probe = do
  (live, ready, _) <- newPipelineProbeChecks probe
  pure (live, ready)

newPipelineProbeChecks :: ReadyProbe -> IO (ProbeCheck, ProbeCheck, ProbeCheck)
newPipelineProbeChecks probe = do
  trackLive <- newFailureTracker
  trackReady <- newFailureTracker
  trackPipeline <- newFailureTracker
  let admission = sequenceChecks [boundedCheck "draining" (probe ^. #acceptingTraffic), boundedCheck "pgmq_reachable" (isRight <$> (probe ^. #pgmqReachable))]
      topology = withProbeTimeout 750_000 "clickhouse_topology_unavailable" $ safeCheck "clickhouse_topology_unavailable" $ do
        failed <- probe ^. #topologyReady
        maybe (pure Healthy) (\name -> Unhealthy name <$> getCurrentTime) failed
      pipelineOk name = all ((/= name) . checkName) <$> (probe ^. #pipelineReady)
  pure
    ( trackLive (withProbeTimeout 2_000_000 "liveness" (safeCheck "liveness" (getCurrentTime >> pure Healthy))),
      trackReady (withProbeTimeout 2_000_000 "readiness" admission),
      trackPipeline
        ( withProbeTimeout
            2_000_000
            "pipeline"
            ( sequenceChecks
                [ boundedCheck "writer_alive" (probe ^. #writerAlive),
                  admission,
                  topology,
                  boundedCheck "writer_storage_parked" ((/= Parked) <$> (probe ^. #storageState)),
                  boundedCheck "writer_storage_unavailable" ((/= Unavailable) <$> (probe ^. #storageState)),
                  boundedCheck "clickhouse_query_reachable" (probe ^. #clickhouseReachable),
                  boundedCheck "queue_depth" (pipelineOk "queue_depth"),
                  boundedCheck "writer_flush_stale" (pipelineOk "writer_flush_stale")
                ]
            )
        )
    )

boundedCheck :: Text -> IO Bool -> ProbeCheck
boundedCheck name = withProbeTimeout 750_000 name . safeCheck name . boolCheck name

operational :: ProbeCheck -> ProbeCheck -> ProbeCheck -> Middleware
operational liveCheck readyCheck pipelineCheck inner req respond =
  case pathInfo req of
    ["health", "live"] -> probes req respond
    ["health", "ready"] -> probes req respond
    ["health", "pipeline"] -> probes req respond
    _ -> inner req respond
  where
    probes = pipelineProbeApplication liveCheck readyCheck pipelineCheck

-- | Serve the operational Prometheus scrape without adding it to the public
-- Servant API or OpenAPI document. This middleware sits outside the EP-14
-- ingest stack, so CORS and body limits remain scoped to ingestion.
internalMetrics :: Bool -> Middleware
internalMetrics enabled inner req respond =
  case pathInfo req of
    ["internal", "metrics"]
      | enabled -> do
          body <- Prometheus.exportMetricsAsText
          respond
            ( responseLBS
                status200
                [(hContentType, "text/plain; version=0.0.4")]
                body
            )
      | otherwise ->
          respond (responseLBS status404 [(hContentType, "text/plain")] "Not Found")
    _ -> inner req respond

-- | Apply browser CORS policy to the /v1 ingestion and public-schema family.
-- Metrics and operational endpoints remain same-origin. Auth headers are
-- pre-authorized for EP-15 so browser SDKs do not need another contract change.
ingestCors :: Maybe [Text] -> Middleware
ingestCors allowedOrigins inner req respond =
  case pathInfo req of
    "v1" : _ -> Cors.cors (const (Just policy)) inner req respond
    _ -> inner req respond
  where
    policy =
      Cors.simpleCorsResourcePolicy
        { Cors.corsOrigins =
            (\origins -> (Text.Encoding.encodeUtf8 <$> origins, False)) <$> allowedOrigins,
          Cors.corsMethods = ["GET", "POST"],
          Cors.corsRequestHeaders = ["Content-Type", "X-Api-Key", "Authorization"],
          Cors.corsExposedHeaders = Just ["Retry-After"],
          Cors.corsMaxAge = Just 3600
        }

-- | Analysis envelopes retain the default 5 MiB transport bound even when an
-- operator lowers the ingest limit. The compact document has its own 32 KiB bound.
requestBodyLimits :: Int -> Middleware
requestBodyLimits ingestLimit inner request respond =
  bodySizeLimit selected inner request respond
  where
    selected = case pathInfo request of
      "analyses" : _ -> 5_242_880
      _ -> ingestLimit

-- | Bound request bodies before Servant parses them. CORS wraps this
-- middleware in 'kansokuApp', so browser callers can read the JSON 413.
bodySizeLimit :: Int -> Middleware
bodySizeLimit maxBytes =
  SizeLimit.requestSizeLimitMiddleware
    ( SizeLimit.setOnLengthExceeded
        (\_maxLength _inner _request respond -> respond (payloadTooLarge maxBytes))
        ( SizeLimit.setMaxLengthForRequest
            (\_request -> pure (Just (fromIntegral maxBytes)))
            SizeLimit.defaultRequestSizeLimitSettings
        )
    )

payloadTooLarge :: Int -> Response
payloadTooLarge maxBytes =
  responseLBS
    status413
    [(hContentType, "application/problem+json")]
    ( Aeson.encode
        ( tooLarge
            "payload_too_large"
            ("request body exceeds the " <> Text.pack (show maxBytes) <> "-byte limit")
        )
    )

-- | Operational/meta routes stay at WAI level; all analytics routes delegate
-- to the one Servant application. Taking the inner app keeps this wrapper
-- testable without database connections.
waiWrapper :: Middleware
waiWrapper inner req respond =
  case pathInfo req of
    ["openapi.json"] ->
      respond (responseLBS status200 [(hContentType, "application/json")] (Aeson.encode kansokuOpenApi))
    _ ->
      inner req respond

-- | Make Servant's parser and routing rejections use the typed problem contract.
envelopeFormatters :: ErrorFormatters
envelopeFormatters =
  defaultErrorFormatters
    { bodyParserErrorFormatter = malformed,
      urlParseErrorFormatter = malformed,
      headerParseErrorFormatter = malformed,
      notFoundErrorFormatter = const unknownPath
    }
  where
    malformed :: ErrorFormatter
    malformed _typeRep _request detail =
      envelopeError err400 (badRequest "malformed_request" (Text.pack detail))

    unknownPath =
      envelopeError err404 (Response.notFound "not_found" "no such endpoint")

envelopeError :: ServerError -> ProblemDetails -> ServerError
envelopeError err envelope =
  err
    { errBody = Aeson.encode envelope,
      errHeaders = [(hContentType, "application/problem+json")]
    }

-- | Fill only empty framework rejections; never consume a streaming body.
-- This boundary is inside CORS so browser clients can read every failure.
problemBoundary :: Middleware
problemBoundary inner req respond =
  catchSynchronous (inner req (respond . frameworkProblem)) handle
  where
    handle err = do
      runEff . runLogStderr $ logError ("HTTP request failed: " <> Text.pack (show err))
      respond
        ( responseLBS
            status500
            [(hContentType, "application/problem+json")]
            (Aeson.encode (Response.problem 500 "internal_error" "an unexpected error occurred"))
        )
    frameworkProblem response =
      case response of
        Wai.ResponseBuilder status headers builder
          | Just code <-
              lookup
                (statusCode status)
                [(405, "method_not_allowed"), (406, "not_acceptable"), (415, "unsupported_media_type")],
            LBS.null (toLazyByteString builder) ->
              responseLBS
                status
                ((hContentType, "application/problem+json") : filter ((/= hContentType) . fst) headers)
                (Aeson.encode (Response.problem (statusCode status) code "the request is not supported by this endpoint"))
        _ -> response

-- | Check that PostgreSQL and pgmq answer one inexpensive metrics query.
pgmqReady :: Pool.Pool -> QueueName -> IO (Either Text ())
pgmqReady pool queueName = do
  result <-
    runEff $
      Error.runErrorNoCallStack @PgmqRuntimeError $
        runPgmq pool $
          queueMetrics queueName
  pure $ case result of
    Left err -> Left (Text.pack (show err))
    Right _metrics -> Right ()

-- | Read the configured port, log a startup line, and run Warp. This blocks.
startServer :: (IOE :> es, Reader Config :> es, Log :> es) => IO () -> Application -> Eff es ()
startServer shutdown app = do
  port <- asks @Config (^. #serverPort)
  logInfo ("kansoku-server listening on port " <> Text.pack (show port) <> " (GET /health/live, GET /health/ready, GET /health/pipeline, GET /internal/metrics, GET /openapi.json, GET /v1/schemas, POST /v1/events, POST /v1/batch, POST /v1/beacon, GET /metrics/*)")
  liftIO $ do
    listener <- newEmptyMVar
    let settings =
          Warp.setInstallShutdownHandler (putMVar listener) $
            Warp.setGracefulShutdownTimeout (Just 30) $
              Warp.setPort port Warp.defaultSettings
    withAsync (shutdown >> takeMVar listener >>= id) $ \_ -> Warp.runSettings settings app
