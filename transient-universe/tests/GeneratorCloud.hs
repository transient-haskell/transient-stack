{-
Module      : Main
Description : Runner of the random programs of GeneratorCore in a cluster of nodes (Cloud)

Glory to God, the source of all wisdom and inspiration.

The same programs of the local generator, but part of their atoms run in other nodes of the cluster (@at k atom@). The oracle
is the same: the location of a computation does not change its results (it adds only the tag @\@k@ of the node where it ran,
so a result that ran in the wrong node is a failure).

The nodes replay the log of a call executing this program again, so each one has to build the same tree: the seed is the
same for all (environment variable SEED) and the trial @i@ is the program of the seed @SEED + i@.

Run it with @distributed/rungeneratorcloud.sh@.
-}

{-# LANGUAGE ScopedTypeVariables #-}
{-# OPTIONS_GHC -w #-}

module Main where

import GeneratorCore

import Transient.Internals
import Transient.Console (keep, option)
import Transient.Move.Defs
import Transient.Move.Logged
import Transient.Move.Internals
import Transient.Move.Utils
import Transient.Move.Job (collectc)

import Control.Applicative
import Control.Monad
import Control.Monad.IO.Class
import Data.List (sort, sortOn)
import System.Environment (lookupEnv)

-- | The atoms that run in the node @k@ return their input with the tag of the node where they really ran.
atomT :: Atom -> String -> TransIO String
atomT Ret       x = return x
atomT (Async d) x = asyncD d x
atomT (React d) x = reactD d x
atomT (At _ a)  x = atomT a x

compileC :: Int -> [Node] -> Tree -> String -> Cloud String
compileC base ns (Leaf (At k a)) x = runAt (ns !! k) $ local $ do
                                        r  <- atomT a x
                                        me <- getMyNode
                                        return $ r ++ "@" ++ show (nodePort me - base)
compileC _ _  (Leaf a)       x = local (atomT a x)
compileC b ns (Group t)      x = compileC b ns t x
compileC b ns (Bin AltOp  l r) x = compileC b ns l x <|> compileC b ns r x
compileC b ns (Bin MonOp  l r) x = compileC b ns l x <>  compileC b ns r x
compileC b ns (Bin BindOp l r) x = compileC b ns l x >>= compileC b ns r

main = keep $ initNode $ inputNodes <|> do
  local $ option ("go" :: String) "run the generated programs"
  nodes0 <- local getNodes
  let nodes   = sortOn nodePort nodes0
      base    = nodePort (head nodes)
  seed   <- localIO $ maybe 1 read <$> lookupEnv "SEED"
  trials <- localIO $ maybe 20 read <$> lookupEnv "TRIALS"
  localIO $ putStrLn $ "seed=" ++ show seed ++ " trials=" ++ show trials ++ " nodes=" ++ show (map nodePort nodes)
  forM_ [1 .. trials :: Int] $ \i -> do
    name <- trial base nodes seed i
    localIO $ putStrLn name
    localIO $ appendFile "RESULT.txt" (name ++ "\n")
  localIO $ putStrLn "==================== GENERATOR DONE ===================="
  empty :: Cloud ()

trial :: Int -> [Node] -> Int -> Int -> Cloud String
trial base nodes seed i = loggedc $ do
  let ts          = seed + i
      t           = programOf False False (length nodes) ts
      (evs, _, _) = eval t 0 "x"
      expected    = sort (map snd evs)
      -- the first call to a node opens the connection, and a loaded machine takes seconds: the margin is not in units of time
      duration    = (maximum (0 : map fst evs) + 6) * unit + 4000000
  rs <- collectc 0 duration (compileC base nodes t "x")
  let ok = sort rs == expected
  return $ (if ok then "ok   " else "FAIL ") ++ show i ++ "  return \"x\" >>= \\x -> " ++ render t
           ++ (if ok then "" else "\n     expected " ++ show expected ++ "\n     got      " ++ show (sort rs)
                                   ++ "\n     replay:   SEED=" ++ show (ts - 1) ++ " TRIALS=1")
