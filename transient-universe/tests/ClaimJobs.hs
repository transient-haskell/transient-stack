-- | Several 'Transient.Move.Job.Ping's of a node can arrive at once: each job that waits for it is claimed (and so
-- launched) only once. Prints how many jobs two successive claims get (see @distributed/runall.sh@).
module Main where

import Transient.Move.Defs
import Transient.Move.Job (claimJobs)
import Data.TCache
import Data.TCache.IndexQuery
import Control.Exception (evaluate)

main :: IO ()
main = do
  index jobNode
  let node port = Node "127.0.0.1" port Nothing []
      owner = node 9741
      down  = node 9742
  -- evaluated before: the key of the job is computed inside another getDBRef, and TCache is not reentrant there
  closure <- evaluate $ getDBRef "claimed-once"
  (first, second) <- atomically $ do
    let job = Job{jobClosure= closure, jobNode= down, jobError= Nothing, jobScoped= False, jobSent= Nothing}
    writeDBRef (getDBRef $ keyResource job) job  -- not newJob: it needs the record of the closure
    a <- claimJobs down owner
    b <- claimJobs down owner
    return (length a, length b)
  putStrLn $ "claimed: " ++ show first ++ " " ++ show second
