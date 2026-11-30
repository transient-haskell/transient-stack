{-#LANGUAGE FlexibleContexts, ExistentialQuantification, ScopedTypeVariables, 
OverloadedStrings, TypeSynonymInstances, FlexibleInstances, MonoLocalBinds #-}
-- | Incremental byte-string parser for the Transient log format.
--
-- Parsing operates on a 'ParseContext' stored in the 'TranShip' state.
-- The context holds a buffer ('BS.ByteString') and an optional stream of further
-- chunks ('StreamData').  Primitive parsers consume from the buffer; when the
-- buffer is empty they pull the next chunk from the stream transparently.
--
-- Typical use: set the input with 'setParseString' or 'setParseStream', then
-- compose primitive parsers ('int', 'string', 'tChar', …) inside a 'TransIO'
-- action.
module Transient.Parse(
-- * Setting the stream
setParseStream, setParseString, withParseString, withParseStream,
-- * parsing
string, tDropUntilToken, tTakeUntilToken, integer, hex, int, double, tChar,anyChar, manyTill, chainManyTill,between, symbol,parens, braces,angles,brackets,
semi, comma, dot,colon, sepBy, chainSepBy, chainSepBy1, chainMany,
commaSep, semiSep,  dropSpaces,dropTillEndOfLine,
parseString, tTakeWhile,tTakeUntil, tTakeWhile', tTake, tDrop, tDropUntil, tPutStr,
isDone,dropUntilDone,
-- * giving the parse string
withGetParseString, giveParseString, makeParseContextFromStream,
-- * debug
notParsed, getParseBuffer,clearParseBuffer, showNext,
-- Composing parsing processes
(|-)) where

import Transient.Internals
import Control.Applicative
import Data.Char
import Data.Monoid
import System.IO
import System.IO.Unsafe
import Control.Monad
import Control.Monad.State
-- import Control.Exception (throw,IOException)
import Control.Concurrent.MVar
import qualified Data.ByteString.Lazy.Char8  as BS
import Data.ByteString.Builder
import Control.Exception hiding (try)
import Data.IORef
import Control.Concurrent
import Data.Maybe
import Data.Typeable

-- | Set a stream of 'StreamData' chunks as the parse input.

setParseStream :: (TransMonad m,MonadIO m) =>  TransIO (StreamData BS.ByteString) -> m ()
setParseStream iox=  do
   done <- liftIO $ newIORef False
   str <- liftIO $ streamOf iox done
   modify $ \s -> s{execMode=Serial,parseContext= ParseContext iox str done} -- (let io=unsafePerformIO $ newIORef False in io `seq` io)} -- setState $ ParseContext iox ""

-- | The lazy stream of what the source gives: it is read when the parser reaches the end of what it already has.
streamOf :: TransIO (StreamData BS.ByteString) -> IORef Bool -> IO BS.ByteString
streamOf readMore done = loop
  where
  loop = unsafeInterleaveIO $ do
    d <- readIORef done
    if d then return mempty else do
      (mr,_) <- runTransient readMore
      case mr of
        Just (SMore r) -> (r <>) `liftM` loop
        Just (SLast r) -> do writeIORef done True; return r
        Just SDone     -> do writeIORef done True; return mempty
        Nothing        -> return mempty


-- | set a string to be parsed
setParseString :: (TransMonad m,MonadIO m) => BS.ByteString -> m ()
setParseString x =  do
   done <- liftIO $ newIORef False
   modify $ \s -> s{execMode=Serial,parseContext= ParseContext (return SDone) x done} -- newDone} --  setState $ ParseContext (return SDone) x 

-- | Run a parser with a fixed 'BS.ByteString' input, restoring the previous parse context on exit.
withParseString ::  BS.ByteString -> TransIO a -> TransIO a
withParseString x parse= do
     p <- gets parseContext
     setParseString x
     parse <*** do modify $ \s -> s{parseContext= p}



-- | Run a parser driven by a 'StreamData' stream, restoring the previous parse context on exit.
withParseStream stream parse= do
     p <- gets parseContext -- tryState <|> return(ParseContext (return SDone) mempty)
     setParseStream stream
     r <- parse
     modify $ \s -> s{parseContext= p} --setState (ParseContext c (str :: BS.ByteString))
     return r

