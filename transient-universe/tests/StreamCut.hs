{-# LANGUAGE ForeignFunctionInterface #-}
-- | A stream between two nodes whose link fails in the middle (see @distributed/runcut.sh@ and @distributed/rundead.sh@).
--
-- The node called by 'runAt' produces 20 results, 400 ms apart. Each one has its own session ('newSession') and therefore
-- its own 'job', so the ones that can not be sent are sent again when the calling node is reachable.
--
-- Where the environment variable @CUTAT@ is set (milliseconds), the program shuts down all its established TCP sockets at
-- that time, as a failed link would, and stays alive.
--
-- Each node prints one line for each result, in a single write: the lines of concurrent threads are not mixed.
module Main where

import Transient.Base hiding (try)
import Transient.Indeterminism (choose)
import Transient.Move
import Transient.Move.Job (job, runJobs)
import Transient.Move.Utils (initNode, inputNodes)

import Control.Applicative
import Control.Concurrent (forkIO, threadDelay)
import Control.Exception
import Control.Monad
import qualified Data.ByteString.Char8 as BC
import Foreign.C.Types
import System.Directory (listDirectory)
import System.Environment (lookupEnv)
import System.IO
import System.Posix.Files (readSymbolicLink)

foreign import ccall unsafe "shutdown" c_shutdown :: CInt -> CInt -> IO CInt

-- | Shut down, in both directions, the established TCP sockets of this process after @ms@ milliseconds
cutAfter :: Int -> IO ()
cutAfter ms = void $ forkIO $ do
  threadDelay (ms * 1000)
  table <- concat <$> mapM (fmap (map words . drop 1 . lines) . readFile) ["/proc/net/tcp", "/proc/net/tcp6"]
  let established = [ row !! 9 | row <- table, row !! 3 == "01" ]   -- the inodes of the sockets
  fds <- listDirectory "/proc/self/fd"
  forM_ fds $ \fd -> do
    link <- try (readSymbolicLink ("/proc/self/fd/" ++ fd)) :: IO (Either SomeException FilePath)
    case link of
      Right l | take 8 l == "socket:[", init (drop 8 l) `elem` established -> do
        _ <- c_shutdown (read fd) 2
        line ("CUT fd " ++ fd)
      _ -> return ()

line :: String -> IO ()
line s = BC.hPutStr stderr $ BC.pack $ s ++ "\n"

main :: IO ()
main = void $ keep $ initNode $ inputNodes <|> do
  localIO $ lookupEnv "CUTAT" >>= maybe (return ()) (cutAfter . read)
  runJobs
  local $ option "go" "run the stream"
  [_, node1] <- local getNodes
  i <- runAt node1 $ do
         i <- local $ choose [1 .. 20 :: Int]
         localIO $ threadDelay (i * 400000)
         local newSession
         job
         localIO $ line ("SENT " ++ show i)
         return i
  localIO $ line ("GOT " ++ show i)
