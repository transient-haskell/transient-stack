{-# LANGUAGE OverloadedStrings #-}
-- API keys and sessions (Transient.TLS.Auth). Prints OK or the first failure; exit code 1 if something fails.
import Transient.Internals
import Transient.Move.Defs
import Transient.TLS.Auth
import qualified Data.ByteString.Char8 as B
import Control.Monad
import Data.CaseInsensitive (mk)
import System.Directory
import System.Exit
import Data.IORef

-- the owner that the headers authenticate, if any
who :: Auth -> [(B.ByteString, B.ByteString)] -> IO (Maybe String)
who auth hs = do
  (r, _) <- runTransient $ do
    setState $ HTTPHeaders (mempty, mempty, mempty) [(mk k, v) | (k, v) <- hs]
    owner <$> authenticate auth
  return r

check :: String -> Bool -> IO ()
check name ok = unless ok $ putStrLn ("FAIL: " ++ name) >> exitFailure

main :: IO ()
main = do
  auth <- memoryAuth
  key <- createKey auth "alice" ["read"] Nothing
  r1 <- who auth [("Authorization", "Bearer " <> B.pack key)]
  check "bearer" (r1 == Just "alice")
  r2 <- who auth [("Authorization", "Bearer " <> B.pack key <> "0")]
  check "wrong key" (r2 == Nothing)
  r3 <- who auth []
  check "no credentials" (r3 == Nothing)

  Just (token, p) <- openSession auth key
  check "session principal" (owner p == "alice")
  r4 <- who auth [("Cookie", "session=" <> B.pack token)]
  check "cookie" (r4 == Just "alice")
  r4b <- who auth [("Cookie", "x=1; session=" <> B.pack token <> "; y=2")]
  check "cookie among others" (r4b == Just "alice")
  closeSession auth token
  r5 <- who auth [("Cookie", "session=" <> B.pack token)]
  check "closed session" (r5 == Nothing)

  ok <- revokeKey auth (takeWhile (/= '_') (drop 3 key))
  r6 <- who auth [("Authorization", "Bearer " <> B.pack key)]
  check "revoked" (ok && r6 == Nothing)
  expired <- createKey auth "bob" ["*"] (Just 0)
  r7 <- who auth [("Authorization", "Bearer " <> B.pack expired)]
  check "expired" (r7 == Nothing)

  let path = "/tmp/transient-auth-test.db"
  doesFileExist path >>= \e -> when e (removeFile path)
  a1 <- openAuth path
  k <- createKey a1 "carol" ["*"] Nothing
  a2 <- openAuth path
  r8 <- who a2 [("Authorization", "Bearer " <> B.pack k)]
  check "survives restart" (r8 == Just "carol")
  stored <- readFile path
  check "secret not stored" (not (drop (length k - 64) k `isIn` stored))
  removeFile path

  -- passwords
  pa <- memoryAuth
  short <- createUser pa "ana@x.org" "short" ["read"]
  check "short password refused" (not short)
  created <- createUser pa "ana@x.org" "correct horse battery" ["read"]
  again <- createUser pa "ana@x.org" "another password" ["read"]
  check "user created once" (created && not again)
  Just (tok1, p1) <- openSessionPassword pa "ana@x.org" "correct horse battery" ""
  check "login with password" (owner p1 == "ana@x.org" && scopes p1 == ["read"])
  Just (tok2, _) <- openSessionPassword pa "ana@x.org" "correct horse battery" ""
  nobody <- openSessionPassword pa "nobody@x.org" "correct horse battery" ""
  check "unknown email" (null nobody)
  ss <- sessionsOf pa "ana@x.org"
  check "two sessions" (length ss == 2)
  wrongOld <- changePassword pa "ana@x.org" "bad password!!" "a new password 1" (Just tok1)
  tooShort <- changePassword pa "ana@x.org" "correct horse battery" "tiny" (Just tok1)
  check "change needs the current password and a long one" (not wrongOld && not tooShort)
  ok <- changePassword pa "ana@x.org" "correct horse battery" "a new password 1" (Just tok1)
  check "password changed" ok
  rs <- who pa [("Cookie", "session=" <> B.pack tok1)]
  rs2 <- who pa [("Cookie", "session=" <> B.pack tok2)]
  check "only the current session survives" (rs == Just "ana@x.org" && rs2 == Nothing)
  old <- openSessionPassword pa "ana@x.org" "correct horse battery" ""
  new <- openSessionPassword pa "ana@x.org" "a new password 1" ""
  check "the old password does not work and the new one does" (null old && not (null new))
  [s1] <- take 1 <$> sessionsOf pa "ana@x.org"
  closed <- closeSessionOf pa "ana@x.org" (sessionId s1)
  notMine <- closeSessionOf pa "other@x.org" (sessionId s1)
  check "close a session of the owner only" (closed && not notMine)

  -- 5 failures in a row lock the email, also for the right password
  la <- memoryAuth
  _ <- createUser la "bob@x.org" "correct horse battery" []
  replicateM_ 5 $ openSessionPassword la "bob@x.org" "wrong password!!" ""
  locked <- openSessionPassword la "bob@x.org" "correct horse battery" ""
  check "locked after 5 failures" (null locked)

  -- reset by mail
  ra <- memoryAuth
  _ <- createUser ra "eva@x.org" "correct horse battery" []
  inbox <- newIORef []
  requestReset ra "eva@x.org"                        -- no mailer: nothing is sent
  setMailer ra (\to _ body -> modifyIORef inbox ((to, body) :))
  requestReset ra "nobody@x.org"
  requestReset ra "eva@x.org"
  requestReset ra "eva@x.org"                        -- not again within a minute
  mails <- readIORef inbox
  check "one mail, only to a user" (map fst mails == ["eva@x.org"])
  let code' = lines (snd (head mails)) !! 2
  Just (tokR, _) <- openSessionPassword ra "eva@x.org" "correct horse battery" ""
  badReset <- resetPassword ra "not the code" "a brand new password"
  shortReset <- resetPassword ra code' "tiny"
  check "wrong code and short password refused" (not badReset && not shortReset)
  okReset <- resetPassword ra code' "a brand new password"
  againReset <- resetPassword ra code' "another brand new one"
  check "reset once" (okReset && not againReset)
  rr <- who ra [("Cookie", "session=" <> B.pack tokR)]
  check "reset closes the sessions" (rr == Nothing)
  n1 <- openSessionPassword ra "eva@x.org" "a brand new password" ""
  check "new password after reset" (not (null n1))

  -- second factor (RFC 6238: the secret 12345678901234567890 at 59 seconds gives 287082)
  check "totp vector" (totpCode "3132333435363738393031323334353637383930" 1 == "287082")
  ta <- memoryAuth
  _ <- createUser ta "tom@x.org" "correct horse battery" []
  Just _ <- beginTotp ta "tom@x.org"
  pending <- openSessionPassword ta "tom@x.org" "correct horse battery" ""
  check "not active until confirmed" (not (null pending))
  badConfirm <- confirmTotp ta "tom@x.org" "000000"
  check "wrong code does not confirm" (not badConfirm)

  -- roles, rotation, audit
  xa <- memoryAuth
  setRole xa "reader" ["read", "list"]
  k1 <- createKey xa "dan" ["role:reader", "extra"] Nothing
  rk <- who xa [("Authorization", "Bearer " <> B.pack k1)]
  check "key with a role" (rk == Just "dan")
  Just k2 <- rotateKey xa (takeWhile (/= '_') (drop 3 k1)) 3600
  r1' <- who xa [("Authorization", "Bearer " <> B.pack k1)]
  r2' <- who xa [("Authorization", "Bearer " <> B.pack k2)]
  check "both keys work during the grace time" (r1' == Just "dan" && r2' == Just "dan")
  ks <- keysOf xa "dan"
  check "two keys, the first used" (length ks == 2 && any ((/= Nothing) . keyLastUsed) ks)
  Just kx <- rotateKey xa (takeWhile (/= '_') (drop 3 k2)) 0
  r3' <- who xa [("Authorization", "Bearer " <> B.pack k2)]
  check "grace 0 ends at once" (r3' == Nothing)
  auditEvent xa "dan" "something"
  ev <- auditLog xa
  check "audit" (any (\(_, w, what) -> w == "dan" && what == "something") ev)

  -- sign-up with the verification of the email
  sa <- memoryAuth
  inbox2 <- newIORef []
  setMailer sa (\to _ body -> modifyIORef inbox2 ((to, body) :))
  signUp sa "new@x.org" "correct horse battery"
  closed <- null <$> readIORef inbox2
  setSignUp sa ["read"]
  signUp sa "new@x.org" "short"
  signUp sa "bad address@x.org" "correct horse battery"
  signUp sa "new@x.org\nBcc: other@x.org" "correct horse battery"
  nothingSent <- null <$> readIORef inbox2
  check "closed, short password and bad addresses send nothing" (closed && nothingSent)
  signUp sa "new@x.org" "correct horse battery"
  signUp sa "new@x.org" "correct horse battery"      -- not again within a minute
  ms <- readIORef inbox2
  check "one code" (map fst ms == ["new@x.org"])
  let vcode = lines (snd (head ms)) !! 2
  early <- openSessionPassword sa "new@x.org" "correct horse battery" ""
  check "no account before the code" (null early)
  badCode <- verifyEmail sa "not the code"
  okCode <- verifyEmail sa vcode
  again2 <- verifyEmail sa vcode
  check "code works once" (not badCode && okCode && not again2)
  Just (_, pn) <- openSessionPassword sa "new@x.org" "correct horse battery" ""
  check "new user with the scopes of the sign-up" (scopes pn == ["read"])
  signUp sa "new@x.org" "correct horse battery"
  ms2 <- readIORef inbox2
  check "no code for an email that is a user" (length ms2 == 1)
  putStrLn "OK"
  where isIn n h = any (\i -> take (length n) (drop i h) == n) [0 .. length h]
