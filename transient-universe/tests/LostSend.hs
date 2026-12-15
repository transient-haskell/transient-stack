-- | A message is lost in a link that fails after the write has succeeded: the request of a call, or its response.
-- The job of the caller must not be closed until the called node answers (see @distributed/runlost.sh@).
module Main where

import Transient.Base
import Transient.Move
import Transient.Move.Job
import Transient.Move.Utils (initNode, inputNodes)
import Control.Applicative
import Control.Monad (void)
import System.IO

main :: IO ()
main = void $ keep $ initNode $ inputNodes <|> do
  runJobs
  local $ option "go" "call the other node"
  [_, n1] <- local getNodes
  job
  r <- runAt n1 $ do
         localIO $ hPutStrLn stderr "CALLED"
         return "hello"
  localIO $ hPutStrLn stderr ("GOT " ++ r)
