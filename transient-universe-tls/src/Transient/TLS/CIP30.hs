-----------------------------------------------------------------------------
--
-- Module      :  Transient.TLS.CIP30
--
-- | Login with a CIP-30 wallet. It proves that who connects holds the key of an address, which the list of addresses that
-- the browser sends does not. The Rust version is @cip30.rs@.
--
-- 1. 'issue' gives a text to sign: it names the domain and the address, and has a random nonce that can be used once, in
--    two minutes.
-- 2. The browser signs it with @api.signData(address, hex(text))@. The wallet answers with a @COSE_Sign1@ and a @COSE_Key@
--    (CIP-8), in hexadecimal.
-- 3. 'verify' checks the signature of Ed25519, that the text signed is the one that was issued for that address (and
--    consumes it), and that the key is the one of the address: the Blake2b-224 of the key is the credential of the address.
--    The owner that results is @stake:\<hex>@ for a reward address, so that a wallet is known by its stake key (the @Creed@
--    of cardano-cloud), or @pay:\<hex>@ for an address with a payment key.
-- 4. 'walletLogin' does all that and opens a session like 'Transient.TLS.Auth.login' does for an API key.
--
-- The text is not hashed and must be legible: the wallet shows it to the user before it signs.
-- Not checked here with a wallet of the real world: the tests build the signatures as the specification says.
-----------------------------------------------------------------------------

