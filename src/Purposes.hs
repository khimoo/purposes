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
  , ArgumentKind(..)
  , ruleRequired
  , Argument(..)
  , Arguments
  , ArgumentError(..)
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
import Control.Monad (foldM, guard, unless, void, when)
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

data Fact a = Assign Path a | Member Path a | Unsafe UnsafeModule
  deriving (Eq, Ord, Show, Functor, Foldable, Traversable)

-- | A module expression in Nix, which the compiler never interprets. The place
-- of its opening fence identifies it.
data UnsafeModule = UnsafeModule
  { unsafeLocation :: Location
  , unsafePath :: [Text]
  -- ^ The option path at which the module applies; empty for the top level.
  , unsafeArguments :: [Value]
  -- ^ The values to which the module expression is applied, in order.
  , unsafeCode :: Text
  } deriving (Eq, Ord, Show)

-- | 'Reference' is a named argument, written @\@name@. Parameters of rules have
-- a separate namespace.
data Expr = Constant Value | Parameter Name | Reference Location Name | Sequence [Expr]

-- | A declared option path: a literal, or components below a named argument.
data Target literal = Literal literal | Under Location Name [Text]

data Operator = Equals | Includes

data Setting path = Setting Operator path Expr

data Clause
  = Invoke (Call Expr)
  | Assert (Setting (Target Path))
  | Embed Location (Target [Text]) [Expr] Text

-- | What a named argument stands for.
data ArgumentKind = PathKind | ValueKind deriving (Eq, Ord)

instance Show ArgumentKind where
  show PathKind = "Path"
  show ValueKind = "Value"

-- | A named argument. The components of a path replace @\@name@ at the start of
-- an option path, and an empty list is the root.
data Argument = PathArgument [Text] | ValueArgument Value
  deriving (Eq, Show)

type Arguments = Map.Map Name Argument

-- | A 1-based line and column in a named source.
data Location = Location
  { locationSource :: FilePath
  , locationLine :: Int
  , locationColumn :: Int
  } deriving (Eq, Ord, Show)

data Rule = Rule Location Name [Name] [Clause]

type Rules = Map.Map Name Rule

-- | The kind of each named argument, with one place that needs it.
type Needs = Map.Map Name (ArgumentKind, Location)

-- | Rules in declaration order. '(<>)' puts the rules of several sources into
-- one namespace; 'validate' then rejects a name that two of them define.
newtype Parsed = Parsed [Rule]

-- | Rules, and for each of them the arguments that it and its callees need.
data Validated = Validated Rules (Map.Map Name Needs)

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
  | MixedArgument Name Name (ArgumentKind, Location) (ArgumentKind, Location)
  -- ^ The rule needs one argument as two kinds, at the given places.
  deriving Eq

instance Show ValidationError where
  show (DuplicateRule name) = "duplicate rule " ++ renderName name
  show (DuplicateParameter name parameter) =
    inRule name ("duplicate parameter " ++ renderName parameter)
  show (ReservedRule name) = renderName name ++ " is reserved"
  show (ReservedParameter name parameter) =
    inRule name ("reserved parameter " ++ renderName parameter)
  show (InvalidRule name err@(UnboundParameter parameter)) =
    inRule name (show err ++ "; write @" ++ renderName parameter ++ " for a named argument")
  show (InvalidRule name err) = inRule name (show err)
  show (MixedArgument name key (kind, at) (other, otherAt)) = inRule name $
    "@" ++ renderName key ++ " is a " ++ show kind ++ " at " ++ renderLocation at
      ++ " but a " ++ show other ++ " at " ++ renderLocation otherAt
  show (RuleCycle names) = "cycle among rules: " ++ intercalate ", " (map renderName names)

data Error
  = UndefinedCall Name
  | ArityMismatch Name Int Int
  | UnboundParameter Name
  | PurposeOutsideUniverse (Call Value)
  | InvalidArgument ArgumentError
  | EmptyPath Location Name
  -- ^ The argument is the root, and no component follows it.
  deriving Eq