-- | Succeed if the next bytes match the given string exactly.
string :: BS.ByteString -> TransIO BS.ByteString
string s= withGetParseString $ \str -> do
    let len= BS.length s
        ret@(s',_) = BS.splitAt len str

    if s == s'  --  !> ("parse string looked, found",s,s')

      then return ret
      else empty -- !> "STRING EMPTY"

-- | fast search for a token.
-- If the token is not found, the parse is left in the original state.
tDropUntilToken token= withGetParseString $ \str ->
    if BS.null str then empty else  drop2 str
  where
  drop2 str
    | token `BS.isPrefixOf` str = return ((),BS.drop (BS.length token) str)
    | not $ BS.null str = drop2 $ BS.tail str
    | otherwise = empty



-- | Accumulate input up to (but not including) @token@; the token is consumed and discarded.
tTakeUntilToken :: BS.ByteString -> TransIO BS.ByteString
tTakeUntilToken token= withGetParseString $ \str -> takeit mempty str
  where
  takeit :: Builder -> BS.ByteString -> TransIO ( BS.ByteString, BS.ByteString)
  takeit res str
    | BS.null str = empty
    | token `BS.isPrefixOf` str = return (toLazyByteString res ,BS.drop (BS.length token) str)
    | not $ BS.null str = takeit (  res <> (lazyByteString $ BS.singleton $ BS.head str)) $ BS.tail str
    | otherwise = empty


-- | read an Integer
integer :: TransIO Integer
integer= withGetParseString $ \str ->
           maybe empty return (BS.readInteger str)

-- | parse an hexadecimal number
hex ::  TransIO Int
hex = withGetParseString $ \s ->  parsehex (-1) s
  where

  parsehex v s=
    case (BS.null s,v) of
      (True, -1) ->  empty
      (True,_) -> return (v, mempty)
      _  -> do


          let h= BS.head s -- !> ("HEX",BS.head s)

              t= BS.tail s
              v'= if v== -1 then 0 else v
              x | h >= '0' && h <= '9' = v' * 16 + ord (h) -ord '0'
                | h >= 'A' && h <= 'F' = v' * 16 + ord h -ord 'A' +10
                | h >= 'a' && h <= 'f' = v' * 16 + ord h -ord 'a' +10
                | otherwise = -1
          case (v,x) of
              (-1,-1) -> empty
              (v, -1) -> return (v,s)
              (_, x) -> parsehex x t
-- | read an Int
int :: TransIO Int
int= withGetParseString $ \str ->
           let i=BS.readInt str
            in if BS.null str then tr "int: null str"  >> empty
                              else  maybe empty return i
          --  maybe empty return (BS.readInt str)

-- | read a double in floating point/scientific notation: an optional sign, the integer part (required), and an optional
-- @.fraction@ and @e@\/@E@ exponent (which may have a sign). What follows is not consumed: @3.@ reads @3@ and leaves the dot.
double :: TransIO Double
double= withGetParseString $ \s -> maybe empty return (parseDouble s)
  where
  parseDouble s =
    let (neg, s1)  = case BS.uncons s of
                       Just ('-', r) -> (True, r)
                       Just ('+', r) -> (False, r)
                       _             -> (False, s)
        (ip, s2)   = BS.span isDigit s1
        (fp, s3)   = case BS.uncons s2 of
                       Just ('.', r) | (f, r') <- BS.span isDigit r, not (BS.null f) -> ('.' `BS.cons` f, r')
                       _                                                             -> (mempty, s2)
        (ep, s4)   = case BS.uncons s3 of
                       Just (e, r) | e `elem` ("eE" :: String)
                                   , (sg, r1) <- sign r
                                   , (ds, r2) <- BS.span isDigit r1
                                   , not (BS.null ds)                                -> ('e' `BS.cons` (sg <> ds), r2)
                       _                                                             -> (mempty, s3)
        sign r     = case BS.uncons r of
                       Just (c, r') | c `elem` ("+-" :: String) -> (BS.singleton c, r')
                       _                                        -> (mempty, r)
        txt        = BS.unpack (ip <> fp <> ep)
    in if BS.null ip then Nothing
         else Just ((if neg then negate else id) (read txt), s4)

