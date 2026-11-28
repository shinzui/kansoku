-- | Stable, serializable publication of the in-source event registry.
module Kansoku.Event.Contract
  ( ContractProperty (..),
    EventVersions (..),
    SchemaCatalog (..),
    VersionedEventSchema (..),
    propertyTypeText,
    schemaCatalog,
  )
where

import Data.Aeson.Types (Options (..))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Kansoku.Event.Registry
import Kansoku.Event.Types (EventName (..), allowedIdentifierKindNames)
import Kansoku.Prelude

data ContractProperty = ContractProperty
  { name :: !Text,
    propertyType :: !Text,
    required :: !Bool,
    validationPattern :: !(Maybe Text),
    description :: !(Maybe Text),
    minimum :: !(Maybe Int),
    maximum :: !(Maybe Int),
    minLength :: !(Maybe Int),
    maxLength :: !(Maybe Int),
    multipleOf :: !(Maybe Int),
    allowedValues :: !(Maybe [Text])
  }
  deriving stock (Generic, Eq, Show)

data VersionedEventSchema = VersionedEventSchema
  { version :: !Int,
    note :: !Text,
    additionalProperties :: !(Maybe Bool),
    properties :: ![ContractProperty]
  }
  deriving stock (Generic, Eq, Show)

instance ToJSON VersionedEventSchema where
  toJSON = genericToJSON defaultOptions {omitNothingFields = True}

instance FromJSON VersionedEventSchema

newtype EventVersions = EventVersions
  { versions :: NonEmpty VersionedEventSchema
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (FromJSON, ToJSON)

data SchemaCatalog = SchemaCatalog
  { catalogVersion :: !Int,
    service :: !Text,
    identifierKinds :: ![Text],
    events :: !(Map Text EventVersions)
  }
  deriving stock (Generic, Eq, Show)
  deriving anyclass (FromJSON, ToJSON)

contractPropertyOptions :: Options
contractPropertyOptions =
  defaultOptions
    { omitNothingFields = True,
      fieldLabelModifier = \case
        "propertyType" -> "type"
        "validationPattern" -> "pattern"
        "allowedValues" -> "enum"
        field -> field
    }

instance ToJSON ContractProperty where
  toJSON = genericToJSON contractPropertyOptions

instance FromJSON ContractProperty where
  parseJSON = genericParseJSON contractPropertyOptions

propertyTypeText :: PropertyType -> Text
propertyTypeText = \case
  PTString -> "string"
  PTNumber -> "number"
  PTBool -> "bool"
  PTObject -> "object"
  PTArray -> "array"
  PTAny -> "any"

schemaCatalog :: EventRegistry -> SchemaCatalog
schemaCatalog (EventRegistry registry) =
  SchemaCatalog
    { catalogVersion = 6,
      service = "kansoku",
      identifierKinds = allowedIdentifierKindNames,
      events =
        Map.fromList
          [ (unEventName eventName, EventVersions (toContractSchema <$> schemas))
          | (eventName, schemas) <- Map.toAscList registry
          ]
    }

toContractSchema :: EventSchema -> VersionedEventSchema
toContractSchema EventSchema {eventName, version, note, properties} =
  VersionedEventSchema
    { version = version,
      note = note,
      additionalProperties = if isMcpAnalyticsEvent eventName then Just False else Nothing,
      properties = toContractProperty <$> properties
    }

toContractProperty :: PropertySpec -> ContractProperty
toContractProperty PropertySpec {name, propertyType, required, validationPattern, description} =
  ContractProperty
    { name = name,
      propertyType = propertyTypeText propertyType,
      required = required,
      validationPattern = case validationPattern of
        Just rule@SqlNamePattern -> Just (propertyPatternText rule)
        Just rule@WebVitalMetricPattern -> Just (propertyPatternText rule)
        Just rule@McpLabelPattern -> Just (propertyPatternText rule)
        _ -> Nothing,
      description = description,
      minimum = case validationPattern of
        Just NonNegativeNumberPattern -> Just 0
        Just NonNegativeIntegerPattern -> Just 0
        Just (NonNegativeNumberAtMost _) -> Just 0
        Just (NonNegativeIntegerAtMost _) -> Just 0
        _ -> Nothing,
      maximum = case validationPattern of
        Just (NonNegativeNumberAtMost limit) -> Just limit
        Just (NonNegativeIntegerAtMost limit) -> Just limit
        _ -> Nothing,
      minLength = case validationPattern of
        Just NonEmptyStringPattern -> Just 1
        Just (BoundedStringPattern _) -> Just 1
        Just McpLabelPattern -> Just 1
        _ -> Nothing,
      maxLength = case validationPattern of
        Just (BoundedStringPattern limit) -> Just limit
        Just McpLabelPattern -> Just 128
        _ -> Nothing,
      multipleOf = case validationPattern of
        Just NonNegativeIntegerPattern -> Just 1
        Just (NonNegativeIntegerAtMost _) -> Just 1
        _ -> Nothing,
      allowedValues = case validationPattern of
        Just (EnumPattern values) -> Just values
        _ -> Nothing
    }