-- | A reached rule needs an argument that is missing or has the other kind.
data ArgumentError = ArgumentError
  { argumentName :: Name
  , argumentExpected :: ArgumentKind
  , argumentGiven :: Maybe ArgumentKind
  , argumentLocation :: Location
  , argumentCalls :: NonEmpty Name
  -- ^ The calls from a root or candidate to the rule that uses the argument.
  , argumentRequired :: Map.Map Name ArgumentKind
  -- ^ Every argument that this root or candidate needs.
  } deriving Eq

instance Show ArgumentError where
  show err = renderLocation (argumentLocation err) ++ ": "
    ++ inRule (NonEmpty.last calls) problem
    ++ concat ["; called through " ++ intercalate " -> " (map renderName (NonEmpty.toList calls)) | length calls > 1]
    ++ "; " ++ renderName (NonEmpty.head calls) ++ " requires "
    ++ intercalate ", " [renderName name ++ ": " ++ show kind | (name, kind) <- Map.toAscList (argumentRequired err)]
    where
      calls = argumentCalls err
      problem = case argumentGiven err of
        Nothing -> "missing argument " ++ renderName (argumentName err) ++ ", expected a " ++ show (argumentExpected err)
        Just given -> "argument " ++ renderName (argumentName err) ++ " is a " ++ show given
          ++ ", expected a " ++ show (argumentExpected err)

instance Show Error where
  show (UndefinedCall name) = "undefined call " ++ renderName name
  show (ArityMismatch name expected actual) = "arity error in " ++ renderName name
    ++ ": expected " ++ show expected ++ ", got " ++ show actual
  show (UnboundParameter name) = "unbound parameter " ++ renderName name
  show (PurposeOutsideUniverse (Call name arguments)) =
    "purpose outside the grounded universe: " ++ renderName name ++ " " ++ show arguments
  show (InvalidArgument err) = show err
  show (EmptyPath location name) =
    renderLocation location ++ ": @" ++ renderName name ++ " is the root, which is no option"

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
ruleLocation (Validated rules _) name = fmap (\(Rule location _ _ _) -> location) (Map.lookup name rules)

-- | The named arguments that a rule and its callees need, whether or not a
-- query reaches it.
ruleRequired :: Validated -> Name -> Map.Map Name ArgumentKind
ruleRequired (Validated _ needs) name = maybe Map.empty (Map.map fst) (Map.lookup name needs)

parseName :: Text -> Either ParseError Name
parseName = parseText "name" nameParser

parsePath :: Text -> Either ParseError Path
parsePath = parseText "path" pathParser

parseCall :: Text -> Either ParseError (Call Value)
parseCall = parseText "call" (callParser exprParser >>= traverse literalValue)

-- | A fact about a concrete option path, in which a string literal can spell a
-- component, as in @users."first.last".enable = true@. An unsafe block is no
-- such fact: its identity is its place in a source, so take it from a 'Node'.
parseFact :: Text -> Either ParseError (Fact Value)
parseFact = parseText "fact" $ do
  Setting operator path value <- settingParser (pathOf (segmentParser <|> quoted))
  settingFact operator path <$> literalValue value
  where
    quoted = Text.pack <$> stringLiteral

parseText :: String -> Parser a -> Text -> Either ParseError a
parseText label parser = either (Left . ParseError) Right . P.parse (P.spaces *> parser <* P.eof) label . Text.unpack

settingFact :: Operator -> Path -> a -> Fact a
settingFact Equals = Assign
settingFact Includes = Member

-- | A value outside every rule, where no parameter or argument is in scope.
literalValue :: Expr -> Parser Value
literalValue (Constant value) = pure value
literalValue (Sequence items) = List <$> traverse literalValue items
literalValue (Parameter name) = fail (show (UnboundParameter name))
literalValue (Reference _ name) = fail ("@" ++ renderName name ++ " has a value only inside a rule")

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

-- | The place and name of @\@name@.
referenceParser :: Parser (Location, Name)
referenceParser = do
  location <- positionLocation <$> P.getPosition
  name <- P.char '@' *> nameParser
  pure (location, name)

