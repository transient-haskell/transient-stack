-- A program for the universal web console (static/index.html): the first endpoint is "start", then an input with a
-- parameter, and a response made of several chunks (several moutput) before the next endpoint.
--   uidemo -p start/127.0.0.1/9330     (with ./static/index.html and ./static/handlers.js in the current directory)
module Main where

import Transient.Base
import Transient.Move
import Transient.Move.Web
import Transient.Move.Utils (initNode)
import Control.Monad (void, forM_)
import Control.Concurrent (threadDelay)

main :: IO ()
main = void $ keep $ initNode $ do
  minput "start" ("Welcome: press to begin" :: String) :: Cloud ()
  name <- minput "name" ("your name" :: String) :: Cloud String
  n <- minput "count" (name <> ": how many lines?") :: Cloud Int
  forM_ [1 .. n] $ \i -> moutput ("line " <> show i <> " for " <> name)
  -- numbers, one chunk each, arriving a little apart
  forM_ [1 .. 3 :: Int] $ \i -> do localIO (threadDelay 600000); moutput (i * 11)
  minput "done" ("finished" :: String, name, n) :: Cloud ()
