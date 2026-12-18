module Main (main) where

import Control.Monad (when)
import Data.List (intercalate, isPrefixOf)
import qualified Data.Map.Strict as Map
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
      (paths, named, query) <- either die pure (parseArguments arguments)
      collected <- checked (readSources paths)
      given <- traverse (\(name, file) -> checked (readSource name file)) named
      project <- either (die . show) pure (loadProject (collected ++ given))
      grounded <- either (die . show) pure (instantiate (projectRules project) query)
      putStrLn (jsonReport project query grounded)
  where
    checked action = action >>= either (die . show) pure

usage :: String
usage = intercalate "\n"
  [ "usage: purposes [--props PATH]... [--source NAME FILE]... [PATH] ROOT..."
  , "                [--candidate CALL]... [--have FACT]..."
  , "Without --props or --source, the first argument is the PATH."
  , "--props PATH       read the file PATH, or every .dsl file below the directory PATH"
  , "--source NAME FILE read FILE as the source NAME; unsafe files lie beside NAME"
  ]

data Arguments = Arguments
  { argumentPaths :: [FilePath]
  , argumentNamed :: [(FilePath, FilePath)]
  , argumentRest :: [String]
  , argumentQuery :: Query
  }

parseArguments :: [String] -> Either String ([FilePath], [(FilePath, FilePath)], Query)
parseArguments arguments = do
  parsed <- go arguments (Arguments [] [] [] (Query [] [] mempty))
  (paths, roots) <- case (reverse (argumentPaths parsed), argumentNamed parsed, reverse (argumentRest parsed)) of
    ([], [], path : rest) -> Right ([path], rest)
    ([], [], []) -> Left usage
    (paths, _, rest) -> Right (paths, rest)
  calls <- traverse (fromArgument "root" parseCall) roots
  let query = argumentQuery parsed
  when (null calls && null (queryCandidates query)) (Left usage)
  pure (paths, reverse (argumentNamed parsed), query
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
    go (input : rest) parsed
      | "--" `isPrefixOf` input = Left usage
      | otherwise = go rest parsed { argumentRest = input : argumentRest parsed }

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
