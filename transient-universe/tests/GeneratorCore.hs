{-
Module      : GeneratorCore
Description : The tree, the oracle, the text and the generation of the random programs (shared by the runners), for transient

Glory to God, the source of all wisdom and inspiration.

A random program is first a pure 'Tree'. From the tree we derive:

  * 'render'  : the program text, with NO parentheses except the explicit 'Group's,
                so that the text means what the tree says only if the operator
                precedences used to build the tree are the real ones of Haskell.
  * 'eval'    : the expected results as timed events (logical time), a pure function.
  * 'compile' : the TransIO computation that is run and compared with 'eval'.

Every asynchronous atom has an explicit delay (threadDelay), so the arrival time of each
result is deterministic. The semantics modeled are:

  * return x        : one result inline, at the start time t.
  * async/react d x : one result at t+d, nothing inline.
  * a <|> b         : the results of a and of b; b runs only if a produced nothing inline.
  * a >>= f         : for each result of a at time t, the results of f applied at time t.
  * a <> b          : combineLatest. Each time a result arrives at either side, and both
                      sides have already one, the combination of the latest of each is a result.
                      It is not the cartesian product.

Operators and fixities (Control.Monad, Control.Applicative, Data.Semigroup):

    infixl 1 >>=      -- but `>>= \x -> ..` extends to the right as far as possible,
                      -- so textually it associates to the right
    infixl 3 <|>
    infixr 6 <>

-- cabal:
    build-depends:    base >= 4.7 && < 5, transient, random
    ghc-options:      -Wall -threaded -rtsopts -with-rtsopts=-N
-}

