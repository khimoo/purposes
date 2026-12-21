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
  , Location(..)
  , renderLocation
  , ruleLocations
  , ruleLocation
  , validate
  , instantiate
  , relation
  , Name
  , nameText
  , parseName
  , Symbol
  , symbolText
  , Key(..)
  , factDeclarations
  , Value(..)
  , Call(..)
  , parseCall
  , Setting(..)
  , parseSetting
  , UnsafeBlock(..)
  , Requirements
  , requirement
  , requirementSettings
  , requirementUnsafe
  , Conflict(..)
  , conflicts
  , Purposes
  , purposeCalls
  , rootPurposes
  , selectedCalls
  , selectPurposes
  , Node(..)
  , groundedNodes
  , module Galois
  ) where

import Control.Exception (Exception, throw)
import Control.Monad (foldM, guard, void, when)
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
import qualified Text.Parsec.Token as Token
import qualified Text.Parsec.Error as Error

newtype Name = Name Text deriving (Eq, Ord, Show)

newtype Symbol = Symbol (NonEmpty Text) deriving (Eq, Ord, Show)

-- | A symbol applied to a tuple of strings. Only the backend interprets it.
data Key = Key Symbol (NonEmpty Text) deriving (Eq, Ord, Show)

-- | A 'List' is an exact finite sequence: order and multiplicity matter.
data Value = Text String | Number Integer | Boolean Bool | Package Symbol | List [Value]
  deriving (Eq, Ord, Show)

data Call a = Call Name [a]
  deriving (Eq, Ord, Show, Functor, Foldable, Traversable)

-- | An exact assignment or a membership.
data Setting = Assign Key Value | Member Key Value
  deriving (Eq, Ord, Show)

-- | A module expression in Nix, which the compiler never interprets. The place
-- of its opening fence identifies it.
data UnsafeBlock = UnsafeBlock
  { unsafeLocation :: Location
  , unsafeScope :: Name
  , unsafeArguments :: NonEmpty Value
  , unsafeCode :: Text
  } deriving (Eq, Ord, Show)

data Expr
  = Constant Value
  | Identifier Name
  | Sequence [Expr]
  | Lookup Location Name [Expr]

data SettingExpr = SettingExpr (Key -> Value -> Setting) Symbol (NonEmpty Expr) Expr

data Clause
  = Invoke (Call Expr)
  | Require SettingExpr
  | Embed Location Name (NonEmpty Expr) Text

-- | A 1-based line and column in a named source.
data Location = Location
  { locationSource :: FilePath
  , locationLine :: Int
  , locationColumn :: Int
  } deriving (Eq, Ord, Show)

data Rule = Rule Location Name [Name] [Clause]

type Rules = Map.Map Name Rule

-- | Fixed before grounding. Derived requirements never feed back into lookups.
type World = Map.Map (Call Text) Value

data Parsed = Parsed [Rule] [(Location, Call Text, Value)] [Call Expr]
data Validated = Validated Rules World [Call Expr]

instance Semigroup Parsed where
  Parsed a w p <> Parsed b v q = Parsed (a ++ b) (w ++ v) (p ++ q)

instance Monoid Parsed where
  mempty = Parsed [] [] []

factDeclarations :: [(Call Text, Value)] -> Parsed
factDeclarations entries = Parsed [] [(Location "--facts" 1 1, k, v) | (k, v) <- entries] []

data Slot = Equality Key | Membership Key deriving (Eq, Ord, Show)
data Requirements = Requirements (Map.Map Slot (Set.Set Value)) (Set.Set UnsafeBlock)
  deriving (Eq, Show)

instance Semigroup Requirements where
  Requirements a u <> Requirements b v = Requirements (normalize (Map.unionWith Set.union a b)) (Set.union u v)

instance Monoid Requirements where
  mempty = Requirements Map.empty Set.empty

instance Join Requirements

-- | Drops each membership that an exact list at the same key already contains,
-- so @p has x@ is below @p = [x]@ under the join order.
normalize :: Map.Map Slot (Set.Set Value) -> Map.Map Slot (Set.Set Value)
normalize rows = Map.filter (not . Set.null) (Map.mapWithKey prune rows)
  where
    prune (Membership key) members = Set.filter (not . listed key) members
    prune _ values = values
    listed key member = any (contains member) (Map.findWithDefault Set.empty (Equality key) rows)
    contains member (List items) = member `elem` items
    contains _ _ = False

requirement :: Setting -> Requirements
requirement setting = case setting of
  Assign key value -> one (Equality key) value
  Member key value -> one (Membership key) value
  where
    one slot value = Requirements (Map.singleton slot (Set.singleton value)) Set.empty

-- | Assignments and memberships in key and value order within each kind.
requirementSettings :: Requirements -> [Setting]
requirementSettings (Requirements rows _) =
  [setting slot value | (slot, values) <- Map.toAscList rows, value <- Set.toAscList values]
  where
    setting (Equality key) = Assign key
    setting (Membership key) = Member key

