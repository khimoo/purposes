module Main (main) where

import qualified Data.Text as Text
import Purposes
import Purposes.Manifest
import Purposes.Project (Source(..), readSource)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (hSetEncoding, mkTextEncoding, stderr)

-- | Succeeds when the manifest AVAILABLE covers every requirement of the
-- manifest REQUIRED. Messages name option paths and never their values.
main :: IO ()
main = do
  -- Activation may run without a locale, and a path may hold any bytes.
  mkTextEncoding "UTF-8//ROUNDTRIP" >>= hSetEncoding stderr
  arguments <- getArgs
  case arguments of
    [requiredFile, availableFile] -> do
      required <- load "required requirements" requiredFile
      available <- load "published requirements" availableFile
      case unmet required available of
        [] -> pure ()
        missing -> die (unlines (
          ("purposes: the published requirements in " ++ availableFile ++ " do not cover:")
            : map describe missing
            ++ ["Select a purpose that requires these settings in the configuration that publishes the file, publish their paths, and activate it first."]))
    _ -> die "usage: requirements-check PUBLISHED_REQUIREMENTS_FILE"

load :: String -> FilePath -> IO Requirements
load label file = do
  source <- readSource file file >>= either (failed "cannot read" . show) pure
  either (failed "invalid" . ((file ++ ": ") ++) . show) pure (parseManifest (sourceText source))
  where
    failed :: String -> String -> IO a
    failed why message = die ("purposes: " ++ why ++ " " ++ label ++ ": " ++ message)

describe :: Unmet -> String
describe (Unpublished fact) = "  " ++ factText fact ++ ": no published requirement for this path"
describe (Different fact) = "  " ++ factText fact ++ ": the published requirement does not imply this one"

factText :: Fact Value -> String
factText (Assign path _) = Text.unpack (pathText path) ++ " (set)"
factText (Member path _) = Text.unpack (pathText path) ++ " (member)"
factText (Unsafe block) = renderLocation (unsafeLocation block) ++ " (unsafe)"