{-# LANGUAGE ScopedTypeVariables #-}
{-# OPTIONS_GHC -fno-warn-type-defaults #-}

module GeneratorCore where

import Transient.Internals
import Transient.Indeterminism
import Transient.Console

import Control.Applicative
import Control.Concurrent
import Control.Monad
import Control.Monad.IO.Class
import Control.Monad.State (State, state, evalState, modify)
import Data.IORef
import Data.List (sort, sortOn)
import System.Environment
import System.Exit
import System.IO.Unsafe (unsafePerformIO)
import System.Random

------------------------------------------------------------------ the pure program

data Op   = AltOp | MonOp | BindOp deriving (Eq, Show, Enum, Bounded)
-- | @At k a@: the atom @a@ runs in the node @k@ of the cluster (Cloud runners only). Its result carries the tag @\@k@, so
-- the test sees where it was executed. It does not return inline: the answer comes by the network.
data Atom = Ret | Async Int | React Int | At Int Atom deriving (Eq, Show)

data Tree
  = Leaf Atom
  | Group Tree              -- explicit parentheses
  | Bin Op Tree Tree
  deriving (Eq, Show)

prec :: Op -> Int
prec BindOp = 1
prec AltOp  = 3
prec MonOp  = 6

rightAssoc :: Op -> Bool
rightAssoc AltOp = False
rightAssoc _     = True      -- BindOp: because of the lambda

-- | Precedence climbing over the flat sequence @t0 op1 t1 op2 t2 ...@.
climb :: Int -> Tree -> [(Op, Tree)] -> (Tree, [(Op, Tree)])
climb minP lhs ((o, t) : rest)
  | prec o >= minP =
      let (rhs, rest') = climb (if rightAssoc o then prec o else prec o + 1) t rest
      in  climb minP (Bin o lhs rhs) rest'
climb _ lhs rest = (lhs, rest)

fromFlat :: Tree -> [(Op, Tree)] -> Tree
fromFlat t ots = fst (climb 0 t ots)

------------------------------------------------------------------ oracle

type Ev = (Int, String)      -- (logical arrival time, value)

-- | @eval tree t x@: the results of the computation started at time @t@ with input @x@, whether
-- it produces a result inline (synchronously), and whether the prediction is ambiguous
-- (simultaneous arrivals in a @<>@ whose order is not determined).
eval :: Tree -> Int -> String -> ([Ev], Bool, Bool)
eval (Leaf Ret)       t x = ([(t, x)], True, False)
eval (Leaf (Async d)) t x = ([(t + d, x)], False, False)
eval (Leaf (React d)) t x = ([(t + d, x)], False, False)
eval (Leaf (At k a))  t x = let (ev, _, amb) = eval (Leaf a) t x
                            in ([(tt, v ++ "@" ++ show k) | (tt, v) <- ev], False, amb)
eval (Group a)        t x = eval a t x
eval (Bin AltOp a b)  t x =
  let (ea, sa, aa) = eval a t x
      (eb, sb, ab) = eval b t x
  in if sa then (ea, True, aa) else (ea ++ eb, sb, aa || ab)
eval (Bin MonOp a b)  t x =
  let (ea, sa, aa) = eval a t x
      (eb, sb, ab) = eval b t x
      times        = map fst ea ++ map fst eb
      tie          = length times /= length (dedup times)
      -- a tie is harmless only if each side has one single result: one emission
      harmless     = length ea == 1 && length eb == 1
  in (combineLatest ea eb, sa && sb, aa || ab || (tie && not harmless))
eval (Bin BindOp a b) t x =
  let (ea, sa, aa) = eval a t x
      rs           = [eval b t' v | (t', v) <- ea]
  in (concat [e | (e, _, _) <- rs], sa && and [s | (_, s, _) <- rs], aa || or [m | (_, _, m) <- rs])

dedup :: [Int] -> [Int]
dedup = foldr (\y ys -> if y `elem` ys then ys else y : ys) []

-- | Each event of one side, if the other side has already a value, emits the combination of the latest
-- of each. Events at the same time: the left one first.
combineLatest :: [Ev] -> [Ev] -> [Ev]
combineLatest ls rs = go Nothing Nothing (sortOn key (map ((,) True) ls ++ map ((,) False) rs))
  where
  key (isL, (t, _)) = (t, not isL)
  go _ _ [] = []
  go l r ((isL, (t, v)) : es) =
    let l' = if isL then Just v else l
        r' = if isL then r else Just v
    in case (l', r') of
         (Just a, Just b) -> (t, a <> b) : go l' r' es
         _                -> go l' r' es

------------------------------------------------------------------ text

render :: Tree -> String
render (Leaf Ret)       = "return x"
render (Leaf (Async d)) = "asyncD " ++ show d ++ " x"
render (Leaf (React d)) = "reactD " ++ show d ++ " x"
render (Leaf (At k a))  = "at " ++ show k ++ " (" ++ render (Leaf a) ++ ")"
render (Group t)        = "(" ++ render t ++ ")"
render (Bin AltOp  a b) = render a ++ " <|> " ++ render b
render (Bin MonOp  a b) = render a ++ " <> "  ++ render b
render (Bin BindOp a b) = render a ++ " >>= \\x -> " ++ render b

------------------------------------------------------------------ the real thing

-- | Microseconds per unit of logical time; environment variable @UNIT@ (default 60000). A larger unit
-- tolerates more scheduling jitter.
{-# NOINLINE unit #-}
unit :: Int
unit = unsafePerformIO $ maybe 60000 read <$> lookupEnv "UNIT"

-- | @asyncD d x@ = @async (threadDelay (d*unit) >> return x)@; @reactD@ is the same through react.
asyncD :: Int -> a -> TransIO a
asyncD d x = async (threadDelay (d * unit) >> return x)

reactD :: Int -> a -> TransIO a
reactD d x = do
  refcallback <- liftIO $ newIORef []
  let onEV f = atomicModifyIORef refcallback $ \fs -> (f : fs, ())
      send y = do
        async $ do
          threadDelay (d * unit)
          fs <- readIORef refcallback
          mapM_ ($ y) fs
        empty
  r <- react onEV (return ()) <|> send x
  delListener ""
  return r

-- | Force the execution mode of the computation (Serial is the default of the runtime;
-- async and react switch to Parallel).
setMode :: ExecMode -> TransIO ()
setMode m = transient $ do modify (\s -> s{execMode = m}); return (Just ())

------------------------------------------------------------------ generation

-- | The generation is a pure function of a seed: a failing program can be generated again with it.
type Gen = State StdGen

rnd :: (Int, Int) -> Gen Int
rnd r = state (randomR r)

pickOp :: Gen Op
pickOp = toEnum <$> rnd (0, fromEnum (maxBound :: Op))

-- | @pickAtom nodes@: with @nodes > 0@ half of the atoms run in a node of the cluster (no random numbers are drawn
-- for it when @nodes == 0@, so the programs of a seed do not change).
pickAtom :: Int -> Gen Atom
pickAtom nodes = do
  k <- rnd (0, 2)
  d <- rnd (1, 6)
  let base = case k of 0 -> Ret; 1 -> Async d; _ -> React d
  if nodes <= 0 then return base else do
    remote <- rnd (0, 1)
    n <- rnd (0, nodes - 1)
    return $ if remote == 0 then base else At n base

-- | @genTree depth@: a flat sequence of terms and operators, folded by precedence.
genTree :: Int -> Int -> Gen Tree
genTree nodes depth = do
  n   <- rnd (1, 4)
  t0  <- term
  ots <- replicateM (n - 1) $ (,) <$> pickOp <*> term
  return $ fromFlat t0 ots
  where
  term = do
    g <- rnd (0, 2)
    if depth > 0 && g == 0 then Group <$> genTree nodes (depth - 1)
                           else Leaf  <$> pickAtom nodes

hasMon :: Tree -> Bool
hasMon (Leaf _)        = False
hasMon (Group t)       = hasMon t
hasMon (Bin MonOp _ _) = True
hasMon (Bin _ a b)     = hasMon a || hasMon b

-- | Programs whose prediction is ambiguous are discarded. @nomon@: no @<>@ at all. @ordered@: also the
-- programs with two results that arrive at the same time, since their relative order is not determined.
genWith :: Bool -> Bool -> Int -> Gen Tree
genWith nomon ordered nodes = do
  t <- genTree nodes 2
  let (evs, _, amb) = eval t 0 "x"
      tied          = ordered && length evs /= length (dedup (map fst evs))
  if not amb && not tied && (not nomon || not (hasMon t)) then return t else genWith nomon ordered nodes

-- | The program of the trial that has this seed, for a cluster of @nodes@ nodes (0: a single process).
programOf :: Bool -> Bool -> Int -> Int -> Tree
programOf nomon ordered nodes seed = evalState (genWith nomon ordered nodes) (mkStdGen seed)

