-----------------------------------------------------------------------------
--
-- Module      :  Transient.Move.Job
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
{-# LANGUAGE ScopedTypeVariables #-}
module Transient.Move.Job(job, jobTask, config, runJobs,collectc,getMicroSeconds, Ping(..), claimJobs) where
import Transient.Internals
import Transient.Move.Internals
import Transient.Move.Defs
import Transient.Console
import Transient.Move.Logged
import qualified Data.ByteString.Char8 as BC
import Control.Monad.IO.Class
import Data.TCache  hiding (onNothing)
import Data.TCache.IndexQuery
import qualified Data.TCache.DefaultPersistence as TC

import Control.Applicative
import Control.Monad.State
import Control.Exception.Base hiding (onException)
import Control.Monad
import Data.List
import qualified Data.Map as M
import qualified Data.Set as Set
import Data.Maybe
import Data.Typeable
import Data.IORef
import System.Time
import System.IO
import Unsafe.Coerce 

import Control.Concurrent(threadDelay)

-- | -- a job is intended to create tasks that will finish even if the program is interrupted
--
-- If the state of the program is commited (saved) the created thread is restored
-- when the program is restarted if it executes `runJobs`.
--
-- if the thread and all his children becomes inactive the job is removed and it is no longer activated when the program restarts. Until then, the job can send new processes down to the next statements of the monad
-- https://matrix.to/#/!kThWcanpHQZJuFHvcB:gitter.im/$RuHHrgBX410PbJV5TBVEStNGoZgLhBl1SKh6ogxQurk?via=gitter.im&via=matrix.org&via=matrix.freyachat.eu

-- Or search for "On-flow jobs for better composability and clean program design & ease verification"
--
-- Author: Bendito sea Dios que me inspira todo lo bueno que hago. Porque Él es el que obra en mi
--
-- a job can be inserted at any place in the computation, be multithreaded, emit console options, 
-- perform distributed computing etc.
--
-- A job starts from the beginning when it is restarted. To store intermediate results and advance the computation
-- step by step for processes that last for long time, the process could be divided into smaller jobs that are 
-- being completed sucessively
--
-- > main= keep $ initNode $  do
-- >  runJobs
-- >  local $ option "go" "go"
-- >  job $  localIO $ print "hello"  -- of course this is a silly example. a job is useful for potentially very long tasks
-- >  job $ local $ option1 "c" "continue to world" <|>( option1 "s" "stop" >> empty)
-- >  job $  localIO $ print "world"
--
job= job' Nothing

-- | When is a job closed?
--
--  * by the next 'job': the computation has advanced, and the previous one is not needed.
--
--  * when a call to another node ('Transient.Move.Cloud.runAt' etc.) is answered, with a result or with the notice that
--    it has finished there: the rest of the computation is in the other node, with its own jobs. Sending it is not enough,
--    since a write in a socket can succeed and the message be lost. If the sending fails, or the link fails before the
--    answer, the job stays and it is launched again when the node recovers (see 'runJobs'). So the call is done "at least
--    once": if what is lost is the answer, it is executed again. With a connection that is not between nodes (a browser,
--    HTTP) there is no answer to wait for and the job is closed when the call is sent.
--
-- To avoid the repetition, 'Transient.Move.Internals.idempotent' before the job: the called node drops the call that is
-- sent again if it already has it (running, or under a job of its own that will resume it).
--
-- The second rule closes the job when the first call of a computation is answered, even if the computation has more calls
-- still to be sent, as in @job; t1 <*> t2@: the job is closed by the answer to @t1@. The execution of @t2@ is not the
-- responsibility of the job, but of the computation that has to be protected as a whole. For that, 'jobTask'.
job' :: Maybe String -> Cloud ()
job' mname = jobWith False mname

