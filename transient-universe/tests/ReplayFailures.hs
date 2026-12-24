-- Uncaught exceptions that are stored and run again later: see tests/distributed/runreplay.sh
--
-- The node called @go@ from another one fails in a remote step (throwt); the options err, io and div make it fail
-- in a local step with an 'error', an IO exception and an arithmetic one.
import Transient.Base
import Transient.Move.Internals
import Transient.Move.Utils
import Transient.Move.Defs
import Control.Exception hiding (onException)
import Control.Monad.IO.Class
import Control.Applicative

main = keep $ initNode $
  remote <|> failing "err" (error "PLAIN ERROR") <|> failing "io" (ioError (userError "IO FAIL"))
         <|> failing "div" (evaluate (1 `div` (0 :: Int)) >> return ())

remote = do
  local $ option "go" "call the node 9641 and fail there"
  node <- localIO $ createNode "localhost" 9641
  x <- local $ return (21 :: Int)
  runAt node $ do
    y <- localIO $ do putStrLn "FIRST STEP RUNS"; return (x * 2)
    local (throwt (ErrorCall ("BOOM with " ++ show y)) :: TransIO ())

failing name act = do
  local $ option name ("fail with " ++ name)
  localIO $ putStrLn ("before " ++ name)
  localIO act
