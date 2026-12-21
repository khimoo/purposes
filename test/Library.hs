{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (evaluate, try)
import Control.Monad (forM_, unless)
import Data.List (permutations, subsequences)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import Purposes
import Purposes.Project

main :: IO ()
main = do
  invalidStages
  adjunction
  exactLists
  projects
  putStrLn "Library API verification passed"

invalidStages :: IO ()
invalidStages = do
  expectLeft "malformed declaration" (parse "a <= { p = }")
  expectLeft "extra input after a call" (parseCall "a() b")
  equal "bare string in a query" (parseCall "a(\"x\")") (parseCall "a(x)")
  equal "bare string in a requirement" (parseSetting "p(m) = \"x\"") (parseSetting "p(m) = x")
  expectLeft "incomplete symbol" (parseSetting "p.(a) = 1")
  pa <- right (parseName "a")
  pb <- right (parseName "b")
  px <- right (parseName "x")
  true <- right (parseName "true")
  forM_
    [ ("a <= {} a <= {}", DuplicateRule pa)
    , ("a(x,x) <= {}", DuplicateParameter pa px)
    , ("a(true) <= {}", ReservedParameter pa true)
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

  valid <- right (parse "a(x) <= {p(m) = x} select { a }") >>= right . validate
  expectError "selection arity" (ArityMismatch pa 1 0) (instantiate valid [])

adjunction :: IO ()
adjunction = do
  rules <- right (parse source) >>= right . validate
  extra <- right (parseCall "extra(box)")
  empty <- right (parseCall "empty")
  grounded <- right (instantiate rules [extra, empty])
  bundle <- right (parseCall "bundle(box)")
  member <- right (parseCall "member(box)")
  exact <- right (parseCall "exact(box)")
  let connection = relation grounded
      roots = rootPurposes grounded
      forward = lower connection roots
      nodes = groundedNodes grounded
      values = map nodeTransitive (Map.elems nodes)
      evidence = map mconcat (subsequences values)
  equal "only select creates roots" [bundle] (selectedCalls grounded)
  equal "ordered direct calls" (Just [member, exact]) (nodeCalls <$> Map.lookup bundle nodes)
  equal "closure adds the empty candidate" (Set.fromList [bundle, member, exact, empty])
    (purposeCalls (closure connection roots))
  equal "a value for one machine cannot satisfy another" (Set.singleton empty)
    . purposeCalls . upper connection . requirement =<< right (parseSetting "p(elsewhere) = [1]")
  equal "no evidence for unsafe" (Set.singleton empty) (purposeCalls (upper connection mempty))
  equal "normalization removes implied members" 1 (length (requirementSettings forward))
  equal "a shared block is inherited once" 1 (Set.size (requirementUnsafe forward))
  forM_ (subsequences (Map.keys nodes)) $ \calls -> do
    selected <- right (selectPurposes grounded calls)
    equal "closure is idempotent" (closure connection selected)
      (closure connection (closure connection selected))
    forM_ evidence $ \have -> do
      equal "F(S) <= R iff S is a subset of G(R)"
        (lower connection selected `below` have)
        (purposeCalls selected `Set.isSubsetOf` purposeCalls (upper connection have))
      equal "interior is idempotent" (interior connection have)
        (interior connection (interior connection have))

  unknown <- right (parseCall "unknown")
  expectError "unknown selection" (PurposeOutsideUniverse unknown) (selectPurposes grounded [unknown])
  smaller <- right (instantiate rules [])
  outside <- right (selectPurposes grounded [extra])
  mismatch <- try (evaluate (lower (relation smaller) outside))
  expectError "selection from another graph" (PurposeOutsideUniverse extra)
    (mismatch :: Either Error Requirements)
  where
    source = Text.unlines
      [ "bundle(m) <= { member(m), exact(m), member(m) }"
      , "exact(m) <= { p(m) = [1], member(m) }"
      , "member(m) <= { 1 in p(m), nixos.unsafe(m) ```nix"
      , "  import ./module.nix"
      , "``` }"
      , "extra(m) <= { p(m) has 2 }"
      , "empty <= {}"
      , "select { bundle(box), bundle(box) }"
      ]

exactLists :: IO ()
exactLists = do
  let fact = fmap requirement . right . parseSetting
  exact <- fact "p(m) = [1, [2], 1]"
  one <- fact "p(m) has 1"
  two <- fact "p(m) has 2"
  nested <- fact "p(m) has [2]"
  shorter <- fact "p(m) = [1, [2]]"
  reordered <- fact "p(m) = [1, 1, [2]]"
  scalar <- fact "p(m) = 1"
  equal "the list entails top-level members" exact (one <> nested <> exact)
  equal "a list is stronger than its members" False (below exact (one <> nested))
  equal "a nested element is not a member" [Set.singleton (Number 2)]
    (map conflictMissing (conflicts (exact <> two)))
  equal "a scalar has no members" [Set.singleton (Number 1)]
    (map conflictMissing (conflicts (scalar <> one)))
  equal "order and multiplicity matter" [3]
    (map (Set.size . conflictValues) (conflicts (exact <> shorter <> reordered)))
  joinLaws [mempty, exact, one, two, nested, shorter, reordered, scalar, exact <> two]

projects :: IO ()
projects = do
  let rules = Source "rules.dsl" (Text.unlines
        [ "install(m) <= { home.name(m, user(m)) = name(user(m)) }"
        , "unused(m) <= { p(m) = missing(m) }"
        ])
      facts = Source "facts.dsl" "user(box) = alice"
      selection = Source "use.dsl" "select { install(box) }"
  name <- right (parseName "name")
  expected <- right (parseSetting "home.name(box, alice) = Alice")
  forM_ (permutations [rules, facts, selection]) $ \order -> do
    project <- right (loadProject [(Call name ["alice"], Text "Alice")] (rules : order))
    graph <- right (instantiate (projectRules project) [])
    equal "input order and duplicate sources have no effect" (requirement expected)
      (lower (relation graph) (rootPurposes graph))

  let failure label expectedLines sources = case loadProject [] sources of
        Left err -> equal label expectedLines (lines (show err))
        Right _ -> fail (label ++ ": expected an error")
  failure "a duplicate names every definition"
    ["a.dsl:2:1: duplicate rule install", "rules.dsl:1:1: duplicate rule install"]
    [rules, Source "a.dsl" "\ninstall <= {}"]
  failure "a cycle names each rule"
    ["a.dsl:1:1: cycle among rules: a, b", "b.dsl:1:1: cycle among rules: a, b"]
    [Source "b.dsl" "b <= { a }", Source "a.dsl" "a <= { b }"]
  failure "conflicting sources" ["rules.dsl: given twice with different text"]
    [rules, rules { sourceText = "" }]
  failure "a source needs a name" ["a source needs a name"] [Source "" ""]

joinLaws :: [Requirements] -> IO ()
joinLaws samples =
  forM_ [(x, y, z) | x <- samples, y <- samples, z <- samples] $ \(x, y, z) -> do
    equal "union is idempotent" x (x <> x)
    equal "union is commutative" (x <> y) (y <> x)
    equal "union is associative" ((x <> y) <> z) (x <> (y <> z))
    equal "below follows the join" (x <> y == y) (below x y)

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
