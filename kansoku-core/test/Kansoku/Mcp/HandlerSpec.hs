module Kansoku.Mcp.HandlerSpec (spec) where

import Data.Either (isLeft)
import Data.UUID qualified as UUID
import Kansoku.Api.Response qualified as Response
import Kansoku.Auth.Types (ApiKeyId (..), AuthenticatedPrincipal (..), CredentialKind (..), MetricsPrincipal (..))
import Kansoku.Cohort.Api (PageResult (..))
import Kansoku.Event (AccountId (..))
import Kansoku.Mcp.Api qualified as Api
import Kansoku.Mcp.Handler (mcpServer)
import Kansoku.Mcp.Query qualified as Query
import Kansoku.Mcp.Types
import Kansoku.Mcp.Validation
import Relay.Pagination qualified as R
import Relay.Pagination.Hasql qualified as R
import Servant (runHandler)
import Test.Hspec

spec :: Spec
spec = describe "MCP analytics request bounds" $ do
  let lo = read "2026-11-28"
      hi = read "2026-11-29"
      account = AccountId "unit"
      range = Query.McpRange account lo hi (Just "Doc.Server")
      api = mcpServer (error "query pool must not be forced by MCP validation")
      principal = MetricsPrincipal (AuthenticatedPrincipal (ApiKeyId UUID.nil) ServiceToken account)
  it "accepts a one-day UTC window and rejects bad ranges or labels" $ do
    validateRange lo hi (Just "Doc.Server") `shouldBe` Right ()
    validateRange lo lo Nothing `shouldSatisfy` isLeft
    validateRange lo (read "2028-01-01") Nothing `shouldSatisfy` isLeft
    validateRange lo hi (Just "invalid label") `shouldSatisfy` isLeft
  it "rejects a tool selection for explicit capability gaps without querying storage" $ do
    result <- runHandler (Api.breakdown api principal lo hi Nothing ByCapabilityTag (Just "search"))
    case result of
      Right (Response.KansokuBadRequest problem) -> Response.code problem `shouldBe` "invalid_mcp_query"
      _ -> expectationFailure "invalid breakdown reached the query pool"
  it "rejects a malformed session before querying storage" $ do
    result <- runHandler (Api.sessionEvents api "malformed" principal lo hi "Doc.Server" (R.PageRequest 1 R.Forward Nothing))
    case result of
      Right (PageBad _) -> pure ()
      _ -> expectationFailure "malformed session reached the query pool"
  it "binds generated cursor keys to the dates, account and server selection" $ do
    let sort = Query.sessionSort range
        row = McpSession "Doc.Server" "ecbf02da-2465-4034-bd1a-f5012e12df12" "first" "last" 1 0
        connection = R.mkConnection sort (R.PageRequest 1 R.Forward Nothing) [row]
    case R.edges connection of
      [R.Edge {cursor}] -> do
        let page = R.PageRequest 1 R.Forward (Just cursor)
        Query.scopedCursor range Nothing sort page `shouldBe` Right (Just ["last", "Doc.Server", "ecbf02da-2465-4034-bd1a-f5012e12df12"])
        Query.scopedCursor (Query.McpRange account lo hi Nothing) Nothing sort page `shouldSatisfy` isLeft
        Query.scopedCursor (Query.McpRange (AccountId "other") lo hi (Just "Doc.Server")) Nothing sort page `shouldSatisfy` isLeft
      _ -> expectationFailure "expected one cursor"