requirementUnsafe :: Requirements -> Set.Set UnsafeBlock
requirementUnsafe (Requirements _ blocks) = blocks

-- | A key whose exact values disagree, or whose members its exact value lacks.
data Conflict = Conflict
  { conflictKey :: Key
  , conflictValues :: Set.Set Value
  , conflictMissing :: Set.Set Value
  } deriving (Eq, Show)

conflicts :: Requirements -> [Conflict]
conflicts (Requirements rows _) =
  [ Conflict key values missing
  | (Equality key, values) <- Map.toAscList rows
  -- Normalization already removed every member that some exact list contains.
  , let missing = Map.findWithDefault Set.empty (Membership key) rows
  , Set.size values > 1 || not (Set.null missing)
  ]

data Node = Node
  { nodeCalls :: [Call Value]
  , nodeDirect :: Requirements
  , nodeTransitive :: Requirements
  } deriving (Eq, Show)

type Graph = Map.Map (Call Value) Node

newtype Purposes = Purposes (Set.Set (Call Value)) deriving (Eq, Ord, Show)
data Grounded = Grounded [Call Value] Graph

purposeCalls :: Purposes -> Set.Set (Call Value)
purposeCalls (Purposes calls) = calls

rootPurposes :: Grounded -> Purposes
rootPurposes = Purposes . Set.fromList . selectedCalls

selectedCalls :: Grounded -> [Call Value]
selectedCalls (Grounded roots _) = roots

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
  = ConflictingFact Location Location (Call Text)
  | DuplicateRule Name
  | DuplicateParameter Name Name
  | ReservedRule Name
  | ReservedParameter Name Name
  | InvalidRule Name Error
  | RuleCycle [Name]
  deriving Eq

instance Show ValidationError where
  show (ConflictingFact here there key) = renderLocation here ++ ": conflicting fact "
    ++ renderKey key ++ " (also at " ++ renderLocation there ++ ")"
  show (DuplicateRule name) = "duplicate rule " ++ renderName name
  show (DuplicateParameter name parameter) =
    inRule name ("duplicate parameter " ++ renderName parameter)
  show (ReservedRule name) = renderName name ++ " is reserved"
  show (ReservedParameter name parameter) =
    inRule name ("reserved parameter " ++ renderName parameter)
  show (InvalidRule name err) = inRule name (show err)
  show (RuleCycle names) = "cycle among rules: " ++ intercalate ", " (map renderName names)

data Error
  = MissingFact Location (Call Text)
  | InvalidKey Name
  | UndefinedCall Name
  | ArityMismatch Name Int Int
  | PurposeOutsideUniverse (Call Value)
  deriving Eq

instance Show Error where
  show (MissingFact place key) = renderLocation place ++ ": undefined fact " ++ renderKey key
  show (InvalidKey name) = "expected string arguments for " ++ renderName name
  show (UndefinedCall name) = "undefined call " ++ renderName name
  show (ArityMismatch name expected actual) = "arity error in " ++ renderName name
    ++ ": expected " ++ show expected ++ ", got " ++ show actual
  show (PurposeOutsideUniverse (Call name arguments)) =
    "purpose outside the grounded universe: " ++ renderName name ++ " " ++ show arguments

instance Exception Error

nameText :: Name -> Text
nameText (Name name) = name

renderName :: Name -> String
renderName = Text.unpack . nameText

inRule :: Name -> String -> String
inRule name message = "in rule " ++ renderName name ++ ": " ++ message

renderKey :: Call Text -> String
renderKey (Call name args) = renderName name ++ "(" ++ intercalate ", " (map show args) ++ ")"

symbolText :: Symbol -> Text
symbolText (Symbol parts) = Text.intercalate "." (NonEmpty.toList parts)

renderLocation :: Location -> String
renderLocation (Location source line column) = source ++ ":" ++ show line ++ ":" ++ show column

positionLocation :: P.SourcePos -> Location
positionLocation position = Location (P.sourceName position) (P.sourceLine position) (P.sourceColumn position)

-- | Parses text without a path. Its locations name the source @purposes@.
parse :: Text -> Either ParseError Parsed
parse = parseSource "purposes"

-- | Parses the source with the given name. Locations use the name unchanged.
parseSource :: FilePath -> Text -> Either ParseError Parsed
parseSource source = parseText source (mconcat <$> P.many declaration)

-- | Every definition in declaration order, including repeated names.
ruleLocations :: Parsed -> [(Name, Location)]
ruleLocations (Parsed rules _ _) = [(name, location) | Rule location name _ _ <- rules]

ruleLocation :: Validated -> Name -> Maybe Location
ruleLocation (Validated rules _ _) name = fmap (\(Rule location _ _ _) -> location) (Map.lookup name rules)

