{-# LANGUAGE ScopedTypeVariables #-}
module Main where

import           Control.Monad
import           Control.Applicative
import           Control.Monad.IO.Class
import           Data.List
import           System.Environment
import           Transient.Internals
import           Transient.Console (keep, option)
import           Transient.Move.Logged
import           Transient.Move.Internals
import           Transient.Move.Utils
import           Transient.Move.Patterns
import           Transient.Move.Defs (nodePort)
import           Control.Concurrent (threadDelay, forkIO)
import           Transient.Mailboxes ()

-- two peers (BASE, BASE+1) and three workers (BASE+2..4), announced to the peers at runtime. Each peer writes its result in RESULT.txt
main = keep $ initNode $ inputNodes <|> do
  local $ option ("go" :: String) "go"
  base <- localIO $ read <$> getEnv "BASE"
  nodes <- localIO $ mapM (\i -> createNode "127.0.0.1" (base + i)) [0 .. 4]
  let peers = take 2 nodes
      workers = drop 2 nodes
  me <- local getMyNode
  let mine = if nodePort me == base then take 2 workers else drop 2 (take 3 workers) -- peer 0: two workers, peer 1: one
  -- the workers announce themselves to the peer at runtime, when it is already collecting
  localIO $ void $ forkIO $ do threadDelay 600000; forM_ mine $ \w -> putMailbox' ("workers-" ++ show (nodePort me)) w
  r <- federated peers 2500000 (local $ nodePort <$> getMyNode)
  localIO $ appendFile "RESULT.txt" (show (nodePort me, sort r) ++ "\n")
