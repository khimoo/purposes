-- One process per source tree. Starting coreutils once per file is especially
-- expensive when a foreign architecture runs under emulation.
module Stage (main) where

import Control.Monad (when)
import qualified Data.Text.IO as Text
import Purposes (Value(Text))
import Purposes.JSON (Json(..), parseJson)
import System.Directory (copyFile, createDirectoryIfMissing, doesPathExist)
import System.Environment (getEnv)
import System.Exit (die)
import System.FilePath ((</>), isAbsolute, splitDirectories, takeDirectory)
import System.IO (hSetEncoding, stdin, utf8)

main :: IO ()
main = do
  out <- getEnv "out"
  hSetEncoding stdin utf8
  manifest <- parseJson <$> Text.getContents
  case manifest of
    Right (Array entries) -> mapM_ (install out) entries
    _ -> die "purposes: invalid source manifest"

install :: FilePath -> Json -> IO ()
install out (Array [Literal (Text src), Literal (Text relative)]) = do
  let target = out </> relative
  when (isAbsolute relative || ".." `elem` splitDirectories relative) $
    die "purposes: invalid relative source path"
  createDirectoryIfMissing True (takeDirectory target)
  exists <- doesPathExist target
  when exists (die ("purposes: duplicate output " ++ relative))
  copyFile src target
install _ _ = die "purposes: invalid source entry"
