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
  exactLists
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

exactLists :: IO ()
exactLists = do
  parsed <- right (parse source)
  fonts <- right (parseName "fonts")
  exact <- right (parseName "exact")
  wants <- right (parseName "wants")
  nested <- right (parseName "nested")
  extra <- right (parseName "extra")
  scalar <- right (parseName "scalar")
  equal "rule names in declaration order" [fonts, exact, wants, nested, extra, scalar] (ruleNames parsed)
  validated <- right (validate parsed)
  mono <- right (parsePath "fonts.monospace")
  p <- right (parsePath "p")
  q <- right (parsePath "q")
  noto <- right (parsePath "pkgs.noto")
  let fontsCall = Call fonts [Text "Iosevka"]
      exactCall = Call exact []
      wantsCall = Call wants []
      nestedCall = Call nested []
      exactList = List [Number 1, List [Number 2], Number 1]
      expectedFonts = List
        [Text "Iosevka", Text "Noto", List [], List [Number 1, List [Boolean True]], Package noto]
  grounded <- right (instantiate validated (Query [fontsCall] [exactCall, wantsCall, nestedCall] mempty))
  let connection = relation grounded
      satisfied have = purposeCalls (Galois.upper connection (foldMap requirement have))
      forward calls = right (selectPurposes grounded calls) >>= pure . Galois.lower connection
  fontsLeaves <- forward [fontsCall]
  equal "an implied member is shown only through its exact list" [Assign mono expectedFonts]
    (requirementFacts fontsLeaves)

  equal "an exact list satisfies its members" (Set.fromList [exactCall, wantsCall, nestedCall])
    (satisfied [Assign p exactList])
  equal "a member does not satisfy an exact list" (Set.singleton wantsCall) (satisfied [Member p (Number 1)])
  equal "a reordered list keeps its members but not the equality" (Set.fromList [wantsCall, nestedCall])
    (satisfied [Assign p (List [Number 1, Number 1, List [Number 2]])])
  equal "a list without the duplicate keeps its members but not the equality" (Set.fromList [wantsCall, nestedCall])
    (satisfied [Assign p (List [List [Number 2], Number 1])])
  equal "membership does not look inside nested lists" Set.empty (satisfied [Assign p (List [List [Number 1, List [Number 2]]])])
  equal "a scalar is not a list" Set.empty (satisfied [Assign p (Number 1)])

  let exactly = requirement (Assign p exactList)
      member = requirement (Member p (Number 1))
      other = requirement (Member p (Number 3))
      samples = [mempty, exactly, member, other, requirement (Assign p (List [])), exactly <> other]
  equal "a listed member is below its list" True (Galois.below member exactly)
  equal "a list is not below its member" False (Galois.below exactly member)
  equal "joining a listed member changes nothing" exactly (member <> exactly)
  forM_ [(x, y, z) | x <- samples, y <- samples, z <- samples] $ \(x, y, z) -> do
    equal "union is idempotent" x (x <> x)
    equal "union is commutative" (x <> y) (y <> x)
    equal "union is associative" ((x <> y) <> z) (x <> (y <> z))
    equal "below follows the join" (x <> y == y) (Galois.below x y)

  conflicting <- right (instantiate validated (Query [exactCall, Call extra [], Call scalar []] [] mempty))
  let leaves = Galois.lower (relation conflicting) (rootPurposes conflicting)
  equal "missing members conflict across roots"
    [ Conflict p (Set.singleton exactList) (Set.singleton (Number 3))
    , Conflict q (Set.singleton (Number 1)) (Set.singleton (Number 1))
    ]
    (conflictDetails leaves)
  equal "conflicts project the details" [(p, Set.singleton exactList), (q, Set.singleton (Number 1))]
    (conflicts leaves)
  equal "order and multiplicity distinguish exact lists"
    [(p, Set.fromList [List [Number 1, Number 2], List [Number 2, Number 1], List [Number 1]])]
    (conflicts (foldMap (requirement . Assign p . List . map Number) [[1, 2], [2, 1], [1]]))

  equal "a ground list argument" (Right (Call fonts [List [Text "x", List []]])) (parseCall "fonts([\"x\", []])")
  expectLeft "bare parameter in a ground list" (parseFact "p = [x]")
  expectLeft "unterminated list" (parse "a <= { p = [1, }")
  unbound <- right (parse "a <= { p = [[x]] }")
  a <- right (parseName "a")
  x <- right (parseName "x")
  expectError "unbound parameter inside a list" (InvalidRule a (UnboundParameter x)) (validate unbound)
  where
    source = Text.unlines
      [ "fonts(font) <= {"
      , "  fonts.monospace = [font, \"Noto\", [], [1, [true]], pkgs.noto],"
      , "  fonts.monospace has font,"
      , "  [] in fonts.monospace,"
      , "}"
      , "exact <= { p = [1, [2], 1] }"
      , "wants <= { p has 1 }"
      , "nested <= { [2] in p }"
      , "extra <= { p has 3, p has 1 }"
      , "scalar <= { q = 1, q has 1 }"
      ]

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
