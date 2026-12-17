{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (evaluate, try)
import Control.Monad (forM_, unless)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Galois
import Purposes

main :: IO ()
main = do
  invalidStages
  groundingAndRelation
  conflictReporting
  putStrLn "Library API verification passed"

invalidStages :: IO ()
invalidStages = do
  expectLeft "malformed declaration" (parse "a <= { p = }")
  expectLeft "extra input after a call" (parseCall "a() b")
  expectLeft "bare parameter in a query" (parseCall "a(x)")
  expectLeft "bare parameter in a requirement" (parseFact "p = x")
  expectLeft "incomplete path" (parsePath "p.")
  pa <- right (parseName "a")
  pb <- right (parseName "b")
  px <- right (parseName "x")
  assume <- right (parseName "assume")
  true <- right (parseName "true")
  forM_
    [ ("a <= {} a <= {}", DuplicateRule pa)
    , ("a(x,x) <= {}", DuplicateParameter pa px)
    , ("assume <= {}", ReservedRule assume)
    , ("a(true) <= {}", ReservedParameter pa true)
    , ("a <= {p = x}", InvalidRule pa (UnboundParameter px))
    , ("a <= {b}", InvalidRule pa (UndefinedCall pb))
    , ("a <= {b(1)} b <= {}", InvalidRule pa (ArityMismatch pb 0 1))
    , ("a(x) <= {a(1)}", RuleCycle [pa])
    ] $ \(source, expected) -> do
      parsed <- right (parse source)
      expectError (Text.unpack source) expected (validate parsed)
  parsedCycle <- right (parse "a <= {b} b <= {a}")
  case validate parsedCycle of
    Left (RuleCycle names) -> equal "mutual cycle" (Set.fromList [pa, pb]) (Set.fromList names)
    _ -> fail "expected a mutual cycle"

  valid <- right (parse "a(x) <= {p = x}") >>= right . validate
  let unknown = Call pb []
  expectError "unknown root" (UndefinedCall pb) (instantiate valid (Query [unknown] [] mempty))
  expectError "unknown candidate" (UndefinedCall pb)
    (instantiate valid (Query [Call pa [Number 1]] [unknown] mempty))
  expectError "query arity" (ArityMismatch pa 1 0)
    (instantiate valid (Query [Call pa []] [] mempty))

groundingAndRelation :: IO ()
groundingAndRelation = do
  validated <- right (parse source) >>= right . validate
  bundle <- Call <$> right (parseName "bundle") <*> pure [Text "Iosevka"]
  terminal <- right (parseCall "terminal(\"Iosevka\")")
  editor <- right (parseCall "editor")
  ssh <- right (parseCall "ssh(22)")
  sync <- right (parseCall "sync")
  empty <- right (parseCall "empty")
  enabledPath <- right (parsePath "services.ssh.enable")
  portsPath <- right (parsePath "services.ssh.ports")
  fontPath <- right (parsePath "terminal.font")
  packages <- right (parsePath "environment.systemPackages")
  neovim <- right (parsePath "pkgs.neovim")
  let sshFacts = [Assign enabledPath (Boolean True), Member portsPath (Number 22)]
      haveSsh = foldMap requirement sshFacts
      peer = Text "peer reachable"
      expectedFacts = Assign fontPath (Text "Iosevka") : Member packages (Package neovim) : sshFacts
  grounded <- right (instantiate validated (Query [bundle] [sync, empty] haveSsh))
  let connection = relation grounded
      roots = rootPurposes grounded
      forward = Galois.lower connection roots
      nodes = groundedNodes grounded
  equal "forward requirements" (Set.fromList expectedFacts) (Set.fromList (requirementFacts forward))
  equal "candidate assumptions are absent from roots" Set.empty (requirementAssumptions forward)
  equal "satisfied calls" (Set.fromList [empty, ssh]) (purposeCalls (Galois.upper connection haveSsh))
  equal "closure" (Set.fromList [bundle, editor, terminal, ssh, empty])
    (purposeCalls (Galois.closure connection roots))
  equal "interior" haveSsh
    (Galois.interior connection (haveSsh <> requirement (Assume (Text "unrelated"))))
  equal "explicit assumption adds sync" (Set.fromList [empty, ssh, sync])
    (purposeCalls (Galois.upper connection (haveSsh <> requirement (Assume peer))))

  bundleNode <- maybe (fail "missing root node") pure (Map.lookup bundle nodes)
  equal "direct calls are ordered and deduplicated" [editor, terminal, ssh] (nodeCalls bundleNode)
  equal "bundle has no direct facts" mempty (nodeFacts bundleNode)
  syncNode <- maybe (fail "missing candidate node") pure (Map.lookup sync nodes)
  equal "sync direct calls" [ssh] (nodeCalls syncNode)
  equal "sync direct assumption" (Set.singleton peer) (requirementAssumptions (nodeFacts syncNode))
  equal "sync transitive facts" sshFacts (requirementFacts (nodeLeaves syncNode))
  selected <- right (selectPurposes grounded [sync])
  equal "selected purpose includes its assumption" (Set.singleton peer)
    (requirementAssumptions (Galois.lower connection selected))

  missing <- right (parseCall "missing")
  expectError "unknown selection" (PurposeOutsideUniverse missing) (selectPurposes grounded [missing])
  emptyGraph <- right (instantiate validated (Query [] [] mempty))
  mismatch <- try (evaluate (Galois.lower (relation emptyGraph) selected))
  expectError "selection from another graph" (PurposeOutsideUniverse sync)
    (mismatch :: Either Error Requirements)
  equal "empty query has empty roots" Set.empty (purposeCalls (rootPurposes emptyGraph))
  where
    source = Text.unlines
      [ "bundle(font) <= { editor, terminal(font), ssh(22), ssh(22), }"
      , "editor <= { pkgs.neovim in environment.systemPackages }"
      , "terminal(f) <= { terminal . font = f }"
      , "ssh(p) <= { services.ssh.enable = true, services.ssh.ports has p }"
      , "sync <= { ssh(22), assume(\"peer reachable\") }"
      , "empty <= {}"
      ]

conflictReporting :: IO ()
conflictReporting = do
  validated <- right (parse "a <= { p = false, m has -14 } b <= {p = \"tab\\t雪\", m has -22}")
    >>= right . validate
  a <- right (parseCall "a")
  b <- right (parseCall "b")
  p <- right (parsePath "p")
  m <- right (parsePath "m")
  grounded <- right (instantiate validated (Query [a, b] [] mempty))
  let leaves = Galois.lower (relation grounded) (rootPurposes grounded)
  equal "all assignment values appear in the conflict" [(p, Set.fromList [Boolean False, Text "tab\t雪"])]
    (conflicts leaves)
  equal "multiple memberships do not conflict" (Set.fromList [Member m (Number (-14)), Member m (Number (-22))])
    (Set.fromList [fact | fact@(Member _ _) <- requirementFacts leaves])
  equal "requirements union is idempotent" leaves (leaves <> leaves)
  equal "requirements union has an identity" leaves (mempty <> leaves)

right :: Show e => Either e a -> IO a
right = either (fail . show) pure

expectLeft :: String -> Either e a -> IO ()
expectLeft label result = case result of
  Left _ -> pure ()
  Right _ -> fail (label ++ ": expected an error")

expectError :: (Eq e, Show e) => String -> e -> Either e a -> IO ()
expectError label expected result = case result of
  Left actual -> equal label expected actual
  Right _ -> fail (label ++ ": expected " ++ show expected)

equal :: (Eq a, Show a) => String -> a -> a -> IO ()
equal label expected actual =
  unless (actual == expected) (fail (label ++ ": expected " ++ show expected ++ ", got " ++ show actual))