parseName :: Text -> Either ParseError Name
parseName = parseText "name" nameParser

parseCall :: Text -> Either ParseError (Call Value)
parseCall = parseText "call" (callParser exprParser >>= traverse literalValue)

parseSetting :: Text -> Either ParseError Setting
parseSetting = parseText "requirement" $ do
  SettingExpr operator option args value <- settingParser
  keys <- traverse stringKey args
  operator (Key option keys) <$> literalValue value

type Parser = P.Parsec String Bool

parseText :: String -> Parser a -> Text -> Either ParseError a
parseText label parser = either (Left . ParseError) Right . P.runParser (space *> parser <* P.eof) False label . Text.unpack

-- | A value outside every rule, where no parameter or argument is in scope.
literalValue :: Expr -> Parser Value
literalValue (Constant value) = pure value
literalValue (Sequence items) = List <$> traverse literalValue items
literalValue (Identifier name) = pure (Text (renderName name))
literalValue (Lookup _ _ _) = fail "expected a literal, not a fact reference"

stringKey :: Expr -> Parser Text
stringKey expr = do
  value <- literalValue expr
  case value of
    Text key -> pure (Text.pack key)
    _ -> fail "expected a string key"

space :: Parser ()
space = P.skipMany (void P.space <|> (P.char '#' *> P.skipMany (P.noneOf "\r\n")))

-- The last token consumes the separator before the next clause.
lexeme :: Parser a -> Parser a
lexeme parser = do
  start <- P.getPosition
  value <- parser
  space
  end <- P.getPosition
  P.putState (P.sourceLine start < P.sourceLine end)
  pure value

delimited :: String -> String -> Parser a -> Parser [a]
delimited open close item = symbol open *> next
  where
    next = ([] <$ symbol close) <|> ((:) <$> item <*> rest)
    rest = ([] <$ symbol close) <|> (separator *> next)
    separator = void (symbol ",") <|> (P.getState >>= guard) P.<?> "comma or newline"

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

symbolParser :: Parser Symbol
symbolParser = Symbol <$> ((:|) <$> segmentParser <*> P.many (symbol "." *> segmentParser))

parens :: Parser a -> Parser a
parens = P.between (symbol "(") (symbol ")")

argsParser :: Parser a -> Parser [a]
argsParser item = P.option [] (parens (P.sepBy item (symbol ",")))

callParser :: Parser a -> Parser (Call a)
callParser item = Call <$> nameParser <*> argsParser item

stringLiteral :: Parser String
stringLiteral = lexeme (Token.stringLiteral (Token.makeTokenParser emptyDef))

exprParser :: Parser Expr
exprParser = (Constant . Text <$> stringLiteral)
  <|> (Constant . Number <$> integer)
  <|> (Sequence <$> delimited "[" "]" exprParser)
  <|> named
  where
    integer = lexeme $ do
      sign <- P.option "" (P.string "-")
      digits <- P.many1 P.digit
      P.notFollowedBy nameChar
      pure (read (sign ++ digits))

    named = do
      at <- positionLocation <$> P.getPosition
      path@(Symbol (first :| rest)) <- symbolParser
      case (first, rest) of
        ("true", []) -> pure (Constant (Boolean True))
        ("false", []) -> pure (Constant (Boolean False))
        (parameter, []) -> P.option (Identifier (Name parameter))
          (Lookup at (Name parameter) <$> parens (P.sepBy exprParser (symbol ",")))
        ("pkgs", _) -> pure (Constant (Package path))
        _ -> fail "a value path must start with pkgs."

operands :: Parser (NonEmpty Expr)
operands = parens ((:|) <$> exprParser <*> P.many (symbol "," *> exprParser))

settingParser :: Parser SettingExpr
settingParser = optionSetting <|> memberSetting
  where
    optionSetting = do
      (option, args, operator) <- P.try $
        (,,) <$> symbolParser <*> operands <*> ((Assign <$ symbol "=") <|> (Member <$ keyword "has"))
      SettingExpr operator option args <$> exprParser
    memberSetting = do
      value <- P.try (exprParser <* keyword "in")
      SettingExpr Member <$> symbolParser <*> operands <*> pure value

unsafeParser :: Parser Clause
unsafeParser = do
  scope <- P.try (nameParser <* symbol "." <* keyword "unsafe")
  arguments <- operands
  location <- positionLocation <$> P.getPosition
  Embed location scope arguments <$> lexeme (fenceParser (locationLine location))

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

