{-# LANGUAGE ScopedTypeVariables #-}
-- An auction for several users, from mainAuction of cardano-cloud/tests/test.hs. One user creates an auction with a duration;
-- the others enter it with a name and bid. The bids of all of them are streamed to all of them, and when the time is over
-- the winner is announced in the same stream. For the web console (static/index.html):
--   auctiondemo -p start/127.0.0.1/9340
module Main where

import Transient.Base
import Transient.Internals
import Transient.Move
import Transient.Move.Utils (initNode)
import Transient.Move.Job (runJobs, collectc)
import Transient.Move.Web
import Control.Applicative
import Control.Monad (void)
import Data.Typeable

-- | What goes through the mailbox of an auction
data AuctionEvent = Bid String Int      -- ^ bidder and amount
                  | Closed String       -- ^ the announcement of the result
                  deriving Typeable

main :: IO ()
main = void $ keep $ initNode $ do
  runJobs
  minput "start" ("start" :: String) :: Cloud ()
  createAuction <|> enterAuctions
  return ()

  where
    createAuction = do
      (product', price, seconds) <- minput "create" ("create an auction: product, minimum price and duration in seconds" :: String)
                                      :: Cloud (String, Int, Int)
      auction <- local $ (\n -> product' ++ "-" ++ show n) <$> genNewId
      moutput ("auction created" :: String)
      -- the whole auction: each result is a bid, and it ends when the time is over
      bids <- collectc 0 (seconds * 1000000) $ do
        publish False "auction" $ minput "enterIt" ("enter this auction" :: String, product', price) :: Cloud ()
        bidder <- minput "bidder" ("auction of " ++ product' ++ ": enter your name") :: Cloud String
        enterBid auction price bidder <|> (mstream (local $ streamBids auction) >> empty)
      let result = "auction closed. " ++ case bids of
            [] -> "No bids for " ++ product'
            _  -> let (amount, bidder) = maximum [ (a, w) | (w, a) <- bids ]
                  in "Winner: " ++ bidder ++ ", product: " ++ product' ++ ", price: " ++ show amount
      moutput result
      localIO $ putStrLn result
      local $ do
        putMailbox' auction $ Closed result
        deleteMailbox' auction (Closed result)     -- no more events: the streams finish

    enterBid auction price bidder = do
      amount :: Int <- minput "enterBid" (bidder ++ ": enter your bid")
      if amount < price
        then moutput ("bid too low: the minimum is " ++ show price) >> empty
        else do
          local $ putMailbox' auction $ Bid bidder amount
          return (bidder, amount)

    -- the stream of a bidder: all the bids and, at the end, the result
    streamBids auction = do
      event <- getMailbox' auction
      output $ case event of
        Bid bidder amount -> bidder ++ " bids " ++ show amount
        Closed result     -> result

    enterAuctions = do
      minput "enterAuctions" ("list of auctions" :: String) :: Cloud ()
      published "auction"
