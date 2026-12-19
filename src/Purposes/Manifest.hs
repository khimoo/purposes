-- | Reads a published requirements manifest and compares requirements with it.
--
-- A manifest is the JSON object @{"version":1,"facts":[...]}@. Each fact has an
-- @op@ of @set@ or @member@, a dotted @path@ and a @value@ built from booleans,
-- integers, strings and lists. Everything else is an error, so a manifest that
-- this version cannot interpret never counts as satisfied.
module Purposes.Manifest
  ( ManifestError(..)
  , parseManifest
  , Unmet(..)
  , unmet
  ) where

import Control.Monad (unless, void, when)
import Data.Bifunctor (first)
import Data.Char (chr, digitToInt)
import Data.List (intercalate, nub, sortOn)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import Purposes
import qualified Text.Parsec as P
import Text.Parsec ((<|>))
import Text.Parsec.String (Parser)

-- | No error carries a value from the manifest.
data ManifestError
  = MalformedManifest Int Int
  | UnsupportedVersion
  | InvalidManifest String
  | ConflictingManifest [Path]
  deriving Eq

instance Show ManifestError where
  show (MalformedManifest line column) =
    "malformed or unsupported JSON at line " ++ show line ++ ", column " ++ show column
  show UnsupportedVersion = "unsupported manifest version; this checker reads version 1"
  show (InvalidManifest message) = message
  show (ConflictingManifest paths) =
    "conflicting requirements for " ++ intercalate ", " (map (Text.unpack . pathText) paths)

parseManifest :: Text -> Either ManifestError Requirements
parseManifest text = do
  json <- first malformed (P.parse (space *> jsonParser <* P.eof) "" (Text.unpack text))
  requirements <- manifest json
  case conflicts requirements of
    [] -> Right requirements
    found -> Left (ConflictingManifest (map fst found))
  where
    malformed err = MalformedManifest (P.sourceLine position) (P.sourceColumn position)
      where position = P.errorPos err

-- | A required fact that the available requirements do not entail. The second
-- case has some requirement at the same path.
data Unmet = Unpublished (Fact Value) | Different (Fact Value)
  deriving (Eq, Show)

-- | Empty exactly when the first requirements are 'below' the second.
unmet :: Requirements -> Requirements -> [Unmet]
unmet required available =
  [ (if factPath fact `elem` published then Different else Unpublished) fact
  | fact <- requirementFacts required
  , not (requirement fact `below` available)
  ]
  ++ map (Unpublished . Unsafe) (Set.toAscList missingFiles)
  where
    missingFiles = Set.difference (requirementUnsafe required) (requirementUnsafe available)
    published = map factPath (requirementFacts available)
    factPath (Assign path _) = Just path
    factPath (Member path _) = Just path
    factPath (Unsafe _) = Nothing

-- The JSON subset. A number with a fraction or exponent, and null, have no
-- counterpart among the DSL's values and fail to parse.
data Json = Literal Value | Array [Json] | Object [(String, Json)]

manifest :: Json -> Either ManifestError Requirements
manifest (Object members) = case lookup "version" members of
  Nothing -> invalid "the manifest has no version"
  Just (Literal (Number 1)) -> case sortOn fst members of
    [("facts", Array items), ("version", _)] -> mconcat <$> traverse factAt (zip [0 :: Int ..] items)
    _ -> invalid "the manifest must hold only its version and a list of facts"
  Just _ -> Left UnsupportedVersion
  where
    factAt (index, item) = requirement <$> factFrom ("facts[" ++ show index ++ "]") item
manifest _ = invalid "the manifest must be an object"

factFrom :: String -> Json -> Either ManifestError (Fact Value)
factFrom at (Object members)
  | [("op", op), ("path", path), ("value", value)] <- sortOn fst members = do
      build <- case op of
        Literal (Text "set") -> Right Assign
        Literal (Text "member") -> Right Member
        _ -> invalid (at ++ ": op must be \"set\" or \"member\"")
      build <$> optionPath path <*> plain value
  where
    optionPath (Literal (Text text))
      | Right path <- parsePath (Text.pack text), pathText path == Text.pack text = Right path
    optionPath _ = invalid (at ++ ": path must be a dotted option path")
    plain (Literal value) = Right value
    plain (Array items) = List <$> traverse plain items
    plain (Object _) = invalid (at ++ ": value must hold only booleans, integers, strings and lists")
factFrom at _ = invalid (at ++ " must be an object with exactly the keys op, path and value")

invalid :: String -> Either ManifestError a
invalid = Left . InvalidManifest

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
