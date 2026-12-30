 {-# LANGUAGE OverloadedStrings, FlexibleContexts, RecordWildCards #-}
-----------------------------------------------------------------------------
--
-- Module      :  Transient.Logged
-- Copyright   :
-- License     :  MIT
--
-- Maintainer  :  agocorona@gmail.com
-- Stability   :
-- Portability :
-- 
--
-- Author: Alabado sea Dios que inspira todo lo bueno que hago. Porque Él es el que obra en mi
--
-- | The 'logged' primitive is used to save the results of the subcomputations
-- of a transient computation (including all its threads) in a  buffer.  The log
-- contains purely application level state, and is therefore independent of the
-- underlying machine architecture. The saved logs can be sent across the wire
-- to another machine and the computation can then be resumed on that machine.
-- We can also save the log to gather diagnostic information.
--

-----------------------------------------------------------------------------
{-# LANGUAGE  CPP, ExistentialQuantification, FlexibleInstances, ScopedTypeVariables, UndecidableInstances #-}
{-# LANGUAGE InstanceSigs #-}
{-# LANGUAGE NamedFieldPuns #-}
module Transient.Move.Logged(Cloud(..),
Loggable(..), logged, logged', endpoint, endpointPinned, received, param, getLog, exec,wait, emptyLog,
 Log(..),hashExec,genPersistId,persistDBRef,firstCont,
  firstEndpoint,dbClos0, noExState, setLastClosureForConnection,getLastClosureForConnection,updateLastClosureForConnection,setLog,
  processMessage, sendToClosure, getClosureLog, getClosureLogFrom, firstFragment) where

import Data.Typeable
import Data.Maybe
import Unsafe.Coerce
import Transient.Internals
import Transient.EVars
import Transient.Parse
import Transient.Loggable
import Transient.Move.Defs

import Control.Applicative
import Control.Monad.State
import Control.Exception
import Control.Monad
import qualified Data.ByteString.Lazy.Char8 as BS
import qualified Data.ByteString.Char8 as BSS
import qualified Data.ByteString as B(ByteString)
import qualified Data.Map as M
import Data.TCache hiding (onNothing)
import qualified Data.TCache.DefaultPersistence as TC

import Data.IORef
import System.IO.Unsafe ( unsafePerformIO )

import Data.ByteString.Builder

import Control.Concurrent.MVar

-- | Log marker for an executed branch (@e\/@).
exec :: LogB
exec=  "e/"
-- | Log marker for a waiting (alternative) branch (@w\/@).
-- Inside an applicative, 'logged' uses a mutable 'hole' initialised to this value instead.
wait :: LogB
wait=  "w/"

-- | Record the last closure reached on a given connection, so that subsequent
-- messages from that node are routed to the correct continuation.
setLastClosureForConnection :: (MonadIO m,TransMonad m) => Int -> Closure -> m ()
setLastClosureForConnection c cl =do
   void $ setIndexData c (lazy $ newIORef cl)

-- | Update an already-recorded last-closure entry, or create one if absent.
updateLastClosureForConnection :: (TransMonad m,MonadIO m) => Int -> Closure -> m ()
updateLastClosureForConnection c cl= do
  mref <- getIndexData c
  case mref of
    Nothing -> void $ setIndexData c (lazy $ newIORef cl)
    Just ref -> liftIO $ writeIORef ref cl

-- | Retrieve the last closure recorded for a connection, or 'empty' if none.
getLastClosureForConnection ::  (TransMonad m, MonadIO m, Alternative m) => Int -> m Closure
getLastClosureForConnection c = do
  mref <- getIndexData c

  case mref of
    Nothing -> empty
    Just ref ->do
      cl <- liftIO $ readIORef ref
      return cl



newtype PersistId = PersistId Integer deriving (Read, Show, Typeable)

instance TC.Indexable PersistId where key _ = "persistId"

persistDBRef = getDBRef "persistId" :: DBRef PersistId

-- | Atomically allocate a globally unique integer from the TCache-persisted counter.
genPersistId :: MonadIO m => m Integer
genPersistId = liftIO $
  atomically $ do
    PersistId n <- readDBRef persistDBRef `onNothing` return (PersistId 0)
    writeDBRef persistDBRef $ PersistId $ n + 1
    return n

-- | Block on the closure's 'EVar' waiting for the next incoming message
-- ('SMore' or 'SLast'), then update the connection, headers, and log so
-- that execution resumes in the correct context.
receive1 ::  Bool -> LocalClosure -> TransIO ()

-- the first parameter is True when the endpoint is the one of a teleport (it has no name): only then the session of the
-- responses is adopted. The named endpoints (minput) keep the session
receive1  isTeleport lc = do
  -- a request of another node arrives at the root closure, from the network or from the storage (a job that is launched
  -- again): the execution goes on in the session of the caller (see 'Transient.Move.Internals.callerSession'). The web
  -- sessions are not adopted
  let adoptSession s2@(SessionId s) = when (localClos lc == closureId0 && '~' `BSS.elem` s) $
        void $ modifyState' (\pc -> pc {pnewSession = Just s2}) (noExState "receive1")
  guard (isJust  $ localEvar lc) <|> error "receive: No EVar"
  conn <- tryState

  tr ("RECEIVE1'",localClos lc)
  labelState $ "endpoint " <> let ClosureId id =localClos lc in id

  let ev= fromJust $ localEvar lc
  ctr :: Maybe ClosToRespond <- getData
  lg <- getLog

  -- the endpoints of the arrival of the request in the called node (the second) and of the return in the calling node (the fourth) are read
  -- once: both have a closure to respond to and are created in a replay. The third one (the response) stays active
  -- each visit has its own subscription, identified to remove only it when its last message arrives
  mr <- if isJust ctr && recover lg then readEVar1 ev else readEVar ev

  -- tr ("RECEIVED", mr)

  case mr of
    Right (SDone, _, _, _,_)    -> error "endpoint/teleport: SDone not expected"
    Right (SError e, _, _, _,_) -> error $ show ("unexpected remote error:",e)
    Right (SLast logs, s2, closr, map, isfromremote) -> do
      -- each visit of a run expects its own final message: the subscription is removed when the last one arrives. The
      -- count and the removal are one transaction: a visit that arrives in between would lose its subscription
      lastVisit <- liftIO $ atomically $ do
        let dbr= getDBRef (keyResource lc) :: DBRef LocalClosure
        cur <- readDBRef dbr
        case cur of
          Just c | localVisits c > 1 -> writeDBRef dbr c {localVisits = localVisits c - 1} >> return False
          -- the closure has no subscription any more: the next visit (the next iteration of a loop that goes through this
          -- point again) subscribes again. It is the stored closure that changes, not a copy of it: `writeResource` writes
          -- the persistent storage and not the cache that `readDBRef` reads
          Just c -> writeDBRef dbr c {localEvar = Nothing} >> return True
          Nothing -> return True
      when lastVisit $ cleanEVar ev
      -- the finish of the called node ('notifyCallingNode') carries no log: there is nothing to continue with
      when (null logs) empty
      let conn' = fromMaybe (error "receive1: no connection") $ unsafeCoerce $ M.lookup (typeOf (ofType :: Connection))  map

      -- let hdrs= fromMaybe (unsafeCoerce emptyHeaders) $ unsafeCoerce $ M.lookup (typeOf (ofType :: HTTPHeaders))  map
      
      modify $ \st -> st{mfData= transfer [typeOf (ofType :: ClosToRespond),
                                          (typeOf (ofType :: HTTPHeaders))] 
                                           map  $ mfData st }
      
      setData conn'{calling= calling conn}
      adoptSession s2

      -- a closure within an applicative term can not be the last one: the other term would not be resolved there
      when isfromremote $ do
        pc@PrevClos{isApplicativ= app} <- getData `onNothing` noExState "receive1"
        when (not app) $ setLastClosureForConnection (idConn conn')  (getDBRef (kLocalClos s2 closr))
        -- the endpoints that follow are created in the session of the remote closure that answered: the names of the
        -- endpoints are the same in all the nodes, and so must be their sessions
        -- the first endpoint of a call (the calling node, not in recover) receives the responses of the third: the
        -- endpoints that follow are created in the session of the remote closure that answered, since the names of the
        -- endpoints are the same in all the nodes, and so must be their sessions
        when (isTeleport && calling conn && not (recover lg)) $ setState pc{pnewSession= Just s2}

      setLog (idConn conn') logs s2 closr

    Right (SMore logs, s2, closr, map,isfromremote) -> do
      let conn' = fromMaybe (error "receive1: no connection") $ unsafeCoerce $ M.lookup (typeOf (ofType :: Connection))  map
      -- let hdrs= fromMaybe (unsafeCoerce emptyHeaders) $ unsafeCoerce $ M.lookup (typeOf (ofType :: HTTPHeaders))  map
      

      -- pass lastClosureForConnection, clostorespond and and HTTP headers
      modify $ \st -> st{mfData= transfer [typeOf (ofType :: ClosToRespond),
                                          (typeOf (ofType :: HTTPHeaders))] 
                                           map  $ mfData st }
    
      -- a closure within an applicative term can not be the last one: the other term would not be resolved there
      when isfromremote $ do
        pc@PrevClos{isApplicativ= app} <- getData `onNothing` noExState "receive1"
        when (not app) $ setLastClosureForConnection (idConn conn')  (getDBRef (kLocalClos s2 closr))
        -- the endpoints that follow are created in the session of the remote closure that answered: the names of the
        -- endpoints are the same in all the nodes, and so must be their sessions
        -- the first endpoint of a call (the calling node, not in recover) receives the responses of the third: the
        -- endpoints that follow are created in the session of the remote closure that answered, since the names of the
        -- endpoints are the same in all the nodes, and so must be their sessions
        when (isTeleport && calling conn && not (recover lg)) $ setState pc{pnewSession= Just s2}


      setData conn'{calling= calling conn}
      adoptSession s2
      setLog (idConn conn') logs s2 closr


    Left except -> do
      throwt except
      empty

-- | Copy the values of the given keys from one map into another.  Keys not
-- present in the source map leave the destination untouched.  The inserts are
-- nested, so @transfer [k1,k2] from to@ is
-- @M.insert k1 v1 (M.insert k2 v2 to)@ for the keys that exist in @from@.
transfer :: Ord k => [k] -> M.Map k v -> M.Map k v -> M.Map k v
transfer ks from to = foldr ins to ks
  where ins k acc = maybe acc (\v -> M.insert k v acc) $ M.lookup k from
{-# INLINE transfer #-}

-- | Consume the first fragment of a log list: a 'Fragment' is replayed as it is and the paths of a 'Collect'
-- are replayed one after the other, the oldest first.
firstFragment :: [FragmentType] -> TransIO Builder
firstFragment logs = if null logs then mempty else case head logs of
  Fragment x -> return $ renderLog x
  Collect xs -> for $ map renderLog $ reverse xs

-- | Install a fragment list as the current parse buffer and set 'recover=True'.
setLogFromFile :: [FragmentType] -> TransIO ()
setLogFromFile [] = return()
setLogFromFile logs = do
  log <- firstFragment logs
  tr ("SENDING LOG",log)
  setParseString $ toLazyByteString log
  void $ modifyLog (\l -> l {recover = True, restLog= tail logs})
  tr "setLog done"
  return ()

-- | Record the last-reached closure for a connection and install the log
-- fragment list as the recovery parse buffer.
setLog idConn log sessionId  closr = do
  -- app <- gets isApplicative
  -- when (not app) $ setLastClosureForConnection idConn  (getDBRef (kLocalClos sessionId closr))
  setLogFromFile  log  


{-| Save the current execution state (continuation) under the given name, or a
hash-derived name if 'Nothing' is provided, so that remote nodes can resume
execution here.  Blocks waiting for a message on the associated 'EVar'.

Endpoints can be continued by messages written to their 'EVar'.  The name is
stable across nodes that share the same code base, so distributed peer nodes
refer to the same continuation by the same identifier.
-}
endpoint maybeName= endpoint1 False (return ()) maybeName <|> (tr "escape" >> empty)

-- | An endpoint that can be invoked after a restart, as the one of a request ('Transient.Move.Web.minput'): when it is
-- created, it counts as a job that never ends, so that its closure and the path to it are stored (see 'addJobRef').
-- After a restart the closure is read from the files, already counted.
--
-- @onSubscribe@ runs if this visit is the one that subscribes to the endpoint, before it does: of the concurrent visits of
-- the same point only one does.
endpointPinned :: TransIO () -> Maybe BSS.ByteString -> TransIO ()
endpointPinned onSubscribe maybeName= endpoint1 True onSubscribe maybeName <|> (tr "escape" >> empty)

endpoint1 :: Bool -> TransIO () -> Maybe BSS.ByteString  -> TransIO ()
endpoint1 pin onSubscribe maybeName = do

  log@Log {recover, partLog, restLog, hashClosure=hash} <- getLog
  pstring <- giveParseString
  closName <- maybe ( return $ BSS.pack $ show  hash ) return maybeName
  PrevClos dbprevclos mn _ isapp iscollect  :: PrevClos <- getData `onNothing` error "teleport: please use `initNode to perform distrubuted computing"
  let idSession = if isJust mn then fromJust mn else fst $ getSessClosure dbprevclos :: SessionId

  let dblocalclos = getDBRef $ kLocalClos idSession (ClosureId closName) :: DBRef LocalClosure
  putLog  log{partLog= mempty}
  cont <- get


  mr <- liftIO $ atomically $ readDBRef dblocalclos
 
  -- the endpoints of the concurrent visits of the same point of the program (the iterations of a `for` that calls
  -- `runAt`) have the same name: the first one creates the closure, the others visit it
  let attach mr = case mr of
        Just locClos@LocalClosure {..} -> do
          let newLog =
                      if  recover  then localLog               -- unaltered
                      else if  iscollect  then  Collect $ partLog:
                        case localLog of
                          Collect rest -> rest -- all the paths are stored in the closure log
                          Fragment rest -> [rest]
                          other -> error $ "teleport, collect mismatch: " <> show other
                      else Fragment partLog                    -- only the current and remove the previous
          -- the endpoint is active: it keeps its subscription, but the response to send is the one of this visit
          let revisit = not (nullLog partLog) && isJust localEvar && not recover
          closure <- if nullLog partLog then return locClos     -- two consecutive endpoints: it is reused
            else if revisit
              then return $ locClos {localLog = newLog, localVisits = localVisits + 1}
            else do 
              ev <-  newEVar 
              return locClos {localEvar = Just ev, localCont = Just cont, localLog = newLog}
          -- preservePath= True
          setState (PrevClos dblocalclos Nothing True isapp iscollect :: PrevClos)
          -- A replay that revisits an endpoint whose continuation is alive does not replace it: the messages addressed to
          -- the endpoint must reach the continuation of the execution that created it, with its state and its stack of
          -- continuations (where the sandboxes restore the connection and the closure to respond to). This visit
          -- goes on with its own event variable and continuation, but they are not registered.
          let stored = if recover && isJust localCont then closure {localEvar = localEvar, localCont = localCont} else closure
          -- the counters are the current ones: a job could have counted this closure since it was read
          -- the visits are counted on the current closure, not on the copy that was read: visits that overlap would lose counts,
          -- and the subscription would be removed by the last message of the first one while the others are still expected
          -- a pinned endpoint that subscribes again (not in a replay, where the count is the one that was stored) is needed
          -- again: see the unpin in 'receive1'
          let newSub = not (nullLog partLog) && not revisit && not recover
          -- the closure may have lost or gained its subscription since it was read (a final message, another visit): what
          -- was decided is not valid, and the visit starts again with the current one
          changed <- liftIO $ atomically $ do
            cur <- readDBRef dblocalclos
            case cur of
              Just c@LocalClosure{localEvar= current} | isJust current /= isJust localEvar -> return $ Just c
              _ -> do
                writeDBRef dblocalclos $ case cur of
                  Just LocalClosure{localJobs= j, localVisits= v} -> stored{localJobs= j, localVisits= if revisit then v + 1 else localVisits}
                  Nothing                                         -> stored
                when (pin && newSub) $ addJobRef 1 dblocalclos
                return Nothing

          case changed of
            Just c -> attach (Just c)
            Nothing -> do
              liftIO $ tryPutMVar localMvar ()   -- getClosurelog blocks on the MVar, so we need to release it here when it has been restored

              return (Just locClos, closure)
        _ -> do
      
          mv <- liftIO  newEmptyMVar
          ev <-  newEVar -- if isNothing ctr then runTrans newEVar else return Nothing
          -- the first teleport of a runAt in the called side: remember who called, to respond after a restart
          mconn :: Maybe Connection <- getData
          mcaller <- case mconn of
            Just c | recover && not (calling c) -> liftIO $ do
                        ty <- readIORef (connData c)
                        mn <- readIORef (remoteNode c)
                        return $ case ty of {Just Self -> Nothing; _ -> mn}
            _ -> return Nothing

          let closure=
                LocalClosure
                  { localSession = idSession,
                    prevClos = dbprevclos,
                    localLog =  Fragment partLog,
                    localClos = ClosureId closName,
                    localEvar = Just ev,
                    localMvar = mv,
                    localCont = Just cont,
                    localCaller = mcaller,
                    localSource = Nothing,
                    localVisits = 1,
                    localJobs = 0
                  }


          tr ("SETCONT", closName, idSession,"PREVCLOS",dbprevclos,partLog)
          -- here the flag True is set to preserve the endpoint/teleport/continuation si that every log restore pass trough this continuation
          setState (PrevClos dblocalclos Nothing True isapp iscollect :: PrevClos)


          -- the check and the write are one transaction: if another visit created the closure first, this one visits it
          lost <- liftIO $ atomically $ do
            cur <- readDBRef dblocalclos
            case cur of
              Nothing    -> do writeDBRef dblocalclos closure
                               when pin (addJobRef 1 dblocalclos)
                               return Nothing
              Just other -> return (Just other)
          case lost of
            Just other -> attach (Just other)
            Nothing -> do
              liftIO $ tryPutMVar (localMvar closure) ()   -- getClosurelog blocks on the MVar, so we need to release it here when it has been restored
              return (Nothing, closure)

  -- `visited` is the closure that this visit found, if it was not the one that created it
  (visited, closure) <- attach mr
  -- the stored closure is shared by the concurrent visits of this point: what this computation sends is in its own copy
  -- in a collect the stored closure keeps the paths of all the visits (to replay them all after a restart), but what this
  -- visit sends is its own path (when it has one: two consecutive endpoints reuse the closure as it is)
  setData $ if iscollect && not recover && not (nullLog partLog) then closure{localLog= Fragment partLog} else closure
  when (maybe True (isNothing . localEvar) visited) onSubscribe

  conn <- tryState <|> error "endpoint: No connection" :: TransIO Connection

  let injectNextSegment=  do
        guard $ not $ null restLog
        b <- firstFragment restLog
        let segment= toLazyByteString b
            isw=  "w/" `BS.isPrefixOf` segment

        let injectHere= do
              guard (recover && not isw)
              
              setState conn
              mfdata <- gets mfData
              let msg= Right $ (SMore restLog          :: StreamData [FragmentType]
                                , idSession            :: SessionId
                                , ClosureId closName   :: ClosureId
                                , mfdata               :: PolyMap
                                , False   )  -- is not from a remote node
              -- substitute for sendToClosure
              writeEVar (fromJust $ localEvar closure) msg
              -- noTrans $ sendToClosure restLog idSession (ClosureId closName) mfdata False closure False
              when(not $ null restLog) $ void $ modifyLog (\l -> l {partLog=mempty,restLog= tail restLog})
              -- modify $ \s -> s{execMode= Remote}
              empty

        let leaveToAlternative= do
              mode <- gets execMode
              if recover 
                then do
                  -- only for a "w/" segment: injectHere is for the others. Without this, after a successful
                  -- injectHere (it ends with empty) this alternative would run as well, with a segment that is not "w/"
                  guard $ not (null restLog) && isw
                  mode <- gets execMode
                  setParseString $ BS.drop 2 segment
                  -- setParseString sets the Serial mode, which would stop the alternative computation if it is the
                  -- second term of an applicative (see xparallel in Transient.LEngine)
                  modify $ \s -> s{execMode= mode}
                  -- the hash advances as the execution that wrote the "w/" did: in an applicative (see addWait in
                  -- logged) and in an alternative (see the other branch). The statement that skipped is not replayed, so
                  -- its step must be applied here, or the alternative would get the name of the endpoint that is skipped
                  app <- gets isApplicative
                  void $ modifyLog (\l -> l {recover = True, partLog=mempty,restLog= tail restLog
                                              ,hashClosure= if app then hashStep (hashStep hash hashTerm) hashAlt else hashStep (hashStep hash hashExec) hashWait})
                  
                else do
                  tr "set the log for alternative computation"
                  putLog log{partLog= "w/",restLog= if not $ null restLog then tail restLog else restLog,hashClosure= hashStep hash hashWait}
              -- log <-getLog
              -- ttr ("setting wait",log)
              empty
  
        injectHere <|> leaveToAlternative
        

  -- an active endpoint that is visited again by a run (not a replay) keeps its single subscription: another one would
  -- run its continuation twice for each message. The visit is counted in 'localVisits'
  let reused = not recover && maybe False (\lc' -> not (nullLog partLog) && isJust (localEvar lc')) visited
  (if reused then empty else receive1 (isNothing maybeName) closure) <|> void injectNextSegment
  log <- getLog
  return ()


-- | first endpoint for cloud applications. It is internally used by initNode
firstEndpoint= firstCont >>= receive1 False


-- | first checkpoint to be serialized in cloud applications that do not use distributed/web computing.
-- normally could application use firstEndpoint which makes the checkpoint and can receive serializations of
-- remote stacks (logs) to continue the execution from the checkpoint on.
firstCont =  do
  setState (PrevClos  dbClos0 Nothing False False False :: PrevClos)

  cont <- get
  log <- getLog

  ev <- newEVar
  mv <- liftIO $ newMVar ()

  let this =
        LocalClosure
          { localSession = sessionId0,
            prevClos  = dbClos0,
            localLog  = Fragment $ partLog log,
            localClos = closureId0, -- hashClosure log,
            localEvar = Just ev,
            localMvar = mv,
            localCont = Just cont,
            localCaller = Nothing,
            localSource = Nothing,
                    localVisits = 1,
            localJobs = 0
          }

  liftIO $ atomically $ writeDBRef dbClos0 this
  return this

-- | Throw a missing-execution-state error with a context label.
noExState :: String -> a
noExState s= error $ s <> ": no execution state. Use initNode to init the Cloud computation"


-- | Run the computation, write its result in a log in the state
-- and return the result. If the log already contains the result of this
-- computation ('restore'd from previous saved state) then that result is used
-- instead of running the computation.
--
-- 'logged' can be used for computations inside a nother 'logged' computation. Once
-- the parent computation is finished its internal (subcomputation) logs are
-- discarded.
--
-- == Logged terms of an applicative
--
-- In an applicative ('apTransIO' in "Transient.LEngine" explains how its nodes compose)
-- the term that is asynchronous leaves @w\/@ (@addWait@) in the thread T0, that goes on with the
-- next term, while its result arrives in another thread. The applicative puts in the log of the
-- next term a 'Pending' hole that is read when the log is serialised: the log of the resolved term
-- (its value) or, if it is not resolved yet, the @w\/@ that the term has left.
--
-- Each term is compacted to its value, even if it went through endpoints (e.g. 'runAt',
-- which has two teleports): a node that replays the internal path of a term would follow its
-- teleports and could not complete the applicative. The handler of 'logged' restores the
-- previous closure ('PrevClos'), so the internal closures of the term are not part of the path.
--
-- The hash of the first term of a node is one step ('hashTerm'), resolved or not, so endpoint
-- names do not depend on whether the term was resolved when the log was replayed.
--
-- A closure created within an applicative term can not be the last closure invoked in a
-- connection, since a node that continues from it would not have the value of the other
-- term. 'logged' marks the term in 'PrevClos' ('isApplicativ') and 'receive1' does not
-- update the last closure of the connection in that case.


logged :: Loggable a => TransIO a -> TransIO a
logged = logged' False

-- | 'logged' with the compaction as a parameter. With @compact= True@ the log of the statement is always substituted by its result,
-- even if the statement went through endpoints (teleports). It is for the transitions between nodes that have not the same code
-- (e.g. from the browser to the server) since the node that receives the result could not replay the path inside. With
-- @compact= False@ ('logged') the endpoints inside decide it ('preservePath').
logged' :: Loggable a => Bool -> TransIO a -> TransIO a
logged' compact mx =  sandboxDataCond handle $ do

    -- Jesuschrist loves you

    modifyState' ( \prevc -> prevc{preservePath= False}) $ noExState "logged"

    -- indent
    r <- logit  -- <*** outdent
    -- l <- getLog

    return r

    where

    -- an applicative term (the logged statement that set isApplicativ) is compacted to its value
    -- relative to the closure previous to the term (see logit): its internal closures are not part of the path
    -- the session that the term started (see 'initSession') is kept: what follows the term, as the next endpoint, belongs
    -- to the session that the browser got in the cookie
    handle (Just mnow) (Just mprev)
      | isApplicativ mnow && not (isApplicativ mprev) = Just mprev{pnewSession= pnewSession mprev <|> pnewSession mnow}
      | compact = Just mprev{pnewSession= pnewSession mprev <|> pnewSession mnow}
    handle (Just mnow) (Just mprev) = Just (PrevClos (prevDBRef mnow) (pnewSession mnow)
                                           ( preservePath mnow || preservePath mprev)
                                           (isApplicativ mprev)  -- set by logit only within an applicative term
                                           (isCollect mnow || isCollect mprev) :: PrevClos)
    handle _ _ = error "no log initialized: use initNode before logging"
    logit = do
          initialLog0 <- getLog
          rest <- getParseBuffer

          let initialLog= initialLog0
              initialSegment= partLog initialLog


          putLog initialLog{partLog=  initialSegment <> exec, hashClosure= hashStep (hashClosure initialLog) hashExec}

          app <- gets isApplicative

          -- the path is within an applicative term: receive1 must not record its closures as the last ones of the connection
          when app $ void $ modifyState' (\p -> p{isApplicativ= True}) (noExState "logged")

          -- nested logged statements within mx are not applicative terms
          r <- sandboxApp (do modify (\s -> s{isApplicative= False})
                              -- a failure from here on is thrown with the log of this point, so it can be replayed
                              if not $ BS.null rest then recoverIt else  throwtOnException >> mx)
               <|> addWait initialLog app

          rest <- giveParseString

          let add= serialize r <> "/"
              recov=  not $ (BS.null rest && null (restLog initialLog))
              parlog= initialSegment <> fixed add
              -- hash of a statement compacted to its value
              compactHash= hashStep (hashClosure initialLog) hashDone


          prevc <- getData `onNothing` noExState "logged"

          l <-getLog

          -- an applicative term is always compacted to its value, even if it went through endpoints (e.g. runAt):
          -- a node that replays its internal path would follow its teleports and could not complete the applicative
          if preservePath prevc && not app && not compact
            then do
              -- the internal path is kept in the log, so a replay goes through mx again and adds the same hashes.
              -- Continue from the final hash so that later endpoints do not collide with the internal ones (e.g. runAt)
              modifyLog  (\finalLog -> finalLog{recover=recov, hashClosure= hashStep (hashClosure finalLog) hashDone })

            else
              modifyLog  (\finalLog -> finalLog{recover=recov, partLog= parlog, hashClosure= compactHash })

          return r


    -- restore the isApplicative flag after the computation, also when it fails or continues asynchronously in other threads
    sandboxApp mx = do
          app <- gets isApplicative
          mx <*** modify (\s -> s{isApplicative= app})

    -- when   p1 <|> p2, to avoid the re-execution of p1 at the
    -- recovery when p1 is asynchronous or  empty
    addWait initialLog app = do
          -- the alternative branch has been chosen. This is a algebraic composition. the execution continues in the alternative branch
          --
          let initialSegment= partLog initialLog
              waitMark= wait
              -- in an applicative the first term counts as one step whatever it is resolved or not ('apTransIO'): same
              -- hash as the path with its value, so that endpoint names do not depend on whether it was resolved
              waitHash finalLog= if app then hashStep (hashStep (hashClosure initialLog) hashTerm) hashAlt
                                        else hashStep (hashClosure finalLog) hashWait
          tr ("finish logged stmt of type",typeOf logit, "with empty")
          prevc <- getData `onNothing` noExState "logged"

          rest <- giveParseString

          let recov= not $ (BS.null rest && null (restLog initialLog))
          tr ("addWait: HADTELEPORT", preservePath prevc,recov)

          if preservePath prevc && not compact
            then do
              modifyLog  (\finalLog -> finalLog{recover=recov
                    ,partLog=partLog finalLog <> waitMark
                    ,hashClosure= waitHash finalLog })

            else do
              modifyLog  (\finalLog -> finalLog{recover=recov
                  , partLog= initialSegment <> waitMark
                  , hashClosure= waitHash finalLog })

          empty




    recoverIt = do

        s <- giveParseString

        let (h,t)=  BS.splitAt 2 s
        case  (BS.unpack h,t) of
          ("e/",r) -> do
            setParseString r
            throwtOnException >> mx

          ("w/",r) -> do
            setParseString r
            modify $ \s -> s{execMode= if execMode s /= Remote then Parallel else Remote}
                          -- in recovery, execmode can not be parallel(NO; see below)
            empty

          _ -> value s

    value s = r
      where
      typeOfr :: TransIO a -> a
      typeOfr _= undefined

      r= (do
        -- set serial for deserialization, restore execution mode
        x <- do mod <- gets execMode;modify $ \s -> s{execMode=Serial}; r <- deserialize; modify $ \s -> s{execMode= mod};return r
        tr ("value parsed",x)
        psr <- giveParseString
        tr ("parsestring after deserialize",psr)

        when (not $ BS.null psr) $ void (tChar '/')

        return x) <|> errparse

      errparse :: TransIO a
      errparse = do
        -- psr <- getParseBuffer;
        let err= "error parsing <" <> BS.unpack s <> ">  to " <> show (typeOf $ typeOfr r) <> "\n"
        error  err





-------- parsing the log for API's

-- | Succeed only if the next 'param' in the log equals @n@; otherwise 'empty'.
received :: (Loggable a, Eq a) => a -> TransIO ()
received n= Transient.Internals.try $ do
   r <- param
   if r == n then  return () else empty

-- | Parse the next slash-delimited value from the log, deserializing it to the
-- expected type.  Handles 'String', strict\/lazy 'ByteString', and any
-- 'Loggable' via 'deserialize'.
param :: (Loggable a, Typeable a) => TransIO a
param = r where
  r=  do
       let t = typeOf $ type1 r
       Transient.Internals.try (void (tChar '/'))<|> return () --maybe there is a '/' to drop
       if      t == typeRep (Proxy :: Proxy String)     then unsafeCoerce . BS.unpack <$> tTakeWhile' (/= '/')
       else if t == typeRep (Proxy :: Proxy BS.ByteString) then unsafeCoerce <$> tTakeWhile' (/= '/')
       else if t == typeRep (Proxy :: Proxy BSS.ByteString)  then unsafeCoerce . BS.toStrict <$> tTakeWhile' (/= '/')
       else deserialize  -- <* tChar '/'


       where
       type1  :: TransIO x ->  x
       type1 = undefined


-- | Route an incoming log fragment to the closure identified by (@s1@, @closl@).
-- A session starting with @#@ denotes a cross-session jump: the closure is
-- copied under the new session and execution continues there.
-- @deleteClosure@ controls whether the EVar receives 'SLast' (close) or
-- 'SMore' (keep open).
processMessage :: SessionId -> ClosureId -> SessionId -> ClosureId -> Either CloudException [FragmentType] -> Bool -> StateIO (Maybe ())
processMessage s1@(SessionId ss1) closl s2 closr mlog deleteClosure = do
  conn <- getData `onNothing` error "Listen: myNode not set, use initNode"
  tr ("processMessage REMOTE NODE", unsafePerformIO $ readIORef $ remoteNode conn, idConn conn)

  -- a call of an idempotent session (see 'Transient.Move.Internals.idempotent') that starts here: if the closure with the
  -- name of its origin exists, the call has already arrived, and it is being executed or it will be resumed
  repeated <- if closl == closureId0 && isIdempotent s2
    then liftIO $ isJust <$> atomically (readDBRef (getDBRef (kLocalClos s2 closr) :: DBRef LocalClosure))
    else return False

  case BSS.head ss1 of
      '#' -> do  -- is a jump
        let (sx,sx')= BSS.span(/= '-') ss1
        let s= BSS.tail sx; s'= BSS.tail sx'
        let contref = getDBRef $ kLocalClos (SessionId s) closl
            contref'= getDBRef $ kLocalClos (SessionId s') closl

        ev <- newEVar

        prevclos <- liftIO $  do
          -- create a new closure copy of the endpoint referenced but with the new session id
          cl <- (atomically $ readDBRef contref) `onNothing` errClosure conn (SessionId s) closl

          let cl'= cl{localSession=SessionId s', localSource= Just (kLocalClos (SessionId s) closl)} -- ,localEvar = Just ev} --,prevClos= prevclos} --,localCont=Nothing}
          atomically $ writeDBRef contref'  cl'
          return $ prevClos cl
        -- send to this new closure
        modifyState' (\pc ->pc{prevDBRef= prevclos}) $ error "processMessage: no prevclos"
        return()
        processMessage (SessionId s) closl  s2 closr mlog deleteClosure

      _ | closr == killClosureId -> do
          -- the order of the caller to kill what hangs from this endpoint: the computation that was started by the call
          mcont <- liftIO $ atomically $ readDBRef (getDBRef (kLocalClos s1 closl) :: DBRef LocalClosure)
          forM_ (mcont >>= localCont) $ liftIO . killChildren
          return Nothing
        | repeated -> return Nothing
        | otherwise -> do
          -- the other node answers: the job that sent from this closure is done
          liftIO $ atomically $ confirmJob (getDBRef (kLocalClos s1 closl) :: DBRef LocalClosure)

          mcont <- liftIO $ atomically $
              readDBRef (getDBRef (kLocalClos s1 closl) :: DBRef LocalClosure)

          -- a copy made by a jump that is not alive (the node was restarted) while its source is: the session goes on in
          -- the execution of the source, which holds the state shared with the others (a 'collectc')
          msource <- case mcont of
            Just LocalClosure {localCont = Nothing, localSource = Just src} -> liftIO $ do
              ms <- atomically $ readDBRef (getDBRef src :: DBRef LocalClosure)
              return $ case ms of
                Just LocalClosure {localCont = Just _} -> Just $ fst $ getSessClosure (getDBRef src :: DBRef LocalClosure)
                _ -> Nothing
            _ -> return Nothing

          tr ("mcont", isJust mcont)
          case msource of
            Just (SessionId ssrc) -> processMessage (SessionId $ BSS.concat [BSS.pack "#", ssrc, BSS.pack "-", ss1]) closl s2 closr mlog deleteClosure
            Nothing -> case mcont of
                Nothing -> do
                  -- a browser that already has a session asks for an input of session 0 (the start of the flow): the
                  -- user starts the flow again, in its session
                  cdata <- liftIO $ readIORef $ connData conn
                  start <- liftIO $ atomically $ readDBRef (getDBRef (kLocalClos sessionId0 closl) :: DBRef LocalClosure)
                  let http = case cdata of
                        Just HTTP2Node{}  -> True
                        Just HTTPS2Node{} -> True
                        _                 -> False
                  if http && isJust start && s1 /= sessionId0
                    then processMessage (SessionId $ BSS.concat [BSS.pack "#0-", ss1]) closl s2 closr mlog deleteClosure
                    else do
                      errClosure conn s1 closl
                      return Nothing

                Just LocalClosure {localCont = Nothing} -> do
                  tr "RESTORECLOSuRE"
                  (log', closreg) <- getClosureLog s1 closl
                  tr "AFTER RESTORECLOS"
                  case mlog of
                    Right log -> do
                      setState $ ClosToRespond $ getDBRef $ kLocalClos s2 closr


                      mfdata <- gets mfData
                      sendToClosure ((log' :: [FragmentType]) <> log) s2 closr mfdata deleteClosure closreg True
                    Left except -> do
                      tr ("receive:", except)
                      runTrans $ writeEVar (fromJust $ localEvar closreg) $ Left except
                      return()
                  return Nothing

                Just closreg@LocalClosure {localEvar = Just ev, localCont = Just cont} -> do
                  tr "localcont found"

                  when (synchronous conn) $ liftIO $ void (tryPutMVar (localMvar closreg) ())
                  case mlog of
                    Right log -> do
                      setState $ ClosToRespond $ getDBRef $ kLocalClos s2 closr
                      mfdata <- gets mfData
                      sendToClosure log s2 closr mfdata deleteClosure closreg True
                    Left except -> do
                      tr ("receive:", except)
                      runTrans $ writeEVar ev $ Left except
                      return()
                  return Nothing

errClosure conn s clos = do
  node <- liftIO $ readIORef (remoteNode conn) `onNothing` error "mconnect: no remote node?"
  let err = CloudException node s clos "request received for non existent closure"
  tr err
  throw err

-- | Write a log fragment to a closure's 'EVar', using 'SLast' if
-- @deleteClosure@ is 'True' (last message) or 'SMore' otherwise.
sendToClosure :: [FragmentType] -> SessionId -> ClosureId -> PolyMap -> Bool -> LocalClosure -> IsFromRemoteNode -> StateIO ()
sendToClosure logs s2 closr map deleteClosure clos@LocalClosure{localEvar = mev} is = do
  tr "before writeevar"
  case mev of
    Nothing -> error $ show ("NO EVAR IN CLOSURE",clos)
    Just ev -> do
      runTrans $ do
        if deleteClosure
            then writeEVar ev $ Right (SLast logs, s2, closr, map,is)
            else writeEVar ev $ Right (SMore logs, s2, closr, map,is)
      return()


-- | Retrieve the accumulated log and the live closure for (@idSession@, @clos@).
-- Walks the prevClos chain until a closure with a live continuation is found,
-- prepending each closure's stored fragment to the log. Live means with a subscription: a closure that has released it
-- (the endpoint of a job whose call has been sent) keeps its continuation but can not receive the log.
-- Blocks on the closure's 'MVar' to serialise concurrent recoveries.
getClosureLog :: MonadIO m => SessionId -> ClosureId -> m ([FragmentType], LocalClosure)
getClosureLog (SessionId "0") (ClosureId "0") = do
  clos <- liftIO $ atomically $ readDBRef (getDBRef $ kLocalClos sessionId0 closureId0) `onNothing` error "closure 0 not found in DB"
  return (mempty, clos)

getClosureLog idSession clos = do
  let dbref= getDBRef $ kLocalClos idSession clos
  closReg <- liftIO $ atomically (readDBRef dbref)  `onNothing` error ("closure not found in DB:" <> show (idSession, clos))
-- liftIO $ takeMVar (localMvar closReg) -- avoid being recovered by different threads
-- closReg <- liftIO $ atomically $ readDBRef dbref  `onNothing` error ("closure not found in DB:" <> show (idSession, clos))
  case localEvar closReg >> localCont closReg of
    Nothing -> do
      prev <- liftIO $ atomically $ readDBRef (prevClos closReg) `onNothing` error "prevClos not found"
      (prevLog, clos) <- getClosureLog (localSession prev) (localClos prev)
      let locallogclos = localLog closReg
      tr ("PREVLOG",   prevLog)
      tr ("LOCALLOG",  locallogclos)
      tr ("SUM",       prevLog <> [locallogclos])
      return (prevLog <> [locallogclos], clos)
    Just cont -> do
      tr ("JUST", idSession, clos)
      return (mempty, closReg)

less (ClosureId s1) (ClosureId s2)
   | BSS.length s1 < BSS.length s2= True
   | BSS.length s1 > BSS.length s2= False
   | s1 < s2= True
   | otherwise= False

-- | Collect the log fragments on the path from @remclos@ up to (but not
-- including) @prevclos@, stopping at 'dbClos0'.

getClosureLogFrom :: DBRef LocalClosure -> DBRef LocalClosure -> StateIO [FragmentType]
getClosureLogFrom prevclos remclos
  | prevclos == dbClos0 = return mempty
  -- | snd (getSessClosure prevclos) `less` snd (getSessClosure remclos)= getClosureLogFrom remclos prevclos
  | otherwise = do
  prevReg <- liftIO $ atomically $ readDBRef prevclos `onNothing` error ("closure not found in DB:" <> keyObjDBRef prevclos)
  case prevclos == remclos of
    False -> do
      prevLog <- getClosureLogFrom (prevClos prevReg) remclos
      let locallogclos = localLog prevReg
      return (prevLog <> [locallogclos])
    True ->
      return mempty


