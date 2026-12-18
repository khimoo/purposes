{-# LANGUAGE DeriveFoldable #-}
{-# LANGUAGE DeriveFunctor #-}
{-# LANGUAGE DeriveTraversable #-}
{-# LANGUAGE OverloadedStrings #-}

module Purposes
  ( Parsed
  , Validated
  , Grounded
  , ParseError
  , ValidationError(..)
  , Error(..)
  , parse
  , ruleNames
  , validate
  , instantiate
  , relation
  , Name
  , nameText
  , parseName
  , Path
  , pathText
  , parsePath
  , Value(..)
  , Call(..)
  , parseCall
  , Fact(..)
  , parseFact
  , UnsafeFile
  , unsafeFileText
  , parseUnsafeFile
  , Requirements
  , requirement
  , requirementFacts
  , requirementAssumptions
  , requirementUnsafe
  , Conflict(..)
  , conflictDetails
  , conflicts
  , Query(..)
  , Purposes
  , purposeCalls
  , rootPurposes
  , selectPurposes
  , Node(..)
  , groundedNodes
  , module Galois
  ) where

import Control.Exception (Exception, throw)
import Control.Monad (foldM, unless, void, when)
import Data.Char (isAlphaNum, isAsciiLower, isAsciiUpper, isDigit)
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (traverse_)
import Data.Graph (SCC(..), stronglyConnComp)
import Data.List (intercalate, isSuffixOf)
import Data.List.NonEmpty (NonEmpty(..))
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import Galois
import qualified Text.Parsec as P
import Text.Parsec ((<|>))
import Text.Parsec.Language (emptyDef)
import Text.Parsec.String (Parser)
import qualified Text.Parsec.Token as Token

newtype Name = Name Text deriving (Eq, Ord, Show)
newtype Path = Path (NonEmpty Name) deriving (Eq, Ord, Show)

-- | A 'List' is an exact finite sequence: order and multiplicity matter.
data Value = Text String | Number Integer | Boolean Bool | Package Path | List [Value]
  deriving (Eq, Ord, Show)

data Call a = Call Name [a]
  deriving (Eq, Ord, Show, Functor, Foldable, Traversable)

-- | 'Unsafe' names a manually written module that the compiler never reads.
-- It holds no value, so parameters cannot reach it.
data Fact a = Assign Path a | Member Path a | Assume a | Unsafe UnsafeFile
  deriving (Eq, Ord, Show, Functor, Foldable, Traversable)

-- | A file name without directories that ends in @.nix@.
newtype UnsafeFile = UnsafeFile Text deriving (Eq, Ord, Show)

data Expr = Constant Value | Parameter Name | Sequence [Expr]

data Clause a = Invoke (Call a) | Assert (Fact a)
  deriving (Functor, Foldable, Traversable)

data Rule = Rule Name [Name] [Clause Expr]

type Rules = Map.Map Name Rule

newtype Parsed = Parsed [Rule]
newtype Validated = Validated Rules

data Slot = Equality Path | Membership Path | Assumption deriving (Eq, Ord, Show)
data Requirements = Requirements (Map.Map Slot (Set.Set Value)) (Set.Set UnsafeFile)
  deriving (Eq, Show)

instance Semigroup Requirements where
  Requirements a u <> Requirements b v = Requirements (normalize (Map.unionWith Set.union a b)) (Set.union u v)

instance Monoid Requirements where
  mempty = Requirements Map.empty Set.empty

instance Join Requirements

-- | Drops each membership that an exact list at the same path already contains,
-- so @p has x@ is below @p = [x]@ under the join order.
normalize :: Map.Map Slot (Set.Set Value) -> Map.Map Slot (Set.Set Value)
normalize rows = Map.filter (not . Set.null) (Map.mapWithKey prune rows)
  where
    prune (Membership path) members = Set.filter (not . listed path) members
    prune _ values = values
    listed path member = any (contains member) (Map.findWithDefault Set.empty (Equality path) rows)
    contains member (List items) = member `elem` items
    contains _ _ = False

requirement :: Fact Value -> Requirements
requirement fact = case fact of
  Assign path value -> one (Equality path) value
  Member path value -> one (Membership path) value
  Assume value -> one Assumption value
  Unsafe file -> Requirements Map.empty (Set.singleton file)
  where
    one slot value = Requirements (Map.singleton slot (Set.singleton value)) Set.empty

-- | Assignments and memberships in path and value order within each kind.
requirementFacts :: Requirements -> [Fact Value]
requirementFacts (Requirements rows _) =
  [fact value | (slot, values) <- Map.toAscList rows, fact <- fieldFact slot, value <- Set.toAscList values]
  where
    fieldFact (Equality path) = [Assign path]
    fieldFact (Membership path) = [Member path]
    fieldFact Assumption = []

requirementAssumptions :: Requirements -> Set.Set Value
requirementAssumptions (Requirements rows _) = Map.findWithDefault Set.empty Assumption rows

requirementUnsafe :: Requirements -> Set.Set UnsafeFile
requirementUnsafe (Requirements _ files) = files

-- | A path whose exact values disagree, or whose members its exact value lacks.
data Conflict = Conflict
  { conflictPath :: Path
  , conflictValues :: Set.Set Value
  , conflictMissing :: Set.Set Value
  } deriving (Eq, Show)

conflicts :: Requirements -> [(Path, Set.Set Value)]
conflicts requirements =
  [(conflictPath conflict, conflictValues conflict) | conflict <- conflictDetails requirements]

conflictDetails :: Requirements -> [Conflict]
conflictDetails (Requirements rows _) =
  [ Conflict path values missing
  | (Equality path, values) <- Map.toAscList rows
  -- Normalization already removed every member that some exact list contains.
  , let missing = Map.findWithDefault Set.empty (Membership path) rows
  , Set.size values > 1 || not (Set.null missing)
  ]

data Query = Query
  { queryRoots :: [Call Value]
  , queryCandidates :: [Call Value]
  , queryHave :: Requirements
  } deriving (Eq, Show)

data Node = Node
  { nodeCalls :: [Call Value]
  , nodeFacts :: Requirements
  , nodeLeaves :: Requirements
  } deriving (Eq, Show)

type Graph = Map.Map (Call Value) Node

newtype Purposes = Purposes (Set.Set (Call Value)) deriving (Eq, Ord, Show)
data Grounded = Grounded Purposes Graph

purposeCalls :: Purposes -> Set.Set (Call Value)
purposeCalls (Purposes calls) = calls

rootPurposes :: Grounded -> Purposes
rootPurposes (Grounded roots _) = roots

groundedNodes :: Grounded -> Map.Map (Call Value) Node
groundedNodes (Grounded _ graph) = graph

newtype ParseError = ParseError P.ParseError deriving Eq

instance Show ParseError where
  show (ParseError err) = show err

data ValidationError
  = DuplicateRule Name
  | DuplicateParameter Name Name
  | ReservedRule Name
  | ReservedParameter Name Name
  | InvalidRule Name Error
  | RuleCycle [Name]
  deriving Eq

instance Show ValidationError where
  show (DuplicateRule name) = "duplicate rule " ++ renderName name
  show (DuplicateParameter name parameter) =
    inRule name ("duplicate parameter " ++ renderName parameter)
  show (ReservedRule name) = renderName name ++ " is reserved"
  show (ReservedParameter name parameter) =
    inRule name ("reserved parameter " ++ renderName parameter)
  show (InvalidRule name err) = inRule name (show err)
  show (RuleCycle names) = "cycle among rules: " ++ intercalate ", " (map renderName names)

data Error
  = UndefinedCall Name
  | ArityMismatch Name Int Int
  | UnboundParameter Name
  | PurposeOutsideUniverse (Call Value)
  deriving Eq

instance Show Error where
  show (UndefinedCall name) = "undefined call " ++ renderName name
  show (ArityMismatch name expected actual) = "arity error in " ++ renderName name
    ++ ": expected " ++ show expected ++ ", got " ++ show actual
  show (UnboundParameter name) = "unbound parameter " ++ renderName name
  show (PurposeOutsideUniverse (Call name arguments)) =
    "purpose outside the grounded universe: " ++ renderName name ++ " " ++ show arguments

instance Exception Error

nameText :: Name -> Text
nameText (Name name) = name

renderName :: Name -> String
renderName = Text.unpack . nameText

inRule :: Name -> String -> String
inRule name message = "in rule " ++ renderName name ++ ": " ++ message

pathText :: Path -> Text
pathText (Path names) = Text.intercalate "." (map nameText (NonEmpty.toList names))

parse :: Text -> Either ParseError Parsed
parse = parseText "purposes" (Parsed <$> P.many ruleParser)

ruleNames :: Parsed -> [Name]
ruleNames (Parsed rules) = [name | Rule name _ _ <- rules]

parseName :: Text -> Either ParseError Name
parseName = parseText "name" nameParser

parsePath :: Text -> Either ParseError Path
parsePath = parseText "path" pathParser

parseCall :: Text -> Either ParseError (Call Value)
parseCall = parseText "call" (groundParser (callParser exprParser))

parseFact :: Text -> Either ParseError (Fact Value)
parseFact = parseText "fact" (groundParser factParser)

unsafeFileText :: UnsafeFile -> Text
unsafeFileText (UnsafeFile file) = file

parseUnsafeFile :: Text -> Either ParseError UnsafeFile
parseUnsafeFile =
  either (Left . ParseError) Right . P.parse (P.many P.anyChar >>= either fail pure . unsafeFile) "unsafe file" . Text.unpack

-- | Directories, a leading dot or dash, and characters outside ASCII letters,
-- digits, @.@, @_@ and @-@ are rejected, so a resolver can treat the name as a
-- key or join it to one directory.
unsafeFile :: String -> Either String UnsafeFile
unsafeFile file = case file of
  first : _
    | ".nix" `isSuffixOf` file && length file > 4 && leading first && all allowed file ->
        Right (UnsafeFile (Text.pack file))
  _ -> Left ("unsafe expects a file name such as \"bluetooth.nix\", got " ++ show file)
  where
    leading char = isAsciiLower char || isAsciiUpper char || isDigit char || char == '_'
    allowed char = leading char || char == '.' || char == '-'

parseText :: String -> Parser a -> Text -> Either ParseError a
parseText label parser =
  either (Left . ParseError) Right . P.parse (P.spaces *> parser <* P.eof) label . Text.unpack

groundParser :: Traversable t => Parser (t Expr) -> Parser (t Value)
groundParser parser = parser >>= traverse (either (fail . show) pure . resolve Map.empty)

lexeme :: Parser a -> Parser a
lexeme parser = parser <* P.spaces

symbol :: String -> Parser String
symbol = lexeme . P.string

nameChar :: Parser Char
nameChar = P.satisfy (\char -> isAlphaNum char || char == '_' || char == '-')

keyword :: String -> Parser ()
keyword word = lexeme (P.try (P.string word *> P.notFollowedBy nameChar))

nameParser :: Parser Name
nameParser = lexeme (Name . Text.pack <$> ((:) <$> (P.letter <|> P.char '_') <*> P.many nameChar))

pathParser :: Parser Path
pathParser = Path <$> ((:|) <$> nameParser <*> P.many (symbol "." *> nameParser))

parens :: Parser a -> Parser a
parens = P.between (symbol "(") (symbol ")")

argsParser :: Parser a -> Parser [a]
argsParser item = P.option [] (parens (P.sepBy item (symbol ",")))

callParser :: Parser a -> Parser (Call a)
callParser item = Call <$> nameParser <*> argsParser item

stringLiteral :: Parser String
stringLiteral = Token.stringLiteral (Token.makeTokenParser emptyDef)

exprParser :: Parser Expr
exprParser = (Constant . Text <$> stringLiteral)
  <|> (Constant . Number <$> integer)
  <|> (Sequence <$> P.between (symbol "[") (symbol "]") (P.sepBy exprParser (symbol ",")))
  <|> named
  where
    integer = lexeme $ do
      sign <- P.option "" (P.string "-")
      digits <- P.many1 P.digit
      P.notFollowedBy nameChar
      pure (read (sign ++ digits))

    named = do
      path@(Path (name :| rest)) <- pathParser
      case (name, rest) of
        (Name "true", []) -> pure (Constant (Boolean True))
        (Name "false", []) -> pure (Constant (Boolean False))
        (parameter, []) -> pure (Parameter parameter)
        (Name "pkgs", _) -> pure (Constant (Package path))
        _ -> fail "a value path must start with pkgs."

factParser :: Parser (Fact Expr)
factParser = fieldFact <|> memberFact <|> assumption <|> unsafe
  where
    fieldFact = do
      (field, operation) <- P.try $
        (,) <$> pathParser <*> ((Assign <$ symbol "=") <|> (Member <$ keyword "has"))
      operation field <$> exprParser

    memberFact = do
      value <- P.try (exprParser <* keyword "in")
      field <- pathParser
      pure (Member field value)

    assumption = Assume <$> (keyword "assume" *> parens exprParser)

    unsafe = Unsafe <$> (keyword "unsafe" *> parens (stringLiteral >>= either fail pure . unsafeFile))

ruleParser :: Parser Rule
ruleParser = do
  name <- nameParser
  parameters <- argsParser nameParser
  void (symbol "<=")
  clauses <- P.between (symbol "{") (symbol "}") (P.sepEndBy clause (symbol ","))
  pure (Rule name parameters clauses)
  where
    clause = (Assert <$> factParser) <|> (Invoke <$> callParser exprParser)

validate :: Parsed -> Either ValidationError Validated
validate (Parsed declarations) = do
  checkUnique DuplicateRule [name | Rule name _ _ <- declarations]
  traverse_ checkRule declarations
  traverse_ checkCycle $ stronglyConnComp
    [(name, name, [callee | Invoke (Call callee _) <- body]) | Rule name _ body <- declarations]
  pure (Validated rules)
  where
    rules = Map.fromList [(name, rule) | rule@(Rule name _ _) <- declarations]

    checkRule (Rule name parameters body) = do
      when (name `elem` [Name "assume", Name "unsafe"]) (Left (ReservedRule name))
      checkUnique (DuplicateParameter name) parameters
      traverse_ (checkParameter name) parameters
      traverse_ (checkClause name (Set.fromList parameters)) body

    checkParameter name parameter =
      when (parameter `elem` [Name "true", Name "false"]) $
        Left (ReservedParameter name parameter)

    checkClause name parameters clause = do
      traverse_ checkValue clause
      case clause of
        Invoke call -> either (Left . InvalidRule name) (const (Right ())) (findRule rules call)
        Assert _ -> pure ()
      where
        checkValue (Constant _) = pure ()
        checkValue (Sequence items) = traverse_ checkValue items
        checkValue (Parameter parameter) =
          unless (Set.member parameter parameters) $
            Left (InvalidRule name (UnboundParameter parameter))

    checkCycle (AcyclicSCC _) = pure ()
    checkCycle (CyclicSCC names) = Left (RuleCycle names)

checkUnique :: Ord a => (a -> e) -> [a] -> Either e ()
checkUnique duplicate = go Set.empty
  where
    go _ [] = pure ()
    go seen (item : rest)
      | Set.member item seen = Left (duplicate item)
      | otherwise = go (Set.insert item seen) rest

findRule :: Rules -> Call a -> Either Error Rule
findRule rules (Call name arguments) =
  case Map.lookup name rules of
    Nothing -> Left (UndefinedCall name)
    Just rule@(Rule _ parameters _)
      | length parameters == length arguments -> Right rule
      | otherwise -> Left (ArityMismatch name (length parameters) (length arguments))

resolve :: Map.Map Name Value -> Expr -> Either Error Value
resolve _ (Constant value) = Right value
resolve bindings (Sequence items) = List <$> traverse (resolve bindings) items
resolve bindings (Parameter name) =
  maybe (Left (UnboundParameter name)) Right (Map.lookup name bindings)

instantiate :: Validated -> Query -> Either Error Grounded
instantiate (Validated rules) query = do
  graph <- foldM visit Map.empty (queryRoots query ++ queryCandidates query)
  pure (Grounded (Purposes (Set.fromList (queryRoots query))) graph)
  where
    visit graph call = fst <$> expand rules graph call

expand :: Rules -> Graph -> Call Value -> Either Error (Graph, Requirements)
expand rules graph call@(Call _ arguments) =
  case Map.lookup call graph of
    Just node -> pure (graph, nodeLeaves node)
    Nothing -> do
      Rule _ parameters body <- findRule rules call
      let bindings = Map.fromList (zip parameters arguments)
      clauses <- traverse (traverse (resolve bindings)) body
      let children = nubOrd [child | Invoke child <- clauses]
          facts = foldMap requirement [fact | Assert fact <- clauses]
      (subgraph, leaves) <- foldM expandChild (graph, facts) children
      let node = Node children facts leaves
      pure (Map.insert call node subgraph, leaves)
  where
    expandChild (visited, leaves) child = do
      (visited', childLeaves) <- expand rules visited child
      pure (visited', leaves <> childLeaves)

-- | Select calls in this grounded graph for a forward lookup.
selectPurposes :: Grounded -> [Call Value] -> Either Error Purposes
selectPurposes grounded = checkedPurposes (groundedNodes grounded) . Set.fromList

checkedPurposes :: Graph -> Set.Set (Call Value) -> Either Error Purposes
checkedPurposes graph calls =
  case Set.lookupMin (Set.filter (`Map.notMember` graph) calls) of
    Nothing -> Right (Purposes calls)
    Just unknown -> Left (PurposeOutsideUniverse unknown)

-- | The universe includes the roots, candidates, and their dependencies.
-- 'lower' throws 'PurposeOutsideUniverse' if given a selection with a call
-- outside that universe. Use 'selectPurposes' to check calls before lowering.
relation :: Grounded -> Connection Purposes Requirements
relation (Grounded _ graph) = Connection forward (Purposes . upper connection)
  where
    connection = fromRelation (Map.map nodeLeaves graph)
    forward (Purposes calls) =
      case checkedPurposes graph calls of
        Left err -> throw err
        Right _ -> lower connection calls