targetParser :: Parser (Target Path)
targetParser = (uncurry Under <$> referenceParser <*> P.many (symbol "." *> segmentParser))
  <|> (Literal <$> pathParser)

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
  <|> (uncurry Reference <$> referenceParser)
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

-- | Option paths use the given parser.
settingParser :: Parser path -> Parser (Setting path)
settingParser path = fieldSetting <|> memberSetting
  where
    fieldSetting = do
      (field, operator) <- P.try $
        (,) <$> path <*> ((Equals <$ symbol "=") <|> (Includes <$ keyword "has"))
      Setting operator field <$> exprParser

    memberSetting = do
      value <- P.try (exprParser <* keyword "in")
      field <- path
      pure (Setting Includes field value)

-- | @unsafe@ or @prefix.unsafe@, optional arguments, then a fenced block. A path
-- that ends in @unsafe@ still names an option when an operator follows it.
unsafeParser :: Parser Clause
unsafeParser = do
  destination <- P.try $ do
    target <- targetParser
    found <- maybe P.parserZero pure (unsafeDestination target)
    P.notFollowedBy (void (symbol "=") <|> keyword "has" <|> keyword "in")
    pure found
  arguments <- argsParser exprParser
  location <- positionLocation <$> P.getPosition
  Embed location destination arguments <$> lexeme (fenceParser (locationLine location))
  where
    unsafeDestination (Literal (Path segments)) = Literal <$> beforeUnsafe segments
    unsafeDestination (Under location name rest) = Under location name <$> (NonEmpty.nonEmpty rest >>= beforeUnsafe)
    beforeUnsafe segments = NonEmpty.init segments <$ guard (NonEmpty.last segments == "unsafe")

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
    clause = unsafeParser
      <|> (Assert <$> settingParser targetParser)
      <|> (Invoke <$> callParser exprParser)

validate :: Parsed -> Either ValidationError Validated
validate (Parsed declarations) = do
  checkUnique DuplicateRule [name | Rule _ name _ _ <- declarations]
  traverse_ checkRule declarations
  Validated rules <$> foldM infer Map.empty (stronglyConnComp
    [(rule, name, [callee | Invoke (Call callee _) <- body]) | rule@(Rule _ name _ body) <- declarations])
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
      traverse_ checkValue (clauseValues clause)
      case clause of
        Invoke call -> either (Left . InvalidRule name) (const (Right ())) (findRule rules call)
        _ -> pure ()
      where
        checkValue (Constant _) = pure ()
        checkValue (Reference _ _) = pure ()
        checkValue (Sequence items) = traverse_ checkValue items
        checkValue (Parameter parameter) =
          unless (Set.member parameter parameters) $
            Left (InvalidRule name (UnboundParameter parameter))

    -- Callees come before their callers.
    infer _ (CyclicSCC cycled) = Left (RuleCycle [name | Rule _ name _ _ <- cycled])
    infer known (AcyclicSCC (Rule _ name _ body)) = do
      needs <- foldM (need name) Map.empty (concatMap (clauseNeeds known) body)
      pure (Map.insert name needs known)

    need name needs (key, use) = case Map.lookup key needs of
      Nothing -> Right (Map.insert key use needs)
      Just found
        | fst found == fst use -> Right needs
        | otherwise -> Left (MixedArgument name key found use)

clauseValues :: Clause -> [Expr]
clauseValues (Invoke (Call _ arguments)) = arguments
clauseValues (Assert (Setting _ _ value)) = [value]
clauseValues (Embed _ _ arguments _) = arguments

-- | The named arguments that a clause needs, given the needs of its callees.
clauseNeeds :: Map.Map Name Needs -> Clause -> [(Name, (ArgumentKind, Location))]
clauseNeeds known clause = outer ++ concatMap valueNeeds (clauseValues clause)
  where
    outer = case clause of
      Invoke (Call callee _) -> Map.toAscList (Map.findWithDefault Map.empty callee known)
      Assert (Setting _ target _) -> targetNeeds target
      Embed _ target _ _ -> targetNeeds target
    targetNeeds (Literal _) = []
    targetNeeds (Under location name _) = [(name, (PathKind, location))]
    valueNeeds (Reference location name) = [(name, (ValueKind, location))]
    valueNeeds (Sequence items) = concatMap valueNeeds items
    valueNeeds _ = []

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

