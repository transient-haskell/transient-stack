-- Monadic, alternative and applicative combinations of 'minput': every response must end by itself, once, with the messages
-- of its step. Driven with curl by distributed/runcombos.py.
--   minputcombos -p start/127.0.0.1/9350
module Main where

import Transient.Base
import Transient.Move
import Transient.Move.Web
import Transient.Move.Utils (initNode)
import Control.Applicative
import Control.Monad (void)
import Control.Concurrent (threadDelay)

step :: String -> Cloud ()
step s = minput s s

out :: String -> Cloud ()
out = moutput

main :: IO ()
main = void $ keep $ initNode $ do
  step "start"
  seqCase <|> altCase <|> mixCase <|> chainsCase <|> outBranchCase <|> lateCase <|> applCase <|> nestedCase <|> streamCase

  where
  -- monadic
  seqCase = do
    step "a1"
    step "a2"
    step "a-end"
  -- alternative, then a common continuation
  altCase = do
    step "b1" <|> step "b2"
    step "b-after"
  -- a monadic chain of statements, several of them alternatives
  mixCase = do
    step "m1"
    step "m2a" <|> step "m2b"
    step "m3"
    step "m4a" <|> step "m4b"
    out "m done"
  -- alternative of two chains
  chainsCase = (do step "c1"; step "c2"; out "c done") <|> (do step "d1"; step "d2"; out "d done")
  -- a branch that only responds, and the other that waits
  outBranchCase = do
    step "e1"
    (out "e hello" >> empty) <|> step "e2"
    out "e done"
  -- a branch that responds later, while the other waits
  lateCase = do
    step "f1"
    (localIO (threadDelay 700000) >> out "f late" >> empty) <|> step "f2"
    out "f done"
  -- applicative
  applCase = do
    step "g1"
    r <- (,) <$> (minput "g-p" "g-p" :: Cloud String) <*> (minput "g-q" "g-q" :: Cloud String)
    out ("g done " ++ fst r ++ " " ++ snd r)
  -- nested alternatives
  nestedCase = do
    step "h1" <|> (step "h2" <|> step "h3")
    step "h-after"
  -- a stream whose computation finishes: its response ends then, not before
  streamCase = do
    step "s1"
    step "s2" <|> mstream (localIO (threadDelay 700000) >> out "s late" >> empty)
    out "s done"
