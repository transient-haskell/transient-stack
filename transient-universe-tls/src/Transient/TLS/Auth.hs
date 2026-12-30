-----------------------------------------------------------------------------
--
-- Module      :  Transient.TLS.Auth
--
-- | Authentication of the callers of the endpoints: API keys for programs and sessions for browsers. Both end in the
-- same 'Principal', which the endpoints that follow read from the state. The Rust version is @auth.rs@.
--
-- > auth <- openAuth "auth.db"                         -- the keys survive a restart
-- > admin <- createKey auth "alice" ["*"] Nothing      -- "cc_<id>_<secret>": shown once, only its hash is kept
-- >
-- > -- a program:  curl -H "Authorization: Bearer cc_..."
-- > -- a browser:  the key is exchanged for a session cookie, which JavaScript can not read
-- > do login auth key
-- >    authenticate auth                               -- from now on @getState :: TransIO Principal@
-- >    requireScope "keys"
--
-- * The secret of a key and the token of a session are 32 random bytes. Only their SHA-256 is stored, and the hashes are
--   compared in constant time. A slow hash (as for passwords) is not needed for secrets with that entropy.
-- * A session carries the scopes of the key that opened it and ends at a fixed time ('sessionTTL'), or when it is closed.
-- * A key can have an expiration and can be revoked. The scope @"*"@ allows everything.
-- * The cookie is @Secure@: the browser only sends it over https ('Transient.TLS.initTLS'); @localhost@ is also accepted.
-----------------------------------------------------------------------------

