{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Data.Bifunctor (first)
import Purposes
import System.Exit (die)

main :: IO ()
main = either die (mapM_ print) example

example :: Either String [Setting]
example = do
  parsed <- first show (parse source)
  validated <- first show (validate parsed)
  grounded <- first show (instantiate validated [])
  pure (requirementSettings (lower (relation grounded) (rootPurposes grounded)))
  where
    source = "ssh(m, port) <= { nixos.services.openssh.enable(m) = true, nixos.services.openssh.ports(m) has port } select { ssh(server, 22) }"