-- | A job that protects a whole computation: it is closed only when @x@ is completed, not when a call that @x@ sends to
-- another node is sent. If the program is interrupted before, @x@ is executed again from the start when it is
-- restarted (the calls that @x@ did are done again: it is "at least once").
--
-- > r <- jobTask $ (,) <$> runAt node1 t1 <*> runAt node2 t2
--
-- The content of the task has to be coherent with that: if it has jobs of its own, or the called nodes respond to the
-- node that was interrupted, the results can arrive more than once when the task is executed again.
jobTask :: Cloud a -> Cloud a
jobTask x= do
  jobWith True Nothing
  r <- x
  onAll $ do mjob <- getData
             forM_ mjob jobRemove
  return r

jobWith :: Bool -> Maybe String -> Cloud ()
jobWith scoped mname  =  local  $ sandboxData (ofType:: PrevClos) $ do
  -- the next job checkpoint eliminates the previous to reflect the advancement of the computation
  mprev :: Maybe Job <- getData
  when (isJust mprev) $ jobRemove $ fromJust mprev

  liftIO $ writeIORef save True
  -- p@(PrevClos thisclos ms _ isapp isCollect) :: PrevClos <- getData `onNothing` error "no job state 2"

  endpoint (fmap BC.pack mname) <|> return ()  
  PrevClos thisclos ms _ isapp isCollect :: PrevClos <- getData `onNothing` error "no job state 2"

  -- -- false to force the log Not to reconstruct the computation with this endpoint after replaying
  -- ttr ("JOB PREVCLOS",p )
  -- setState (PrevClos { prevDBRef = thisclos, pnewSession = ms, preservePath = False, isApplicative = isapp, isCollect = isCollect } :: PrevClos)


  myNode <- getMyNode
  let this= Job { jobClosure = thisclos, jobNode = myNode, jobError = Nothing, jobScoped = scoped, jobSent = Nothing }
  liftIO $ atomically $ newJob this
  -- a job is a promise that the computation will finish even if the process dies: it is on disk before the program goes on
  liftIO syncCache

  setData  this
  onException $ \(e :: SomeException) -> do
    -- Only a job that still exists is updated. A job is deleted when its send succeeds, and an error of an earlier attempt
    -- of that send can be reported after it (the first send fails some seconds late, when the job, launched again, has
    -- already sent). Writing the record again would leave a pending job for a closure that has been released: launching it
    -- fails with \"NO EVAR IN CLOSURE\"
    let update failed = liftIO $ atomically $ do
          let ref = getDBRef $ keyResource this
          open <- isJust <$> readDBRef ref
          when open $ writeDBRef ref failed
    -- distinguish connection errors to reschedule jobs when nodes recover
    case fromException e of
      Just (ConnectionError _ node) -> update this{jobNode=node, jobError= Just $ show e}
      -- a thread of the job that is cancelled (e.g. the internal timeout of a connection attempt) is not a failure of
      -- the job: it must not undo the node that a 'ConnectionError' of another thread recorded
      Nothing | fromException e == Just ThreadKilled -> return ()
      Nothing ->                       update this{jobError= Just $ show e}
  return()

-- | Remove a job from TCache and clear it from the current state.
jobRemove :: Job -> TransIO ()
jobRemove job= do
      liftIO $ atomically $ delJob job
      releaseJobEndpoint job
      delState job



newtype AllJobsExecutedFor= AllJobsExecutedFor Node


-- | The jobs that wait for @node@, to be launched now: in the same transaction they are marked as of @owner@, the node
-- that launches them. Several 'Ping's of a node can arrive at once (it connects, this node connects to it, it announces
-- itself) and each job has to be launched only once. A job whose send fails again waits for that node again (see the
-- exception handler of 'job'). If it fails for another reason, it stays as a job of @owner@, which launches it again
-- when it restarts.
claimJobs :: Node -> Node -> STM [Job]
claimJobs node owner = do
  refs <- jobNode .==. node :: STM [DBRef Job]
  fmap catMaybes $ forM refs $ \ref -> do
    j <- readDBRef ref >>= maybe (error $ "claimJobs: job not found " ++ show ref) return
    -- a call that has been sent and not answered is not launched while the link is not lost
    if isJust (jobSent j) then return Nothing
    else do
      let claimed = j{jobNode= owner}
      writeDBRef ref claimed
      return $ Just claimed