declaration :: Parser Parsed
declaration = selection <|> definition <|> rule
  where
    selection = do
      _ <- P.try (keyword "select" *> P.lookAhead (P.char '{'))
      Parsed [] [] <$> delimited "{" "}" (callParser exprParser)
    definition = do
      at <- positionLocation <$> P.getPosition
      (name, args) <- P.try $ (,) <$> nameParser <*> parens (P.sepBy exprParser (symbol ",")) <* symbol "="
      keys <- traverse stringKey args
      value <- exprParser >>= literalValue
      pure (Parsed [] [(at, Call name keys, value)] [])
    rule = do
      location <- positionLocation <$> P.getPosition
      name <- nameParser
      parameters <- argsParser nameParser
      void (symbol "<=")
      clauses <- delimited "{" "}" clause
      pure (Parsed [Rule location name parameters clauses] [] [])
    clause = (Require <$> settingParser)
      <|> unsafeParser
      <|> (Invoke <$> callParser exprParser)

validate :: Parsed -> Either ValidationError Validated
validate (Parsed declarations definitions roots) = do
  world <- Map.map snd <$> foldM bind Map.empty definitions
  checkUnique DuplicateRule [name | Rule _ name _ _ <- declarations]
  traverse_ checkRule declarations
  traverse_ checkCycle (stronglyConnComp
    [(name, name, [callee | Invoke (Call callee _) <- body]) | Rule _ name _ body <- declarations])
  pure (Validated rules world roots)
  where
    bind world (at, key, value) = case Map.lookup key world of
      Just (previous, old) | old /= value -> Left (ConflictingFact at previous key)
      _ -> Right (Map.insert key (at, value) world)
    rules = Map.fromList [(name, rule) | rule@(Rule _ name _ _) <- declarations]

    checkRule (Rule _ name parameters body) = do
      when (name == Name "unsafe") (Left (ReservedRule name))
      checkUnique (DuplicateParameter name) parameters
      traverse_ (checkParameter name) parameters
      traverse_ (checkClause name) body

    checkParameter name parameter =
      when (parameter `elem` [Name "true", Name "false"]) $
        Left (ReservedParameter name parameter)

    checkClause name (Invoke call) = either (Left . InvalidRule name) (const (Right ())) (findRule rules call)
    checkClause _ _ = pure ()

    checkCycle (CyclicSCC names) = Left (RuleCycle names)
    checkCycle (AcyclicSCC _) = Right ()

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

-- | Ground the DSL selection and any extra calls in the analysis universe.
instantiate :: Validated -> [Call Value] -> Either Error Grounded
instantiate (Validated rules world selections) candidates = do
  roots <- nubOrd <$> traverse (traverse (resolve (Scope world Map.empty))) selections
  graph <- foldM (\g call -> fst <$> expand g call) Map.empty (roots ++ candidates)
  pure (Grounded roots graph)
  where
    expand graph call@(Call _ values) = case Map.lookup call graph of
      Just node -> pure (graph, nodeTransitive node)
      Nothing -> do
        Rule _ _ parameters body <- findRule rules call
        let scope = Scope world (Map.fromList (zip parameters values))
        resolved <- traverse (resolveClause scope) body
        let children = nubOrd [child | Left child <- resolved]
            direct = mconcat [requirements | Right requirements <- resolved]
        (subgraph, transitive) <- foldM expandChild (graph, direct) children
        pure (Map.insert call (Node children direct transitive) subgraph, transitive)

    expandChild (visited, requirements) child = do
      (visited', inherited) <- expand visited child
      pure (visited', requirements <> inherited)

data Scope = Scope World (Map.Map Name Value)

resolveClause :: Scope -> Clause -> Either Error (Either (Call Value) Requirements)
resolveClause scope clause = case clause of
  Invoke call -> Left <$> traverse (resolve scope) call
  Require (SettingExpr operator option keys value) -> do
    args <- traverse (resolveKey scope (Name (symbolText option))) keys
    Right . requirement . operator (Key option args) <$> resolve scope value
  Embed location name values code -> do
    concrete <- traverse (resolve scope) values
    pure (Right (Requirements Map.empty (Set.singleton (UnsafeBlock location name concrete code))))

resolveKey :: Scope -> Name -> Expr -> Either Error Text
resolveKey scope name expr = do
  value <- resolve scope expr
  case value of
    Text key -> Right (Text.pack key)
    _ -> Left (InvalidKey name)

resolve :: Scope -> Expr -> Either Error Value
resolve _ (Constant value) = Right value
resolve scope (Sequence items) = List <$> traverse (resolve scope) items
resolve (Scope _ parameters) (Identifier name) =
  Right (Map.findWithDefault (Text (renderName name)) name parameters)
resolve scope@(Scope world _) (Lookup at name args) = do
  key <- Call name <$> traverse (resolveKey scope name) args
  maybe (Left (MissingFact at key)) Right (Map.lookup key world)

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
    connection = fromRelation (Map.map nodeTransitive graph)
    forward (Purposes calls) =
      case checkedPurposes graph calls of
        Left err -> throw err
        Right _ -> lower connection calls
