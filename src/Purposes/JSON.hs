module Purposes.JSON
  ( jsonString, jsonArray, jsonObject, jsonCall, jsonFacts, jsonUnsafe, jsonLeaves, jsonConflict, jsonLocation, jsonRequired
  , Json(..), parseJson ) where

import Control.Monad (unless, void, when)
import Data.Bifunctor (first)
import Data.Char (chr, digitToInt, ord)
import Data.List (intercalate, nub)
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import Numeric (showHex)
import Purposes
import qualified Text.Parsec as P
import Text.Parsec ((<|>))
import Text.Parsec.String (Parser)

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
  , ("unsafe", jsonUnsafe requirements)
  ]

jsonFacts :: Requirements -> String
jsonFacts = jsonArray id . mapMaybe field . requirementFacts
  where
    field (Assign path value) = Just (render "set" path value)
    field (Member path value) = Just (render "member" path value)
    field (Unsafe _) = Nothing
    render operation path value = jsonObject
      [ ("op", jsonString operation)
      , ("path", jsonPath path)
      , ("segments", jsonSegments (pathSegments path))
      , ("value", jsonValue value)
      ]

jsonSegments :: [Text] -> String
jsonSegments = jsonArray (jsonString . Text.unpack)

-- | The unsafe blocks, ordered by the location of the opening fence, then by the
-- option path and then by the arguments.
jsonUnsafe :: Requirements -> String
jsonUnsafe = jsonArray block . Set.toAscList . requirementUnsafe
  where
    block unsafe = jsonObject $ locationFields (unsafeLocation unsafe) ++
      [ ("path", jsonSegments (unsafePath unsafe))
      , ("args", jsonArray jsonValue (unsafeArguments unsafe))
      , ("code", jsonString (Text.unpack (unsafeCode unsafe)))
      ]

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

-- | The kind of each named argument, as in @{"hm":"Path","user":"Value"}@.
jsonRequired :: Map.Map Name ArgumentKind -> String
jsonRequired required = jsonObject
  [(Text.unpack (nameText name), jsonString (show kind)) | (name, kind) <- Map.toAscList required]

jsonLocation :: Location -> String
jsonLocation = jsonObject . locationFields

locationFields :: Location -> [(String, String)]
locationFields location =
  [ ("file", jsonString (locationSource location))
  , ("line", show (locationLine location))
  , ("column", show (locationColumn location))
  ]

-- | The JSON subset that the DSL's values cover. A number with a fraction or
-- exponent, null and a repeated key fail to parse.
data Json = Literal Value | Array [Json] | Object [(String, Json)]

-- | The error is a line and a column, so that it carries no value.
parseJson :: Text -> Either (Int, Int) Json
parseJson = first (place . P.errorPos) . P.parse (space *> jsonParser <* P.eof) "" . Text.unpack
  where
    place position = (P.sourceLine position, P.sourceColumn position)

space :: Parser ()
space = P.skipMany (P.oneOf " \t\r\n")

token :: Parser a -> Parser a
token parser = parser <* space

jsonParser :: Parser Json
jsonParser = token (Literal . Text <$> string)
  <|> token (Literal . Number <$> integer)
  <|> token (Literal (Boolean True) <$ P.string "true")
  <|> token (Literal (Boolean False) <$ P.string "false")
  <|> Array <$> group '[' ']' jsonParser
  <|> object
  where
    group open close item =
      P.between (token (P.char open)) (token (P.char close)) (P.sepBy item (token (P.char ',')))

    object = do
      members <- group '{' '}' ((,) <$> token string <* token (P.char ':') <*> jsonParser)
      let keys = map fst members
      when (nub keys /= keys) (fail "duplicate key")
      pure (Object members)

    integer = do
      sign <- P.option id (negate <$ P.char '-')
      digits <- P.string "0" <|> ((:) <$> P.oneOf ['1' .. '9'] <*> P.many ascii)
      P.notFollowedBy (P.oneOf ".eE" <|> ascii)
      pure (sign (read digits))
    ascii = P.oneOf ['0' .. '9']

    string = P.between (P.char '"') (P.char '"') (P.many character)
    character = P.satisfy (\char -> char >= ' ' && char /= '"' && char /= '\\')
      <|> (P.char '\\' *> escape)
    escape = P.oneOf "\"\\/"
      <|> P.choice [value <$ P.char name | (name, value) <- zip "bfnrt" "\b\f\n\r\t"]
      <|> (P.char 'u' *> (unit >>= codePoint))
    unit = foldl (\value digit -> value * 16 + digitToInt digit) 0 <$> P.count 4 P.hexDigit
    codePoint high
      | high >= 0xD800 && high < 0xDC00 = do
          void (P.string "\\u")
          low <- unit
          unless (low >= 0xDC00 && low < 0xE000) (fail "unpaired surrogate")
          pure (chr (0x10000 + (high - 0xD800) * 0x400 + (low - 0xDC00)))
      | high >= 0xDC00 && high < 0xE000 = fail "unpaired surrogate"
      | otherwise = pure (chr high)
