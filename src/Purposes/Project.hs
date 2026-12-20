-- | Loads the rules of many DSL files into one namespace.
--
-- File and directory boundaries carry no meaning: a call resolves to a rule in
-- any source, and two definitions of one name are an error. An unsafe block
-- keeps its place in its source, because a relative path in it starts there.
module Purposes.Project
  ( Source(..)
  , LoadError(..)
  , collectSources
  , readSource
  , readSources
  , ProjectError(..)
  , Project
  , projectSources
  , projectParsed
  , projectRules
  , loadProject
  ) where

import Control.Monad (foldM)
import Data.Bifunctor (first)
import Data.List (intercalate, isPrefixOf, isSuffixOf, sort)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text.IO as Text
import Purposes
import System.Directory (doesDirectoryExist, listDirectory, pathIsSymbolicLink)
import System.IO (IOMode(ReadMode), hSetEncoding, utf8, withFile)
import System.IO.Error (isDoesNotExistError, tryIOError)

-- | A source's name is its path, reported exactly as given. The text may come
-- from elsewhere, such as a copy in the Nix store.
data Source = Source
  { sourceName :: FilePath
  , sourceText :: Text
  } deriving (Eq, Show)

data LoadError
  = MissingPath FilePath
  | SymbolicLink FilePath
  | UnreadablePath FilePath String
  deriving Eq

instance Show LoadError where
  show (MissingPath path) = path ++ ": no such file or directory"
  show (SymbolicLink path) =
    path ++ ": is a symbolic link; give the file or directory it points to instead"
  show (UnreadablePath path message) = path ++ ": " ++ message

data Kind = Missing | Link | Directory | File

-- | Lists the sources under the given paths, normalized, sorted and each once.
-- A given file is a source whatever its name. A given directory contributes
-- every @.dsl@ file below it. Entries whose names start with a dot are skipped.
-- No symbolic link is followed, so a source lies where its path says: a link given as a path, or found as a @.dsl@ entry, is an error,
-- and other links in a directory are ignored.
collectSources :: [FilePath] -> IO (Either LoadError [FilePath])
collectSources paths =
  fmap (Set.toAscList . Set.fromList . concat) . sequence <$> traverse (given . normalizePath) paths
  where
    given path = do
      kind <- kindOf path
      case kind of
        Left err -> pure (Left err)
        Right Directory -> walk path
        Right File -> pure (Right [path])
        Right Link -> pure (Left (SymbolicLink path))
        Right Missing -> pure (Left (MissingPath path))

    entry path = do
      kind <- kindOf path
      case kind of
        Left err -> pure (Left err)
        Right Directory -> walk path
        Right File | dsl path -> pure (Right [path])
        Right Link | dsl path -> pure (Left (SymbolicLink path))
        Right _ -> pure (Right [])

    walk directory = do
      listed <- tryIOError (listDirectory (onDisk directory))
      case listed of
        Left err -> pure (Left (UnreadablePath directory (show err)))
        Right names ->
          fmap concat . sequence <$> traverse (entry . within directory) (sort (filter visible names))

    visible name = not ("." `isPrefixOf` name)
    dsl path = ".dsl" `isSuffixOf` path
    within "" name = name
    within "/" name = '/' : name
    within directory name = directory ++ '/' : name

kindOf :: FilePath -> IO (Either LoadError Kind)
kindOf path = do
  link <- tryIOError (pathIsSymbolicLink (onDisk path))
  case link of
    Left err
      | isDoesNotExistError err -> pure (Right Missing)
      | otherwise -> pure (Left (UnreadablePath path (show err)))
    Right True -> pure (Right Link)
    Right False -> Right . (\directory -> if directory then Directory else File) <$> doesDirectoryExist (onDisk path)

-- | Removes empty and @.@ segments and folds each @..@ into the segment before
-- it without reading the file system, as Nix does for path values. The current
-- directory becomes the empty path.
normalizePath :: FilePath -> FilePath
normalizePath path = root ++ intercalate "/" (reverse (foldl step [] (splitSlashes path)))
  where
    absolute = take 1 path == "/"
    root = if absolute then "/" else ""
    step kept segment | segment `elem` ["", "."] = kept
    step (previous : kept) ".." | previous /= ".." = kept
    step [] ".." | absolute = []
    step kept segment = segment : kept
    splitSlashes text = case break (== '/') text of
      (segment, []) -> [segment]
      (segment, _ : rest) -> segment : splitSlashes rest

-- | 'normalizePath' writes the current directory as the empty path.
onDisk :: FilePath -> FilePath
onDisk "" = "."
onDisk path = path

-- | Reads a file as UTF-8 into a source with the given name.
readSource :: FilePath -> FilePath -> IO (Either LoadError Source)
readSource name file =
  either (Left . UnreadablePath file . show) (Right . Source name)
    <$> tryIOError (withFile (onDisk file) ReadMode (\handle -> hSetEncoding handle utf8 >> Text.hGetContents handle))

-- | 'collectSources', then 'readSource' with each path as its name.
readSources :: [FilePath] -> IO (Either LoadError [Source])
readSources paths = do
  collected <- collectSources paths
  case collected of
    Left err -> pure (Left err)
    Right files -> sequence <$> traverse (\file -> readSource file file) files

data ProjectError
  = UnnamedSource
  | ConflictingSource FilePath
  | SyntaxError ParseError
  | DefinitionError [Location] ValidationError

-- | A definition error is shown once for each rule it concerns, as
-- @source:line:column: message@.
instance Show ProjectError where
  show UnnamedSource = "a source needs a name"
  show (ConflictingSource name) = name ++ ": given twice with different text"
  show (SyntaxError err) = show err
  show (DefinitionError [] err) = show err
  show (DefinitionError locations err) =
    intercalate "\n" [renderLocation location ++ ": " ++ show err | location <- locations]

data Project = Project
  { projectSources :: [FilePath]
  -- ^ The source names in ascending order.
  , projectParsed :: Parsed
  -- ^ The rules of every source, ordered by source name and then position.
  , projectRules :: Validated
  }

-- | Parses each source and validates their rules as one namespace. The result
-- does not depend on the order of the sources. A source given twice with the
-- same name and text counts once.
loadProject :: [Source] -> Either ProjectError Project
loadProject given = do
  sources <- foldM add Map.empty given
  parsed <- first SyntaxError (mconcat <$> traverse (uncurry parseSource) (Map.toAscList sources))
  rules <- first (located parsed) (validate parsed)
  pure (Project (Map.keys sources) parsed rules)
  where
    add sources (Source name text)
      | null name = Left UnnamedSource
      | maybe False (/= text) (Map.lookup name sources) = Left (ConflictingSource name)
      | otherwise = Right (Map.insert name text sources)

located :: Parsed -> ValidationError -> ProjectError
located parsed err = DefinitionError (sort (concatMap at (concerned err))) err
  where
    at name = [location | (defined, location) <- ruleLocations parsed, defined == name]
    concerned (DuplicateRule name) = [name]
    concerned (DuplicateParameter name _) = [name]
    concerned (ReservedRule name) = [name]
    concerned (ReservedParameter name _) = [name]
    concerned (InvalidRule name _) = [name]
    concerned (RuleCycle names) = names
    concerned (MixedArgument name _ _ _) = [name]