-- | read many results with a parser (at least one) until a `end` parser succeed. The end IS consumed
manyTill :: TransIO a -> TransIO b -> TransIO [a]
manyTill= chainManyTill (:)

--chainManyTill   :: Monoid m =>  (m -> a -> a) -> TransIO m -> TransIO t -> TransIO a
-- | like `manyTill` with an adittional parmeter that define how the fragments are chained
chainManyTill op p end= scan
      where
      -- not with `op <$> p <*> scan`: every element would nest another node of the applicative, with its own bookkeeping of
      -- the log, and the reader of a connection that parses the headers of every request would keep all of it
      scan  = do { end ; return mempty }
            <|>
              do{ x <- p; xs <- scan; return (x `op` xs) }



-- | Run @p@ surrounded by the @open@ and @close@ parsers, returning @p@'s result.
between open close p = do { open; x <- p; close; return x }

-- | Alias for 'string'.
symbol = string

-- | Parse a value enclosed in @(@ … @)@.
parens = between (symbol "(") (symbol ")")
-- | Parse a value enclosed in @{@ … @}@.
braces = between (symbol "{") (symbol "}")
-- | Parse a value enclosed in @<@ … @>@.
angles p        = between (symbol "<") (symbol ">") p
-- | Parse a value enclosed in @[@ … @]@.
brackets p      = between (symbol "[") (symbol "]") p

-- | Consume a semicolon.
semi            = symbol ";"
-- | Consume a comma.
comma           = symbol ","
-- | Consume a dot.
dot             = symbol "."
-- | Consume a colon.
colon           = symbol ":"

-- | Zero or more @p@ values separated by @sep@.
sepBy
  :: TransIO a
     -> TransIO x -> TransIO [a]
sepBy p sep  = sepBy1 p sep <|> return []


sepBy1 = chainSepBy1 (:)


chainSepBy chain p sep= chainSepBy1 chain p sep <|> return mempty

-- take a byteString of elements separated by a separator and  apply the desired operator to the parsed results
-- chainSepBy1
--   :: (MonadIO m, TransMonad m,Alternative m, Monoid b) =>
--      (a -> b -> b) -> m a -> m x -> m b
chainSepBy1 :: Monoid b => (a1 -> b -> b) -> TransIO a1 -> TransIO a2 -> TransIO b
chainSepBy1 chain p sep= do
                        x <- p
                        xs <- chainMany chain (try $ sep >> p)
                        return (x `chain` xs)

                        -- !> "chainSepBy "

-- | Greedily apply @chain@ to accumulate zero or more occurrences of @v@.
chainMany chain v= (chain <$> v <*> chainMany chain v) <|> return mempty

-- | Zero or more @p@ values separated by commas.
commaSep p      = sepBy p comma
-- | Zero or more @p@ values separated by semicolons.
semiSep p       = sepBy p semi

commaSep1 p     = sepBy1 p comma
semiSep1 p      = sepBy1 p semi

-- | Consume leading whitespace.
dropSpaces= withGetParseString $ \str ->  return ( (),BS.dropWhile isSpace str)

-- | Consume all bytes up to (but not including) the next newline.
dropTillEndOfLine= withGetParseString $ \str -> return ((),BS.dropWhile ( /= '\n') str)


-- | drop spaces and return a String delimited by the next space
parseString= do
    dropSpaces
    tTakeWhile (not . isSpace)
    -- tr ("PARSESTRING",r)
    -- if BS.null r then empty else return r


-- | take characters while they meet the condition. if no char matches, it returns empty
tTakeWhile :: (Char -> Bool) -> TransIO BS.ByteString
tTakeWhile cond= -- parse (BS.span cond)
    withGetParseString $ \s -> do
      let ret@(h,_)= BS.span cond s
      --return () !> ("takewhile'",h,t)
      -- if BS.null h then empty else 
      ret `seq` return ret



