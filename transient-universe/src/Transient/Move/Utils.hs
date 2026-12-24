-----------------------------------------------------------------------------
--
-- Module      :  Transient.Move.Utils
-- Copyright   :
-- License     :  MIT
--
-- Maintainer  :  agocorona@gmail.com
-- Stability   :
-- Portability :
--
-- |
--
-----------------------------------------------------------------------------
{-# LANGUAGE CPP, ScopedTypeVariables #-}
module Transient.Move.Utils (initNode,initNodes, initWebApp,initNodeDef, initNodeServ, addService, inputNodes
, onServer, onBrowser, atServer, atBrowser
#ifndef BROWSER
, showURL, getURL
#endif
 )
 where

import Transient.Internals
import Transient.Move.Logged
import Transient.Console
import Transient.Move.Internals
import Transient.Move.Defs
#ifndef BROWSER
import Transient.Move.Web
import Data.TCache hiding (onNothing)
import qualified Data.ByteString.Char8 as BC
import Control.Concurrent.MVar
import Data.Maybe
import System.Process (callProcess)
import System.Directory (removeFile)
#endif
import Control.Applicative
import Control.Monad
import Control.Monad.State
import Data.IORef
import qualified Data.Map as M
import System.Environment
import System.IO.Error
import Data.Typeable
import Data.List((\\), isPrefixOf)
import qualified Data.ByteString.Lazy.Char8 as BS
import Control.Exception hiding(onException)
import System.IO.Unsafe
import System.Directory.Internal.Prelude (exitFailure)

{-# NOINLINE rretry #-}
-- | Flag set when the user chose "retry" at startup; makes 'initNode' try the next port on EADDRINUSE.
rretry :: IORef Bool
rretry= unsafePerformIO $ newIORef False

-- | ask in the console for the port number and initializes a node in the port specified
-- It needs the application to be initialized with `keep` to get input from the user.
-- the port can be entered in the command line with "<program> -p  start/<HOSTNAME>/<PORT>"
--
-- A node is also a web server that send to the browser the program if it has been
-- compiled to JavaScript with ghcjs. `initNode` also initializes the web nodes.
--
-- This sequence compiles to JScript and executes the program with a node in the port 8080
--
-- > ghc program.hs
-- > ghcjs program.hs -o static/out
-- > ./program -p start/myhost/8080
--
-- `initNode`, when the application has been loaded and executed in the browser, will perform a `wormhole` to his server node.
--  So the application run within this wormhole.
--
--  Since the code is executed both in server node and browser node, to avoid confusion and in order
-- to execute in a single logical thread, use `onServer` for code that you need to execute only in the server
-- node, and `onBrowser` for code that you need in the browser, although server code could call the browser
-- and vice-versa.
--
-- To invoke from browser to server and vice-versa, use `atRemote`.
--
-- To translate the code from the browser to the server node, use `teleport`.
--
initNode :: Loggable a => Cloud a -> TransIO a
initNode app= do
   node <- getNodeParams
   rport <- liftIO $ newIORef $ nodePort node
   node' <- return node `onException'` ( \(e :: IOException) -> do
             if ioeGetErrorString e ==  "resource busy"
              then do
                 liftIO $ putStr "Port busy: " >> print (nodePort node)
                 retry <- liftIO $ readIORef rretry
                 if retry then do liftIO $ print "retrying with next port" ;continue 
                          else exitLeft $ show (nodePort node) <>": port busy"
                 delNodes [node]
                 port <- liftIO $ atomicModifyIORef rport $ \p -> (p+1,p+1)
                 return node{nodePort= port}

              else backtrack)
   ns <- getNodes    
   tr ("nodes",ns)      
   liftIO $ print ("trying port", node')
   initWebApp node' app



-- | Read node parameters from the console (or command line): hostname, port, optional retry flag.
-- In browser instances returns a new web node directly.
getNodeParams  :: TransIO Node
getNodeParams  =
      if isBrowserInstance then  liftIO createWebNode else
#ifdef BROWSER
              empty
#else
        do
          option "start" "re/start node"

          host  <-input' "localhost" (const True) "hostname of this node. (Must be reachable, default:localhost)? "
          retry <-input' "noretry" (== "retry") "if you want to retry with higher port numbers when the port is busy, write 'retry'"
          when (retry == "retry") $ liftIO $ writeIORef rretry True
          port <- input  (const True) "port to listen? "
          createNode host port
         <|> getCookie

    where


    getCookie= do
      if isBrowserInstance then return () else do
         option "cookie" "set the cookie"
         c <- input (const True) "cookie: "
         liftIO $ writeIORef rcookie  c
      empty
#endif

-- | Like 'initNode' but uses @host@:@port@ as the default when no command-line args are given.
initNodeDef :: Loggable a => String -> Int -> Cloud a -> TransIO a
initNodeDef host port app= do
   node <- def <|> getNodeParams
   initWebApp node app
   where
   def= do
        args <- liftIO  getArgs
        if null args then liftIO $ createNode host port else empty

-- | Append a 'Service' to the local node's service list and update the global node registry.
addService :: Service -> Cloud ()
addService s= local $ do
   node <- getMyNode
   let node'= node{nodeServices= s:nodeServices node}
   setMyNode node'
   nodes <- getNodes
   setNodes $ node' : tail nodes





-- | Like 'initNodeDef' but registers the node with a specific 'Service' descriptor.
initNodeServ :: Loggable a => Service -> String -> Int -> Cloud a -> TransIO a
initNodeServ services host port app= do
   node <- def <|> getNodeParams
   let node'= node{nodeServices=[services]}
   initWebApp node' app
   where
   def= do
        args <- liftIO  getArgs
        if null args then liftIO $ createNode host port else empty

-- | ask for nodes to be added to the list of known nodes. it also ask to connect to the node to get
-- his list of known nodes. It returns empty.
-- to input a node, enter "add" then the host and the port, the service description (if any) and "y" or "n"
-- to either connect to that node and synchronize their lists of nodes with the new node or not. 
--
-- A typical sequence of initiation of an application that includes `initNode` and `inputNodes` is:
--
-- > program -p start/host/8000/add/host2/8001/n/add/host3/8005/n
--
-- "start/host/8000" is read by `initNode`. The rest is initiated by `inputNodes` in this case two nodes are added.
-- the first of the two is not connected to synchronize their list of nodes. The second does.
inputNodes :: Loggable empty => Cloud empty
inputNodes= onServer $ do
  r <- onAll genNewId
  tr ("inputNodes",r)
  listNodes <|> addNew

  where
  addNew= do
          local $ option "add"  "add a new node"
          host      <- local $ do
                          r <- input (const True) "Hostname of the node (none): "
                          if r ==  "" then stop else return r

          port      <- local $ input (const True) "port? "
          serv      <- local $ nodeServices <$> getMyNode
          services  <- local $ input' serv (const True) ("services? ("++ show serv ++ ") ")

          connectit <- local $ input (\x -> x=="y" || x== "n") "connect to the node to interchange node lists? (n) "


          nnode <- localIO $ createNodeServ host port  services
          if connectit== "y" then connect'  nnode
                             else  local $ do
                               liftIO $ putStr "Added node: ">> print nnode
                               addNodes [nnode]
          empty

  listNodes= local $  do
         option "nodes" "list nodes"
         nodes <- getNodes
         liftIO $ putStrLn "list of nodes known in this node:"
         liftIO $ mapM  (\(i,n) -> do putStr (show i); putChar '\t'; print n) $ zip [0..] nodes
         empty

-- | init the node and- the list of available nodes before calling the distributed computation.AdditionalOperators
-- `getNodes` bring the list of nodes. The computation is executed when the option "go" is selected either in the console
-- or the command lone
initNodes :: Loggable a => Cloud a -> TransIO a
initNodes proc= initNode $ inputNodes <|> do
   local $ option "go" "execute the distributed computation"
   proc


-- | executes the application in the server and the Web browser.
-- the browser must point to http://hostname:port where port is the first parameter.
-- It creates a wormhole to the server.
-- The code of the program after `simpleWebApp` run in the browser unless `teleport` translates the execution to the server.
-- To run something in the server and get the result back to the browser, use  `atRemote`
-- This last also works in the other side; If the application was teleported to the server, `atRemote` will
-- execute his parameter in the browser.
--
-- It is necesary to compile the application with ghcjs:
--
-- > ghcjs program.js
-- > ghcjs program.hs -o static/out
--
-- > ./program
--
--
simpleWebApp :: (Typeable a, Loggable a) => Integer -> Cloud a -> IO ()
simpleWebApp port app = do
   node <- createNode "localhost" $ fromIntegral port
   keep $ initWebApp node app
   return ()




-- | use this instead of simpleWebApp when you have to do some initializations in the server prior to the
-- initialization of the web server
initWebApp :: (Loggable a) => Node -> Cloud a -> TransIO a
initWebApp node app=  do
    conn <- defConnection
    liftIO $ writeIORef (myNode conn)  node
    setNodes  [node]
    setState conn
    serverNode <- getWebServerNode  :: TransIO Node
    mynode     <- if isBrowserInstance
                    then  do
                        addNodes [serverNode]
                        return node
                    else return serverNode

    do

#ifndef BROWSER
        -- `replay` is after the closure 0, where it sends the log, and it is not a step of the program
        (listen mynode >> empty) <|>  firstEndpoint <|> replayOption <|> return()
#else
        (listen mynode >> empty) <|>  firstEndpoint <|> return()
#endif
        
        abduce  -- to allow onFinish and onWaitthreads to fire
#ifndef BROWSER
        onException storeFailure
#endif

        unCloud $ wormhole serverNode $ do 
#ifndef BROWSER
            (initPublishMinput >> optionEndpoints) <|> 
#else
            local empty  <|>
#endif
              app

#ifndef BROWSER
-- | The name of the closure that this process is replaying, to tell whether the program is still the one that failed
{-# NOINLINE replaying #-}
replaying :: IORef (Maybe String)
replaying = unsafePerformIO $ newIORef Nothing

-- | For an exception that no handler of the program has stopped: store the path where it happened as a closure and print
-- the command that runs it again. The path is the one of the state that the handler gets: the one of the last 'logged'
-- step, which throws its exceptions with 'throwt' (see 'throwtOnException').
storeFailure :: SomeException -> TransIO ()
storeFailure e = unless (isJust (fromException e :: Maybe AsyncException)) $ do
  Log{partLog= path, hashClosure= hash} <- getLog
  PrevClos prev msession _ _ _ <- getData `onNothing` error "storeFailure: no PrevClos"
  -- the name is not the one of the endpoint of the same hash, which may be alive and would be overwritten
  let name = "x" ++ show hash
  expected <- liftIO $ atomicModifyIORef' replaying $ \r -> (Nothing, r)
  case expected of
    Just n -> liftIO $ lockOut $ putStrLn $
      if n == name then "replay: reproduced"
                   else "replay: the program has changed its steps (" ++ name ++ ", the original was " ++ n ++ ")"
    Nothing -> unless (prev == dbClos0 && nullLog path) $ do
      let session = fromMaybe (fst $ getSessClosure prev) msession
          key = kLocalClos session (ClosureId $ BC.pack name)
      liftIO $ do
        mv <- newMVar ()
        atomically $ do
          let ref = getDBRef key :: DBRef LocalClosure
          old <- readDBRef ref
          when (isNothing old) $ do
            writeDBRef ref $ LocalClosure (ClosureId $ BC.pack name) session prev (Fragment path) mv Nothing Nothing Nothing Nothing 1 0
            addJobRef 1 ref     -- stores it and the path to it
        syncCache
      -- 'keep' writes it with the exception in the file of failures, from where 'replayOption' can run it again
      setData $ FailureKey $ escape key
      node <- getMyNode
      liftIO $ do
        exe <- getExecutablePath
        lockOut $ putStrLn $ "replay: mkdir -p /tmp/replay && cp -r .tcachedata /tmp/replay/ && cd /tmp/replay && "
          ++ exe ++ " -p start/" ++ nodeHost node ++ "/" ++ show (nodePort node + 1) ++ "/replay/" ++ escape key
  where
  -- the command line splits its arguments at ':', and a session that comes from a node has them
  escape = concatMap $ \c -> if c == ':' then "%3A" else [c]

-- | The exceptions with a closure to run again, in the file of failures of 'keep': (time, key, text), the oldest first.
-- They include the ones of the previous executions.
storedFailures :: IO [(String, String, String)]
storedFailures = do
  ls <- (readFile failuresFile >>= \c -> evaluate (length c) >> return (lines c)) `catch` \(_ :: IOException) -> return []
  return [(t, k, drop 1 r2) | l <- ls, let (t, r1) = break (== '\t') l, let (k, r2) = break (== '\t') (drop 1 r1), k /= "-"]

-- | Lists the exceptions of 'storedFailures' and gets the one that the user chooses, by its number or by its closure.
-- When the closure is not in the list (a command line @replay/<closure>@) its time and text are empty.
chooseFailure :: TransIO (String, String, String)
chooseFailure = do
  fs <- liftIO storedFailures
  liftIO $ listFailures fs
  answer <- input (const True) "number or closure? "
  return $ case reads answer of
    [(n, "")] | n >= 1 && n <= length fs -> fs !! (n - 1)
    _ -> head $ [f | f@(_, k, _) <- fs, k == answer] ++ [("", answer, "")]

listFailures :: [(String, String, String)] -> IO ()
listFailures fs = lockOut $ do
  when (null fs) $ putStrLn "no exceptions stored"
  forM_ (zip [1 :: Int ..] fs) $ \(n, (t, k, e)) -> putStrLn $ show n ++ "  " ++ take 19 t ++ "  " ++ k ++ "  " ++ take 100 e

-- | Run again the path of an exception, when the console gets @replay@. The exceptions of this and of the previous
-- executions are listed (@failures@ lists them only) and one is chosen by its number or by its closure
-- (see 'storeFailure')
replayOption :: TransIO a
replayOption = failuresOption <|> exportOption <|> importOption <|> do
    option "replay" "run again the path of an uncaught exception"
    (_, key, _) <- chooseFailure
    runClosure key
  where
  failuresOption = do
    option "failures" "list the uncaught exceptions of this and the previous executions"
    liftIO $ storedFailures >>= listFailures
    empty

-- | Pack an exception to send it to the developers: the closures of its path, up to the closure 0, and its line of the file
-- of failures, in the compressed file @failure-<name>.tar.gz@ of the current directory. It does not carry the rest of
-- the data of the program. Uses the @tar@ command.
exportOption :: TransIO a
exportOption = do
  option "export" "pack the path of an uncaught exception in a compressed file, to send it to the developers"
  (t, key, e) <- chooseFailure
  keys <- liftIO $ closureChain $ getDBRef $ unescape key
  let file = "failure-" ++ takeWhile (/= '-') key ++ ".tar.gz"
  liftIO $ do
    writeFile exportedLine $ t ++ "\t" ++ key ++ "\t" ++ e ++ "\n"
    callProcess "tar" $ ["czf", file, exportedLine] ++ [".tcachedata/" ++ k | k <- keys]
    removeFile exportedLine
    lockOut $ putStrLn $ "exported " ++ show (length keys) ++ " closures to " ++ file
  empty

-- | The inverse of 'exportOption': unpack a file of it in the current directory, so its exception is in the list of
-- @failures@ and can be run again here with @replay@.
importOption :: TransIO a
importOption = do
  option "import" "unpack an exception packed with export, to run it again with replay"
  file <- input (const True) "file? "
  liftIO $ do
    callProcess "tar" ["xzf", file]
    line <- readFile exportedLine
    appendFile failuresFile line
    removeFile exportedLine
    lockOut $ putStrLn "imported: it is in the list of failures"
  empty

-- | The name in the package of the line of the file of failures
exportedLine :: FilePath
exportedLine = "failure.log"

-- | The keys of the closure and of the ones before it, up to (not including) the closure 0, which every program creates
closureChain :: DBRef LocalClosure -> IO [String]
closureChain ref
  | ref == dbClos0 = return []
  | otherwise = do
      mc <- atomically $ readDBRef ref
      case mc of
        Nothing -> return []
        Just c  -> (keyObjDBRef ref :) <$> closureChain (prevClos c)

runClosure :: String -> TransIO a
runClosure key = do
  let (session, clos@(ClosureId name)) = getSessClosure (getDBRef $ unescape key)
  liftIO $ writeIORef replaying $ Just $ BC.unpack name
  (logs, closure0) <- getClosureLog session clos
  states <- gets mfData
  noTrans $ sendToClosure logs session closureId0 states False closure0 False
  empty

unescape :: String -> String
unescape ('%':'3':'A':rest) = ':' : unescape rest
unescape (c:rest)           = c : unescape rest
unescape []                 = []
#endif

-- | Reset the published-endpoint map at the start of each request so stale entries don't accumulate.
initPublishMinput =  onAll $ newRState (M.empty :: M.Map String [InputData])