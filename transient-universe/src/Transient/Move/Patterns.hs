-----------------------------------------------------------------------------
--
-- Module      :  Transient.Move.Patterns
-- License     :  MIT
--
-- Maintainer  :  agocorona@gmail.com
--
-- Patterns of distributed computation built on the primitives of "Transient.Move.Internals" ('runAt', 'wormhole',
-- 'teleport', 'foldNodes\''): the ways of running a computation in many nodes and of combining what they produce.
--
-----------------------------------------------------------------------------
{-# LANGUAGE CPP #-}
{-# LANGUAGE ScopedTypeVariables #-}

module Transient.Move.Patterns
  ( -- * In all the nodes
    clustered, mclustered
    -- * In a list of nodes (defined in "Transient.Move.Internals")
  , foldNodes, foldNodes'
    -- * In the whole network
  , foldNet, exploreNet, exploreNetUntil
    -- * Relays
  , wormholeRelay
    -- * Peers
  , syncNodes
    -- * Two levels, peer to peer
  , federated
  ) where

import Prelude hiding (drop, length)
import Transient.Internals
import Transient.Loggable
import Transient.Move.Logged
import Transient.Move.Defs
import Transient.Move.Internals
import Transient.Move.Job (job, collectc)

import Control.Applicative
import Control.Monad
import Control.Monad.State
import Data.IORef
import Data.List ((\\), union)
import Data.Maybe
import qualified Data.Map as M

-- | A wormhole opens a connection with another node anywhere in a computation.
-- `teleport` uses this connection to translate the computation back and forth between the two nodes connected.
-- If the connection fails, it search the network for suitable relay nodes to reach the destination node.
wormholeRelay :: Loggable b => Node -> Cloud b -> Cloud b
wormholeRelay node comp = do
    onAll $
        onException $ \e@(ConnectionError "no connection" nodeerr) ->
           when (nodeerr == node) $ do unCloud $ findRelay node; continue
    wormhole node comp
    where
        findRelay node = do
            relaynode <- exploreNetUntil $ do
                nodes <- local getNodes
                let thenode = filter (== node) nodes
                if not (null thenode) && isJust (connection $ Prelude.head thenode) then return $ Prelude.head nodes else empty
              <|> error ("no connection to: " ++ show node)
            local $ addNodes [node {nodeServices = nodeServices node ++ [Service $ M.fromList [("relay", show (nodeHost (relaynode :: Node), nodePort relaynode))]]}]



-- | execute a Transient action in each of the nodes connected.
--
-- The response of each node is received by the invoking node and processMessageed by the rest of the procedure.
-- By default, each response is processMessageed in a new thread. To restrict the number of threads
-- use the thread control primitives.
--
-- this snippet receive a message from each of the simulated nodes:
--
-- > main = keep $ do
-- >    let nodes= map createLocalNode [2000..2005]
-- >    addNodes nodes
-- >    (foldl (<|>) empty $ map listen nodes) <|> return ()
-- >
-- >    r <- clustered $ do
-- >               Connection (Just(PortNumber port, _, _, _)) _ <- getSData
-- >               return $ "hi from " ++ show port++ "\n"
-- >    liftIO $ putStrLn r
-- >    where
-- >    createLocalNode n= createNode "localhost" (PortNumber n)
clustered :: Loggable a => Cloud a -> Cloud a
clustered proc = foldNodes (<|>) empty proc

-- A variant of `clustered` that wait for all the responses and `mappend` them
mclustered :: (Monoid a, Loggable a) => Cloud a -> Cloud a
mclustered proc = foldNodes (<>) mempty proc


-- | crawl the nodes executing the same action in each node and accumulate the results using a binary operator
foldNet :: Loggable a => (Cloud a -> Cloud a -> Cloud a) -> Cloud a -> Cloud a -> Cloud a
foldNet op init action = atServer $ do
  ref <- onAll $ liftIO $ newIORef Nothing -- eliminate additional results due to unneded parallelism when using (<|>)
  r <- exploreNetExclude []
  v <- localIO $ atomicModifyIORef ref $ \v -> (Just r, v)
  case v of
    Nothing -> return r
    Just _ -> empty
  where
    exploreNetExclude nodesexclude = loggedc $ do
      action `op` otherNodes
      where
        otherNodes = do
          node <- local getMyNode
          nodes <- local getNodes'
          tr ("NODES to explore", nodes)
          let nodesToExplore = Prelude.tail nodes \\ (node : nodesexclude)
          foldNodes' nodesToExplore op init $
            exploreNetExclude ((node : nodesexclude) `union` nodes)

        getNodes' = getEqualNodes -- if isBrowserInstance then  return <$>getMyNode  -- getEqualNodes
        -- else   getEqualNodes <> getWebNodes

-- | execute in all nodes discoverable and mappend all the results 
exploreNet :: (Loggable a, Monoid a) => Cloud a -> Cloud a
exploreNet = foldNet mappend mempty

-- | execute in all nodes discoverable and return every result in a stream
exploreNetUntil :: (Loggable a) => Cloud a -> Cloud a
exploreNetUntil = foldNet (<|>) empty

-- | @syncNodes nodes@ makes the rest of the program go on in every node of the list, each one with the execution stack that led
-- to this point: it is a @'wormhole' node 'teleport'@ to each node, joined with '<|>'. What each node had at this point (for
-- example the results of a stream of its own) is seen, in every node, as one more item of a stream. A 'teleport' to the
-- own node is transparent, so the list can include the local node. With no nodes the program does not go on anywhere.
--
-- > x <- local $ choose [myItems]
-- > syncNodes peers
-- > -- from here on, in each node, for the items of all the nodes
syncNodes :: [Node] -> Cloud ()
syncNodes nodes = foldr ((<|>) . (\n -> wormhole n teleport)) empty nodes

-- | A computation in two levels, peer to peer, with no single point of centralisation or of failure. Every peer runs this:
-- it collects, during @duration@ microseconds, the results of @work@ in the workers that announce themselves to it at
-- runtime, and then 'syncNodes' makes the aggregate of each peer arrive at all the peers known at that moment ('getEqualNodes',
-- without the workers that returned a result): the peers, like the workers, are not known when the program starts.
--
-- A worker announces itself to a peer by putting its node in the mailbox @"workers-" ++ show port@ of the peer (the port is
-- the one of the peer): the workers are not known when the program starts. The collection is a 'collectc': the results are
-- kept (with 'job') if the communication or a node fails, and the program goes on after a restart.
--
-- The workers run the same program: it is the one that decides, in each node, what is a peer and what is a worker.
--
-- > r <- federated 60000000 (local $ getMyNode >>= return . nodePort)
-- > -- r: the results of the workers of all the peers, in every peer
federated :: Loggable a => Int -> Cloud a -> Cloud [a]
federated duration work = do
  -- each result carries the node of its worker, so the log of the collection (and a restart) keeps who they are
  collected <- collectc 0 duration $ do
    me <- local getMyNode
    worker <- local $ getMailbox' ("workers-" ++ show (nodePort me)) :: Cloud Node
    runAt worker $ do
      r <- work
      job
      return (worker, r)
  -- 'getEqualNodes' gives all the nodes that are connected, the workers of this peer too: they are not part of the
  -- synchronisation, since the rest of the program is for the peers
  peers <- onAll getEqualNodes
  syncNodes [p | p <- peers, p `notElem` map fst collected]
  return $ map snd collected