-- | take characters while they meet the condition and drop the next character
tTakeWhile' :: (Char -> Bool) -> TransIO BS.ByteString
tTakeWhile' cond= withGetParseString $ \s -> do
   let (h,t)= BS.span cond s
  --  return () !> ("takewhile'",h,t)
  --  if BS.null h then empty else 
   h `seq` return (h, if BS.null t then t else BS.tail t)


-- | Wrap the first component of a split result in 'Just'.
just1 f x= let (h,t)= f x in (Just h,t)

-- | take n characters 
tTake n= withGetParseString $ \s ->  return $ BS.splitAt n s  -- !> ("tTake",n)

-- | drop n characters
tDrop n= withGetParseString $ \s ->  return $ ((),BS.drop n s)

-- | read a char. If there is no input left it fails with empty
anyChar= withGetParseString $ \s -> if BS.null s then empty else  return (BS.head s ,BS.tail s ) -- !> ("anyChar",s)

-- | verify that the next character is the one expected
tChar c= withGetParseString $ \s -> if BS.null s || BS.head s /= c then empty else return (BS.head s,BS.tail s)  -- !> ("tChar", BS.head s) 
   --  anyChar >>= \x -> if x == c then return c else empty !> ("tChar",x)

-- | bring the lazy byteString state to a parser which return the rest of the stream together with the result
-- and actualize the byteString state with it
-- The tuple that the parser returns should be :  (what it returns, what should remain to be parsed)


