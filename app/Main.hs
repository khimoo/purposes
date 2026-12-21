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
      options <- either die pure (parseArguments arguments)
      let facts = fromMaybe [] (argumentFacts options)
      collected <- checked (readSources (argumentPaths options))
      given <- traverse (\(name, file) -> checked (readSource name file)) (argumentNamed options)
      project <- either (die . show) pure (loadProject facts (collected ++ given))
      grounded <- either (die . show) pure (instantiate (projectRules project) (candidates options))
      putStrLn (jsonReport project options grounded)
  where
    checked action = action >>= either (die . show) pure

usage :: String
usage = intercalate "\n"
  [ "usage: purposes (PATH | [--props PATH]... [--source NAME FILE]...)"
  , "                [--candidate CALL]... [--have REQUIREMENT]... [--facts JSON]"
  , "Selections come from select blocks in the DSL."
  , "--props PATH       read a file, or all .dsl files below a directory"
  , "--source NAME FILE read FILE as the source NAME"
  , "--facts JSON       add a nested object of input facts"
  , "--candidate CALL   include a call in the analysis without selecting it"
  , "--have REQUIREMENT suppose that a concrete setting holds"
  ]

data Options = Options
  { argumentPaths :: [FilePath]
  , argumentNamed :: [(FilePath, FilePath)]
  , argumentFacts :: Maybe [(Call Text.Text, Value)]
  , candidates :: [Call Value]
  , assumptions :: Requirements
  }

parseArguments :: [String] -> Either String Options
parseArguments arguments = go arguments Nothing (Options [] [] Nothing [] mempty)
  where
    fromPath path parsed = case (path, argumentPaths parsed, argumentNamed parsed) of
      (Nothing, [], []) -> Left usage
      (Nothing, _, _) -> Right parsed
      (Just file, [], []) -> Right parsed { argumentPaths = [file] }
      _ -> Left usage

    fromArgument label parser input =
      either (\err -> Left (label ++ ": " ++ show err)) Right (parser (Text.pack input))

    go [] path parsed = fromPath path parsed { candidates = reverse (candidates parsed) }
    go ("--props" : file : rest) path parsed =
      go rest path parsed { argumentPaths = file : argumentPaths parsed }
    go ("--source" : name : file : rest) path parsed =
      go rest path parsed { argumentNamed = (name, file) : argumentNamed parsed }
    go ("--candidate" : input : rest) path parsed = do
      call <- fromArgument "--candidate" parseCall input
      go rest path parsed { candidates = call : candidates parsed }
    go ("--have" : input : rest) path parsed = do
      setting <- fromArgument "--have" parseSetting input
      go rest path parsed { assumptions = requirement setting <> assumptions parsed }
    go ("--facts" : input : rest) path parsed = do
      when (isJust (argumentFacts parsed)) (Left "--facts: given twice")
      facts <- either (Left . ("--facts: " ++)) Right (parseFacts (Text.pack input))
      go rest path parsed { argumentFacts = Just facts }
    go (input : rest) path parsed
      | isPrefixOf "--" input || isJust path = Left usage
      | otherwise = go rest (Just input) parsed

jsonLiteral :: Json -> Maybe Value
jsonLiteral (Literal literal) = Just literal
jsonLiteral (Array items) = List <$> traverse jsonLiteral items
jsonLiteral (Object _) = Nothing

parseFacts :: Text.Text -> Either String [(Call Text.Text, Value)]
parseFacts input = case parseJson input of
  Right (Object fields) -> concat <$> traverse field fields
  _ -> Left "expected a JSON object of facts"
  where
    field (key, json) = case parseName (Text.pack key) of
      Right name | nameText name == Text.pack key -> collect name [] json
      _ -> Left (show key ++ " is not a name")
    collect name args (Object children) =
      concat <$> traverse (\(key, child) -> collect name (Text.pack key : args) child) children
    collect name args json = case jsonLiteral json of
      Just value -> Right [(Call name (reverse args), value)]
      Nothing -> Left "expected a boolean, integer, string or list of these"

jsonReport :: Project -> Options -> Grounded -> String
jsonReport project options grounded = jsonObject
  [ ("sources", jsonArray jsonString (projectSources project))
  , ("roots", jsonArray jsonCall (selectedCalls grounded))
  , ("candidates", jsonArray jsonCall (candidates options))
  , ("forward", jsonRequirements forward)
  , ("satisfied", calls (upper connection have))
  , ("closure", calls (closure connection roots))
  , ("interior", jsonRequirements (interior connection have))
  , ("conflicts", jsonArray jsonConflict (conflicts forward))
  , ("nodes", jsonArray (jsonNode (projectRules project)) (Map.toAscList (groundedNodes grounded)))
  ]
  where
    connection = relation grounded
    roots = rootPurposes grounded
    forward = lower connection roots
    have = assumptions options
    calls = jsonArray jsonCall . Set.toAscList . purposeCalls

jsonNode :: Validated -> (Call Value, Node) -> String
jsonNode rules (call@(Call name _), node) = jsonObject
  [ ("call", jsonCall call)
  , ("location", maybe "null" jsonLocation (ruleLocation rules name))
  , ("calls", jsonArray jsonCall (nodeCalls node))
  , ("direct", jsonRequirements (nodeDirect node))
  , ("transitive", jsonRequirements (nodeTransitive node))
  ]