{-# LANGUAGE OverloadedStrings, ScopedTypeVariables, DeriveGeneric, DeriveAnyClass, MultiWayIf #-}

module Transient.TLS.Auth
  ( Auth, Principal(..), KeyInfo(..), can, sessionTTL
  , memoryAuth, openAuth, createKey, revokeKey, keysOf, isEmptyAuth, openSession, openSessionAs, closeSession, setSessionCookie
  , authenticate, requireScope, login, loginPassword, logout
  , createUser, openSessionPassword, changePassword, sessionsOf, closeSessionOf, closeOtherSessions, SessionInfo(..), minPasswordLength
  , Mailer, setMailer, consoleMailer, sendmailMailer, requestReset, resetPassword
  , setSignUp, signUpOpen, signUp, verifyEmail, validEmail
  , beginTotp, confirmTotp, disableTotp, totpCode
  , setRole, rolesOf, rotateKey, auditEvent, auditLog
  , authManagement, authStart, NewKey(..), NewUser(..), Credentials(..), PasswordChange(..), ResetRequest(..), RoleDef(..), SecondFactor(..), Registration(..), help, helpAuth
  ) where

import           Transient.Internals
import           Transient.Move.Defs
import           Transient.Move
import           Transient.Move.Web
import           Transient.Loggable
import           Data.Aeson                   (ToJSON, FromJSON, Value(..), object, (.=), toJSON)
import qualified Data.Aeson.KeyMap            as KM
import           Data.String                  (fromString)
import           Data.Default
import           Data.Typeable
import           GHC.Generics                 (Generic)

import           Control.Applicative
import           Control.Exception            (evaluate)
import           Control.Monad
import           Control.Monad.IO.Class       (liftIO)
import           Crypto.Hash                  (Digest, SHA256, hash)
import           Crypto.KDF.PBKDF2            (fastPBKDF2_SHA256, Parameters(..))
import           Crypto.MAC.HMAC              (hmac, HMAC)
import           Crypto.Hash                  (SHA1)
import           Data.ByteArray.Encoding      (convertFromBase)
import           Data.Bits                    (shiftL, shiftR, (.&.), (.|.))
import qualified Data.Map.Strict              as M
import           System.Process               (readProcess)
import           Crypto.Random                (getRandomBytes)
import qualified Data.ByteArray               as BA
import           Data.ByteArray.Encoding      (Base(Base16), convertToBase)
import qualified Data.ByteString              as B
import qualified Data.ByteString.Char8        as BC
import qualified Data.ByteString.Lazy.Char8   as BL
import           Data.IORef
import           Data.List                    (find)
import           Data.Maybe
import           Data.Time.Clock.POSIX        (getPOSIXTime)
import           System.Directory             (doesFileExist, renameFile)

-- | How long a browser session lasts, in seconds
sessionTTL :: Integer
sessionTTL = 12 * 3600

-- | Who is calling and what it can do. It is in the state of the computation after 'authenticate'
data Principal = Principal { owner :: String, scopes :: [String] } deriving (Show, Read, Eq)

-- | The principal has that scope (@"*"@ is all of them)
can :: Principal -> String -> Bool
can (Principal _ sc) scope = "*" `elem` sc || scope `elem` sc

-- | What can be seen of a key: never its secret
data KeyInfo = KeyInfo
  { keyId :: String, keyOwner :: String, keyScopes :: [String], keyExpires :: Maybe Integer, keyRevoked :: Bool
  , keyLastUsed :: Maybe Integer }
  deriving (Show, Read, Eq, Generic, ToJSON)

data Db = Db { dbKeys :: [(KeyInfo, String)]                 -- the key and the hash of its secret
             , dbSessions :: [(String, Principal, Integer)]  -- the hash of the token, who, and when it ends
             , dbUsers :: [User]
             , dbResets :: [(String, String, Integer)]       -- the hash of a reset code, the email and when it ends
             , dbRoles :: [(String, [String])]               -- a role and its scopes; a user or key has them with @role:name@
             , dbAudit :: [(Integer, String, String)]        -- the last events: time, who and what
             , dbPending :: [(String, String, String, Integer)] -- sign-ups to confirm: hash of the code, email, hash of the password, when it ends
             } deriving (Show, Read)

-- | A user: the email, the hash of the password ('hashPassword'), the scopes and the second factor if any: the secret in
-- hexadecimal, if it is confirmed, and the last time step that was used (a code is not valid twice)
data User = User { uEmail :: String, uHash :: String, uScopes :: [String], uTotp :: Maybe (String, Bool, Integer) }
  deriving (Show, Read)

emptyDb :: Db
emptyDb = Db [] [] [] [] [] [] []

-- | How a message is sent: to, subject and text. See 'setMailer'
type Mailer = String -> String -> String -> IO ()

-- | What the program sets: how messages are sent, and whether anybody can sign up (with which scopes)
data Config = Config { cfgMailer :: Maybe Mailer, cfgSignUp :: Maybe [String] }

-- | The keys, the sessions and the users. The failed attempts of login are only in memory: email, how many in a row, and
-- the time until which the email is locked
data Auth = Auth (Maybe FilePath) (IORef Db) (IORef (M.Map String (Int, Integer))) (IORef Config)

now :: IO Integer
now = floor <$> getPOSIXTime

randomHex :: Int -> IO String
randomHex n = do
  b <- getRandomBytes n :: IO B.ByteString
  return $ BC.unpack (convertToBase Base16 b)

sha256 :: String -> String
sha256 s = show (hash (BC.pack s) :: Digest SHA256)

same :: String -> String -> Bool
same a b = BA.constEq (BC.pack a) (BC.pack b)

-- | A store that is lost when the process ends
memoryAuth :: IO Auth
memoryAuth = Auth Nothing <$> newIORef emptyDb <*> newIORef M.empty <*> newIORef (Config Nothing Nothing)

-- | A store kept in a file, which is read if it exists and written after every change
openAuth :: FilePath -> IO Auth
openAuth path = do
  exists <- doesFileExist path
  db <- if exists then readFile path >>= \s -> evaluate (length s) >> return (read s) else return emptyDb
  Auth (Just path) <$> newIORef db <*> newIORef M.empty <*> newIORef (Config Nothing Nothing)

change :: Auth -> (Integer -> Db -> (Db, r)) -> IO r
change (Auth mpath ref _ _) f = do
  t <- now
  (db, r) <- atomicModifyIORef' ref $ \db ->
               let (db', r) = f t db{dbSessions = [s | s@(_, _, e) <- dbSessions db, e > t], dbResets = [r | r@(_, _, e) <- dbResets db, e > t], dbPending = [r | r@(_, _, _, e) <- dbPending db, e > t]} in (db', (db', r))
  forM_ mpath $ \path -> do
    writeFile (path ++ ".tmp") (show db)
    renameFile (path ++ ".tmp") path
  return r

-- | A new API key of an owner; the result is the key to give to the owner, and it is not stored
createKey :: Auth -> String -> [String] -> Maybe Integer -> IO String
createKey auth who sc ttl = do
  (i, secret) <- (,) <$> randomHex 8 <*> randomHex 32
  change auth $ \t db ->
    let info = KeyInfo i who sc ((t +) <$> ttl) False Nothing
    in (db{dbKeys = (info, sha256 secret) : dbKeys db}, ())
  return $ "cc_" ++ i ++ "_" ++ secret

-- | The key stops working. False if there is no such key
revokeKey :: Auth -> String -> IO Bool
revokeKey auth i = change auth $ \_ db ->
  ( db{dbKeys = [(if keyId k == i then k{keyRevoked = True} else k, h) | (k, h) <- dbKeys db]}
  , any ((== i) . keyId . fst) (dbKeys db) )

-- | The keys of an owner, also the revoked ones
keysOf :: Auth -> String -> IO [KeyInfo]
keysOf (Auth _ ref _ _) who = do
  db <- readIORef ref
  return [k | (k, _) <- dbKeys db, keyOwner k == who]

-- | A fresh store has no keys: the first one has to be made by the program at start (from the command line, for example)
isEmptyAuth :: Auth -> IO Bool
isEmptyAuth (Auth _ ref _ _) = (\db -> null (dbKeys db) && null (dbUsers db)) <$> readIORef ref

checkKey :: Auth -> String -> IO (Maybe Principal)
checkKey auth@(Auth _ ref _ _) token = case splitOn3 token of
  Just ("cc", i, secret) -> do
    db <- readIORef ref
    t <- now
    let found = do
          (k, h) <- find ((== i) . keyId . fst) (dbKeys db)
          guard $ same h (sha256 secret) && not (keyRevoked k) && maybe True (> t) (keyExpires k)
          return k
    -- the last use is written at most once a minute: a key that is used all the time would write the file in every call
    forM_ found $ \k -> when (maybe True (< t - 60) (keyLastUsed k)) $
      change auth $ \_ d -> (d{dbKeys = [(if keyId k' == i then k'{keyLastUsed = Just t} else k', h) | (k', h) <- dbKeys d]}, ())
    return $ (\k -> Principal (keyOwner k) (expandScopes db (keyScopes k))) <$> found
  _ -> return Nothing
  where
  splitOn3 s = case break (== '_') s of
    (a, '_' : r) -> case break (== '_') r of
      (b, '_' : c) -> Just (a, b, c)
      _ -> Nothing
    _ -> Nothing

-- | A new key for the owner, with the same scopes and expiration. The old one stops working after the grace time (in
-- seconds), so that the programs that use it have time to change. Nothing if there is no such key or it is revoked
rotateKey :: Auth -> String -> Integer -> IO (Maybe String)
rotateKey auth@(Auth _ ref _ _) i grace = do
  db <- readIORef ref
  t <- now
  case find ((== i) . keyId) (map fst (dbKeys db)) of
    Just k | not (keyRevoked k) -> do
      new <- createKey auth (keyOwner k) (keyScopes k) ((subtract t) <$> keyExpires k)
      change auth $ \_ d -> (d{dbKeys = [(if keyId k' == i then k'{keyExpires = Just (maybe (t + grace) (min (t + grace)) (keyExpires k'))} else k', h) | (k', h) <- dbKeys d]}, ())
      return $ Just new
    _ -> return Nothing

-- Roles and audit ---------------------------------------------------------------------------------------------------------

-- | A role is a name for a list of scopes. A user or a key that has the scope @role:name@ has them. An empty list removes the
-- role. A session keeps the scopes that it had when it was opened
setRole :: Auth -> String -> [String] -> IO ()
setRole auth name sc = change auth $ \_ db ->
  (db{dbRoles = [r | r@(n, _) <- dbRoles db, n /= name] ++ [(name, sc) | not (null sc)]}, ())

rolesOf :: Auth -> IO [(String, [String])]
rolesOf (Auth _ ref _ _) = dbRoles <$> readIORef ref

expandScopes :: Db -> [String] -> [String]
expandScopes db = concatMap $ \s -> case stripPrefix' "role:" s of
  Just name -> fromMaybe [] (lookup name (dbRoles db))
  Nothing -> [s]
  where stripPrefix' p x = if take (length p) x == p then Just (drop (length p) x) else Nothing

-- | The last 500 events are kept: login, change of password, keys, users, roles...
auditEvent :: Auth -> String -> String -> IO ()
auditEvent auth who what = change auth $ \t db -> (db{dbAudit = take 500 ((t, who, what) : dbAudit db)}, ())

-- | The events, the last first
auditLog :: Auth -> IO [(Integer, String, String)]
auditLog (Auth _ ref _ _) = dbAudit <$> readIORef ref

-- | Exchanges an API key for the token of a session
openSession :: Auth -> String -> IO (Maybe (String, Principal))
openSession auth key = checkKey auth key >>= \mp -> case mp of
  Nothing -> return Nothing
  Just p -> do
    token <- openSessionAs auth p
    auditEvent auth (owner p) "login with key"
    return $ Just (token, p)

-- | The token of a new session of a principal that has been proved by other means (a wallet, "Transient.TLS.CIP30")
openSessionAs :: Auth -> Principal -> IO String
openSessionAs auth p = do
  token <- randomHex 32
  change auth $ \t db -> (db{dbSessions = (sha256 token, p, t + sessionTTL) : dbSessions db}, ())
  return token


-- Passwords ---------------------------------------------------------------------------------------------------------------

-- | The shortest password that is accepted
minPasswordLength :: Int
minPasswordLength = 10

pbkdf2Iterations :: Int
pbkdf2Iterations = 600000

-- | @pbkdf2-sha256$iterations$salt$hash@, in hexadecimal. A slow hash with a salt, since a password has little entropy
hashPassword :: String -> IO String
hashPassword password = do
  salt <- randomHex 16
  return $ passwordHash pbkdf2Iterations salt password

passwordHash :: Int -> String -> String -> String
passwordHash iterations salt password =
  "pbkdf2-sha256$" ++ show iterations ++ "$" ++ salt ++ "$" ++ BC.unpack (convertToBase Base16 derived)
  where
  derived = fastPBKDF2_SHA256 (Parameters iterations 32) (BC.pack password) (BC.pack salt) :: B.ByteString

-- | Is the password the one of the stored hash?
verifyPassword :: String -> String -> Bool
verifyPassword stored password = case splitOn '$' stored of
  ["pbkdf2-sha256", it, salt, _] -> same stored (passwordHash (read it) salt password)
  _ -> False
  where
  splitOn c str = case break (== c) str of
    (a, _ : r) -> a : splitOn c r
    (a, _) -> [a]

-- | A user with a password. False if the email is already there or the password is too short
createUser :: Auth -> String -> String -> [String] -> IO Bool
createUser auth email password sc
  | length password < minPasswordLength = return False
  | otherwise = do
      h <- hashPassword password
      change auth $ \_ db ->
        if any ((== email) . uEmail) (dbUsers db)
          then (db, False)
          else (db{dbUsers = User email h sc Nothing : dbUsers db}, True)

-- | The failed attempts of login of an email: after 5 in a row it is locked 30 seconds, and the time doubles with each
-- one more, up to 15 minutes. While it is locked, the password is not even looked at
attempt :: Auth -> String -> IO a -> (a -> Bool) -> IO (Maybe a)
attempt auth@(Auth _ _ failures _) email action ok = do
  t <- now
  locked <- atomicModifyIORef' failures $ \m ->
    let m' = M.filter (\(_, until') -> until' > t - 3600) m
    in (m', maybe False (\(_, until') -> until' > t) (M.lookup email m'))
  if locked then return Nothing else do
    r <- action
    atomicModifyIORef' failures $ \m ->
      if ok r
        then (M.delete email m, ())
        else let n = maybe 1 ((+ 1) . fst) (M.lookup email m)
                 wait = if n < 5 then 0 else min 900 (30 * 2 ^ (n - 5))
             in (M.insert email (n, t + wait) m, ())
    unless (ok r) $ auditEvent auth email "login failed"
    return $ if ok r then Just r else Nothing

-- | Checks the password of an email. The hash is always computed, also for an email that does not exist, so that the time
-- does not tell which emails are users. If the user has a second factor and a code is given, the code is also checked
checkPassword :: Auth -> String -> String -> Maybe String -> IO (Maybe Principal)
checkPassword auth@(Auth _ ref _ _) email password mcode = do
  r <- attempt auth email check isJust
  return $ join r
  where
  check = do
    db <- readIORef ref
    t <- now
    let user = find ((== email) . uEmail) (dbUsers db)
        dummy = "pbkdf2-sha256$" ++ show pbkdf2Iterations ++ "$00$00"
        good = verifyPassword (maybe dummy uHash user) password
    case user of
      Just u | good -> do
        second <- case (uTotp u, mcode) of
          (Just (secret, True, lastStep), Just code) -> case totpStep secret t code of
            Just step | step > lastStep -> do
              change auth $ \_ d -> (d{dbUsers = [if uEmail x == email then x{uTotp = Just (secret, True, step)} else x | x <- dbUsers d]}, ())
              return True
            _ -> return False
          _ -> return True
        return $ if second then Just (Principal email (expandScopes db (uScopes u))) else Nothing
      _ -> return Nothing

-- | Login with email and password (and the code of the second factor, if the user has one): the token of a new session
openSessionPassword :: Auth -> String -> String -> String -> IO (Maybe (String, Principal))
openSessionPassword auth email password code = checkPassword auth email password (Just code) >>= \mp -> case mp of
  Nothing -> return Nothing
  Just p -> do
    token <- openSessionAs auth p
    auditEvent auth email "login with password"
    return $ Just (token, p)

-- | Changes the password if the current one is right, and closes the sessions of the user except the one of that token. False
-- if the current password is wrong or the new one is too short
changePassword :: Auth -> String -> String -> String -> Maybe String -> IO Bool
changePassword auth email old new keep
  | length new < minPasswordLength = return False
  | otherwise = checkPassword auth email old Nothing >>= \mp -> case mp of
      Nothing -> return False
      Just _ -> do
        h <- hashPassword new
        change auth $ \t db ->
          ( (audit t email "password changed" db)
              { dbUsers = [if uEmail u == email then u{uHash = h} else u | u <- dbUsers db]
              , dbSessions = [s | s@(sh, Principal o _, _) <- dbSessions db, o /= email || Just sh == fmap sha256 keep] }
          , True )

audit :: Integer -> String -> String -> Db -> Db
audit t who what db = db{dbAudit = take 500 ((t, who, what) : dbAudit db)}

-- Reset of the password by mail -------------------------------------------------------------------------------------------

-- | How long a reset code is valid, in seconds
resetTTL :: Integer
resetTTL = 1800

-- | The way that the messages are sent. Without it, the reset of passwords does not work
setMailer :: Auth -> Mailer -> IO ()
setMailer (Auth _ _ _ c) mailer = modifyIORef c (\x -> x{cfgMailer = Just mailer})

-- | Writes the message to the standard output, to try it without a mail server
consoleMailer :: Mailer
consoleMailer to subject body = putStrLn $ "MAIL to " ++ to ++ ": " ++ subject ++ "\n" ++ body

-- | Sends with the program @sendmail@ of the system (postfix, msmtp and others provide it), from that address
sendmailMailer :: String -> Mailer
sendmailMailer from to subject body
  | any (`elem` ("\r\n" :: String)) (from ++ to ++ subject) = ioError (userError "a line break in an address or subject of a mail")
  | otherwise = void $ readProcess "sendmail" ["-t"] $ unlines ["From: " ++ from, "To: " ++ to, "Subject: " ++ subject, "", body]

-- | Sends a reset code to the email, if it is a user. It never tells whether it is, and the same email gets one a minute at most
requestReset :: Auth -> String -> IO ()
requestReset auth@(Auth _ ref _ mref) email = do
  mailer <- cfgMailer <$> readIORef mref
  db <- readIORef ref
  t <- now
  let isUser = any ((== email) . uEmail) (dbUsers db)
      recent = any (\(_, e, x) -> e == email && x > t + resetTTL - 60) (dbResets db)
  case mailer of
    Just mail | isUser && not recent -> do
      code <- randomHex 32
      change auth $ \t' d -> (audit t' email "password reset requested" d{dbResets = (sha256 code, email, t' + resetTTL) : dbResets d}, ())
      mail email "Password reset" $ "Your code to set a new password (valid " ++ show (resetTTL `div` 60) ++ " minutes):\n\n" ++ code
        ++ "\n\nIf you did not ask for it, ignore this message."
    _ -> return ()

-- | Sets a new password with the code of 'requestReset'. The code is used once, and all the sessions of the user end
resetPassword :: Auth -> String -> String -> IO Bool
resetPassword auth code new
  | length new < minPasswordLength = return False
  | otherwise = do
      h <- hashPassword new
      change auth $ \t db -> case [e | (c, e, x) <- dbResets db, same c (sha256 code), x > t] of
        (email : _) ->
          ( (audit t email "password reset" db)
              { dbUsers = [if uEmail u == email then u{uHash = h} else u | u <- dbUsers db]
              , dbResets = [r | r@(c, _, _) <- dbResets db, not (same c (sha256 code))]
              , dbSessions = [s | s@(_, Principal o _, _) <- dbSessions db, o /= email] }
          , True )
        [] -> (db, False)


-- Sign-up ------------------------------------------------------------------------------------------------------------------

-- | Opens the sign-up: anybody can ask for an account with an email and a password, and gets it when he proves that the email is
-- his with a code that is sent to it. The new users have these scopes. It is closed until the program calls this, and it also
-- needs 'setMailer'
setSignUp :: Auth -> [String] -> IO ()
setSignUp (Auth _ _ _ c) sc = modifyIORef c (\x -> x{cfgSignUp = Just sc})

signUpOpen :: Auth -> IO Bool
signUpOpen (Auth _ _ _ c) = (\x -> isJust (cfgMailer x) && isJust (cfgSignUp x)) <$> readIORef c

-- | Asks for an account. Nothing is made until 'verifyEmail': the email, the hash of the password and the hash of a code are kept
-- for 30 minutes, and the code is sent to the email. It never tells whether the email is already a user. The same email gets a
-- code a minute at most, and no more than 200 sign-ups wait at the same time (each one costs the hash of a password)
signUp :: Auth -> String -> String -> IO ()
signUp auth@(Auth _ ref _ cfg) email password = do
  c <- readIORef cfg
  db <- readIORef ref
  t <- now
  case (cfgMailer c, cfgSignUp c) of
    (Just mail, Just _)
      | length password >= minPasswordLength && validEmail email
      , not (any ((== email) . uEmail) (dbUsers db))
      , not (any (\(_, e, _, x) -> e == email && x > t + resetTTL - 60) (dbPending db))
      , length (dbPending db) < 200 -> do
          code <- randomHex 32
          h <- hashPassword password
          change auth $ \t' d ->
            ( (audit t' email "sign-up requested" d){dbPending = (sha256 code, email, h, t' + resetTTL) : [p | p@(_, e, _, _) <- dbPending d, e /= email]}, () )
          mail email "Confirm your email" $ "Your code to confirm this email and finish the sign-up (valid " ++ show (resetTTL `div` 60)
            ++ " minutes):\n\n" ++ code ++ "\n\nIf you did not ask for it, ignore this message."
    _ -> return ()

-- | One address, without spaces or line breaks (it goes into the headers of a mail)
validEmail :: String -> Bool
validEmail e = case break (== '@') e of
  (u@(_ : _), '@' : d@(_ : _)) -> '@' `notElem` d && all (\c -> c > ' ' && c /= '\DEL') e && '.' `elem` d && length e <= 254 && not (null u)
  _ -> False

-- | Makes the user of a sign-up with the code that was sent to its email. The code works once
verifyEmail :: Auth -> String -> IO Bool
verifyEmail auth@(Auth _ _ _ cfg) code = do
  c <- readIORef cfg
  case cfgSignUp c of
    Nothing -> return False
    Just sc -> change auth $ \t db -> case [(e, h) | (ch, e, h, x) <- dbPending db, same ch (sha256 code), x > t] of
      ((e, h) : _) | not (any ((== e) . uEmail) (dbUsers db)) ->
        ( (audit t e "account created by sign-up" db)
            { dbUsers = User e h sc Nothing : dbUsers db
            , dbPending = [p | p@(ch, _, _, _) <- dbPending db, not (same ch (sha256 code))] }
        , True )
      _ -> (db, False)

-- Second factor: TOTP (RFC 6238) ------------------------------------------------------------------------------------------

-- | The code of a time step: HMAC-SHA1 of the step with the secret (hexadecimal), 6 digits
totpCode :: String -> Integer -> String
totpCode secretHex step = pad $ show $ (bin `mod` 1000000)
  where
  key = either (const B.empty) id (convertFromBase Base16 (BC.pack secretHex)) :: B.ByteString
  msg = B.pack [fromIntegral (step `shiftR` (8 * k)) | k <- [7, 6 .. 0]]
  mac = BA.convert (hmac key msg :: HMAC SHA1) :: B.ByteString
  off = fromIntegral (B.last mac .&. 15)
  bin = foldl (\a b -> (a `shiftL` 8) .|. fromIntegral b) 0 (B.unpack (B.take 4 (B.drop off mac))) .&. 0x7fffffff :: Integer
  pad x = replicate (6 - length x) '0' ++ x

-- | The time step of the code, if it is the one of the previous, the current or the next period of 30 seconds
totpStep :: String -> Integer -> String -> Maybe Integer
totpStep secret t code = listToMaybe [s | s <- map (+ (t `div` 30)) [-1, 0, 1], same (totpCode secret s) code]

base32 :: B.ByteString -> String
base32 bs = go (concatMap bits (B.unpack bs))
  where
  bits w = [if testBit' w k then '1' else '0' | k <- [7, 6 .. 0]]
  testBit' w k = (w `shiftR` k) .&. 1 == 1
  go [] = []
  go xs = let (c, r) = splitAt 5 xs in ("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567" !! foldl (\a b -> a * 2 + (if b == '1' then 1 else 0)) 0 (take 5 (c ++ repeat '0'))) : go r

-- | A new secret for the second factor of the user, not active until 'confirmTotp'. The result is the secret in base32 for the
-- application of the user (Google Authenticator and others)
beginTotp :: Auth -> String -> IO (Maybe String)
beginTotp auth email = do
  secret <- randomHex 20
  ok <- change auth $ \_ db ->
    if any (\u -> uEmail u == email && maybe True (\(_, active, _) -> not active) (uTotp u)) (dbUsers db)
      then (db{dbUsers = [if uEmail u == email then u{uTotp = Just (secret, False, 0)} else u | u <- dbUsers db]}, True)
      else (db, False)
  return $ if ok then Just (base32 (either (const B.empty) id (convertFromBase Base16 (BC.pack secret)))) else Nothing

-- | Activates the second factor if the code is right, so the user has shown that the application works
confirmTotp :: Auth -> String -> String -> IO Bool
confirmTotp auth email code = do
  t <- now
  change auth $ \_ db -> case [(sec, step) | u <- dbUsers db, uEmail u == email, Just (sec, False, _) <- [uTotp u], Just step <- [totpStep sec t code]] of
    ((sec, step) : _) -> (db{dbUsers = [if uEmail u == email then u{uTotp = Just (sec, True, step)} else u | u <- dbUsers db]}, True)
    [] -> (db, False)

-- | Removes the second factor: it needs the password and a code
disableTotp :: Auth -> String -> String -> String -> IO Bool
disableTotp auth email password code = checkPassword auth email password (Just code) >>= \mp -> case mp of
  Nothing -> return False
  Just _ -> change auth $ \t db -> (audit t email "second factor removed" db{dbUsers = [if uEmail u == email then u{uTotp = Nothing} else u | u <- dbUsers db]}, True)

-- Sessions ----------------------------------------------------------------------------------------------------------------

-- | A session of an owner, by an identifier that is not the token
data SessionInfo = SessionInfo { sessionId :: String, sessionEnds :: Integer } deriving (Show, Read, Eq, Generic, ToJSON)

sessionsOf :: Auth -> String -> IO [SessionInfo]
sessionsOf (Auth _ ref _ _) who = do
  db <- readIORef ref
  return [SessionInfo (take 16 h) e | (h, Principal o _, e) <- dbSessions db, o == who]

-- | Closes a session of the owner by its identifier. False if it is not one of his
closeSessionOf :: Auth -> String -> String -> IO Bool
closeSessionOf auth who i = change auth $ \_ db ->
  ( db{dbSessions = [s | s@(h, Principal o _, _) <- dbSessions db, not (o == who && take 16 h == i)]}
  , any (\(h, Principal o _, _) -> o == who && take 16 h == i) (dbSessions db) )

-- | Closes the sessions of the owner except the one of that token
closeOtherSessions :: Auth -> String -> Maybe String -> IO ()
closeOtherSessions auth who keep = change auth $ \_ db ->
  (db{dbSessions = [s | s@(h, Principal o _, _) <- dbSessions db, o /= who || Just h == fmap sha256 keep]}, ())

-- | The cookie of a session, to send to the browser with the next message
setSessionCookie :: String -> TransIO ()
setSessionCookie token = setCookie "session" (sessionCookie token sessionTTL)

closeSession :: Auth -> String -> IO ()
closeSession auth token = change auth $ \_ db ->
  (db{dbSessions = [s | s@(h, _, _) <- dbSessions db, not (same h (sha256 token))]}, ())

checkSession :: Auth -> String -> IO (Maybe Principal)
checkSession (Auth _ ref _ _) token = do
  db <- readIORef ref
  t <- now
  return $ listToMaybe [p | (h, p, e) <- dbSessions db, same h (sha256 token), e > t]

sessionCookie :: String -> Integer -> BL.ByteString
sessionCookie v maxAge = BL.pack $ v ++ "; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=" ++ show maxAge

-- | Who calls: the API key of the header @Authorization: Bearer@, or else the session of the cookie. The principal is set
-- in the state; if the caller is not known, the computation stops (a branch that ends: 'empty')
authenticate :: Auth -> TransIO Principal
authenticate auth = do
  HTTPHeaders _ headers <- tryState
  mcookie <- getCookie "session"
  mp <- liftIO $ case (lookup "Authorization" headers >>= B.stripPrefix "Bearer ", mcookie) of
          (Just key, _)   -> checkKey auth (BC.unpack key)
          (_, Just token) -> checkSession auth (BC.unpack token)
          _               -> return Nothing
  case mp of
    Nothing -> empty
    Just p  -> setState p >> return p

-- | The principal of 'authenticate' has that scope; if not, the computation stops
requireScope :: String -> TransIO ()
requireScope scope = do
  p <- tryState
  guard $ can p scope

-- | Exchanges an API key for a session cookie for the browser. If the key is not valid, the computation stops
login :: Auth -> String -> TransIO Principal
login auth key = do
  r <- liftIO $ openSession auth key
  case r of
    Nothing -> empty
    Just (token, p) -> setSessionCookie token >> return p

-- | Login with email and password for the browser: the session cookie. If they are not right, or the email is locked by
-- too many failed attempts, the computation stops
loginPassword :: Auth -> String -> String -> String -> TransIO Principal
loginPassword auth email password code = do
  r <- liftIO $ openSessionPassword auth email password code
  case r of
    Nothing -> empty
    Just (token, p) -> setSessionCookie token >> return p

-- | Closes the session of the cookie and removes the cookie from the browser
logout :: Auth -> TransIO ()
logout auth = do
  mcookie <- getCookie "session"
  liftIO $ forM_ mcookie $ closeSession auth . BC.unpack
  setCookie "session" (sessionCookie "" 0)
  delData (Principal "" [])

-- | The body of @createKey@
data NewKey = NewKey { forOwner :: String, withScopes :: String, hours :: Integer }
  deriving (Show, Read, Generic, Default, ToJSON, FromJSON, Typeable)

instance Loggable NewKey where
  serialize = serializeToJSON
  deserialize = deserializeJSON


-- | The body of @loginPassword@
data Credentials = Credentials { email :: String, password :: String, code :: Maybe String }
  deriving (Show, Read, Generic, Default, ToJSON, FromJSON, Typeable)

instance Loggable Credentials where
  serialize = serializeToJSON
  deserialize = deserializeJSON

-- | The body of @resetPassword@: the code that came by mail and the new password
data ResetRequest = ResetRequest { resetCode :: String, resetNewPassword :: String }
  deriving (Show, Read, Generic, Default, ToJSON, FromJSON, Typeable)

instance Loggable ResetRequest where
  serialize = serializeToJSON
  deserialize = deserializeJSON

-- | The body of @signUp@
data Registration = Registration { registerEmail :: String, registerPassword :: String }
  deriving (Show, Read, Generic, Default, ToJSON, FromJSON, Typeable)

instance Loggable Registration where
  serialize = serializeToJSON
  deserialize = deserializeJSON

-- | The body of @disableTotp@
data SecondFactor = SecondFactor { currentPassword :: String, authCode :: String }
  deriving (Show, Read, Generic, Default, ToJSON, FromJSON, Typeable)

instance Loggable SecondFactor where
  serialize = serializeToJSON
  deserialize = deserializeJSON

-- | An event of the audit log, as the console shows it
data AuditEvent = AuditEvent { eventTime :: Integer, eventWho :: String, eventWhat :: String }
  deriving (Show, Generic, ToJSON)

-- | The answer of an operation that can fail: the message of success, or the message of the failure with its HTTP status
answer :: Bool -> String -> String -> Int -> Cloud ()
answer ok good bad status= if ok then moutput good else reply status bad

-- | Answers a message with an HTTP status ('setStatus' before the first byte of the response)
reply :: Int -> String -> Cloud ()
reply status msg= local (setStatus status) >> moutput msg

-- | What the endpoints say about themselves to the HTML console: a title, an explanation, an explanation of each field of
-- the body and of each parameter of the URL. The console shows them next to the fields
help :: String -> String -> [(String, String)] -> [String] -> Value
help title description fields params = object
  [ "title" .= title, "description" .= description
  , "fields" .= object [fromString k .= v | (k, v) <- fields], "params" .= params ]

-- | 'help' for an endpoint that needs a token: the console shows it, and puts the header @Authorization: Bearer@ in its curl. The
-- scope that it needs, if any (the endpoint itself calls 'authenticate' and 'requireScope')
helpAuth :: Maybe String -> String -> String -> [(String, String)] -> [String] -> Value
helpAuth scope title description fields params = case help title description fields params of
  Object o -> Object (KM.insert "auth" (object ["scope" .= scope]) o)
  v -> v

-- | The fields of the console that hold a secret (a password is recognised by its name): the console hides what is typed there
secretly :: [String] -> Value -> Value
secretly names (Object o) = Object (KM.insert "secrets" (toJSON names) o)
secretly _ v = v

-- | The body of @setRole@: the scopes separated by commas; empty removes the role
data RoleDef = RoleDef { roleName :: String, roleScopes :: String }
  deriving (Show, Read, Generic, Default, ToJSON, FromJSON, Typeable)

instance Loggable RoleDef where
  serialize = serializeToJSON
  deserialize = deserializeJSON

-- | The body of @changePassword@
data PasswordChange = PasswordChange { oldPassword :: String, newPassword :: String }
  deriving (Show, Read, Generic, Default, ToJSON, FromJSON, Typeable)

instance Loggable PasswordChange where
  serialize = serializeToJSON
  deserialize = deserializeJSON

-- | The body of @createUser@: scopes are separated by commas
data NewUser = NewUser { userEmail :: String, userPassword :: String, userScopes :: String }
  deriving (Show, Read, Generic, Default, ToJSON, FromJSON, Typeable)

instance Loggable NewUser where
  serialize = serializeToJSON
  deserialize = deserializeJSON


-- | The groups of endpoints of 'authManagement', in the order of use: what the HTML console shows first is what a person needs
-- first. Key of the group, title and explanation
authGroups :: [(String, String, String)]
authGroups =
  [ ("Sign in", "1. Sign in and recover your password", "Start here. A user logs in with email and password; a program logs in with an API key. If you forgot your password, ask for a code by email and use it to set a new one. If you have no account, sign up: a code is sent to your email to prove that it is yours (when the sign-up is closed, an administrator makes the users: 4. Administration).")
  , ("My account", "2. My account", "For a user who is logged in: change the password, see and close your open sessions (other browsers) and protect the account with a second factor (an authenticator application).")
  , ("API keys", "3. API keys", "Keys for programs. Make one, see them, replace one by a new one without stopping the programs that use it, or revoke it. They need the scope 'keys'.")
  , ("Administration", "4. Administration", "Users, roles and the log of events. They need the scopes 'users' and 'audit'.")
  ]

-- | The first endpoint of the HTML console (@/start/S0/u@): the endpoints of 'authManagement' by group in order of use, and then
-- the groups of the program that are named (their key is their title)
authStart :: [String] -> Cloud ()
authStart extra = do
  minput "start" (help "Authentication management" "Users, passwords, API keys and sessions. Each card says what it does and what each field is for." [] []) :: Cloud ()
  -- 'published' ends its branch, so each group goes in an alternative
  foldr (<|>) empty $
    [moutput (help t d [] []) >> published k | (k, t, d) <- authGroups] ++ [moutput (help k "" [] []) >> published k | k <- extra]

-- | The management of API keys as endpoints, published in @General@ so that the HTML console shows them:
-- @login@ (an API key, to get the session cookie), @logout@, @createKey@ ('NewKey'; scopes separated by commas, 0 hours is
-- no expiration; the key is in the response, once), @listKeys@ and @revokeKey@.
--
-- And the users with password, identified by the email: @createUser@ ('NewUser', needs the scope @users@), @loginPassword@
-- ('Credentials'), @changePassword@ ('PasswordChange': needs the current password, and closes the other sessions of the user),
-- @listSessions@ and @closeSession@ (an identifier of @listSessions@, or @others@). After 5 failed logins in a row the
-- email is locked for a time that grows.
--
-- * @signUp@ and @verifyEmail@: anybody asks for an account and proves his email with a code. Closed until 'setSignUp'.
-- * @requestReset@ and @resetPassword@: a code by mail to set a new password. It needs 'setMailer' (without it nothing is sent).
-- * @enableTotp@, @confirmTotp@, @disableTotp@: a second factor with an authenticator application. When it is active,
--   @loginPassword@ needs its code.
-- * @rotateKey@: a new key for the same owner and scopes; the old one works 24 hours more. @listKeys@ shows when each was used.
-- * @setRole@ and @listRoles@ (scope @users@): a name for a list of scopes, given with @role:name@.
-- * @auditLog@ (scope @audit@): the last events.
--
-- The keys need the scope @keys@. A key can only give scopes that the caller has, and only the scope @*@ can make keys for
-- other owners or revoke the keys of others.
authManagement :: Auth -> Cloud ()
authManagement auth = foldr1 (<|>) [publishn True ["General", g] e | (g, e) <- reverse endpoints]
  where
  -- in the order of use; the console lists the published endpoints in the opposite order, hence the 'reverse'
  endpoints =
    [ ("Sign in", loginPasswordE), ("Sign in", signUpE), ("Sign in", verifyEmailE), ("Sign in", requestResetE), ("Sign in", resetPasswordE)
    , ("Sign in", loginE), ("Sign in", logoutE)
    , ("My account", changePasswordE), ("My account", listSessionsE), ("My account", closeSessionE)
    , ("My account", enableTotpE), ("My account", confirmTotpE), ("My account", disableTotpE)
    , ("API keys", createE), ("API keys", listE), ("API keys", rotateE), ("API keys", revokeE)
    , ("Administration", createUserE), ("Administration", setRoleE), ("Administration", listRolesE), ("Administration", auditE) ]

  loginE = do
    POSTData (key :: String) <- minput "login" (secretly ["body"] $ help "Log in with an API key" "Exchanges an API key (the long text that starts with cc_) for a browser session. After this call the server recognises this browser for 12 hours and you do not need to send the key again. The answer is 'logged in' or 'invalid key'." [("body", "The complete API key, exactly as it was shown when it was created.")] [])
    ok <- onAll $ (login auth key >> return True) <|> return False
    answer ok "logged in" "invalid key" 401

  logoutE = do
    POSTData (_ :: String) <- minput "logout" (help "Log out" "Closes the session of this browser and removes its cookie. It needs no data: just press Send." [] [])
    onAll $ logout auth
    moutput ("logged out" :: String)

  createE = do
    POSTData (NewKey who scopeList hs) <- minput "createKey" (helpAuth (Just "keys") "Make an API key" "Makes a key that a program can use in the header 'Authorization: Bearer <key>'. The key appears only in the answer, once: copy it now, because the server keeps just a hash. Needs the scope 'keys'." [("forOwner", "Who the key belongs to: a name or an email. Only an administrator (scope *) can make keys for somebody else."), ("withScopes", "What the key may do, separated by commas, for example: read,keys. You can only give scopes that you have yourself. * means everything and role:<name> adds the scopes of a role."), ("hours", "How long the key lasts, in hours. 0 means that it never expires.")] [])
    withCaller (Just "keys") $ \p -> do
      let sc = words $ map (\c -> if c == ',' then ' ' else c) scopeList
      if (who == owner p || can p "*") && all (can p) sc
        then onAll (liftIO $ createKey auth who sc (if hs == 0 then Nothing else Just (hs * 3600)) <* auditEvent auth (owner p) ("key created for " ++ who)) >>= moutput
        else denied

  listE = do
    POSTData (_ :: String) <- minput "listKeys" (helpAuth (Just "keys") "List my API keys" "Shows the keys that belong to you: id, scopes, expiration, whether it was revoked and when it was last used. The secrets are never shown. Needs the scope 'keys'. It needs no data: just press Send." [] [])
    withCaller (Just "keys") $ \p -> onAll (liftIO $ keysOf auth (owner p)) >>= moutput

  revokeE = do
    i :: String <- minput "revokeKey" (helpAuth (Just "keys") "Revoke an API key" "The key stops working at once. You can revoke your own keys; only an administrator (scope *) can revoke the keys of others. Needs the scope 'keys'." [] ["The id of the key (the 'id' that 'List my API keys' shows), not the key itself."])
    withCaller (Just "keys") $ \p -> do
      mine <- onAll $ liftIO $ map keyId <$> keysOf auth (owner p)
      if i `elem` mine || can p "*"
        then onAll (liftIO $ revokeKey auth i <* auditEvent auth (owner p) ("key revoked " ++ i)) >>= \ok -> answer ok "revoked" "no such key" 404
        else denied

  rotateE = do
    i :: String <- minput "rotateKey" (helpAuth (Just "keys") "Replace an API key by a new one" "Makes a new key with the same owner, scopes and expiration, and shows it once. The old key keeps working for 24 hours, so you have time to change the programs that use it, and then it stops. Needs the scope 'keys'." [] ["The id of the key to replace (the 'id' that 'List my API keys' shows)."])
    withCaller (Just "keys") $ \p -> do
      mine <- onAll $ liftIO $ map keyId <$> keysOf auth (owner p)
      if i `elem` mine || can p "*"
        then onAll (liftIO $ rotateKey auth i (24 * 3600) <* auditEvent auth (owner p) ("key rotated " ++ i))
               >>= maybe (reply 404 "no such key") moutput
        else denied

  loginPasswordE = do
    POSTData (Credentials who pw code) <- minput "loginPassword" (help "Log in with email and password" "Opens a session for a user. After 5 failed attempts in a row the email is blocked for a while (30 seconds, doubling each time up to 15 minutes), even with the right password. The answer is 'logged in' or 'invalid credentials': it is the same if the email does not exist, the password or the code is wrong, or the email is blocked." [("email", "The email of the user."), ("password", "The password of the user."), ("code", "The 6 digits that your authenticator application shows now. Leave it empty if you have not activated the second factor.")] [])
    ok <- onAll $ (loginPassword auth who pw (fromMaybe "" code) >> return True) <|> return False
    answer ok "logged in" "invalid credentials" 401

  changePasswordE = do
    POSTData (PasswordChange old new) <- minput "changePassword" (helpAuth Nothing "Change my password" "Changes the password of the user you are logged in as. Your other sessions (other browsers) are closed; this one stays open." [("oldPassword", "Your current password."), ("newPassword", "The new password: at least 10 characters.")] [])
    withCaller Nothing $ \p -> do
      ok <- onAll $ do
        token <- getCookie "session"
        liftIO $ changePassword auth (owner p) old new (BC.unpack <$> token)
      answer ok "password changed" "wrong password, or the new one has fewer than 10 characters" 400

  createUserE = do
    POSTData (NewUser who pw scopeList) <- minput "createUser" (helpAuth (Just "users") "Make a user" "Makes a user who can log in with email and password. Needs the scope 'users'. You can only give scopes that you have yourself." [("userEmail", "The email of the user. It is the identity of the user and where the codes to recover the password are sent."), ("userPassword", "The first password, at least 10 characters. The user should change it with 'Change my password'."), ("userScopes", "What the user may do, separated by commas, for example: read,keys. role:<name> adds the scopes of a role.")] [])
    withCaller (Just "users") $ \p -> do
      let sc = words $ map (\c -> if c == ',' then ' ' else c) scopeList
      if all (can p) sc
        then onAll (liftIO $ createUser auth who pw sc <* auditEvent auth (owner p) ("user created " ++ who)) >>= \ok -> answer ok "user created" "the user exists, or the password has fewer than 10 characters" 400
        else denied

  listSessionsE = do
    POSTData (_ :: String) <- minput "listSessions" (helpAuth Nothing "List my sessions" "Shows the browsers where you are logged in: an id and when each session ends. Use the id with 'Close one of my sessions'. It needs no data: just press Send." [] [])
    withCaller Nothing $ \p -> onAll (liftIO $ sessionsOf auth (owner p)) >>= moutput

  closeSessionE = do
    i :: String <- minput "closeSession" (helpAuth Nothing "Close one of my sessions" "Logs out another browser of yours. Closing a session of somebody else is not possible." [] ["The id of the session (the 'id' that 'List my sessions' shows), or the word 'others' to close all of them except this one."])
    withCaller Nothing $ \p ->
      if i == "others"
        then onAll (getCookie "session" >>= \t -> liftIO $ closeOtherSessions auth (owner p) (BC.unpack <$> t)) >> moutput ("closed" :: String)
        else onAll (liftIO $ closeSessionOf auth (owner p) i) >>= \ok -> answer ok "closed" "no such session" 404

  signUpE = do
    POSTData (Registration who pw) <- minput "signUp" (help "Sign up: make an account" "Asks for an account. A message with a code is sent to the email; the account is made when you send that code to verifyEmail, so nobody can sign up with an email that is not his. The answer is always the same, so it does not reveal which emails already have an account. A code can be asked once a minute for the same email." [("registerEmail", "Your email. The code is sent to it and it will be your user name."), ("registerPassword", "The password you choose: at least 10 characters.")] [])
    open <- onAll $ liftIO $ signUpOpen auth
    -- what is wrong with the data is said; what depends on the accounts that exist is not
    if | not open -> reply 403 "sign-up is closed: ask an administrator for an account"
       | not (validEmail who) -> reply 400 "that does not look like an email address"
       | length pw < minPasswordLength -> reply 400 ("the password needs at least " ++ show minPasswordLength ++ " characters")
       | otherwise -> onAll (liftIO $ signUp auth who pw) >> moutput ("if the email can be used, a message with a code has been sent to it: use the code in 'Sign up: confirm the email'" :: String)

  verifyEmailE = do
    code' :: String <- minput "verifyEmail" (help "Sign up: confirm the email" "Finishes the sign-up: the account is made and you can log in with the email and the password you chose. A code works once, for 30 minutes." [] ["The code of the message that 'Sign up: make an account' sent to your email."])
    ok <- onAll $ liftIO $ verifyEmail auth code'
    answer ok "account created: now you can log in with 'Log in with email and password'" "invalid or expired code" 400

  requestResetE = do
    who :: String <- minput "requestReset" (help "I forgot my password" "Starts the recovery of a password. If the email belongs to a user, a message with a code is sent to it (the code lasts 30 minutes, and only one message a minute is sent). The answer is always the same, so nobody can find out which emails are users. Then use 'Set a new password with the code of the message' with the code." [] ["The email of the user who forgot the password."])
    onAll $ liftIO $ requestReset auth who
    moutput ("if the email belongs to a user, a message has been sent" :: String)

  resetPasswordE = do
    POSTData (ResetRequest c new) <- minput "resetPassword" (help "Set a new password with the code of the message" "Sets the password of the user to whom the code was sent. A code works once. All the sessions of that user are closed." [("resetCode", "The code of the message that 'I forgot my password' sent."), ("resetNewPassword", "The new password: at least 10 characters.")] [])
    ok <- onAll $ liftIO $ resetPassword auth c new
    answer ok "password changed" "invalid or expired code, or the new password has fewer than 10 characters" 400

  enableTotpE = do
    POSTData (_ :: String) <- minput "enableTotp" (helpAuth Nothing "Activate the second factor (step 1)" "Starts the second factor with an authenticator application (Google Authenticator, Aegis, Authy...). The answer is a secret: type it in the application, or open the otpauth link. The second factor is not active until you confirm it with 'Activate the second factor (step 2)'. It needs no data: just press Send." [] [])
    withCaller Nothing $ \p -> onAll (liftIO $ beginTotp auth (owner p)) >>= \r -> case r of
      Nothing -> reply 400 "not possible: you are not a user, or you have it already"
      Just secret -> moutput $ "secret (base32): " ++ secret ++ "\notpauth://totp/" ++ owner p ++ "?secret=" ++ secret

  confirmTotpE = do
    code' :: String <- minput "confirmTotp" (helpAuth Nothing "Activate the second factor (step 2)" "Proves that the application works and activates the second factor. From now on loginPassword asks for a code." [] ["The 6 digits that your authenticator application shows now."])
    withCaller Nothing $ \p -> onAll (liftIO $ confirmTotp auth (owner p) code' >>= \ok -> ok <$ when ok (auditEvent auth (owner p) "second factor confirmed"))
      >>= \ok -> answer ok "second factor active" "wrong code" 400

  disableTotpE = do
    POSTData (SecondFactor pw code') <- minput "disableTotp" (helpAuth Nothing "Remove the second factor" "Removes the second factor of the user you are logged in as. It needs the password and a current code, so a stolen session cannot remove it." [("currentPassword", "Your password."), ("authCode", "The 6 digits that your authenticator application shows now.")] [])
    withCaller Nothing $ \p -> onAll (liftIO $ disableTotp auth (owner p) pw code')
      >>= \ok -> answer ok "second factor removed" "wrong password or code" 401

  setRoleE = do
    POSTData (RoleDef name scopeList) <- minput "setRole" (helpAuth (Just "users") "Define a role" "A role is a name for a list of scopes. A user or a key that has the scope role:<name> has all of them. Sessions that are already open keep the scopes they had. Needs the scope 'users'. You can only put scopes that you have yourself." [("roleName", "The name of the role, for example: editor. If it exists, it is replaced."), ("roleScopes", "The scopes of the role, separated by commas. Leave it empty to remove the role.")] [])
    withCaller (Just "users") $ \p -> do
      let sc = words $ map (\c -> if c == ',' then ' ' else c) scopeList
      if all (can p) sc
        then onAll (liftIO $ setRole auth name sc <* auditEvent auth (owner p) ("role " ++ name ++ ": " ++ unwords sc)) >> moutput ("ok" :: String)
        else denied

  listRolesE = do
    POSTData (_ :: String) <- minput "listRoles" (helpAuth (Just "users") "List the roles" "Shows each role with its scopes. Needs the scope 'users'. It needs no data: just press Send." [] [])
    withCaller (Just "users") $ \_ -> onAll (liftIO $ M.fromList <$> rolesOf auth) >>= moutput

  auditE = do
    POSTData (_ :: String) <- minput "auditLog" (helpAuth (Just "audit") "Last events" "Shows the last 100 events, the newest first: logins and failed logins, changes and resets of passwords, keys, users and roles that were made or changed, and who did it. Needs the scope 'audit'. It needs no data: just press Send." [] [])
    withCaller (Just "audit") $ \_ -> onAll (liftIO $ map (\(t, w, e) -> AuditEvent t w e) . take 100 <$> auditLog auth) >>= moutput

  -- the caller is known and has the scope; if not, the response says so (a stopped branch would leave the browser waiting)
  withCaller scope k = do
    mp <- onAll $ (Just <$> (authenticate auth <* mapM_ requireScope scope)) <|> return Nothing
    maybe unauthorized k mp

  unauthorized = reply 401 "unauthorized"
  denied = reply 403 "denied"

