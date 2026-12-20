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

import Data.Bifunctor (first)
import Data.List (intercalate, sortOn)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import Purposes
import Purposes.JSON (Json(..), parseJson)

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
  json <- first (uncurry MalformedManifest) (parseJson text)
  requirements <- manifest json
  case conflicts requirements of
    [] -> Right requirements
    found -> Left (ConflictingManifest (map fst found))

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
  ++ map (Unpublished . Unsafe) (Set.toAscList missingBlocks)
  where
    missingBlocks = Set.difference (requirementUnsafe required) (requirementUnsafe available)
    published = map factPath (requirementFacts available)
    factPath (Assign path _) = Just path
    factPath (Member path _) = Just path
    factPath (Unsafe _) = Nothing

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
