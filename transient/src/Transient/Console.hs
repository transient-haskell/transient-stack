{-# LANGUAGE ScopedTypeVariables, CPP, NoMonomorphismRestriction #-}
{-# OPTIONS_GHC -Wno-unrecognised-pragmas #-}
{-# HLINT ignore "Used otherwise as a pattern" #-}
{-# HLINT ignore "Use lambda-case" #-}
{-# LANGUAGE ExistentialQuantification #-}
{-# HLINT ignore "Use unless" #-}





module Transient.Console(keep, keep', exit,exitLeft,keepCollect,option, option1, input, input', inputf, inputNav,Navigation(..),
inputfm, inputParse, processLine,delListener,rprompt,thereIsArgPath,lockOut,FailureKey(..),failuresFile) where

import Control.Applicative
import Control.Concurrent
import Control.Exception hiding (onException,try)
import qualified Control.Exception as CE(onException)
import Control.Monad
import Control.Monad.IO.Class
import qualified Data.ByteString.Char8 as BS
import qualified Data.ByteString.Lazy.Char8 as BSL
import Data.ByteString.Builder

import Data.IORef
import Data.List
import Data.Maybe
import Data.Typeable
import System.Environment
import System.IO
import Transient.Internals
import Transient.Parse
import Transient.Loggable
import System.IO.Error
import System.IO.Unsafe
import System.Exit
import Data.String
import qualified Data.Vector as V
import qualified Data.Map as M
import Data.Functor
import Data.Time.Clock (getCurrentTime)

import qualified Data.TCache.DefaultPersistence as TC
import qualified Data.TCache.Defs  as TC
import Data.TCache  hiding (onNothing)

-- import Data.Aeson
-- import GHC.Generics
import Control.Monad.State
import System.Directory
import Unsafe.Coerce

import System.Signal
import Transient.Mailboxes (putMailbox)

{-# NOINLINE outputlock #-}
outputlock :: MVar ()
outputlock  = unsafePerformIO $ newMVar ()
lockOut =  liftIO . withMVar outputlock . const

-- * Non-blocking keyboard input for multiple threads

-- | listen stdin and triggers a new task every time the input data
-- matches the first parameter.  The value contained by the task is the matched
-- value i.e. the first argument itself. The second parameter is a message for
-- the user. The label is displayed in the console when the option match.
--
-- console operations works in multithreaded programs. If two threads invoque two different console operations, both threads stop and the
-- corresponding menu options appears in the console. If two threads invoque the same menu option, both stop at the option
-- and collapse. no two options with the same key are presented, but one.
-- 
-- As always, options can be composed with alternative operators and others

option ::
  (Typeable b, Show b, Read b, Eq b) =>
  b ->
  String ->
  TransIO b
option = optionf False

-- Implements the same functionality than `option` but waits only once for a single input 
option1 ::
  (Typeable b, Show b, Read b, Eq b) =>
  b ->
  String ->
  TransIO b
option1 = optionf True

optionf ::
  (Typeable b, Show b, Read b, Eq b) =>
  Bool ->
  b ->
  String ->
  TransIO b
optionf remove ret message =  do
      tr ("OPTION", message)
      let sret = if typeOf ret == typeOf "" then unsafeCoerce ret else show ret
          msg = "Enter\t" ++ "\x1b[1;31m" ++ sret ++ "\x1b[0m" ++ "\t\tto: " ++ message ++ "\n"

      -- the option looks for itself in the command line (@-name@ or @--name@) when it is executed, and once its listener is
      -- registered it gives its arguments to the console as if they had been typed: the inputs that follow find their values
      -- (after a short wait: the threads that the program forked are still registering their endpoints and listeners, as when
      -- the command line was given to the console at the start; the jobs that @exec@ resumes must not run before that)
      margs <- liftIO $ optionArgs sret
      inputf' (forM_ margs $ \args -> void $ forkIO $ do threadDelay 100000; withMVar injecting $ \_ -> processLine $ unwords $ sret : map quoteArg args) remove sret msg Nothing (== sret)
      liftIO $ putStrLn message -- "\noption: " >> putStrLn sret
      return ret

-- a new option/input has been added. should be applied to the line if none has parsed the last fragment
newInput= unsafePerformIO $ newIORef False
{-# NOINLINE newInput #-}

-- | General asynchronous console input.
--
-- inputf <remove> <input listener after sucessful or not> <listener identifier> <prompt>
--      <Maybe default value> <validation proc>
-- when ident== "input", if there is a default value and the input do not match, the default value is returned and the input is processed by the active  options . if there is no default value (Nothing) the input string is deleted and prompts for a new input. There is at most one single active input. The next active input in an alternative composition disables the previous.
inputf ::  (Loggable a, Typeable a) => Bool -> String -> String -> Maybe a -> (a -> Bool) -> TransIO a
inputf = inputf' (return ())

-- | Like 'inputf' with an action that is executed once the listener is registered
inputf' ::  (Loggable a, Typeable a) => IO () -> Bool -> String -> String -> Maybe a -> (a -> Bool) -> TransIO a
inputf' onRegister remove ident message mv cond = do
   er <- inputfm' onRegister remove ident message mv cond
   case er of
    Right r -> return r
    _ ->  empty


-- | general multi-threaded console input with ANSI escape control keys. It returns ANSI escape controls as: Left <control code>
-- when ident== "input", if there is a default value and the input do not match, the default value is returned and the input is processed by the active  options. if there is no default value (Nothing) the input string is deleted and prompts for a new input. There is at most one single active statement with ident== "input". The next active input in an alternative composition disables the previous.
--
-- No se puede hacer nada sin caridad, excepto destruir. Y Cristo es el amor. "Sin mi no podéis hacer nada" Jn 15:5
inputfm :: (Loggable a, Typeable a) => Bool -> String -> String -> Maybe a -> (a -> Bool) -> TransIO (Either String a)
inputfm = inputfm' (return ())

-- | Like 'inputfm' with an action that is executed once the listener is registered
inputfm' :: (Loggable a, Typeable a) => IO () -> Bool -> String -> String -> Maybe a -> (a -> Bool) -> TransIO (Either String a)
inputfm' onRegister remove ident message mv cond = do
  -- when remove $ void hang
  -- labelState $ BS.pack ident
  liftIO $ do
    -- prompt <- readIORef rprompt
    lockOut $ do

       putStr message;
      --  putStr prompt;
       hFlush stdout
  when (isJust mv) $ do
     liftIO $ writeIORef rdefault $
                   let s= BSL.unpack $ toLazyByteString $ serialize (fromJust mv)
                   in if s =="[]" then "" else s

  liftIO $ writeIORef newInput True
  liftIO $ delListener ident     -- if the same action has been registered, deregister it

  str <- reactId True ident ConsoleCallback message  (const onRegister) (return ())
              
  case str of
    '\ESC':_ -> do
        liftIO $ do
          writeIORef rdefault ""
          writeIORef rconsumed $ Just ""

        return $ Left str -- control character. Señor, si mis planes no son los tuyos, destruyelos
    otherwise -> do

      when (remove && ident /= "input") $ void $ delListener ident


      c <- liftIO $ readIORef rconsumed
      let
        returnm (Just x) = do
          liftIO $ writeIORef rdefault ""
          when (ident == "input")  $ void $ delListener ident
          return $ Right x
        returnm _ = empty

      if isJust c  || str== " " -- lo ha consumido otro  
                  -- o la linea esta vacia
        then do
          liftIO $ do
             writeIORef rconsumed $ Just $ dropspaces str
             writeIORef rdefault ""
             when (isJust mv) $ do putChar ' '; print $ fromJust mv
          returnm mv
        else do
          -- liftIO $ putStrLn str

          res :: Maybe(a,BSL.ByteString) <- withParseString (BSL.pack str) $ optional ((,) <$> deserialize <*> giveParseString)
          tr ("inputfm res",res)
          case res of
            Nothing ->
                    case mv of    -- ***
                      Nothing -> do
                         when (ident == "input") $ do
                            liftIO $ do
                              lockOut $ putStrLn $ "Must be of type " ++ show (typeOf (fromJust mv))
                              lockOut $ putStr message; hFlush stdout
                            liftIO $ writeIORef rconsumed  $ Just ""

                         empty

                      otherwise ->  do
                         liftIO $ writeIORef rconsumed  $ Just  str  -- to allow other input with defaault value to be evaluated
                         liftIO $ putChar '\n'; returnm mv

            Just (x, rest) ->
              let render=  toLazyByteString $ serialize x in
              if cond x
                then do
                  when (ident == "input")  $ void $ delListener ident

                  liftIO $ do
                    writeIORef rdefault ""
                    writeIORef rconsumed $ Just $ dropspaces $ BSL.unpack rest
                    echo <- readIORef recho
                    when echo $ lockOut $ do putStr ": \x1b[1;31m"; BSL.putStrLn render ;putStr "\x1b[0m"
                  return $ Right x
                else do
                  if ident == "input"   -- XXX considerar si hay default value, meter lo mismo que ***
                    then
                      if isJust mv
                        then do
                          liftIO $ writeIORef rconsumed  $ Just  str  -- to allow other input with defaault value to be evaluated
                          liftIO $ putChar '\n'; returnm mv
                        else
                          liftIO $ do
                            echo <- readIORef recho
                            when echo $ lockOut $ do putStr ": \x1b[1;31m"; BSL.putStrLn render; putStr "\x1b[0m"
                            lockOut $ putStrLn $ "value of type " ++ show (typeOf $ fromJust mv) ++ " failed validation"


                            lockOut $ putStr message;hFlush stdout
                            writeIORef rconsumed  $ Just ""
                            return $ Left ""
                    else do
                      liftIO $ when (isJust mv) $  putStrLn ""
                      returnm mv

-- separators = "/:\t\n; "
dropspaces = dropWhile (`elem` separators)


-- | Waits on stdin and return a value when a console input matches the
-- predicate specified in the first argument.  The second parameter is a string
-- to be displayed on the console before waiting.
-- if the input do not match, the input string is deleted and prompts for a new input. There is at most one single active input. The next active input in an alternative composition disables the previous.
input :: (Typeable a, Loggable a) => (a -> Bool) -> String -> TransIO a
input cond prompt = inputf True "input" prompt Nothing cond

-- | `input` with a default value
--    if the input do not match, the default value is returned. There is at most one single active input. The next active input in an alternative composition disables the previous.
input' :: (Typeable a, Loggable a) =>  a -> (a -> Bool) -> String -> TransIO a
input' v cond prompt = inputf True "input" prompt (Just v) cond

-- -- input removed after use either if it validades or not
-- input1 cond prompt = inputf False "input" prompt Nothing cond

newtype NavBack= NavBack Bool

newtype NavResps  =  NavResps  (M.Map String String) deriving (Read,Show, Typeable) --(Generic,ToJSON,FromJSON,Typeable)

instance TC.Indexable NavResps where
  key _= "NavResps"
  defPath= const "conf/"

instance TC.Serializable NavResps  where
    serialize  = BSL.pack . show
    deserialize= read . BSL.unpack

rNavResps= getDBRef "NavResps"

data Navigation= Navigation deriving (Read,Show,Typeable)

-- | input with navigation back, so previous inputs can be reedited. they can be navigated back and forth using cursor keys.
-- see https://matrix.to/#/!kThWcanpHQZJuFHvcB:gitter.im/$6qbK3PeVGumDnNbbmnP82Gs-g-5xalwPLM3Ayl2BJOw?via=gitter.im&via=matrix.org&via=matrix.freyachat.eu
inputNav :: (Typeable a, Loggable a) =>
     Maybe a -> (a -> Bool) -> String -> TransIO a
inputNav mv cond prompt= do

  def <- default' prompt `onBack` \Navigation ->  do
          NavBack doit <- tryState <|> return (NavBack False)
          -- tr  $ ("doit",doit)
          if not doit
            then do
              setState $ NavBack True
              backtrack
            else do
              forward Navigation
              default' prompt


  inputit def
  where
  default' prompt= do
              NavResps resps <- liftIO $ atomically (readDBRef rNavResps) `onNothing` return (NavResps M.empty)
              if M.null resps then return mv else do
                let s = M.lookup prompt resps
                if isJust s
                  then do
                    r<- withParseString  (BSL.pack $ fromJust s) deserialize
                    return $ Just r
                  else return mv

  inputit def= do
     r <- inputfm True "input"  prompt def cond
     case r of
      Left "\ESC[A" -> do liftIO $ putChar '\n';setState $ NavBack False; back Navigation
      Left ('\ESC':_) -> empty
      Right r -> do
        let str = BSL.unpack $ toLazyByteString $ serialize r

        -- modifyState' (\(NavResps map) -> (NavResps $ M.insert prompt str map )) $ NavResps (M.singleton prompt str)
        liftIO $ withResource (NavResps M.empty) $ \nr -> case nr of
                      Nothing -> NavResps $ M.singleton prompt str
                      Just (NavResps map) -> NavResps $ M.insert prompt str map
        return r



{-# NOINLINE rprompt #-}
rprompt = unsafePerformIO $ newIORef "tr > "

inputLoop =
  do
    -- prompt <- readIORef rprompt
    -- when (not $ null prompt) $  do putStr prompt; hFlush stdout
    line' <- getLineNoBuffering
    let line =if null line' then " " else line' -- to trigger react with something

    processLine  line
    prompt <- readIORef rprompt
    when (not $ null prompt) $  do lockOut $ putStr prompt; hFlush stdout

    inputLoop
 `catch` \(SomeException e) -> -- the end of the input (stdin closed) ends the loop: there is nothing more to read
        case fromException (SomeException e) of
          Just ioe | isEOFError ioe -> return ()
          _ -> inputLoop


{-# NOINLINE rdefault #-}
rdefault= unsafePerformIO $ newIORef ""

getLineNoBuffering= do
  hSetBuffering stdin NoBuffering
  hSetBuffering stdout NoBuffering
  hSetEcho stdin False
  content <- liftIO $ readIORef rdefault
  -- liftIO $ putStr content
  liftIO $ lockOut $ putStr $ "\x1b[1;31m" ++ content ++ "\x1b[0m"
  hFlush stdout
  line <- newIORef $ V.fromList content
  index <- newIORef $ length content


  let loop= do
        c <- getChar
        case c of
          '\n'    -> do
                putChar '\n'
                hSetBuffering stdin LineBuffering
                hSetBuffering stdout LineBuffering
                hSetEcho stdin True

                readIORef line <&> V.toList
          '\ESC'  -> do
                c1 <- getChar
                c2 <- getChar
                if c1== '['
                  then case c2 of
                    'A' -> do
                              hSetBuffering stdin LineBuffering
                              hSetBuffering stdout LineBuffering
                              hSetEcho stdin True
                              return "\ESC[A"
                    'D' -> do
                              i <- readIORef index
                              when (i>0)$ lockOut $ putChar '\b'
                              writeIORef index $ if i> 0 then i - 1 else i
                              loop
                    'C' -> do
                              i <-readIORef index
                              l <- readIORef line
                              when (i < V.length l) $
                                lockOut $ putStr "\ESC[1C";modifyIORef index (+1);

                              -- return "\ESC[C"
                              loop
                    'B' -> do -- return "\ESC[B"
                              putChar '\n'
                              hSetBuffering stdin LineBuffering
                              hSetBuffering stdout LineBuffering
                              hSetEcho stdin True

                              readIORef line <&> V.toList
                  else return $ "\ESC["++ [c2]


          '\DEL' -> do
              lockOut $ do
                  putChar '\b'
                  putStr "\ESC[0K"
                  l <- readIORef line
                  i <- readIORef index

                  let len = V.length l
                  when (len==0) $  putStr "\ESC[1C"
                  let slice2= if i <= len then V.slice i (len -i) l   else V.empty
                  putStr $ V.toList slice2
                  when (len > i) $ putStr $ "\ESC[" ++ show (len - i) ++"D"
                  when (i > 0) $ writeIORef index (i - 1)

                  writeIORef line $  (if i > 0 then V.slice 0 (i-1) l else V.empty)  <>  slice2

              loop
          otherwise -> do
              v <- readIORef line
              let l = V.length v
              i <- readIORef index
              writeIORef index (i+1)
              if i >= l then  writeIORef line $ V.snoc v c else
                writeIORef line $
                  let idx = V.fromList [i+1..l]
                      vhole = V.snoc v ' '
                      lenv = V.length v
                      v'= if lenv > 0 then V.update_ vhole idx $ V.slice i (lenv -i) v else v
                  in  V.unsafeUpd v' [(i,c)]
              when (i < l) $  lockOut $ do putStr "\ESC[4h"

              putChar c
              loop
  loop

{-# NOINLINE rconsumed #-}

-- Remaining line not parsed yet. Nothing -> no parser has consumed any fragment yet. Just -> a parser has consumed a fragment
rconsumed :: IORef (Maybe String)
rconsumed = unsafePerformIO $ newIORef Nothing



-- | execute a set of console commands separated by '/', ':' or space that are consumed by the console input primitives
processLine line' = liftIO $ do
  let line= subst line'

  mbs <- consoleCallbacks
  process  mbs (if null line then " " else line)
  writeIORef recho False
  where
    process ::  [(String,TypeCallback, String, TranShip, Callback)] -> String -> IO ()
    process  _ [] = void (writeIORef rconsumed Nothing)

    process  [] line = do
      threadDelay 100000
      tr ("line",line)
      consumed <- readIORef rconsumed
      r <- readIORef newInput
      if r && isNothing consumed then do
              -- new input handlers, reload the handler list and retry
              writeIORef newInput False
              mbs <- consoleCallbacks
              process  mbs line
           else do
              let (r, rest) = span (`notElem` "/:; ") line
              when ( rest /= " " && not (null r)) $ lockOut $ hPutStr stderr  r >> hPutStrLn stderr ": can't read, skip"
              mbs <- consoleCallbacks
              writeIORef rconsumed Nothing
              process  mbs $ dropspaces rest

    process  mbs line = do
      let  cb = getCb $ trd $ head mbs
      cb line
      r <- atomicModifyIORef' rconsumed $ \res -> (Nothing, res)
      let restLine = fromMaybe line r
      --si se ha consumido leer la lista de callbacks otra vez
      mbs' <- if isJust r then consoleCallbacks  else return $ tail mbs
      process  mbs' restLine
      where
        trd (_, _,_,_,x) =  x


-- | Run the transient computation in a child thread and keeps the main thread
-- running until all the user threads exit or some thread `exit`.
--
-- The main thread provides facilities for interpreting keyboard input in a
-- non-blocking but line-oriented manner. The program reads the standard input
-- and feeds it to all the async input consumers (e.g. 'option' and 'input').
-- All async input consumers contend for each line entered on the standard
-- input and try to read it atomically. When a consumer consumes the input
-- it disspears from the buffer, otherwise it is left in the buffer for others
-- to consume. If nobody consumes the input, it is discarded.
--
-- A @/@ in the input line is treated as a newline.
--
-- When using asynchronous input, regular synchronous IO APIs like getLine
-- cannot be used as they will contend for the standard input along with the
-- asynchronous input thread. Instead you can use the asynchronous input APIs
-- provided by transient.
--
-- A built-in interactive command handler also reads the stdin asynchronously.
-- All available options waiting for input are displayed when the
-- program is run.  The following commands are available:
--
-- entering @options y@ show the available options
----
-- The command line gives values to the options and inputs of the program, in two notations:
--
-- * the options: @--start localhost:8000 --cookie abc@. Each 'option' looks for @-name@ or @--name@ in the command line when
-- it is executed, and gives to the console the arguments that follow it, up to the next one that starts with @-@, as if
-- they had been typed. The inputs that the program executes after the option find their values there. The options may be
-- in any order in the command line, and executed at any time.
-- * the old notation: what follows @-p@ or @--path@, with the fields separated by @/@, is given to the console when the
-- program starts. For example:
--
-- >  foo  -p  ps/end

-- | The file where 'keep' records the exceptions, one per line: time, key, text. It is not erased when the program
-- starts, so the exceptions of the previous executions can be seen and, if they have a key, run again.
failuresFile :: FilePath
failuresFile = "trans.log"

-- | Set it in the state of a thread that fails to tell 'keep' the key of the closure that stores its failure (see
-- @storeFailure@ in Transient.Move.Utils): it is written with the exception.
newtype FailureKey = FailureKey String

keep :: Typeable a => TransIO a -> IO (Either String a)
keep mx = do
  -- line buffering also when stdout is a pipe or a file: the monitor reads the output of the programs it launches line by line
  hSetBuffering stdout LineBuffering
  rexit <- newEmptyMVar
  putStrLn banner
  -- void $ 
    -- forkIO $ do
  do
      void $
        runTransient1 $ do

          onException $ \(e :: SomeException) -> do
                FailureKey key <- getData `onNothing` return (FailureKey "-")
                liftIO $ do
                  th <- myThreadId
                  lockOut $ putStrLn $ "\x1b[31mERROR:\x1b[0m " <> show e   
                  showAllThreads
                  t <- getCurrentTime
                  -- one line per exception: time, the key of its replay closure ("-" if it has none), and the text
                  -- opened for each line: a file open for writing can not be read (by 'failures') in the same process
                  lockOut $ appendFile failuresFile (show t <> "\t" <> key <> "\t" <> unwords (lines $ show e) <> "\n")
                -- log <- getLog
                -- tttr  log
                empty

          onException $ \(e :: IOException) -> do
            when (ioeGetErrorString e == "resource busy") $ do
              lockOut $ do putStrLn $ "\x1b[31mERROR:\x1b[0m " <> show e 
              exitLeft "resource busy"
              empty

          onException $ \ThreadKilled -> do
            liftIO $ putChar '.'
            -- th <- gets rThreadId >>= liftIO . readIORef
            -- back $ Finish $ show (lazy myThreadId, th,ThreadKilled)
            empty

          --  onException $ \(Finish _) -> empty
          let typevar :: MVar (Either String a) -> a
              typevar = error "typevar: should not be executed"
              
          setData $ Exit (typeOf $ typevar rexit ) rexit

          -- readFromFile 
          do
          
              option "options" "show all options"
              mbs <- consoleCallbacks
              let filteryn x = x == "y" || x == "n" || x == "Y" || x  == "N"
              p <- input' "none" (not . filteryn) "command prefix? (default none) "
              let prefix = if p =="none" then "" else p

              liftIO $ mapM_ ((\c -> when (prefix `isPrefixOf` c) $ lockOut $ do putStr c; putStr "|") . (\(fst, _, _,_,_) -> fst)) mbs

              d <- input' "n" filteryn "\nDetails? N/y "
              when (d == "y" || d =="Y") $
                let line (x,_, y, _,_) = when (prefix `isPrefixOf` x) $ putStr y -- do putStr x; putStr "\t\t"; putStrLn y
                in liftIO $ mapM_ line  mbs
              liftIO $ putStrLn ""
              empty
          <|> do
              option "coreoptions" "core options"
              do
                  option "ps" "show threads"
                  liftIO showAllThreads
                  empty
                <|> do
                  option "errs" "show exceptions log"
                  c <- liftIO $ readFile failuresFile `catch` \(e :: IOError) -> return ""
                  liftIO . putStrLn $ if null c then "no errors logged" else c
                  empty

                <|> do
                  option "savepol" "configure saving execution state"
                  maxnum <- input' 1000 (const True) "max number of cached objects?"
                  time   <- input' 10   (const True) "seconds between check for objects to be saved?"
                  liftIO $ clearSyncCacheProc time defaultCheck maxnum
                  liftIO $ writeIORef save True
                  delListener "savepol"
                  liftIO $ do
                      putStr "\n- syncing each "
                      putStr $ show time
                      putStrLn " seconds."
                      putStr "- Max objects: "
                      print maxnum
                      putStrLn ""

                  liftIO $ do
                    putStrLn "- saving cache at the end of the 'keep' execution"
                    writeIORef save True
                  empty
#ifndef BROWSER
          <|> do

                  let react' h= react h (return ())
                  sig <- foldl' (<|>) empty $ map  (react' . installHandler) [sigINT, sigTERM,sigABRT,sigFPE,sigILL,sigINT,sigSEGV]
                  let sigmsg= "signal: "<> show sig <> " received"
                  liftIO $ do
                    hFlush stderr
                    hFlush stdout
                    hPutStrLn  stderr $ sigmsg <> "\n"

                  exitLeft sigmsg
                  empty
#endif
          <|> do
                  option "saveonexit" "commit the current execution state to permanent storage on exit"
                  liftIO $ writeIORef save True
                  empty
          <|> do

                  option "save" "commit the current execution state to permanent storage now"
                  liftIO $ do
                    --  putStr "Saving the execution state..."
                     syncCache
                     putStrLn "\nSaved!!"
                  empty
                {-
                <|> do
                      option "log" "inspect the log of a thread"
                      th <- input (const True)  "thread number>"
                      ml <- liftIO $ getStateFromThread th st
                      liftIO $ print $ fmap (\(Log _ _ log _) -> reverse log) ml
                      empty
                      -}

          <|> do
                  option "end" "exit"
                  -- liftIO $ putStrLn "exiting..."
                  abduce

                  -- st <- threadState $ fromString "input"
                  -- liftIO $ killThread $ threadId st
                  --  killChilds
                  -- top <- topState
                  -- liftIO $ killChildren  top
                  -- liftIO $ killThread $ threadId top
                  -- liftIO $ putMVar rexit $ Left "end"
                  exitLeft "end"
                  empty
            <|> do
              abduce
              st <- get
              liftIO $ atomicModifyIORef (labelth st) $ \(status,lab) -> ((listener "inputLoop" status,lab),())
              liftIO execCommandLine
              liftIO inputLoop
              empty
            <|> do abduce; mx

  stay save rexit
  where
  banner = unlines
    [ ""
    , "          /\\/\\/\\  /\\/\\/\\  /\\/\\/\\"
    , "        \\/      \\/      \\/      \\/"
    , ""
    , "            T R A N S I E N T"
    , "      Concurrent, Distributed & More!"
    , "════════════════════════════════════════════"
    ]
    -- | Wait for the execution of `exit` and return the result or the exhaustion of thread activity
  stay save rexit = do
    r <- takeMVar rexit `catch` \(e :: BlockedIndefinitelyOnMVar) -> return $ Left "No threads left"

    s <- readIORef save
    when s $ do
      putStr "\nsaving cache state..."
      syncCache
      putStrLn "\nsaved\n"


    -- top <- topState
    -- liftIO $ (do 
    --   killChildren  top
    --   killThread $ threadId top) `CE.onException` return()c

    case r of  Left "signal" -> do  print "exiting"; exitFailure
               _ -> return ()
    return r

readFromFile= do
              option "file" "read commands from a file"
              abduce
              -- liftIO $ threadDelay 1000000
              file <- input (const True ) "file: "
              ls <- liftIO $ readFile file
              let l= concatMap homogenize $ words ls
              processLine l
              empty

-- | It is the same as `keep` but with no console interaction, although a command line string of commands with the option -p could be passed as parameter to the program.
-- Useful for debugging or for creating background tasks,
-- as well as to embed the Transient monad inside another computation.
-- It returns the list of results produced by all the threads when all the threads have finished
keep' :: Typeable a => TransIO a -> IO [a]
keep' mx = keepCollect 0 0 $ mx
                -- mx  <->
                -- readFromFile <->
                -- (liftIO  execCommandLine >> empty)


-- | gather all the results returned by all the thread. It waits for a certain number of results and for a certain time (0 as first parameter means "all the results", 0 in the second paramenter means "until all thread finish"). It is the same than `collect'` but it returns in the IO monad.
keepCollect :: Typeable a => Int -> Int -> TransIO a -> IO [a]
keepCollect n time mx = do
  hSetBuffering stdout LineBuffering
  rexit <- newEmptyMVar
  void $
    forkIO $
      do
        void $
          runTransient1 $ do
            onException $ \(e :: SomeException) -> do
              --  top <- topState
              lockOut $ do
                th <- myThreadId
                putStr $ show th
                putStr ": "
                print e
              -- putStrLn "Threads:"
              -- showThreads top
              -- empty
              th <- gets rThreadId >>= liftIO . readIORef
              back $ Finish $ show (lazy myThreadId,th, e)

            onException $ \(e :: IOException) ->
              when (ioeGetErrorString e == "resource busy") $ do
                lockOut $ do putStrLn $ "\x1b[31mERROR:\x1b[0m " <> show e  ; putStrLn "EXITING!!!"
                liftIO $ putMVar rexit $ Left $ show e
                empty


            onException $ \ThreadKilled -> do
              th <- gets rThreadId >>= liftIO . readIORef
              back $ Finish $ show (lazy myThreadId,th, ThreadKilled)
              liftIO $ putMVar rexit $ Right []
              empty

            let typevar :: MVar (Either String a) -> a
                typevar = error "typevar: should not be excuted"
            setData $ Exit (typeOf $ typevar rexit) rexit
            -- tr $ typeOf $ typevar rexit
            r <- collect' n time   mx
            liftIO $ putMVar rexit $ Right r

  stay rexit `catch` \(e :: BlockedIndefinitelyOnMVar) -> return []
  where
  stay rexit= do
    mr <- takeMVar rexit
    case mr of
      Left _ -> return []
      Right x  -> return x

-- echo of the input when processing a command line
{-# NOINLINE recho #-}
recho= unsafePerformIO $ newIORef False

-- is executing the command line or not
{-# NOINLINE commandLine #-}
commandLine= unsafePerformIO $ newIORef False

execCommandLine :: IO ()
execCommandLine = do
      writeIORef commandLine True
      path <- thereIsArgPath
      when(not$ null path) $ do
        putStr "Executing: " >> print  path
        threadDelay 10000
        processLine    path

-- substitute one of more separators by a single '/'
subst = subst1
            where
            subst2 []=[]
            subst2  (h:t)
                  | h== '\"' = let (s,r)= span (/= '\"') t in h : s <> "\"" ++ (if null  r then "" else  subst1 (tail r))
                  | h `elem` separators = subst2 t        -- eliminate repeated spaces/separators
                  | otherwise = h:subst1 t
            subst1 []=[]
            subst1  (h:t)
                  | h== '\"' = let (s,r)= span (/= '\"') t in h : s <> "\"" ++ (if null  r then "" else   subst1 (tail r))
                  | h `elem` separators = whyNot (recho =: True) `seq` if null t then "" else '/':subst2 t
                  | otherwise= h: subst1 t

(=:) = writeIORef
whyNot= unsafePerformIO

-- | The legacy notation of the command line: what follows @-p@ or @--path@ up to the next argument that starts with @-@ is
-- given to the console when the program starts. The options (@--start localhost:8000@) are not transformed: each one is
-- looked for in the command line by the 'option' that is executed, see 'optionArgs'.
thereIsArgPath=  do
  args <- getArgs
  return $ concatMap homogenize $ legacyPath args
  where
  legacyPath (a:rest) | a `elem` ["-p", "--path"] = let (ps, rest')= span (not . isOptionArg) rest in ps ++ legacyPath rest'
                      | otherwise = legacyPath rest
  legacyPath [] = []

isOptionArg s= take 1 s == "-"

-- the console lines are processed one at a time: the options that are executed together give their arguments one after the other
{-# NOINLINE injecting #-}
injecting :: MVar ()
injecting= unsafePerformIO $ newMVar ()

-- the occurrences of the options of the command line that have been given to their option
{-# NOINLINE usedArgs #-}
usedArgs :: IORef [Int]
usedArgs= unsafePerformIO $ newIORef []

-- | The arguments of the option @name@ in the command line: the ones that follow @-name@ or @--name@ up to the next one
-- that starts with @-@. Nothing if it is not there. Each occurrence is given once, in order, to the executions of the option.
optionArgs :: String -> IO (Maybe [String])
optionArgs name= do
  args <- getArgs
  atomicModifyIORef' usedArgs $ \used ->
    case [i | (i, a) <- zip [0..] args, i `notElem` used, a == '-':name || a == "--" <> name] of
      []    -> (used, Nothing)
      (i:_) -> (i:used, Just $ takeWhile (not . isOptionArg) $ drop (i + 1) args)

-- An argument is quoted, to pass it as a single value, if it is a URL or has spaces. (Before it was quoted if it had a @/@ and
-- did not start with @start@, so @--start localhost/8080@ gave the host @"localhost@.)
quoteArg s= if "://" `isInfixOf` s || ' ' `elem` s then '\"':s <> "\"" else s

homogenize s= quoteArg (dropWhile (=='-') s) <> "/"

{-
searchOption op= do
  args <- getArgs
  let s = dropWhile (\s -> let s'='-':op || s /= s' && s /= '-':s')
  return $ takeWhile (\t ->head t /= '.') s
-}

-- | write a message and parse a complete line from the console. The parser is constructed with 'Transient.Parse' primitives
inputParse :: (Typeable b) => TransIO b -> String -> TransIO b
inputParse parse message = r
  where
    r = do
      liftIO $ putStr (message ++ ": " ) >> hFlush stdout
      str <- reactId True message ConsoleCallback message (const $ return ()) (return ()) -- (addInternalCallbackData message message) (return ())
      delListener message

      -- let (str',rest)= span (/= '/') str

      -- liftIO $ putStrLn str
      liftIO $ print str
      (r, rest) <- withParseString (BSL.pack str) $ (,) <$> parse <*> giveParseString
      liftIO $ do writeIORef rconsumed $ Just  $ BSL.unpack rest
      return r
