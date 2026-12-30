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

data Op   = AltOp | MonOp | BindOp deriving (Eq, Show, Read, Enum, Bounded)
data Atom = Ret | Async Int | React Int deriving (Eq, Show, Read)

data Tree
  = Leaf Atom
  | Group Tree              -- explicit parentheses
  -- | @At k t@ is @runAt node_k t'@ (Cloud runners only): the whole computation @t@ runs in the node @k@, whatever it
  -- contains (other calls to nodes too). The value is tagged with the node in each arrival (@\@k@ on going, @\@origin@ on
  -- coming back), so the test sees where it was executed. It does not return inline: the answer comes by the network.
  | At Int Tree
  -- | @Worm k t@ is @wormhole node_k t@: a prefix with its scope, not an atom of the chain (what follows it is not inside). @Port@
  -- is @teleport@: it jumps between the node where it is and the other end of the wormhole that it is in. @At k t@ is
  -- @Worm k (Port >>= t >>= Port)@; apart, they can leave a computation in the other node or jump more than twice. The value
  -- is tagged with the node where it arrives.
  | Worm Int Tree
  | Port
  | Bin Op Tree Tree
  deriving (Eq, Show, Read)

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

-- | @eval tree t x@: the results of the computation started at time @t@ with input @x@, in the node 0, whether
-- it produces a result inline (synchronously), and whether the prediction is ambiguous
-- (simultaneous arrivals in a @<>@ whose order is not determined, or a term of a @<>@ that leaves its result in other node).
eval :: Tree -> Int -> String -> ([Ev], Bool, Bool)
eval tree t x = let (es, s, amb) = evalAt tree (0, -1) t x in ([(tt, v) | (tt, v, _) <- es], s, amb)

-- | Where a computation is: the node where it runs and the other end of the wormhole that it is in (-1: none).
type Loc = (Int, Int)

-- | @evalAt tree loc t x@: the same, started in @loc@; each result carries the place where it arrives.
--
-- @Worm k t@ is a @wormhole@ to the node @k@ around @t@: it sets the two nodes that the @Port@ (@teleport@) inside it
-- jump between. @Port@ moves the rest of the computation to the other end (the value, tagged with the node where it arrives,
-- comes by the network: it is not inline) and the node where it was becomes the other end. @At k t@ is defined as
-- @Worm k (Port >>= t >>= Port)@, as @runAt@ is (it adds only the log of the remote part).
evalAt :: Tree -> Loc -> Int -> String -> ([(Int, String, Loc)], Bool, Bool)
evalAt (Leaf Ret)       l t x = ([(t, x, l)], True, False)
evalAt (Leaf (Async d)) l t x = ([(t + d, x, l)], False, False)
evalAt (Leaf (React d)) l t x = ([(t + d, x, l)], False, False)
-- a teleport out of a wormhole: no connection
evalAt Port             (_, -1) _ _ = ([], False, True)
evalAt Port             (h, o) t x  = ([(t, x ++ "@" ++ show o, (o, h))], False, False)
-- the wormhole is left as it was found: the connection of the outer one is restored
evalAt (Worm k a)       (h, o) t x  =
  let (ev, s, amb) = evalAt a (h, k) t x
  in ([(tt, v, (h', o)) | (tt, v, (h', _)) <- ev], s, amb)
evalAt (At k a)         l t x = evalAt (Worm k (Bin BindOp Port (Bin BindOp a Port))) l t x
evalAt (Group a)        l t x = evalAt a l t x
evalAt (Bin AltOp a b)  l t x =
  let (ea, sa, aa) = evalAt a l t x
      (eb, sb, ab) = evalAt b l t x
  in if sa then (ea, True, aa) else (ea ++ eb, sb, aa || ab)
evalAt (Bin MonOp a b)  l t x =
  let (ea, sa, aa) = evalAt a l t x
      (eb, sb, ab) = evalAt b l t x
      pa           = [(tt, v) | (tt, v, _) <- ea]
      pb           = [(tt, v) | (tt, v, _) <- eb]
      times        = map fst pa ++ map fst pb
      tie          = length times /= length (dedup times)
      -- a tie is harmless only if each side has one single result: one emission
      harmless     = length pa == 1 && length pb == 1
      -- the two terms of an applicative have to end in the node where it started: where would the results be combined?
      stray        = any (\(_, _, (h, _)) -> h /= fst l) (ea ++ eb)
  in ([(tt, v, l) | (tt, v) <- combineLatest pa pb], sa && sb, aa || ab || stray || (tie && not harmless))
evalAt (Bin BindOp a b) l t x =
  let (ea, sa, aa) = evalAt a l t x
      rs           = [evalAt b l' t' v | (t', v, l') <- ea]
  in (concat [e | (e, _, _) <- rs], sa && and [s | (_, s, _) <- rs], aa || or [m | (_, _, m) <- rs])

-- | The program that a Cloud runner executes: if it has teleports out of a @runAt@ (a computation that goes on in other node),
-- it is taken back to the node where it started at the end, with a last @wormhole origin teleport@.
closeAtOrigin :: Tree -> Tree
closeAtOrigin t | hasTele t = Bin BindOp (Group t) (Worm 0 Port)
                | otherwise = t

