{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (evaluate, try)
import Control.Monad (forM_, unless)
import Data.List (isPrefixOf, permutations)
import Data.List.NonEmpty (NonEmpty(..))
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Galois
import Purposes
import Purposes.Manifest (Unmet(..), unmet)
import Purposes.Project

main :: IO ()
main = do
  invalidStages
  groundingAndRelation
  conflictReporting
  exactLists
  unsafeBlocks
  namedArguments
  projects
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
  true <- right (parseName "true")
  forM_
    [ ("a <= {} a <= {}", DuplicateRule pa)
    , ("a(x,x) <= {}", DuplicateParameter pa px)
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
      syncPort = Member portsPath (Number 23)
      expectedFacts = Assign fontPath (Text "Iosevka") : Member packages (Package neovim) : sshFacts
  grounded <- right (instantiate validated (Query [bundle] [sync, empty] haveSsh))
  let connection = relation grounded
      roots = rootPurposes grounded
      forward = Galois.lower connection roots
      nodes = groundedNodes grounded
  equal "forward requirements" (Set.fromList expectedFacts) (Set.fromList (requirementFacts forward))
  equal "satisfied calls" (Set.fromList [empty, ssh]) (purposeCalls (Galois.upper connection haveSsh))
  equal "closure" (Set.fromList [bundle, editor, terminal, ssh, empty])
    (purposeCalls (Galois.closure connection roots))
  equal "interior" haveSsh
    (Galois.interior connection (haveSsh <> requirement (Member portsPath (Number 80))))
  equal "additional port enables sync" (Set.fromList [empty, ssh, sync])
    (purposeCalls (Galois.upper connection (haveSsh <> requirement syncPort)))

  bundleNode <- maybe (fail "missing root node") pure (Map.lookup bundle nodes)
  equal "direct calls are ordered and deduplicated" [editor, terminal, ssh] (nodeCalls bundleNode)
  equal "bundle has no direct facts" mempty (nodeFacts bundleNode)
  syncNode <- maybe (fail "missing candidate node") pure (Map.lookup sync nodes)
  equal "sync direct calls" [ssh] (nodeCalls syncNode)
  equal "sync direct requirement" (requirement syncPort) (nodeFacts syncNode)
  equal "sync transitive facts" (sshFacts ++ [syncPort]) (requirementFacts (nodeLeaves syncNode))
  selected <- right (selectPurposes grounded [sync])
  equal "selected purpose includes its own port" (haveSsh <> requirement syncPort)
    (Galois.lower connection selected)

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
      , "sync <= { ssh(22), services.ssh.ports has 23 }"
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
  joinLaws samples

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

unsafeBlocks :: IO ()
unsafeBlocks = do
  expectLeft "a file name is no block" (parse "a <= { unsafe(\"a.nix\") }")
  expectLeft "a fact holds no block" (parseFact "unsafe ```nix\n{ }\n```")
  unsafeName <- right (parseName "unsafe")
  reserved <- right (parse "unsafe <= {}")
  expectError "unsafe is reserved" (ReservedRule unsafeName) (validate reserved)

  validated <- right (parseSource "./dir//desk.dsl" source) >>= right . validate
  bluetooth <- right (parseCall "bluetooth")
  audio <- right (parseCall "audio")
  desk <- right (parseCall "desk")
  enabled <- right (parsePath "hw.bluetooth")
  grounded <- right (instantiate validated (Query [desk, audio] [] mempty))
  let connection = relation grounded
      forward = Galois.lower connection (rootPurposes grounded)
      have = foldMap requirement
      enable = Assign enabled (Boolean True)
      block line path = UnsafeModule (Location "./dir//desk.dsl" line 10) path []
      bluetoothBlock = block 2 [] "  import ./bluetooth.nix\n"
      audioBlock = block 7 ["hm"] "import ./audio.nix\n"
      otherBlock = block 2 ["hm"] (unsafeCode bluetoothBlock)
      both = Set.fromList [audioBlock, bluetoothBlock]
      satisfied evidence = purposeCalls (Galois.upper connection (have (enable : evidence)))
      node call = maybe (fail ("missing node " ++ show call)) pure (Map.lookup call (groundedNodes grounded))
  equal "forward blocks keep their place and code" both (requirementUnsafe forward)
  equal "blocks are not facts" [enable] (requirementFacts forward)
  equal "blocks never conflict" [] (conflictDetails forward)
  audioNode <- node audio
  deskNode <- node desk
  equal "direct blocks" (Set.singleton audioBlock) (requirementUnsafe (nodeFacts audioNode))
  equal "a caller has no direct block" Set.empty (requirementUnsafe (nodeFacts deskNode))
  equal "a caller inherits blocks" both (requirementUnsafe (nodeLeaves deskNode))

  equal "blocks need explicit evidence" Set.empty (satisfied [])
  equal "evidence at another option path does not count" Set.empty (satisfied [Unsafe otherBlock])
  equal "a published setting cannot cover a missing block" [Unpublished (Unsafe audioBlock)]
    (unmet forward (have [enable, Unsafe bluetoothBlock]))
  equal "explicit evidence satisfies every call" (Set.fromList [bluetooth, audio, desk])
    (satisfied [Unsafe bluetoothBlock, Unsafe audioBlock])
  equal "interior keeps the supported blocks" (have [enable, Unsafe bluetoothBlock])
    (Galois.interior connection (have [enable, Unsafe bluetoothBlock, Unsafe otherBlock]))

  let one = have [Unsafe bluetoothBlock]
      two = have [Unsafe bluetoothBlock, Unsafe audioBlock]
  equal "fewer blocks are below more" True (Galois.below one two)
  equal "more blocks are not below fewer" False (Galois.below two one)
  joinLaws [mempty, one, two, have [Unsafe otherBlock], have [enable, Unsafe audioBlock]]
  where
    source = Text.unlines
      [ "bluetooth <= { hw.bluetooth = true,"
      , "  unsafe ```nix"
      , "  import ./bluetooth.nix"
      , "  ```"
      , "}"
      , "audio <= { bluetooth, hm."
      , "  unsafe ```nix"
      , "import ./audio.nix"
      , "```, }"
      , "desk <= { audio, bluetooth }"
      ]

namedArguments :: IO ()
namedArguments = do
  validated <- right (parse source) >>= right . validate
  a <- right (parseCall "a")
  b <- right (parseCall "b")
  c <- right (parseCall "c")
  hm <- right (parseName "hm")
  home <- right (parseName "home")
  user <- right (parseName "user")
  x <- right (parseName "x")
  nameA <- right (parseName "a")
  nameC <- right (parseName "c")
  nameD <- right (parseName "d")
  exact <- right (parseFact "users.\"first.last\".p = [1]")
  dotted <- right (parseFact "users.first.last.p = [1]")
  let path = PathArgument ["users", "first.last"]
      arguments = Map.fromList [(hm, path), (home, path)]
      satisfied evidence = do
        grounded <- right (instantiateWith arguments validated (Query [a] [b] mempty))
        pure (purposeCalls (Galois.upper (relation grounded) (requirement evidence)))
      run given call = () <$ instantiateWith (Map.fromList given) validated (Query [call] [] mempty)
      needs = Map.fromList [(user, ValueKind), (x, PathKind)]
      failure kind given column name = InvalidArgument
        (ArgumentError name kind given (Location "purposes" 4 column) (nameC :| [nameD]) needs)
  equal "segments keep a dotted component" [["users", "first.last", "p"]]
    [pathSegments declared | Assign declared _ <- [exact]]
  equal "dotted text does not tell the paths apart" False (exact == dotted)
  satisfied exact >>= equal "resolved paths meet concrete evidence" (Set.fromList [a, b])
  satisfied dotted >>= equal "a different path is no evidence" Set.empty

  equal "needs are transitive" needs (ruleRequired validated nameC)
  equal "a path needs a path argument" (Map.singleton hm PathKind) (ruleRequired validated nameA)
  expectError "a missing argument" (failure PathKind Nothing 8 x) (run [] c)
  expectError "a value for a path" (failure PathKind (Just ValueKind) 8 x) (run [(x, ValueArgument (Text "y"))] c)
  expectError "a path for a value" (failure ValueKind (Just PathKind) 13 user)
    (run [(x, path), (user, path)] c)
  expectError "the root is no option" (EmptyPath (Location "purposes" 4 8) x)
    (run [(x, PathArgument []), (user, ValueArgument (Number 1))] c)
  where
    source = Text.unlines
      [ "a <= { @hm.p = [1] }"
      , "b <= { @home.p has 1 }"
      , "c <= { d }"
      , "d <= { @x = @user }"
      ]

projects :: IO ()
projects = do
  let source name text = Source name (Text.unlines text)
      net = source "props/net/net.dsl" ["bluetooth <= { hw.bluetooth = true, unsafe ```nix", "import ./shared.nix", "``` }"]
      audio = source "props/audio/audio.dsl" ["audio <= { bluetooth, unsafe ```nix", "import ./shared.nix", "``` }"]
      mixer = source "props/audio/mixer.dsl" ["", "  mixer <= { audio, unsafe ```nix", "import ./shared.nix", "``` }"]
      other = source "/etc/other.dsl" ["other <= { hw.bluetooth = false }"]
      sources = [net, audio, mixer, other]
  project <- right (loadProject sources)
  equal "sources are sorted"
    ["/etc/other.dsl", "props/audio/audio.dsl", "props/audio/mixer.dsl", "props/net/net.dsl"]
    (projectSources project)
  forM_ (permutations sources) $ \order -> do
    reordered <- right (loadProject (order ++ [net]))
    equal "sources do not depend on order" (projectSources project) (projectSources reordered)
    equal "rules do not depend on order"
      (ruleLocations (projectParsed project)) (ruleLocations (projectParsed reordered))

  mixerCall <- right (parseCall "mixer")
  grounded <- right (instantiate (projectRules project) (Query [mixerCall] [] mempty))
  let forward = Galois.lower (relation grounded) (rootPurposes grounded)
  equal "each block has its own place"
    ["props/audio/audio.dsl:1:30", "props/audio/mixer.dsl:2:28", "props/net/net.dsl:1:44"]
    (map (renderLocation . unsafeLocation) (Set.toAscList (requirementUnsafe forward)))
  equal "a rule nobody selects adds nothing" [] (conflicts forward)
  mixerName <- right (parseName "mixer")
  equal "a rule knows its location" (Just (Location "props/audio/mixer.dsl" 2 3))
    (ruleLocation (projectRules project) mixerName)
  bare <- right (parse "x <= {}")
  equal "text without a path has the source purposes" ["purposes:1:1"]
    (map (renderLocation . snd) (ruleLocations bare))

  let failure label expected sources' = case loadProject sources' of
        Left err -> equal label expected (lines (show err))
        Right _ -> fail (label ++ ": expected an error")
  failure "a duplicate names every definition"
    ["props/dup.dsl:2:1: duplicate rule bluetooth", "props/net/net.dsl:1:1: duplicate rule bluetooth"]
    [net, source "props/dup.dsl" ["", "bluetooth <= {}"]]
  failure "a cycle across sources names each rule"
    ["a.dsl:1:1: cycle among rules: a, b", "b.dsl:1:1: cycle among rules: a, b"]
    [source "b.dsl" ["b <= { a }"], source "a.dsl" ["a <= { b }"]]
  failure "an undefined call names its rule" ["a.dsl:1:1: in rule a: undefined call b"]
    [source "a.dsl" ["a <= { b }"]]
  failure "a source named twice with different text" ["props/net/net.dsl: given twice with different text"]
    [net, net { sourceText = "" }]
  failure "a source needs a name" ["a source needs a name"] [source "" []]
  case loadProject [source "b.dsl" ["b <= {", "  p = }"]] of
    Left (SyntaxError err) ->
      unless ("b.dsl:2:7: unexpected" `isPrefixOf` show err) (fail ("syntax error: " ++ show err))
    _ -> fail "expected a syntax error"

joinLaws :: [Requirements] -> IO ()
joinLaws samples =
  forM_ [(x, y, z) | x <- samples, y <- samples, z <- samples] $ \(x, y, z) -> do
    equal "union is idempotent" x (x <> x)
    equal "union is commutative" (x <> y) (y <> x)
    equal "union is associative" ((x <> y) <> z) (x <> (y <> z))
    equal "below follows the join" (x <> y == y) (Galois.below x y)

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
