module Galois (Connection(..), Join(..), fromRelation, closure, interior) where

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

data Connection a b = Connection { lower :: a -> b, upper :: b -> a }

-- Instances require a commutative, idempotent monoid with x ≤ y iff x <> y == y.
class (Eq b, Monoid b) => Join b where
  below :: b -> b -> Bool
  below x y = x <> y == y

-- The keys form the universe of purposes.
fromRelation :: (Ord a, Join b) => Map.Map a b -> Connection (Set.Set a) b
fromRelation rows = Connection forward backward
  where
    forward = foldMap id . Map.restrictKeys rows
    backward y = Map.keysSet (Map.filter (`below` y) rows)

closure :: Connection a b -> a -> a
closure c = upper c . lower c

interior :: Connection a b -> b -> b
interior c = lower c . upper c
