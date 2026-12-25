{-
Module      : Main
Description : Random program generator with a pure oracle with logical time, for transient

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

module Main where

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
data Atom = Ret | Async Int | React Int deriving (Eq, Show)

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
compile :: Tree -> String -> TransIO String
compile (Leaf Ret)       x = return x
compile (Leaf (Async d)) x = asyncD d x
compile (Leaf (React d)) x = reactD d x
compile (Group t)        x = compile t x
compile (Bin AltOp  a b) x = compile a x <|> compile b x
compile (Bin MonOp  a b) x = compile a x <>  compile b x
compile (Bin BindOp a b) x = compile a x >>= compile b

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
genTree :: Int -> Gen Tree
genTree depth = do
  n   <- rnd (1, 4)
  t0  <- term
  ots <- replicateM (n - 1) $ (,) <$> pickOp <*> term
  return $ fromFlat t0 ots
  where
  term = do
    g <- rnd (0, 2)
    if depth > 0 && g == 0 then Group <$> genTree (depth - 1)
                           else Leaf  <$> pickAtom

hasMon :: Tree -> Bool
hasMon (Leaf _)        = False
hasMon (Group t)       = hasMon t
hasMon (Bin MonOp _ _) = True
hasMon (Bin _ a b)     = hasMon a || hasMon b

-- | Programs whose prediction is ambiguous are discarded. @nomon@: no @<>@ at all. @ordered@: also the
-- programs with two results that arrive at the same time, since their relative order is not determined.
genWith :: Bool -> Bool -> Gen Tree
genWith nomon ordered = do
  t <- genTree 2
  let (evs, _, amb) = eval t 0 "x"
      tied          = ordered && length evs /= length (dedup (map fst evs))
  if not amb && not tied && (not nomon || not (hasMon t)) then return t else genWith nomon ordered

-- | The program of the trial that has this seed.
programOf :: Bool -> Bool -> Int -> Tree
programOf nomon ordered seed = evalState (genWith nomon ordered) (mkStdGen seed)

------------------------------------------------------------------ main

-- | @generator [N] [seed=S] [nomon] [ordered] [serial|parallel]@
--
-- The trial @i@ (from 1) runs the program of the seed @S + i@. Every failure prints the command that runs only that
-- program again. The exit code is the number of programs that failed. The environment variable @UNIT@ sets the
-- microseconds of a unit of logical time (default 60000).
main :: IO ()
main = do
  args <- getArgs
  let trials  = head ([read a | a <- args, all (`elem` "0123456789") a, not (null a)] ++ [50 :: Int])
      nomon   = "nomon" `elem` args
      ordered = "ordered" `elem` args
      mode    = if "serial" `elem` args then Just Serial else if "parallel" `elem` args then Just Parallel else Nothing
      opts    = unwords [a | a <- args, a `elem` ["nomon", "ordered", "serial", "parallel"]]
  seed <- case [read (drop 5 a) | a <- args, take 5 a == "seed="] of
            (s : _) -> return s
            []      -> randomRIO (0, 1000000 :: Int)
  putStrLn $ "seed=" ++ show seed ++ "  trials=" ++ show trials ++ "  unit=" ++ show unit ++ "us  " ++ opts
  rs <- keep' $ do
    oks <- forM [1 .. trials] $ \i -> do
      let ts          = seed + i
          t           = programOf nomon ordered ts
          (evs, _, _) = eval t 0 "x"
          expected    = map snd (sortOn fst evs)
      got <- collect 0 $ maybe (return ()) setMode mode >> compile t "x"
      -- 'collect' gives the results in the reverse order of arrival
      let ok = if ordered then reverse got == expected else sort got == sort expected
      liftIO $ putStrLn $ (if ok then "ok   " else "FAIL ") ++ show i ++ "  return \"x\" >>= \\x -> " ++ render t
      unless ok $ liftIO $ putStrLn $
        "     expected " ++ show expected ++ "\n     got      " ++ show (if ordered then reverse got else sort got) ++
        "\n     replay:   generator 1 seed=" ++ show (ts - 1) ++ " " ++ opts
      return ok
    return oks
  let oks    = concat rs
      failed = length (filter not oks)
  putStrLn $ unwords ["passed", show (length oks - failed), "of", show (length oks), "  seed=" ++ show seed]
  when (failed > 0) $ exitWith (ExitFailure (min 255 failed))
