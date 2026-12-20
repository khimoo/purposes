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
  , parseSource
  , ruleNames
  , Location(..)
  , renderLocation
  , ruleLocations
  , ruleLocation
  , validate
  , Prefixes
  , prefixes
  , instantiate
  , instantiateWith
  , relation
  , Name
  , nameText
  , parseName
  , Path
  , pathText
  , pathSegments
  , parsePath
  , Value(..)
  , Call(..)
  , parseCall
  , Fact(..)
  , parseFact
  , UnsafeModule(..)
  , Requirements
  , requirement
  , requirementFacts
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
import Data.Char (isAlphaNum)
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (traverse_)
import Data.Graph (SCC(..), stronglyConnComp)
import Data.List (intercalate)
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
import qualified Text.Parsec.Error as Error

newtype Name = Name Text deriving (Eq, Ord, Show)

-- | An option path. A component of a concrete path can be any text, even with
-- dots, so only 'pathSegments' tells all paths apart.
newtype Path = Path (NonEmpty Text) deriving (Eq, Ord, Show)

-- | A 'List' is an exact finite sequence: order and multiplicity matter.
data Value = Text String | Number Integer | Boolean Bool | Package Path | List [Value]
  deriving (Eq, Ord, Show)

data Call a = Call Name [a]
  deriving (Eq, Ord, Show, Functor, Foldable, Traversable)

-- | 'Unsafe' holds no value, so parameters cannot reach it.
data Fact a = Assign Path a | Member Path a | Unsafe UnsafeModule
  deriving (Eq, Ord, Show, Functor, Foldable, Traversable)

-- | A module expression in Nix, which the compiler never interprets. The place
-- of its opening fence identifies it.
data UnsafeModule = UnsafeModule
  { unsafeLocation :: Location
  , unsafePath :: [Text]
  -- ^ The option path at which the module applies; empty for the top level.
  , unsafeCode :: Text
  } deriving (Eq, Ord, Show)

data Expr = Constant Value | Parameter Name | Sequence [Expr]

data Clause a = Invoke (Call a) | Assert (Fact a)
  deriving (Functor, Foldable, Traversable)

-- | A 1-based line and column in a named source.
data Location = Location
  { locationSource :: FilePath
  , locationLine :: Int
  , locationColumn :: Int
  } deriving (Eq, Ord, Show)

data Rule = Rule Location Name [Name] [Clause Expr]

type Rules = Map.Map Name Rule

-- | Rules in declaration order. '(<>)' puts the rules of several sources into
-- one namespace; 'validate' then rejects a name that two of them define.
newtype Parsed = Parsed [Rule]
newtype Validated = Validated Rules

instance Semigroup Parsed where
  Parsed a <> Parsed b = Parsed (a ++ b)

instance Monoid Parsed where
  mempty = Parsed []

data Slot = Equality Path | Membership Path deriving (Eq, Ord, Show)
data Requirements = Requirements (Map.Map Slot (Set.Set Value)) (Set.Set UnsafeModule)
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
  Unsafe block -> Requirements Map.empty (Set.singleton block)
  where
    one slot value = Requirements (Map.singleton slot (Set.singleton value)) Set.empty

-- | Assignments and memberships in path and value order within each kind.
requirementFacts :: Requirements -> [Fact Value]
requirementFacts (Requirements rows _) =
  [fact value | (slot, values) <- Map.toAscList rows, fact <- fieldFact slot, value <- Set.toAscList values]
  where
    fieldFact (Equality path) = [Assign path]
    fieldFact (Membership path) = [Member path]

requirementUnsafe :: Requirements -> Set.Set UnsafeModule
requirementUnsafe (Requirements _ blocks) = blocks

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

-- | Shows @source:line:column: message@ on one line.
instance Show ParseError where
  show (ParseError err) = renderLocation (positionLocation (P.errorPos err)) ++ ": " ++ messages
    where
      messages = intercalate "; " $ lines $ dropWhile (== '\n') $
        Error.showErrorMessages "or" "unknown parse error" "expecting" "unexpected" "end of input"
          (Error.errorMessages err)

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
  | UnmappedPath Location Path
  -- ^ The first component of a declared path has no prefix.
  | EmptyPath Location Path
  -- ^ The prefix of a declared path leaves no option to set.
  deriving Eq

instance Show Error where
  show (UndefinedCall name) = "undefined call " ++ renderName name
  show (ArityMismatch name expected actual) = "arity error in " ++ renderName name
    ++ ": expected " ++ show expected ++ ", got " ++ show actual
  show (UnboundParameter name) = "unbound parameter " ++ renderName name
  show (PurposeOutsideUniverse (Call name arguments)) =
    "purpose outside the grounded universe: " ++ renderName name ++ " " ++ show arguments
  show (UnmappedPath location path) =
    renderLocation location ++ ": no prefix is given for the path " ++ Text.unpack (pathText path)
  show (EmptyPath location path) =
    renderLocation location ++ ": the path " ++ Text.unpack (pathText path) ++ " names no option under its prefix"