-- | 'instantiateWith' without named arguments.
instantiate :: Validated -> Query -> Either Error Grounded
instantiate = instantiateWith Map.empty

-- | Grounds the query. Every rule sees the same named arguments, and only rules
-- that the query reaches need theirs. The paths in 'queryHave' are concrete.
instantiateWith :: Arguments -> Validated -> Query -> Either Error Grounded
instantiateWith arguments rules query = do
  graph <- foldM visit Map.empty (queryRoots query ++ queryCandidates query)
  pure (Grounded (Purposes (Set.fromList (queryRoots query))) graph)
  where
    visit graph call = fst <$> expand arguments rules [] graph call

-- | The callers are the names from the nearest one out to the root.
expand :: Arguments -> Validated -> [Name] -> Graph -> Call Value -> Either Error (Graph, Requirements)
expand arguments validated@(Validated rules _) callers graph call@(Call name values) =
  case Map.lookup call graph of
    Just node -> pure (graph, nodeLeaves node)
    Nothing -> do
      Rule _ _ parameters body <- findRule rules call
      let scope = Scope arguments (Map.fromList (zip parameters values)) misused
      resolved <- traverse (resolveClause scope) body
      let children = nubOrd [child | Left child <- resolved]
          facts = foldMap requirement [fact | Right fact <- resolved]
      (subgraph, leaves) <- foldM expandChild (graph, facts) children
      let node = Node children facts leaves
      pure (Map.insert call node subgraph, leaves)
  where
    expandChild (visited, leaves) child = do
      (visited', childLeaves) <- expand arguments validated (name : callers) visited child
      pure (visited', leaves <> childLeaves)

    calls = NonEmpty.reverse (name :| callers)
    misused kind given location key = InvalidArgument $
      ArgumentError key kind given location calls (ruleRequired validated (NonEmpty.head calls))

-- | What the names in one concrete call stand for, and how to report an
-- argument that does not have the expected kind.
data Scope = Scope
  { scopeArguments :: Arguments
  , scopeParameters :: Map.Map Name Value
  , scopeMisused :: ArgumentKind -> Maybe ArgumentKind -> Location -> Name -> Error
  }

resolveClause :: Scope -> Clause -> Either Error (Either (Call Value) (Fact Value))
resolveClause scope clause = case clause of
  Invoke call -> Left <$> traverse (resolve scope) call
  Assert (Setting operator target value) ->
    Right <$> (settingFact operator <$> option target <*> resolve scope value)
  Embed location target values code -> do
    path <- destination target
    concrete <- traverse (resolve scope) values
    pure (Right (Unsafe (UnsafeModule location path concrete code)))
  where
    option (Literal path) = Right path
    option (Under location name rest) = do
      path <- extend location name rest
      maybe (Left (EmptyPath location name)) (Right . Path) (NonEmpty.nonEmpty path)
    destination (Literal path) = Right path
    destination (Under location name rest) = extend location name rest
    extend location name rest = case Map.lookup name (scopeArguments scope) of
      Just (PathArgument path) -> Right (path ++ rest)
      Just (ValueArgument _) -> Left (scopeMisused scope PathKind (Just ValueKind) location name)
      Nothing -> Left (scopeMisused scope PathKind Nothing location name)

resolve :: Scope -> Expr -> Either Error Value
resolve _ (Constant value) = Right value
resolve scope (Sequence items) = List <$> traverse (resolve scope) items
resolve scope (Parameter name) =
  maybe (Left (UnboundParameter name)) Right (Map.lookup name (scopeParameters scope))
resolve scope (Reference location name) = case Map.lookup name (scopeArguments scope) of
  Just (ValueArgument value) -> Right value
  Just (PathArgument _) -> Left (scopeMisused scope ValueKind (Just PathKind) location name)
  Nothing -> Left (scopeMisused scope ValueKind Nothing location name)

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
