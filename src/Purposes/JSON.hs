module Purposes.JSON
  ( jsonString, jsonArray, jsonObject, jsonCall, jsonFacts, jsonUnsafe, jsonLeaves, jsonConflict, jsonLocation ) where

import Data.Char (ord)
import Data.List (intercalate)
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set
import qualified Data.Text as Text
import Numeric (showHex)
import Purposes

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
  [ ("facts", jsonFacts requirements)
  , ("assumptions", jsonArray jsonValue (Set.toAscList (requirementAssumptions requirements)))
  , ("unsafe", jsonUnsafe requirements)
  ]

jsonFacts :: Requirements -> String
jsonFacts = jsonArray id . mapMaybe field . requirementFacts
  where
    field (Assign path value) = Just (render "set" path value)
    field (Member path value) = Just (render "member" path value)
    field (Assume _) = Nothing
    field (Unsafe _) = Nothing
    render operation path value = jsonObject
      [("op", jsonString operation), ("path", jsonPath path), ("value", jsonValue value)]

-- | The unsafe file locations, as 'unsafeFileText' spells them, ordered by
-- directory and then name.
jsonUnsafe :: Requirements -> String
jsonUnsafe = jsonArray (jsonString . Text.unpack . unsafeFileText) . Set.toAscList . requirementUnsafe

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

jsonLocation :: Location -> String
jsonLocation location = jsonObject
  [ ("file", jsonString (locationSource location))
  , ("line", show (locationLine location))
  , ("column", show (locationColumn location))
  ]