instance Exception Error

nameText :: Name -> Text
nameText (Name name) = name

renderName :: Name -> String
renderName = Text.unpack . nameText

inRule :: Name -> String -> String
inRule name message = "in rule " ++ renderName name ++ ": " ++ message

pathText :: Path -> Text
pathText = Text.intercalate "." . pathSegments

pathSegments :: Path -> [Text]
pathSegments (Path segments) = NonEmpty.toList segments

renderLocation :: Location -> String
renderLocation (Location source line column) = source ++ ":" ++ show line ++ ":" ++ show column

positionLocation :: P.SourcePos -> Location
positionLocation position = Location (P.sourceName position) (P.sourceLine position) (P.sourceColumn position)

-- | Parses text without a path. Its locations name the source @purposes@.
parse :: Text -> Either ParseError Parsed
parse = parseSource "purposes"

-- | Parses the source with the given name. Locations use the name unchanged.
parseSource :: FilePath -> Text -> Either ParseError Parsed
parseSource source = parseText source (Parsed <$> P.many ruleParser)

ruleNames :: Parsed -> [Name]
ruleNames (Parsed rules) = [name | Rule _ name _ _ <- rules]

-- | Every definition in declaration order, including repeated names.
ruleLocations :: Parsed -> [(Name, Location)]
ruleLocations (Parsed rules) = [(name, location) | Rule location name _ _ <- rules]

ruleLocation :: Validated -> Name -> Maybe Location
ruleLocation (Validated rules) name = fmap (\(Rule location _ _ _) -> location) (Map.lookup name rules)

parseName :: Text -> Either ParseError Name
parseName = parseText "name" nameParser

parsePath :: Text -> Either ParseError Path
parsePath = parseText "path" pathParser

parseCall :: Text -> Either ParseError (Call Value)
parseCall = parseText "call" (groundParser (callParser exprParser))

-- | A fact about a concrete option path, in which a string literal can spell a
-- component, as in @users."first.last".enable = true@. An unsafe block is no
-- such fact: its identity is its place in a source, so take it from a 'Node'.
parseFact :: Text -> Either ParseError (Fact Value)
parseFact = parseText "fact" (groundParser (factParser (pathOf (segmentParser <|> quoted))))
  where
    quoted = Text.pack <$> stringLiteral

parseText :: String -> Parser a -> Text -> Either ParseError a
parseText label parser = either (Left . ParseError) Right . P.parse (P.spaces *> parser <* P.eof) label . Text.unpack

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
nameParser = Name <$> segmentParser

segmentParser :: Parser Text
segmentParser = lexeme (Text.pack <$> ((:) <$> (P.letter <|> P.char '_') <*> P.many nameChar))

pathParser :: Parser Path
pathParser = pathOf segmentParser

pathOf :: Parser Text -> Parser Path
pathOf segment = Path <$> ((:|) <$> segment <*> P.many (symbol "." *> segment))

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
      path@(Path (first :| rest)) <- pathParser
      case (first, rest) of
        ("true", []) -> pure (Constant (Boolean True))
        ("false", []) -> pure (Constant (Boolean False))
        (parameter, []) -> pure (Parameter (Name parameter))
        ("pkgs", _) -> pure (Constant (Package path))
        _ -> fail "a value path must start with pkgs."

-- | The facts with a value. Their option paths use the given parser.
factParser :: Parser Path -> Parser (Fact Expr)
factParser path = fieldFact <|> memberFact
  where
    fieldFact = do
      (field, operation) <- P.try $
        (,) <$> path <*> ((Assign <$ symbol "=") <|> (Member <$ keyword "has"))
      operation field <$> exprParser

    memberFact = do
      value <- P.try (exprParser <* keyword "in")
      field <- path
      pure (Member field value)

-- | @unsafe@ or @prefix.unsafe@, then a fenced block. A path that ends in
-- @unsafe@ still names an option when an operator follows it.
unsafeParser :: Parser (Fact a)
unsafeParser = do
  destination <- P.try $ do
    Path segments <- pathParser
    unless (NonEmpty.last segments == "unsafe") P.parserZero
    P.notFollowedBy (void (symbol "=") <|> keyword "has" <|> keyword "in")
    pure (NonEmpty.init segments)
  location <- positionLocation <$> P.getPosition
  Unsafe . UnsafeModule location destination <$> lexeme (fenceParser (locationLine location))

-- | The text between the fence lines, unchanged. As in Markdown, the closing
-- fence is at least as long as the opening one. It ends the block only if the
-- rest of its line is blank or continues the rule with a comma or a brace.
fenceParser :: Int -> Parser Text
fenceParser opened = do
  fence <- P.try (P.string "```") P.<?> "a ```nix block"
  longer <- P.many (P.char '`')
  blanks *> P.string "nix" *> blanks *> void P.endOfLine
  Text.pack . concat <$> body (length (fence ++ longer))
  where
    blanks = P.skipMany (P.oneOf " \t")

    body size = ([] <$ P.try (closing size)) <|> ((:) <$> line <*> body size)

    closing size = do
      blanks
      ticks <- P.many1 (P.char '`')
      when (length ticks < size) P.parserZero
      P.lookAhead (blanks *> (void (P.oneOf ",}\r\n") <|> P.eof))

    line = do
      text <- P.many (P.satisfy (/= '\n'))
      (text ++ "\n") <$ P.char '\n'
        <|> fail ("the unsafe block opened on line " ++ show opened ++ " has no closing fence")

