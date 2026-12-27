module Kansoku.EventSpec (spec, storageShapes) where

import Control.Monad (filterM)
import Data.Aeson (Value, decode, eitherDecode, encode)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (parseEither, withObject, (.:))
import Data.ByteString.Lazy.Char8 qualified as LBS8
import Data.Either (isRight)
import Data.Foldable (forM_, traverse_)
import Data.Generics.Labels ()
import Data.List (isInfixOf)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Kansoku.ClickHouse.EventRow (eventRowFromEvent, eventRowFromQueuedEvent)
import Kansoku.Event
import Kansoku.Ingest.QueuedEvent (QueuedEvent, legacyQueuedEvent)
import Kansoku.Metrics.Query.Validate (mkSqlName)
import Kansoku.Prelude
import System.Directory (doesFileExist)
import Test.Hspec

spec :: Spec
spec = describe "Kansoku.Event" $ do
  describe "storage JSON shapes" $ do
    shapes <- runIO storageShapes
    forM_ shapes $ \(name, compatible, object) ->
      it ("validates properties and context: " <> name) $ do
        let event = expectedSample & #eventName .~ EventName "custom" & #properties .~ object & #context .~ object
        if compatible
          then validateEvent event `shouldBe` Right event
          else validateEvent event `shouldBe` Left [IncompatibleJsonPaths "properties", IncompatibleJsonPaths "context"]
    it "bounds errors without disclosing producer keys or values" $ do
      let huge = Text.replicate 10000 "secret"
          object = KeyMap.fromList [("a.b", Aeson.String huge), ("a", Aeson.object ["b" Aeson..= huge])]
          event = expectedSample & #eventName .~ EventName "custom" & #properties .~ object
      case validateEvent event of
        Left errors -> do
          fmap validationReason errors `shouldBe` ["incompatible_json_paths"]
          length (show (fmap renderValidationError errors)) `shouldSatisfy` (< 200)
          all (not . declaredSchemaError) errors `shouldBe` True
        Right _ -> expectationFailure "incompatible JSON admitted"
  describe "AnalyticsEvent JSON codec" $ do
    it "round-trips the sample event (decode then encode equals original JSON)" $ do
      case eitherDecode sampleJson of
        Left err -> expectationFailure ("decode failed: " <> err)
        Right ev -> do
          ev `shouldBe` expectedSample
          decode (encode ev) `shouldBe` (decode sampleJson :: Maybe Value)

    it "rejects an unknown source value" $ do
      (eitherDecode badSourceJson :: Either String AnalyticsEvent)
        `shouldSatisfy` isLeftContaining "unknown event source"

    it "round-trips identifier maps and keeps the field optional" $ do
      let withIdentifiers =
            expectedSample
              & #identifiers
              ?~ Map.fromList
                [ ("fingerprint", "fp-1"),
                  ("email_sha256", "ab12")
                ]
      decode (encode withIdentifiers) `shouldBe` Just withIdentifiers
      expectedSample ^. #identifiers `shouldBe` Nothing

    it "omits a versionless schemaVersion and round-trips an explicit version" $ do
      case Aeson.toJSON expectedSample of
        Aeson.Object object -> KeyMap.member "schemaVersion" object `shouldBe` False
        _ -> expectationFailure "AnalyticsEvent did not encode as an object"
      let pinned = expectedSample & #schemaVersion ?~ 1
      decode (encode pinned) `shouldBe` Just pinned

  describe "governed SDK events" $ do
    let at = read "2026-10-15 12:00:00 UTC"
        validAlias = aliasEvent (EventId "alias") Web at at (Just (AnonymousId "anon")) (Just (UserId "user")) mempty
    it "fills and reserves alias properties from top-level identifiers" $ do
      validateEvent validAlias `shouldBe` Right validAlias
      validateEvent (validAlias & #properties .~ KeyMap.fromList [("previousId", "wrong"), ("newId", "user")]) `shouldSatisfy` isLeft
      validateEvent (aliasEvent (EventId "alias") Web at at (Just (AnonymousId "")) (Just (UserId "user")) mempty) `shouldSatisfy` isLeft
    it "requires organization context for group" $ do
      validateEvent (groupEvent (EventId "group") Web at at Nothing Nothing mempty) `shouldSatisfy` isLeft
      let validGroup = groupEvent (EventId "group") Web at at Nothing (Just (OrganizationId "org")) mempty
      validateEvent validGroup `shouldBe` Right validGroup
    it "requires nonnegative numeric page duration" $ do
      let page value = baseEvent (EventId "leave") (EventName "page_leave") Web at at & #properties .~ KeyMap.singleton "durationMs" value
      validateEvent (page (Aeson.Number 0)) `shouldBe` Right (page (Aeson.Number 0))
      validateEvent (page (Aeson.Number (-1))) `shouldSatisfy` isLeft
      validateEvent (page (Aeson.String "100")) `shouldSatisfy` isLeft

  describe "MCP analytics" $ do
    let timestamp = read "2026-11-26 12:00:00 UTC"
        observation name props =
          baseEvent (EventId "488db263-b0db-41bd-8395-d8f315b18a40") (EventName name) Agent timestamp timestamp
            & #sourceService
            ?~ "Docs-v1"
            & #properties
            .~ KeyMap.fromList props
        call = observation "mcp_tool_call" [("toolName", "Search.docs"), ("durationMs", Aeson.Number 0.25), ("outcome", "success")]
        toolCount value = observation "mcp_tools_list" [("toolCount", Aeson.Number value)]
    it "accepts bounded fractional durations and integer discovery counts" $ do
      validateEvent call `shouldBe` Right call
      forM_ [0, 65535] $ \count -> validateEvent (toolCount count) `shouldBe` Right (toolCount count)
      forM_ [-1, 0.5, 65536] $ \count -> validateEvent (toolCount count) `shouldSatisfy` isLeft
    it "rejects nonterminal outcomes, attempted names, invalid labels and success with errorKind" $ do
      forM_
        [ call & #properties %~ KeyMap.insert "outcome" "input_required",
          call & #properties %~ KeyMap.insert "errorKind" "timeout",
          call & #sourceService ?~ "non ASCII",
          call & #sessionId ?~ SessionId "transport-session",
          observation "mcp_unknown_tool" [("toolName", "attempted")],
          observation "mcp_missing_capability" []
        ]
        $ \invalid ->
          validateEvent invalid `shouldSatisfy` isLeft
    it "treats old wrappers as ineligible and checks a marked fact again at write time" $ do
      let legacy = legacyQueuedEvent call
          old =
            Aeson.object
              [ "queueVersion" Aeson..= (2 :: Int),
                "event" Aeson..= call,
                "enrichment" Aeson..= (legacy ^. #enrichment),
                "traitsEligible" Aeson..= True,
                "mcpAnalyticsEligible" Aeson..= True
              ]
          marked = legacy & #mcpAnalyticsEligible .~ True
      case Aeson.fromJSON old of
        Aeson.Error err -> expectationFailure err
        Aeson.Success (decoded :: QueuedEvent) -> do
          decoded ^. #mcpAnalyticsEligible `shouldBe` False
          decoded ^. #traitsEligible `shouldBe` True
      eventRowFromQueuedEvent marked ^. #mcp_analytics_valid `shouldBe` True
      eventRowFromQueuedEvent (marked & #event . #source .~ Service) ^. #mcp_analytics_valid `shouldBe` False
      eventRowFromEvent call ^. #mcp_analytics_valid `shouldBe` False

  describe "client error and web vital contracts" $ do
    let make name props = expectedSample & #eventName .~ EventName name & #properties .~ KeyMap.fromList props
        errorProps = [("message", Aeson.String "Cannot read property"), ("type", Aeson.String "TypeError"), ("handled", Aeson.Bool False)]
        vitalProps = [("metric", Aeson.String "LCP"), ("value", Aeson.Number 0)]
        replace key value props = (key, value) : filter ((/= key) . fst) props
    it "accepts both handled states and Unicode code-point length boundaries" $ do
      forM_ [False, True] $ \handled -> do
        let ev = make "client_error" (replace "handled" (Aeson.Bool handled) errorProps)
        validateEvent ev `shouldBe` Right ev
      forM_ [("message", 256), ("type", 128)] $ \(key, limit) ->
        forM_ ["a", "é", "😀"] $ \char -> do
          forM_ [1, limit] $ \size -> do
            let ev = make "client_error" (replace key (Aeson.String (Text.replicate size char)) errorProps)
            validateEvent ev `shouldBe` Right ev
          forM_ [0, limit + 1] $ \size ->
            validateEvent (make "client_error" (replace key (Aeson.String (Text.replicate size char)) errorProps)) `shouldSatisfy` isLeft
    it "requires all error fields with their exact types" $ do
      forM_ errorProps $ \(key, _) -> do
        validateEvent (make "client_error" (filter ((/= key) . fst) errorProps)) `shouldSatisfy` isLeft
        forM_ [Aeson.Null, Aeson.Number 1, Aeson.object []] $ \wrong ->
          validateEvent (make "client_error" (replace key wrong errorProps)) `shouldSatisfy` isLeft
      validateEvent (make "client_error" (replace "handled" (Aeson.String "false") errorProps)) `shouldSatisfy` isLeft
      validateEvent (make "client_error" (replace "message" (Aeson.Bool False) errorProps)) `shouldSatisfy` isLeft
      validateEvent (make "client_error" (replace "type" (Aeson.Bool True) errorProps)) `shouldSatisfy` isLeft
    it "accepts all vital names, zero, fractions, and CLS above one" $ do
      forM_ ["LCP", "INP", "CLS", "FCP", "TTFB"] $ \metric ->
        forM_ [0, 0.03, 1.5] $ \value -> do
          let ev = make "web_vital" [("metric", Aeson.String metric), ("value", Aeson.Number value)]
          validateEvent ev `shouldBe` Right ev
    it "rejects invalid vital names and missing or mistyped fields" $ do
      forM_ ["", "lcp", "FID", "XLCP", "LCPX", "LCP\n"] $ \metric ->
        validateEvent (make "web_vital" (replace "metric" (Aeson.String metric) vitalProps)) `shouldSatisfy` isLeft
      forM_ [Aeson.Number (-1), Aeson.Null, Aeson.String "1", Aeson.Bool False] $ \value ->
        validateEvent (make "web_vital" (replace "value" value vitalProps)) `shouldSatisfy` isLeft
      forM_ vitalProps $ \(key, _) -> do
        validateEvent (make "web_vital" (filter ((/= key) . fst) vitalProps)) `shouldSatisfy` isLeft
        validateEvent (make "web_vital" (replace key (Aeson.object []) vitalProps)) `shouldSatisfy` isLeft
      validateEvent (make "web_vital" (replace "metric" Aeson.Null vitalProps)) `shouldSatisfy` isLeft
    it "preserves version and permissive-extra-property behavior" $ do
      forM_ [("client_error", errorProps), ("web_vital", vitalProps)] $ \(name, props) -> do
        let ev = make name (("extra", Aeson.object []) : props)
        validateEvent ev `shouldBe` Right ev
        validateEvent (ev & #schemaVersion ?~ 1) `shouldSatisfy` isRight
        validateEvent (ev & #schemaVersion ?~ 2) `shouldSatisfy` hasError (UnknownSchemaVersion (EventName name) 2 [1])

  describe "schema registry" $ do
    it "finds seeded versions and reports them in ascending order" $ do
      lookupSchemaVersion (EventName "page_view") 1 defaultRegistry `shouldSatisfy` isJust
      latestSchema (EventName "page_view") defaultRegistry
        `shouldBe` lookupSchemaVersion (EventName "page_view") 2 defaultRegistry
      knownVersions (EventName "page_view") defaultRegistry `shouldBe` [1, 2]

    it "returns Nothing for an unregistered name" $
      lookupVersions (EventName "no_such_event") defaultRegistry `shouldBe` Nothing

    it "sorts versions and replaces a duplicate name/version idempotently" $ do
      let name = EventName "versioned_test"
          version1 = EventSchema name 1 "v1" []
          version2 = EventSchema name 2 "v2" []
          replacement = EventSchema name 1 "v1 replacement" []
          registry = foldr registerSchema emptyRegistry [replacement, version2, version1]
      knownVersions name registry `shouldBe` [1, 2]
      lookupSchemaVersion name 1 registry `shouldBe` Just replacement

  describe "validation" $ do
    it "accepts a well-formed registered event" $
      validateEvent expectedSample `shouldBe` Right expectedSample

    it "accepts an event pinned to the known version 1" $ do
      let pinned = expectedSample & #schemaVersion ?~ 1
      validateEvent pinned `shouldBe` Right pinned

    it "rejects an unknown version of a registered event and names known versions" $
      validateEvent (expectedSample & #schemaVersion ?~ 3)
        `shouldSatisfy` hasError (UnknownSchemaVersion (EventName "page_view") 3 [1, 2])

    it "rejects schema versions outside the UInt16 persistence range" $ do
      validateEvent (expectedSample & #schemaVersion ?~ 0)
        `shouldSatisfy` hasError (InvalidSchemaVersion 0)
      validateEvent (expectedSample & #schemaVersion ?~ 65536)
        `shouldSatisfy` hasError (InvalidSchemaVersion 65536)

    it "keeps unknown event names permissive when their version is in range" $ do
      let unknown = expectedSample & #eventName .~ EventName "future_event" & #schemaVersion ?~ 7
      validateEvent unknown `shouldBe` Right unknown

    it "defaults persistence to version 1 and preserves an explicit version" $ do
      eventRowFromEvent expectedSample ^. #schema_version `shouldBe` 1
      eventRowFromEvent (expectedSample & #schemaVersion ?~ 7) ^. #schema_version `shouldBe` 7
      eventRowFromEvent (expectedSample & #schemaVersion ?~ 0) ^. #schema_version `shouldBe` 1
      eventRowFromEvent (expectedSample & #schemaVersion ?~ 65536) ^. #schema_version `shouldBe` 65535

    it "rejects an empty eventId" $
      validateEvent (expectedSample & #eventId .~ EventId "")
        `shouldSatisfy` hasError EmptyEventId

    it "rejects receivedAt before occurredAt" $
      validateEvent (swapTimes expectedSample) `shouldSatisfy` isLeft

    it "flags a missing required property for a registered event" $
      validateEvent (expectedSample & #properties .~ KeyMap.empty)
        `shouldSatisfy` hasError (MissingRequiredProperty (EventName "page_view") "url")

    it "enforces the experiment_viewed property contract" $ do
      let valid = experimentEvent (Aeson.String "checkout_v2") (Just (Aeson.String "treatment"))
      validateEvent valid `shouldBe` Right valid
      validateEvent (experimentEvent (Aeson.String "checkout_v2") Nothing)
        `shouldSatisfy` hasError (MissingRequiredProperty (EventName "experiment_viewed") "variant")
      validateEvent (experimentEvent (Aeson.String "checkout_v2") (Just (Aeson.Number 1)))
        `shouldSatisfy` hasError (WrongPropertyType (EventName "experiment_viewed") "variant" PTString)
      validateEvent (experimentEvent (Aeson.String "checkout_v2") (Just (Aeson.String "Treatment!")))
        `shouldSatisfy` hasError (InvalidPropertyValue (EventName "experiment_viewed") "variant" "expected [a-z0-9_.:-]{1,128}")

    it "keeps registry SqlNamePattern acceptance aligned with mkSqlName" $ do
      let accepted = ["checkout_v2", "control", "a", "x.y:z-1", Text.replicate 128 "a"]
          rejected = ["", Text.replicate 129 "a", "Control", "checkout v2", "variant'--", "bad|variant", "bad\nvariant"]
          agrees value =
            isRight (validateEvent (experimentEvent (Aeson.String "checkout_v2") (Just (Aeson.String value))))
              == isRight (mkSqlName value)
      traverse_ (\value -> agrees value `shouldBe` True) (accepted <> rejected)

    it "accepts every declared identifier kind" $ do
      let ids = Map.fromList [(name, "opaque-value") | name <- allowedIdentifierKindNames]
          event = expectedSample & #identifiers ?~ ids
      validateEvent event `shouldBe` Right event

    it "rejects unknown identifier kinds with the allowed vocabulary" $
      validateEvent (expectedSample & #identifiers ?~ Map.singleton "mac_address" "aa:bb")
        `shouldSatisfy` hasError (UnknownIdentifierKind "mac_address" allowedIdentifierKindNames)

    it "rejects empty, oversized, whitespace, and non-ASCII identifier values" $ do
      let ids =
            Map.fromList
              [ ("cookie", ""),
                ("device", Text.replicate 257 "x"),
                ("fingerprint", "contains space"),
                ("email_sha256", "café")
              ]
          result = validateEvent (expectedSample & #identifiers ?~ ids)
      result `shouldSatisfy` hasError (EmptyIdentifierValue "cookie")
      result `shouldSatisfy` hasError (IdentifierValueTooLong "device" 257 256)
      result `shouldSatisfy` hasError (IdentifierValueBadCharset "fingerprint")
      result `shouldSatisfy` hasError (IdentifierValueBadCharset "email_sha256")

sampleJson :: LBS8.ByteString
sampleJson =
  """
  {
    "eventId": "evt_01HZX8N2Qb",
    "eventName": "page_view",
    "source": "web",
    "sourceService": "marketing-site",
    "occurredAt": "2026-07-01T12:00:00Z",
    "receivedAt": "2026-07-01T12:00:01Z",
    "anonymousId": "anon_abc123",
    "userId": "user_42",
    "organizationId": "org_7",
    "accountId": "acct_9",
    "sessionId": "sess_xyz",
    "url": "https://example.com/pricing",
    "referrer": "https://google.com/",
    "utmSource": "google",
    "utmMedium": "cpc",
    "utmCampaign": "launch",
    "utmContent": "hero",
    "utmTerm": "analytics",
    "correlationId": "corr_1",
    "causationId": "cause_1",
    "sourceEventId": "src_evt_1",
    "sourceGlobalPosition": 12345,
    "properties": { "url": "https://example.com/pricing", "title": "Pricing" },
    "context": { "userAgent": "Mozilla/5.0", "ip": "203.0.113.7" }
  }
  """

badSourceJson :: LBS8.ByteString
badSourceJson =
  """
  {
    "eventId": "evt_bad_source",
    "eventName": "page_view",
    "source": "telepathy",
    "occurredAt": "2026-07-01T12:00:00Z",
    "receivedAt": "2026-07-01T12:00:01Z",
    "properties": { "url": "https://example.com/pricing" },
    "context": {}
  }
  """

expectedSample :: AnalyticsEvent
expectedSample =
  AnalyticsEvent
    { eventId = EventId "evt_01HZX8N2Qb",
      eventName = EventName "page_view",
      source = Web,
      sourceService = Just "marketing-site",
      occurredAt = read "2026-07-01 12:00:00 UTC",
      receivedAt = read "2026-07-01 12:00:01 UTC",
      sentAt = Nothing,
      anonymousId = Just (AnonymousId "anon_abc123"),
      userId = Just (UserId "user_42"),
      identifiers = Nothing,
      organizationId = Just (OrganizationId "org_7"),
      accountId = Just (AccountId "acct_9"),
      sessionId = Just (SessionId "sess_xyz"),
      url = Just "https://example.com/pricing",
      referrer = Just "https://google.com/",
      utmSource = Just "google",
      utmMedium = Just "cpc",
      utmCampaign = Just "launch",
      utmContent = Just "hero",
      utmTerm = Just "analytics",
      correlationId = Just (CorrelationId "corr_1"),
      causationId = Just (CausationId "cause_1"),
      sourceEventId = Just (SourceEventId "src_evt_1"),
      sourceGlobalPosition = Just 12345,
      schemaVersion = Nothing,
      properties =
        KeyMap.fromList
          [ ("url", "https://example.com/pricing"),
            ("title", "Pricing")
          ],
      context =
        KeyMap.fromList
          [ ("userAgent", "Mozilla/5.0"),
            ("ip", "203.0.113.7")
          ]
    }

swapTimes :: AnalyticsEvent -> AnalyticsEvent
swapTimes event =
  event
    & #occurredAt
    .~ read "2026-07-01 12:00:01 UTC"
    & #receivedAt
    .~ read "2026-07-01 12:00:00 UTC"

isLeft :: Either a b -> Bool
isLeft (Left _) = True
isLeft _ = False

isLeftContaining :: String -> Either String a -> Bool
isLeftContaining needle (Left err) = needle `isInfixOf` err
isLeftContaining _ (Right _) = False

hasError :: ValidationError -> Either [ValidationError] AnalyticsEvent -> Bool
hasError expected (Left errs) = expected `elem` errs
hasError _ (Right _) = False

experimentEvent :: Aeson.Value -> Maybe Aeson.Value -> AnalyticsEvent
experimentEvent experiment variant =
  baseEvent
    (EventId "evt_experiment")
    (EventName "experiment_viewed")
    Web
    (read "2026-08-01 10:00:00 UTC")
    (read "2026-08-01 10:00:01 UTC")
    & #userId
    .~ Just (UserId "user_experiment")
    & #properties
    .~ KeyMap.fromList
      ([("experiment", experiment)] <> maybe [] (pure . ("variant",)) variant)

-- Shared corpus: the pure validator and real materialized-column insert tests
-- must agree on every case. Missing fixtures fail rather than skip coverage.
storageShapes :: IO [(String, Bool, Aeson.Object)]
storageShapes = do
  candidates <- filterM doesFileExist ["test/fixtures/json-storage-shapes.json", "kansoku-core/test/fixtures/json-storage-shapes.json"]
  path <- case candidates of
    first : _ -> pure first
    [] -> fail "JSON storage shape corpus missing"
  bytes <- LBS8.readFile path
  values <- either fail pure (Aeson.eitherDecode bytes)
  traverse (either fail pure . parseEither (withObject "storage shape" $ \object -> (,,) <$> object .: "name" <*> object .: "compatible" <*> object .: "value")) values
