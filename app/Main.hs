module Main (main) where

import Control.Monad (when)
import Data.Char (ord)
import Data.List (intercalate, isPrefixOf)
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import Numeric (showHex)
import Purposes
import System.Environment (getArgs)
import System.Exit (die)
import System.IO.Error (tryIOError)

main :: IO ()
main = do
  arguments <- getArgs
  case arguments of
    ["--help"] -> putStrLn usage
    file : queryArguments -> do
      query <- either die pure (parseQuery queryArguments)
      source <- tryIOError (Text.readFile file) >>= either (die . show) pure
      parsed <- either (\err -> die (file ++ ": " ++ show err)) pure (parse source)
      validated <- either (die . show) pure (validate parsed)
      grounded <- either (die . show) pure (instantiate validated query)
      putStrLn (jsonReport query grounded)
    [] -> die usage

usage :: String
usage = "usage: purposes FILE ROOT... [--candidate CALL]... [--have FACT]..."

parseQuery :: [String] -> Either String Query
parseQuery arguments = do
  query <- go arguments (Query [] [] mempty)
  when (null (queryRoots query) && null (queryCandidates query)) (Left usage)
  pure query
    { queryRoots = reverse (queryRoots query)
    , queryCandidates = reverse (queryCandidates query)
    }
  where
    fromArgument label parser input =
      either (\err -> Left (label ++ ": " ++ show err)) Right (parser (Text.pack input))

    go [] query = Right query
    go ("--candidate" : input : rest) query = do
      call <- fromArgument "--candidate" parseCall input
      go rest query { queryCandidates = call : queryCandidates query }
    go ("--have" : input : rest) query = do
      fact <- fromArgument "--have" parseFact input
      go rest query { queryHave = requirement fact <> queryHave query }
    go (input : rest) query
      | "--" `isPrefixOf` input = Left usage
      | otherwise = do
          call <- fromArgument "root" parseCall input
          go rest query { queryRoots = call : queryRoots query }

jsonReport :: Query -> Grounded -> String
jsonReport query grounded = jsonObject
  [ ("roots", jsonArray jsonCall (queryRoots query))
  , ("candidates", jsonArray jsonCall (queryCandidates query))
  , ("forward", jsonLeaves leaves)
  , ("satisfied", calls (upper connection have))
  , ("closure", calls (closure connection roots))
  , ("interior", jsonLeaves (interior connection have))
  , ("conflicts", jsonArray jsonConflict (conflictDetails leaves))
  , ("nodes", jsonArray jsonNode (Map.toAscList (groundedNodes grounded)))
  ]
  where
    connection = relation grounded
    roots = rootPurposes grounded
    leaves = lower connection roots
    have = queryHave query
    calls = jsonArray jsonCall . Set.toAscList . purposeCalls

jsonString :: String -> String
jsonString value = "\"" ++ concatMap escape value ++ "\""
  where
    escape '"' = "\\\""
    escape '\\' = "\\\\"
    escape char
      | ord char < 32 || (ord char >= 0xD800 && ord char <= 0xDFFF) =
          let hex = showHex (ord char) ""
          in "\\u" ++ replicate (4 - length hex) '0' ++ hex
      | otherwise = [char]

jsonArray :: (a -> String) -> [a] -> String
jsonArray render values = "[" ++ intercalate "," (map render values) ++ "]"

jsonObject :: [(String, String)] -> String
jsonObject fields =
  "{" ++ intercalate "," [jsonString key ++ ":" ++ value | (key, value) <- fields] ++ "}"

jsonValue :: Value -> String
jsonValue (Text value) = jsonString value
jsonValue (Number value) = show value
jsonValue (Boolean value) = if value then "true" else "false"
jsonValue (Package reference) = jsonObject [("ref", jsonPath reference)]
jsonValue (List items) = jsonArray jsonValue items

jsonPath :: Path -> String
jsonPath = jsonString . Text.unpack . pathText

jsonCall :: Call Value -> String
jsonCall (Call name arguments) =
  jsonObject [("name", jsonString (Text.unpack (nameText name))), ("args", jsonArray jsonValue arguments)]

jsonLeaves :: Requirements -> String
jsonLeaves requirements = jsonObject
  [ ("facts", jsonArray id (mapMaybe field (requirementFacts requirements)))
  , ("assumptions", jsonArray jsonValue (Set.toAscList (requirementAssumptions requirements)))
  ]
  where
    field (Assign path value) = Just (render "set" path value)
    field (Member path value) = Just (render "member" path value)
    field (Assume _) = Nothing
    render operation path value = jsonObject
      [("op", jsonString operation), ("path", jsonPath path), ("value", jsonValue value)]

jsonConflict :: Conflict -> String
jsonConflict conflict = jsonObject $
  [ ("path", jsonPath (conflictPath conflict))
  , ("values", literals (conflictValues conflict))
  ]
  ++ [("missing", literals missing) | not (Set.null missing)]
  where
    missing = conflictMissing conflict
    literals = jsonArray (jsonString . literal) . Set.toAscList
    literal (Package reference) = Text.unpack (pathText reference)
    literal (List items) = "[" ++ intercalate "," (map literal items) ++ "]"
    literal value = jsonValue value

jsonNode :: (Call Value, Node) -> String
jsonNode (call, node) = jsonObject
  [ ("call", jsonCall call)
  , ("calls", jsonArray jsonCall (nodeCalls node))
  , ("direct", jsonLeaves (nodeFacts node))
  , ("leaves", jsonLeaves (nodeLeaves node))
  ]
