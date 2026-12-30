{-
Module      : Main
Description : Local runner of the random programs (see GeneratorCore), for transient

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

import GeneratorCore

import Transient.Internals
import Transient.Indeterminism
import Transient.Console

import Control.Applicative
import Control.Monad
import Control.Monad.IO.Class
import Data.List (sort, sortOn)
import System.Environment
import System.Exit
import System.Random

------------------------------------------------------------------ the real thing

compile :: Tree -> String -> TransIO String
compile (Leaf Ret)       x = return x
compile (Leaf (Async d)) x = asyncD d x
compile (Leaf (React d)) x = reactD d x
compile (Group t)        x = compile t x
compile (Bin AltOp  a b) x = compile a x <|> compile b x
compile (Bin MonOp  a b) x = compile a x <>  compile b x
compile (Bin BindOp a b) x = compile a x >>= compile b
compile _                _ = error "generator: calls to nodes (at, wormhole, teleport) need the Cloud runner"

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
          t           = programOf nomon ordered 0 ts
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
