module Main (main) where

import Control.Monad (when)
import Data.List (intercalate, isPrefixOf)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust)
import qualified Data.Set as Set
import qualified Data.Text as Text
import Purposes
import Purposes.JSON
import Purposes.Project
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (hSetEncoding, stderr, stdout, utf8)

main :: IO ()
main = do
  mapM_ (`hSetEncoding` utf8) [stdout, stderr]
  arguments <- getArgs
  case arguments of
    ["--help"] -> putStrLn usage
    _ -> do
      (paths, named, bindings, query) <- either die pure (parseArguments arguments)
      collected <- checked (readSources paths)
      given <- traverse (\(name, file) -> checked (readSource name file)) named
      project <- either (die . show) pure (loadProject (collected ++ given))
      grounded <- either (die . show) pure (instantiateWith bindings (projectRules project) query)
      putStrLn (jsonReport project query grounded)
  where
    checked action = action >>= either (die . show) pure

usage :: String
usage = intercalate "\n"
  [ "usage: purposes [--props PATH]... [--source NAME FILE]... [PATH] ROOT..."
  , "                [--candidate CALL]... [--have FACT]... [--args JSON]"
  , "Without --props or --source, the first argument is the PATH."
  , "--props PATH       read the file PATH, or every .dsl file below the directory PATH"
  , "--source NAME FILE read FILE as the source NAME, reported exactly as given"
  , "--have FACT        assume a fact about a concrete option path"
  , "--args JSON        give the named arguments that rules use as @name, such as"
  , "                   {\"user\":\"alice\",\"hm\":{\"path\":[\"home-manager\",\"users\",\"alice\"]}}"
  , "                   a path can start an option path, and {\"path\":[]} is the root"
  ]

data Options = Options
  { argumentPaths :: [FilePath]
  , argumentNamed :: [(FilePath, FilePath)]
  , argumentRest :: [String]
  , argumentBindings :: Maybe Arguments
  , argumentQuery :: Query
  }

parseArguments :: [String] -> Either String ([FilePath], [(FilePath, FilePath)], Arguments, Query)
parseArguments arguments = do
  parsed <- go arguments (Options [] [] [] Nothing (Query [] [] mempty))
  (paths, roots) <- case (reverse (argumentPaths parsed), argumentNamed parsed, reverse (argumentRest parsed)) of
    ([], [], path : rest) -> Right ([path], rest)
    ([], [], []) -> Left usage
    (paths, _, rest) -> Right (paths, rest)
  calls <- traverse (fromArgument "root" parseCall) roots
  let query = argumentQuery parsed
  when (null calls && null (queryCandidates query)) (Left usage)
  pure (paths, reverse (argumentNamed parsed), fromMaybe Map.empty (argumentBindings parsed), query
    { queryRoots = calls
    , queryCandidates = reverse (queryCandidates query)
    })
  where
    fromArgument label parser input =
      either (\err -> Left (label ++ ": " ++ show err)) Right (parser (Text.pack input))

    go [] parsed = Right parsed
    go ("--props" : path : rest) parsed = go rest parsed { argumentPaths = path : argumentPaths parsed }
    go ("--source" : name : file : rest) parsed =
      go rest parsed { argumentNamed = (name, file) : argumentNamed parsed }
    go ("--candidate" : input : rest) parsed = do
      call <- fromArgument "--candidate" parseCall input
      let query = argumentQuery parsed
      go rest parsed { argumentQuery = query { queryCandidates = call : queryCandidates query } }
    go ("--have" : input : rest) parsed = do
      fact <- fromArgument "--have" parseFact input
      let query = argumentQuery parsed
      go rest parsed { argumentQuery = query { queryHave = requirement fact <> queryHave query } }
    go ("--args" : input : rest) parsed = do
      when (isJust (argumentBindings parsed)) (Left "--args: given twice")
      bindings <- either (Left . ("--args: " ++)) Right (parseBindings (Text.pack input))
      go rest parsed { argumentBindings = Just bindings }
    go (input : rest) parsed
      | "--" `isPrefixOf` input = Left usage
      | otherwise = go rest parsed { argumentRest = input : argumentRest parsed }

-- | No error carries a value from the input.
parseBindings :: Text.Text -> Either String Arguments
parseBindings input = case parseJson input of
  Left (line, column) ->
    Left ("malformed or unsupported JSON at line " ++ show line ++ ", column " ++ show column)
  Right (Object members) -> Map.fromList <$> traverse entry members
  Right _ -> Left "expected a JSON object from names to arguments"
  where
    entry (key, json) = (,) <$> name key <*> maybe (Left (key ++ expected)) Right (binding json)
    expected = ": expected a boolean, an integer, a string, a list of these, or {\"path\":[NAME...]}"
    binding (Object [("path", Array items)]) = PathArgument <$> traverse component items
    binding json = ValueArgument <$> value json
    component (Literal (Text text)) | not (null text) = Just (Text.pack text)
    component _ = Nothing
    value (Literal literal) = Just literal
    value (Array items) = List <$> traverse value items
    value (Object _) = Nothing
    name key = case parseName (Text.pack key) of
      Right parsed | nameText parsed == Text.pack key -> Right parsed
      _ -> Left (show key ++ " is not a name")

jsonReport :: Project -> Query -> Grounded -> String
jsonReport project query grounded = jsonObject
  [ ("sources", jsonArray jsonString (projectSources project))
  , ("roots", jsonArray jsonCall (queryRoots query))
  , ("candidates", jsonArray jsonCall (queryCandidates query))
  , ("forward", jsonLeaves leaves)
  , ("satisfied", calls (upper connection have))
  , ("closure", calls (closure connection roots))
  , ("interior", jsonLeaves (interior connection have))
  , ("conflicts", jsonArray jsonConflict (conflictDetails leaves))
  , ("nodes", jsonArray (jsonNode (projectRules project)) (Map.toAscList (groundedNodes grounded)))
  , ("rules", jsonArray rule (ruleNames (projectParsed project)))
  ]
  where
    connection = relation grounded
    roots = rootPurposes grounded
    leaves = lower connection roots
    have = queryHave query
    rule name = jsonObject
      [ ("name", jsonString (Text.unpack (nameText name)))
      , ("required", jsonRequired (ruleRequired (projectRules project) name))
      ]
    calls = jsonArray jsonCall . Set.toAscList . purposeCalls

jsonNode :: Validated -> (Call Value, Node) -> String
jsonNode rules (call@(Call name _), node) = jsonObject
  [ ("call", jsonCall call)
  , ("location", maybe "null" jsonLocation (ruleLocation rules name))
  , ("required", jsonRequired (ruleRequired rules name))
  , ("calls", jsonArray jsonCall (nodeCalls node))
  , ("direct", jsonLeaves (nodeFacts node))
  , ("leaves", jsonLeaves (nodeLeaves node))
  ]