hasTele :: Tree -> Bool
hasTele Port          = True
hasTele (Worm _ _)    = True
hasTele (Leaf _)      = False
hasTele (Group t)     = hasTele t
hasTele (At _ _)      = False
hasTele (Bin _ a b)   = hasTele a || hasTele b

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

-- | Simpler programs than this one, the biggest simplifications first: a term instead of the operation, an atom that runs
-- in the same node, the delays one unit shorter. The ones whose prediction is ambiguous are not candidates.
shrinks :: Tree -> [Tree]
shrinks t0 = [t | t <- go t0, canonical t, let (_, _, amb) = eval t 0 "x", not amb, t /= t0]
  where
        -- the rendered text has no parentheses except Groups: a candidate must
        -- parse back to itself, or the program run is not the tree evaluated
        canonical t = let (a, ots) = flat t in fromFlat (inner a) [(o, inner x) | (o, x) <- ots] == t && all canonical (concatMap parts (a : map snd ots))
        inner (At k g) = At k (let (a, ots) = flat g in fromFlat (inner a) [(o, inner x) | (o, x) <- ots])
        inner (Worm k g) = Worm k (let (a, ots) = flat g in fromFlat (inner a) [(o, inner x) | (o, x) <- ots])
        inner (Group g) = Group (let (a, ots) = flat g in fromFlat (inner a) [(o, inner x) | (o, x) <- ots])
        inner x = x
        parts (Group g) = [g]
        parts (At _ g) = [g]
        parts (Worm _ g) = [g]
        parts _ = []
        flat (Bin o l r) = let (a, ots) = flat l; (b, ots') = flat r in (a, ots ++ [(o, b)] ++ ots')
        flat x = (x, [])
        go (Bin o a b) = [a, b] ++ [Bin o a' b | a' <- go a] ++ [Bin o a b' | b' <- go b]
        go (Group t)   = [t] ++ [Group t' | t' <- go t]
        go (At k t)    = [t] ++ [At k t' | t' <- go t]
        go (Worm k t)  = [t] ++ [Worm k t' | t' <- go t]
        go Port        = [Leaf Ret]
        go (Leaf a)    = map Leaf (atoms a)
        atoms Ret       = []
        atoms (Async d) = Ret : [Async (d - 1) | d > 1]
        atoms (React d) = Ret : Async d : [React (d - 1) | d > 1]

------------------------------------------------------------------ text

render :: Tree -> String
render (Leaf Ret)       = "return x"
render (Leaf (Async d)) = "asyncD " ++ show d ++ " x"
render (Leaf (React d)) = "reactD " ++ show d ++ " x"
render Port             = "teleport"
render (Worm k t)       = "wormhole " ++ show k ++ " (" ++ render t ++ ")"
render (At k t)         = "at " ++ show k ++ " (" ++ render t ++ ")"
render (Group t)        = "(" ++ render t ++ ")"
render (Bin AltOp  a b) = render a ++ " <|> " ++ render b
render (Bin MonOp  a b) = render a ++ " <> "  ++ render b
render (Bin BindOp a b) = render a ++ " >>= \\x -> " ++ render b

------------------------------------------------------------------ the real thing

-- | Programs with @Worm@ and @Port@ apart from @At@ (several jumps in a wormhole, or one that stays in the other node) are generated only with the environment variable @GEN_TELE=1@.
{-# NOINLINE genTele #-}
genTele :: Bool
genTele = unsafePerformIO $ maybe False (== "1") <$> lookupEnv "GEN_TELE"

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

pickAtom :: Gen Atom
pickAtom = do
  k <- rnd (0, 2)
  d <- rnd (1, 6)
  return $ case k of 0 -> Ret; 1 -> Async d; _ -> React d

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
                           else do
                             a <- Leaf <$> pickAtom
                             -- with @nodes > 0@ half of the terms run in a node of the cluster, and what runs there is
                             -- an atom or a whole program (no random numbers are drawn for it when @nodes == 0@, so the
                             -- programs of a seed do not change)
                             if nodes <= 0 then return a else do
                               remote <- rnd (0, 3)
                               n      <- rnd (0, nodes - 1)
                               body   <- rnd (0, 2)
                               case remote of
                                 2 -> At n <$> (if depth > 0 && body == 0 then genTree nodes (depth - 1) else return a)
                                 3 | genTele -> do
                                       -- one to three round trips in the same wormhole, the last one with its way back or not
                                       j     <- rnd (1, 3)
                                       parts <- replicateM j (if depth > 0 then genTree nodes (depth - 1) else return a)
                                       back  <- rnd (0, 2)
                                       let wrap q@(Bin _ _ _) = Group q
                                           wrap q             = q
                                           chain = concatMap (\q -> [wrap q, Port]) parts
                                           ts    = Port : (if back == 0 then init chain else chain)
                                       return $ Worm n (foldr1 (Bin BindOp) ts)
                                 _ -> return a

hasMon :: Tree -> Bool
hasMon (Leaf _)        = False
hasMon (Group t)       = hasMon t
hasMon (At _ t)        = hasMon t
hasMon (Worm _ t)      = hasMon t
hasMon Port            = False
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

