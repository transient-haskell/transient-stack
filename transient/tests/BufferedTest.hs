{-# LANGUAGE ScopedTypeVariables #-}
-- | Test of 'buffered': a fast producer (mailbox) feeds a slow consumer through a bounded buffer.
-- Checks that no value is lost, that the buffer never exceeds its size and that
-- 'BufferAlmostFull' is raised when the filling condition holds.
import Control.Applicative
import Control.Concurrent
import Control.Exception.Base (assert)
import Control.Monad.State
import Control.Monad
import Data.IORef
import Data.List
import System.Exit
import Transient.Base
import Transient.Internals
import Transient.Indeterminism
import Transient.Console
import Transient.Mailboxes

main = do
  warnings <- newIORef []
  void $ keep $ do
    r <- collect 50 $
           (do
              onException $ \(BufferAlmostFull n) -> liftIO $ atomicModifyIORef warnings $ \ns -> (n : ns, ())
              x <- buffered 20 (>= 15) (getMailbox :: TransIO Int)
              liftIO $ threadDelay 20000     -- slow consumer
              return x)
           <|> (do async $ threadDelay 100000          -- let the consumer register first
                   forM_ [1 .. 50 :: Int] putMailbox          -- fast producer: blocks when the buffer is full
                   empty)
    ws <- liftIO $ readIORef warnings
    assert (sort r == [1 .. 50]) $ return ()
    assert (not (null ws)) $ return ()
    assert (all (\n -> n >= 15 && n <= 20) ws) $ return ()
    liftIO $ putStrLn $ "SUCCESS: 50 values, " ++ show (length ws) ++ " warnings, max fill " ++ show (maximum ws)
    exit ()
  exitSuccess