-- | When the node starts, the answers of the calls that were sent can not arrive any more: their jobs are its own again
recoverSentJobs :: Node -> STM ()
recoverSentJobs owner = do
  sent <- indexOf jobSent
  forM_ [ref | (Just _, refs) <- sent, ref <- refs] $ \ref -> do
    mj <- readDBRef ref
    forM_ mj $ \j -> writeDBRef ref j{jobNode= owner, jobSent= Nothing}

-- | Resume all pending 'job's on startup: replays each saved closure so the
-- computation continues from where it was interrupted.  Also listens for 'Ping',
-- which says that a node is alive (it started, or a connection with it was
-- established), to launch again the jobs whose sending to that node failed.
runJobs :: Cloud ()
runJobs= forkCloud $ do
  local $ option "jobs" "manage jobs"
  onAll clearJobs <|> execJobs
  where
  clearJobs= do
    option1 "clear" "remove jobs in this node"
    nodes <- getNodes
    node <- for nodes
    onException  $ \(SomeException e) -> do lockOut $ putStrLn $ "no jobs to send to node: " <> show node;  empty -- if the index o jobs does not exist, do nothing
    dbrjobs <- liftIO $ atomically $  jobNode .==. node :: TransIO [DBRef Job] 
    rjob <- for dbrjobs
    liftIO $ atomically $ readDBRef rjob >>= mapM_ delJob
    lockOut $ putStrLn "jobs removed"

  execJobs = do
    local $ option1 "exec" "execute jobs for this node" >> return ()
    local startJobs <|> local commJobs <|> pingNodes
  
  startJobs= do
    mynode <- getMyNode
    liftIO $ atomically $ recoverSentJobs mynode
    launchJobsForNode mynode


  commJobs= do
    Ping node <- getMailbox
    launchJobsForNode node

  -- A recovered node says hello to the other known nodes: it executes in each one the announcement of its ping
  -- ('Ping'). 'commJobs' of that node launches the jobs that were waiting for this node (the ones whose sending
  -- failed, see 'job').  This is why 'runJobs' is a 'Cloud' computation.
  pingNodes :: Cloud ()
  pingNodes= do
    -- these are logged: the node that receives the call replays the program with the log, where @mynode@ is the
    -- node that pings and @node@ is the node that receives the ping
    mynode <- local getMyNode
    nodes  <- local getNodes
    node   <- local $ for (filter (/= mynode) nodes)
    pingOne mynode node
    empty

  pingOne :: Node -> Node -> Cloud ()
  pingOne mynode node= runAt node $ local $ putMailbox $ Ping mynode
       
  launchJobsForNode :: Node -> TransIO ()
  launchJobsForNode node= do
    mynode <- getMyNode
    claimed <- liftIO $ atomically $ claimJobs node mynode
    job@(Job dbr _ _ _ _) <- for $ reverse claimed

    let (s,clos) = getSessClosure dbr ::  (SessionId, ClosureId)

    (logs,clos') <- getClosureLog s clos
    -- conn :: Connection <- getData `onNothing` error "runJobs(commJobs): conn not found"
    map <- gets mfData
    setState job

    noTrans $ sendToClosure logs s closureId0 map False clos' False
    empty


-- | A config job is executed once and then his data is used for the rest of the
-- computation without being executed when the program is restarted again.
-- it is useful for having a phase of configuration of the program before what
-- would be the ordinary start of the program.
--
-- Once the config jobs are completed, the program will no longer ask
-- for the configuration and ever will answer the original data
--
-- >  runJobs
-- >  n <- config "basic configuration" $ local $ do
-- >        input (const True) "name? "
-- >  s <- config "advanced configuration" $ local $ do
-- >        input (const True)"surname? " 

-- >  localIO $ putStr "hello "; putStr s; putStr " "; putStrLn s
--
-- Once this functionality is finished, there would be a reconfiguration option so that this menu could be possible:
--
--   config -> implantation; acceptance ; reimplantation if needed
--          -> configuration  port, hostname etc ...
--          -> user preferences ...
--
--   All of this before initNode and ordinary code could start with these parameters
--
--   These config parameters could be provided in the command line as well. Instead, reading them from edited configuration files is not programatic. 
--   Configuration files are an antipattern. While command line options can be assigned from environment variables along the execution of a shell program, 
--   instead configuration files demand manual edition and revision which is prone to errors and it is a major part of how hard is to install and manage programs. Moreover if the configuration is part of the program, it is ever in sync with that the program really expects, without deprecations, old documentation, confusing mismatch between program options, file configurations and versions of executables. The dialog with the program could be self explanatory without separate documentation. A separate configutation program even if it is explanatory and intuitive, it is prone of being out of sync with what a new version of the real program expects, and need to maintain two separate programs. having the configuration as a part of the whole program eliminates this possibility since the entered configuration becomes part of the stack of variables which the program will really use and it will recover from the TCache database whenever it restarts

-- A more complete explanation https://matrix.to/#/!kThWcanpHQZJuFHvcB:gitter.im/$DARXcz9ny51BVT1L7RNH7HTa35JQNtatnCaHGFR9LfM?via=gitter.im&via=matrix.org&via=matrix.freyachat.eu

config :: Loggable a => String -> Cloud a -> Cloud a
config name mx = do
  localIO $ putStr $ "Configuring: " <> name
  r <- mx
  job' $ Just  name
  resp <- local $ input' 'Y' (\r -> r== 'Y' || r== 'y' || r == 'n' || r == 'N')   "ok with this configuration? (Y/n) "
  if resp== 'Y' || resp== 'y' then return r else config name mx


newtype CollectJobs= CollectJobs [Job]
-- | persistent non recursive collect that preserves backtracking handlers. Unlike Transient.collect, it keeps the results across 
-- intended and unintended shutdowns and restarts.
collectc :: Loggable a => Int -> Int -> Cloud a -> Cloud [a]
collectc n delta action= Cloud $ sandboxDataCond preserveCollectFlag $ unCloud $ do
  modifyData' (\p -> p{isCollect=True}) $ error "collectc: no Previous closure"

  tinit <- local $ fromIntegral <$> getMicroSeconds

  let tfin= tinit +  delta

  t <- onAll $ fromIntegral <$> getMicroSeconds
  -- 0 means no limit for collect': a time that has already run out (e.g. across a restart) must not become it
  let timeleft= if delta == 0 then 0 else max (tfin - t) 1
  initState <- gets withLog
  states <- onAll $ liftIO $ newIORef M.empty
  onAll $ newRState $ CollectJobs []
  -- the connection of the request that completes the collection, whose response is for what follows it
  completing <- onAll $ liftIO $ newIORef Nothing

  -- liftCloud: only the calling node goes on after the collection. A node that is called inside it replays the path through
  -- the collection and must stop with the response of its endpoint, as with any other collect
  r <- liftCloud (collect' n timeleft) $ do
          r <- action

          modifyState' (\prevclos -> prevclos{preservePath=True}) $ error "no PrevClos state"

          job

          onAll $ do

            j ::  Job <- tryState <|> error "collectc: no Job stete"

            -- add to the list of collect jobs to delete at the end of collect
            Ref ref  <- tryState <|> error "collectc: no state Ref CollectJobs"
            count <- liftIO $ atomicModifyIORef' ref $ \mjobs ->
                       let jobs= maybe [] (\(CollectJobs js) -> js) mjobs
                       in (Just $ CollectJobs $ j:jobs, length jobs + 1)

            -- this branch ends here, and with it its thread: without this, the response of the request would be ended
            -- before the computation that follows the collection could write in it
            when (count == n) $ do
              mconn <- getData
              forM_ mconn $ \conn -> liftIO $ do
                mine <- atomicModifyIORef' keptResponses $ \k -> (Set.insert (idConn conn) k, not $ Set.member (idConn conn) k)
                when mine $ writeIORef completing $ Just conn

          -- merge all states for the result
          onAll $  do
            s <- gets withLog
            s' <-liftIO $ readIORef states
            liftIO $ writeIORef states $ merge  s' s
          return r

  s <- onAll $ liftIO $ readIORef states
  let merged= merge initState s
  -- The closure that follows is reached from the one before the collection (the session of the last call stays), with the log
  -- that has the result of the collection (written when 'local' returned): not from the last branch, whose path is inside
  -- the collection. Only the fragments that remain to be replayed are joined.
  let prevClos m= unsafeCoerce <$> M.lookup (typeOf (undefined :: PrevClos)) m :: Maybe PrevClos
      mergedPrev= case (prevClos initState, prevClos merged) of
        (Just before, Just lastp) -> M.insert (typeOf lastp) (unsafeCoerce lastp{prevDBRef= prevDBRef before}) merged
        _ -> merged
  modify $ \st -> st{mfData= M.delete (typeOf emptyLog) mergedPrev
                    , mfLog= (mfLog st){restLog= maybe (restLog $ mfLog st) (restLog . unsafeCoerce) $ M.lookup (typeOf emptyLog) merged}}

  -- what follows the collection serves the request that completed it
  onAll $ do
    mconn <- liftIO $ atomicModifyIORef' completing $ \c -> (Nothing, c)
    forM_ mconn $ \conn -> do
      liftIO $ atomicModifyIORef' keptResponses $ \k -> (Set.delete (idConn conn) k, ())
      endWithResponse conn

  -- what follows the collection starts at the root: the closures where the branches left the dialogue with the nodes are gone
  onAll $ do
    mclos :: Maybe (M.Map Int (IORef Closure)) <- getData
    liftIO $ forM_ (maybe [] M.elems mclos) $ \ref -> writeIORef ref dbClos0

  -- remove all the jobs inside  collectc
  CollectJobs js <- onAll $ getRState <|> return (CollectJobs []) 
  onAll $ mapM_ jobRemove js

  return r
  where
  -- the log is a field of the state: it travels in the map while the states of the branches are merged
  withLog :: TranShip -> PolyMap
  withLog st= M.insert (typeOf emptyLog) (unsafeCoerce $ mfLog st) $ mfData st

  merge :: PolyMap -> PolyMap -> PolyMap
  merge = M.unionWithKey combine


  isOfTypeBacktrack t= typeRepTyCon t == typeRepTyCon (typeOf (ofType :: Backtrack ()))

  isOfTypeLog t= typeRepTyCon t == typeRepTyCon (typeOf(ofType :: Log))

  combine :: TypeRep -> SData -> SData -> SData
  combine t x y =   -- tracec ("Merging type: " ++ show t) $ 
    
    if isOfTypeBacktrack t then    
          let list  = case unsafeCoerce x :: Backtrack1 () of
                          Backtrack1 _ list  -> list
              list' = case unsafeCoerce y :: Backtrack1 () of
                          Backtrack1 _ list' -> list'
          in   unsafeCoerce $ Backtrack1 Nothing ( list' ++ list)

    else if isOfTypeLog t then
          let log= unsafeCoerce x  :: Log
              log'= unsafeCoerce y :: Log
          in   unsafeCoerce $ log'{restLog = restLog log ++ restLog log'} 

    else y -- Default behavior: take the second value

  -- preserve the previous isCollect if we are in a anidated collectc
  preserveCollectFlag (Just mnow) (Just mprev) = Just mnow{isCollect=isCollect mprev}

  preserveCollectFlag _ _ = error "PrevClos information"

data Backtrack1 a = Backtrack1 (Maybe a) [SData]

-- | Return the current time in microseconds.
getMicroSeconds = liftIO $ do
        (TOD seconds picos) <- getClockTime
        return (seconds * 1000000 + picos `div` 1000000)

-- | Like 'endpoint' but removes the current 'Job' first, since on-demand
-- endpoints do not need to persist across restarts.
endpointc mname= do
  mprev :: Maybe Job <- getData
  when (isJust mprev) $
    let prev= fromJust mprev
    in do jobRemove prev ; delData prev
  endpoint mname

onBack :: (Typeable b, Show b) => Cloud a -> ( b -> Cloud a) -> Cloud a
onBack action handler=  
  onAll $  unCloud action `Transient.Internals.onBack` (\b -> unCloud $ handler b)