{-#INLINE withGetParseString#-}
withGetParseString ::   (BS.ByteString -> TransIO (a,BS.ByteString)) -> TransIO a
withGetParseString parser=  transient $ do
    ParseContext readMore s done <- gets parseContext

    mr <- runTrans $ parser s
    case mr of
                  Nothing -> return Nothing    --  !> "NOTHING"
                  Just (v,str') -> do
                        -- the source signalled the end of a message while the parser was consuming: the context is
                        -- re-armed, and the source is read again for what follows that boundary. Only then, not in
                        -- every operation: each extra layer of the stream is copied in every read of a long connection
                        ended <- liftIO $ readIORef done
                        str'' <- if ended then liftIO $ do writeIORef done False
                                                           (str' <>) `liftM` streamOf readMore done
                                 else return str'
                        modify $ \s-> s{parseContext= ParseContext readMore str'' done}
                        return $ Just v



-- | bring the data of the parse context as a lazy byteString.
-- When the parse context is a stream. once the buffer is consumed, this will wait until the readMore return something. That would
-- hang the computation. Use instead `getParseBuffer` in that case.
giveParseString :: TransIO BS.ByteString
giveParseString= noTrans $ do
   ParseContext _ s _ <- gets parseContext -- getData `onNothing` error "parser: no context"
                                --  :: StateIO (ParseContext BS.ByteString)  -- change to strict BS
   return s

-- | drop from the stream until a condition is met
tDropUntil cond= withGetParseString $ \s -> f s
  where
  f s
    | BS.null s = return ((),s)
    | cond s = return ((),s)
    | otherwise = f $ BS.tail s

-- | take from the stream until a condition is met
tTakeUntil cond= withGetParseString $ \s -> f mempty s
  where
  f r s
    | BS.null s = return (r,s)
    | cond s = return (r,s)
    | otherwise = f (BS.snoc r $ BS.head s) $ BS.tail s

-- | add the String at the beginning of the stream to be parsed
tPutStr s'= withGetParseString $ \s -> return ((),s'<> s)

-- | True if the stream has finished
isDone :: (MonadIO m,TransMonad m) => m Bool
isDone=   do
    ParseContext _ str done<- gets parseContext
    -- tr "ISDONE"
    d <- liftIO $ readIORef done
    return $ d || BS.null str


-- | Consume and discard bytes until the parse stream is marked as done.
dropUntilDone= (withGetParseString $ \s -> do
    -- tr "dropUntilDone"
    ParseContext _ _ done <- gets parseContext
    let loop s= do
            if (unsafePerformIO $ readIORef done)== True ||  BS.null s then return ((), s) else loop $ BS.tail s
            -- end <- s `seq` liftIO $ readIORef   done
            -- if end then return((), s) else loop $ BS.tail s
    loop s)
   <|> return ()



-- | return the portion of the string not parsed
-- it is useful for testing purposes:
--
-- >  result <- myParser  <|>  (do rest <- notParsed ; liftIO (print "not parsed this:"++ rest))
--
--  would print where myParser  stopped working. 
-- This does not work with (infinite) streams. Use `getParseBuffer` instead
notParsed:: TransIO BS.ByteString
notParsed= withGetParseString $ \s -> return (s,mempty) -- !> "notParsed"

-- | get the current buffer already read but not yet parsed
getParseBuffer :: TransMonad m => m BS.ByteString
getParseBuffer= do
  ParseContext _ s _<- gets parseContext
  return s

-- | empty the buffer
clearParseBuffer :: TransIO ()
clearParseBuffer=
   modify$ \s -> s{parseContext= let ParseContext readMore _ d= parseContext s in ParseContext readMore mempty d}

-- | Used for debugging. It shows the next N characters in the parse buffer 
showNext msg n= do
   r <- tTake n
   liftIO $ print (msg,r);
   modify $ \s -> s{parseContext= (parseContext s){buffer= r <>buffer (parseContext s)}}




-- infixl 0 |-

-- | Chain two parsers. The motivation is to parse a chunked HTTP response which contains
-- JSON messages.
--
-- If the REST response is infinite and contains JSON messages, I have to chain the 
-- dechunk parser with the JSON decoder of aeson, to produce a stream of aeson messages. 
-- Since the boundaries of chunks and JSON messages do not match, it is not possible to add a 
-- `decode` to the monadic pipeline. Since the stream is potentially infinite and/or the
-- messages may arrive at any time, I can not wait until all the input finish before decoding 
-- the messages.
--
-- I need to generate a ByteString stream with the first parser, which is the input for
-- the second parser. 
-- 
-- The first parser wait until the second consume the previous chunk, so it is pull-based.
--
-- many parsing stages can be chained with this operator.
--
-- The output is nondeterministic: it can return 0, 1 or more results
--
-- example: https://t.co/fmx1uE2SUd
(|-) :: TransIO (StreamData BS.ByteString) -> TransIO a -> TransIO a
producer |- qonsumer =  sandbox $ do
    pcontext <- liftIO $ newIORef $ Just undefined
    v  <- liftIO $ newEmptyMVar
    initp v pcontext <|> initq v pcontext

  where
  initq v pcontext= do
    --abduce

    setParseStream (liftIO $ takeMVar v)--  `catch`  \(_:: SomeException) -> return SDone ) 
    tr "CONSUMER"
    r <- qonsumer
    tr "consumer end"
    dropUntilDone
    Just p <- liftIO $ readIORef pcontext
    liftIO $ writeIORef pcontext Nothing -- !> "WRITENOTHING"
    pc <- gets parseContext
    modify $ \ s -> s{parseContext= p{done=done pc}}
    return r



  initp v pcontext= do
    abduce
    ParseContext _ _ done <- gets parseContext
    liftIO $ writeIORef done False
    let repeatIt= do
          pc <- liftIO $ readIORef pcontext
          if isNothing pc then tr "FINNNNNNNNNNNNNNNNNNNNNNNN" >> empty  else do
            d <- liftIO $ readIORef done
            if d then do  tr "sendDone";liftIO  $ putMVar v SDone; repeatIt else do
                r <- producer
                -- tr ("PRODUCED",r)
                liftIO  $ putMVar v r  -- `catch` \(_ :: BlockedIndefinitelyOnMVar) -> return  False

                p <- gets parseContext
                liftIO $ writeIORef pcontext $ Just p
                case r of
                  SDone -> empty
                  SLast _ -> empty
                  SMore _ -> repeatIt

    repeatIt

-- | makes a parse context from a a blocking IO ByteString function
makeParseContextFromStream :: MonadIO m => IO BS.ByteString -> m ParseContext
makeParseContextFromStream rec = liftIO $ do
  done <- newIORef False
  let loop = unsafeInterleaveIO $ do
           r <-   rec
           (r <>) `liftM` loop

  str <-  loop
  return $ ParseContext (return SDone) str done


