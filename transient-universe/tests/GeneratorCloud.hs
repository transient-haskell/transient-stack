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
import Data.Maybe (fromMaybe)

-- | The atoms that run where they are called.
atomT :: Atom -> String -> TransIO String
atomT Ret       x = return x
atomT (Async d) x = asyncD d x
atomT (React d) x = reactD d x

-- | The value with the tag of the node where it is.
tagHere :: Int -> String -> TransIO String
tagHere base x = do
  me <- getMyNode
  return $ x ++ "@" ++ show (nodePort me - base)

-- | @Worm k t@ is @wormhole node_k t@ and @Port@ is @teleport@. @At k t@ is the real @runAt@ (the oracle defines it as
-- @Worm k (Port >>= t >>= Port)@). The value is tagged in every arrival.
compileC :: Int -> [Node] -> Tree -> String -> Cloud String
compileC base ns (Worm k t) x = wormhole (ns !! k) (compileC base ns t x)
compileC base ns Port x = do
                                teleport
                                local (tagHere base x)
compileC base ns (At k t) x = do
                                r <- runAt (ns !! k) $ do
                                       y <- local (tagHere base x)
                                       compileC base ns t y
                                local (tagHere base r)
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
  -- TREE: a program given by its text (to reduce a failure): it runs instead of the one of the seed
  mtree  <- localIO $ fmap read <$> lookupEnv "TREE"
  localIO $ putStrLn $ "seed=" ++ show seed ++ " trials=" ++ show trials ++ " nodes=" ++ show (map nodePort nodes)
  forM_ [1 .. trials :: Int] $ \i -> do
    name <- trial base nodes seed mtree i
    localIO $ putStrLn name
    localIO $ appendFile "RESULT.txt" (name ++ "\n")
  localIO $ putStrLn "==================== GENERATOR DONE ===================="
  empty :: Cloud ()

trial :: Int -> [Node] -> Int -> Maybe Tree -> Int -> Cloud String
trial base nodes seed mtree i = loggedc $ do
  let ts          = seed + i
      t0          = fromMaybe (programOf False False (length nodes) ts) mtree
      t           = closeAtOrigin t0     -- a last teleport takes the computation back to the node where it started
      (evs, _, _) = eval t 0 "x"
      expected    = sort (map snd evs)
      -- the first call to a node opens the connection, and a loaded machine takes seconds: the margin is not in units of time
      duration    = (maximum (0 : map fst evs) + 6) * unit + 4000000
  rs <- collectc 0 duration (compileC base nodes t "x")
  let ok = sort rs == expected
  return $ (if ok then "ok   " else "FAIL ") ++ show i ++ "  return \"x\" >>= \\x -> " ++ render t0
           ++ (if ok then "" else "\n     expected " ++ show expected ++ "\n     got      " ++ show (sort rs)
                                   ++ "\n     replay:   SEED=" ++ show (ts - 1) ++ " TRIALS=1")