{-# LANGUAGE OverloadedStrings #-}

module Transient.TLS.CIP30 (Challenges, newChallenges, issue, verify, walletLogin) where

import           Transient.Internals
import           Transient.TLS.Auth

import           Control.Applicative
import           Control.Monad
import           Control.Monad.IO.Class       (liftIO)
import           Crypto.Error                 (maybeCryptoError)
import           Crypto.Hash                  (Blake2b_224, Digest, hash)
import qualified Crypto.PubKey.Ed25519        as Ed
import           Crypto.Random                (getRandomBytes)
import qualified Data.ByteArray               as BA
import           Data.ByteArray.Encoding      (Base(Base16), convertFromBase, convertToBase)
import qualified Data.ByteString              as B
import qualified Data.ByteString.Char8        as BC
import           Data.Bits
import           Data.IORef
import           Data.List                    (isPrefixOf)
import qualified Data.Map.Strict              as M
import           Data.Maybe
import           Data.Time.Clock.POSIX        (getPOSIXTime)
import qualified Data.Text                    as T
import qualified Data.Text.Encoding           as T

-- | How long a challenge can be answered, in seconds
challengeTTL :: Integer
challengeTTL = 120

-- | The challenges issued that are waiting for a signature: nonce -> (text, time when it ends)
newtype Challenges = Challenges (IORef (M.Map String (String, Integer)))

newChallenges :: IO Challenges
newChallenges = Challenges <$> newIORef M.empty

now :: IO Integer
now = floor <$> getPOSIXTime

toHex :: B.ByteString -> String
toHex = BC.unpack . convertToBase Base16

fromHex :: String -> Maybe B.ByteString
fromHex = either (const Nothing) Just . convertFromBase Base16 . BC.pack

-- | The text that the wallet has to sign to prove the address (as hexadecimal of its bytes the wallet gets it)
issue :: Challenges -> String -> String -> IO String
issue (Challenges ref) domain address = do
  nonce <- toHex <$> getRandomBytes 16
  t <- now
  let ends = t + challengeTTL
      text = "Sign in to " ++ domain ++ "\naddress: " ++ address ++ "\nnonce: " ++ nonce ++ "\nvalid until: " ++ show ends
  atomicModifyIORef' ref $ \m -> (M.insert nonce (text, ends) (M.filter ((> t) . snd) m), ())
  return text

-- | The owner of the address, if the signature proves that who answers holds its key. The challenge is used up either way
verify :: Challenges -> String -> String -> String -> IO (Maybe String)
verify (Challenges ref) address signature key = case parts of
  Nothing -> return Nothing
  Just (protected, payload, sig, pubkey) -> do
    let text = T.unpack (T.decodeUtf8 payload)
        mnonce = listToMaybe [drop 7 l | l <- lines text, "nonce: " `isPrefixOf` l]
    t <- now
    issued <- case mnonce of
      Nothing -> return Nothing
      Just n  -> atomicModifyIORef' ref $ \m -> (M.delete n m, M.lookup n m)
    return $ do
      (txt, ends) <- issued
      guard $ txt == text && ends > t && take 1 (drop 1 (lines text)) == ["address: " ++ address]
      -- the structure that is signed: ["Signature1", protected, external_aad (empty), payload]
      let tbs = B.concat [B.pack [0x84, 0x6a], "Signature1", bstr protected, bstr B.empty, bstr payload]
      pk <- maybeCryptoError (Ed.publicKey pubkey)
      sg <- maybeCryptoError (Ed.signature sig)
      guard $ Ed.verify pk tbs sg
      a <- fromHex address
      guard $ B.length a >= 29
      let credential = B.take 28 (B.drop 1 a)
      guard $ BA.convert (hash pubkey :: Digest Blake2b_224) == credential
      case B.head a `shiftR` 4 of
        0xe -> Just ("stake:" ++ toHex credential)
        h | h `elem` [0, 2, 4, 6] -> Just ("pay:" ++ toHex credential)
        _ -> Nothing
  where
  parts = do
    sign1 <- fromHex signature >>= decodeAll
    CArray [CBytes protected, _, CBytes payload, CBytes sig] <- Just sign1
    ckey <- fromHex key >>= decodeAll
    CBytes pubkey <- lookup (CNeg (-2)) =<< cmap ckey
    return (protected, payload, sig, pubkey)
  cmap (CMap m) = Just m
  cmap _ = Nothing

-- | The principal that the wallet proves, with a session and its cookie, like 'login' does. If the signature is not valid, the
-- computation stops
walletLogin :: Auth -> Challenges -> [String] -> String -> String -> String -> TransIO Principal
walletLogin auth challenges scopes' address signature key = do
  mowner <- liftIO $ verify challenges address signature key
  case mowner of
    Nothing -> empty
    Just o  -> do
      let p = Principal o scopes'
      liftIO (openSessionAs auth p) >>= setSessionCookie
      return p

-- ---------------------------------------------------------------------------------------------------------------
-- the part of CBOR that COSE needs

data Cbor = CUint Integer | CNeg Integer | CBytes B.ByteString | CText B.ByteString | CArray [Cbor] | CMap [(Cbor, Cbor)] | COther
  deriving (Eq, Show)

-- | The header of a byte string
bstr :: B.ByteString -> B.ByteString
bstr b = B.append (B.pack hd) b
  where
  n = B.length b
  hd | n < 24    = [0x40 .|. fromIntegral n]
     | n < 256   = [0x58, fromIntegral n]
     | otherwise = [0x59, fromIntegral (n `shiftR` 8), fromIntegral n]

decodeAll :: B.ByteString -> Maybe Cbor
decodeAll b = case decode 0 b of
  Just (c, rest) | B.null rest -> Just c
  _ -> Nothing

decode :: Int -> B.ByteString -> Maybe (Cbor, B.ByteString)
decode depth b0 = do
  guard (depth < 8)
  (first, b1) <- B.uncons b0
  let major = first `shiftR` 5
      info  = first .&. 31
  if info > 27 then (if major == 7 then Just (COther, b1) else Nothing) else do
    (n, b2) <- if info < 24 then Just (fromIntegral info, b1) else do
                 let len = 2 ^ (info - 24)
                 guard (B.length b1 >= len)
                 Just (B.foldl' (\a x -> a * 256 + fromIntegral x) 0 (B.take len b1), B.drop len b1)
    let take' = do guard (B.length b2 >= fromIntegral n); Just (B.take (fromIntegral n) b2, B.drop (fromIntegral n) b2)
        many' 0 b = Just ([], b)
        many' k b = do (x, r) <- decode (depth + 1) b
                       (xs, r') <- many' (k - 1 :: Integer) r
                       Just (x : xs, r')
    case major of
      0 -> Just (CUint n, b2)
      1 -> Just (CNeg (-1 - n), b2)
      2 -> do (s, r) <- take'; Just (CBytes s, r)
      3 -> do (s, r) <- take'; Just (CText s, r)
      4 -> do (xs, r) <- many' n b2; Just (CArray xs, r)
      5 -> do (xs, r) <- many' (2 * n) b2; Just (CMap (pairs xs), r)
      _ -> Just (COther, b2)
  where
  pairs (k : v : r) = (k, v) : pairs r
  pairs _ = []