ruleParser :: Parser Rule
ruleParser = do
  location <- positionLocation <$> P.getPosition
  name <- nameParser
  parameters <- argsParser nameParser
  void (symbol "<=")
  clauses <- P.between (symbol "{") (symbol "}") (P.sepEndBy clause (symbol ","))
  pure (Rule location name parameters clauses)
  where
    clause = (Assert <$> (unsafeParser <|> factParser pathParser))
      <|> (Invoke <$> callParser exprParser)

validate :: Parsed -> Either ValidationError Validated
validate (Parsed declarations) = do
  checkUnique DuplicateRule [name | Rule _ name _ _ <- declarations]
  traverse_ checkRule declarations
  traverse_ checkCycle $ stronglyConnComp
    [(name, name, [callee | Invoke (Call callee _) <- body]) | Rule _ name _ body <- declarations]
  pure (Validated rules)
  where
    rules = Map.fromList [(name, rule) | rule@(Rule _ name _ _) <- declarations]

    checkRule (Rule _ name parameters body) = do
      when (name == Name "unsafe") (Left (ReservedRule name))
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
    Just rule@(Rule _ _ parameters _)
      | length parameters == length arguments -> Right rule
      | otherwise -> Left (ArityMismatch name (length parameters) (length arguments))

resolve :: Map.Map Name Value -> Expr -> Either Error Value
resolve _ (Constant value) = Right value
resolve bindings (Sequence items) = List <$> traverse (resolve bindings) items
resolve bindings (Parameter name) =
  maybe (Left (UnboundParameter name)) Right (Map.lookup name bindings)

-- | Where the first component of each declared option path leads.
data Prefixes = Identity | Prefixes (Map.Map Name [Text])
  deriving (Eq, Show)

-- | Replaces the first component of every path. A path whose first component
-- has no entry is an error. A bare @unsafe@ has no component to replace.
prefixes :: Map.Map Name [Text] -> Prefixes
prefixes = Prefixes

-- | 'instantiateWith' with declared paths taken as concrete.
instantiate :: Validated -> Query -> Either Error Grounded
instantiate = instantiateWith Identity

-- | Grounds the query. Only rules that it reaches have their paths replaced.
-- The paths in 'queryHave' are already concrete.
instantiateWith :: Prefixes -> Validated -> Query -> Either Error Grounded
instantiateWith mapping (Validated rules) query = do
  graph <- foldM visit Map.empty (queryRoots query ++ queryCandidates query)
  pure (Grounded (Purposes (Set.fromList (queryRoots query))) graph)
  where
    visit graph call = fst <$> expand mapping rules graph call

expand :: Prefixes -> Rules -> Graph -> Call Value -> Either Error (Graph, Requirements)
expand mapping rules graph call@(Call _ arguments) =
  case Map.lookup call graph of
    Just node -> pure (graph, nodeLeaves node)
    Nothing -> do
      Rule location _ parameters body <- findRule rules call
      let bindings = Map.fromList (zip parameters arguments)
      clauses <- traverse (traverse (resolve bindings)) body
      placed <- traverse (place mapping location) [fact | Assert fact <- clauses]
      let children = nubOrd [child | Invoke child <- clauses]
          facts = foldMap requirement placed
      (subgraph, leaves) <- foldM expandChild (graph, facts) children
      let node = Node children facts leaves
      pure (Map.insert call node subgraph, leaves)
  where
    expandChild (visited, leaves) child = do
      (visited', childLeaves) <- expand mapping rules visited child
      pure (visited', leaves <> childLeaves)

-- | Makes the option path of a fact from the rule at the location concrete.
place :: Prefixes -> Location -> Fact a -> Either Error (Fact a)
place Identity _ fact = Right fact
place (Prefixes mapping) location fact = case fact of
  Assign path value -> (`Assign` value) <$> option path
  Member path value -> (`Member` value) <$> option path
  Unsafe block -> case unsafePath block of
    [] -> Right fact
    first : rest -> do
      path <- replace (unsafeLocation block) (Path (first :| rest ++ ["unsafe"])) first rest
      Right (Unsafe block { unsafePath = path })
  where
    option path@(Path (first :| rest)) =
      replace location path first rest
        >>= maybe (Left (EmptyPath location path)) (Right . Path) . NonEmpty.nonEmpty
    replace at path first rest =
      maybe (Left (UnmappedPath at path)) (Right . (++ rest)) (Map.lookup (Name first) mapping)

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
