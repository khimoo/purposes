module Main (main) where

import Control.Monad (when)
import Data.List (intercalate, isPrefixOf)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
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
      (paths, named, mapping, query) <- either die pure (parseArguments arguments)
      collected <- checked (readSources paths)
      given <- traverse (\(name, file) -> checked (readSource name file)) named
      project <- either (die . show) pure (loadProject (collected ++ given))
      grounded <- either (die . show) pure (ground mapping (projectRules project) query)
      putStrLn (jsonReport project query grounded)
  where
    checked action = action >>= either (die . show) pure
    ground = maybe instantiate instantiateWith

usage :: String
usage = intercalate "\n"
  [ "usage: purposes [--props PATH]... [--source NAME FILE]... [PATH] ROOT..."
  , "                [--candidate CALL]... [--have FACT]... [--prefixes JSON]"
  , "Without --props or --source, the first argument is the PATH."
  , "--props PATH       read the file PATH, or every .dsl file below the directory PATH"
  , "--source NAME FILE read FILE as the source NAME, reported exactly as given"
  , "--have FACT        assume a fact about a concrete option path"
  , "--prefixes JSON    replace the first component of each option path, such as"
  , "                   {\"hm\":[\"home-manager\",\"users\",\"alice\"],\"system\":[]}"
  ]

data Arguments = Arguments
  { argumentPaths :: [FilePath]
  , argumentNamed :: [(FilePath, FilePath)]
  , argumentRest :: [String]
  , argumentPrefixes :: Maybe Prefixes
  , argumentQuery :: Query
  }

parseArguments :: [String] -> Either String ([FilePath], [(FilePath, FilePath)], Maybe Prefixes, Query)
parseArguments arguments = do
  parsed <- go arguments (Arguments [] [] [] Nothing (Query [] [] mempty))
  (paths, roots) <- case (reverse (argumentPaths parsed), argumentNamed parsed, reverse (argumentRest parsed)) of
    ([], [], path : rest) -> Right ([path], rest)
    ([], [], []) -> Left usage
    (paths, _, rest) -> Right (paths, rest)
  calls <- traverse (fromArgument "root" parseCall) roots
  let query = argumentQuery parsed
  when (null calls && null (queryCandidates query)) (Left usage)
  pure (paths, reverse (argumentNamed parsed), argumentPrefixes parsed, query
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
    go ("--prefixes" : input : rest) parsed = do
      when (isJust (argumentPrefixes parsed)) (Left "--prefixes: given twice")
      mapping <- either (Left . ("--prefixes: " ++)) Right (parsePrefixes (Text.pack input))
      go rest parsed { argumentPrefixes = Just mapping }
    go (input : rest) parsed
      | "--" `isPrefixOf` input = Left usage
      | otherwise = go rest parsed { argumentRest = input : argumentRest parsed }

parsePrefixes :: Text.Text -> Either String Prefixes
parsePrefixes input = case parseJson input of
  Right (Object members) -> prefixes . Map.fromList <$> traverse entry members
  _ -> Left expected
  where
    expected = "expected a JSON object from path components to lists of strings"
    entry (key, Array items) = (,) <$> name (Text.pack key) <*> traverse component items
    entry _ = Left expected
    component (Literal (Text text)) = Right (Text.pack text)
    component _ = Left expected
    name key = case parseName key of
      Right parsed | nameText parsed == key -> Right parsed
      _ -> Left (show key ++ " is not a path component")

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
  ]
  where
    connection = relation grounded
    roots = rootPurposes grounded
    leaves = lower connection roots
    have = queryHave query
    calls = jsonArray jsonCall . Set.toAscList . purposeCalls

jsonNode :: Validated -> (Call Value, Node) -> String
jsonNode rules (call@(Call name _), node) = jsonObject
  [ ("call", jsonCall call)
  , ("location", maybe "null" jsonLocation (ruleLocation rules name))
  , ("calls", jsonArray jsonCall (nodeCalls node))
  , ("direct", jsonLeaves (nodeFacts node))
  , ("leaves", jsonLeaves (nodeLeaves node))
  ]
