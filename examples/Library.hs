{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Data.Bifunctor (first)
import Purposes
import System.Exit (die)

main :: IO ()
main = either die (mapM_ print) example

example :: Either String [Fact Value]
example = do
  parsed <- first show (parse "ssh(port) <= { services.ssh.enable = true, services.ssh.ports has port }")
  validated <- first show (validate parsed)
  ssh <- first show (parseName "ssh")
  let query = Query [Call ssh [Number 22]] [] mempty
  grounded <- first show (instantiate validated query)
  pure (requirementFacts (lower (relation grounded) (rootPurposes grounded)))
