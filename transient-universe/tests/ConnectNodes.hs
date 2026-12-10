module Main where

import           Control.Applicative
import           Control.Concurrent (threadDelay)
import           Data.List (sort)
import           Transient.Internals
import           Transient.Console (keep, option)
import           Transient.Move.Internals
import           Transient.Move.Utils
import           Transient.Move.Defs (nodePort)

-- connect' (the console command add/<host>/<port>/y): the node that connects sends its list of nodes to the other, which adds
-- them in all the nodes that it knows, and receives the list of the other. A while after the command `dump`, each node writes
-- in RESULT.txt the ports of the nodes that it knows. See tests/distributed/runconnect.sh
main = keep $ initNode $ inputNodes <|> do
  local $ option ("dump" :: String) "write the known nodes in RESULT.txt after a while"
  localIO $ threadDelay 4000000
  ns <- local getNodes
  localIO $ writeFile "RESULT.txt" $ show (sort $ map nodePort ns) ++ "\n"
