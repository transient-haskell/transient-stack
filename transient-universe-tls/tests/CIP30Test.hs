{-# LANGUAGE OverloadedStrings #-}
-- Login with a wallet (Transient.TLS.CIP30): the signatures are built as the CIP-8 specification says, with a key of Ed25519.
import Transient.TLS.CIP30
import Crypto.Error (throwCryptoError)
import Crypto.Hash (Blake2b_224, Digest, hash)
import qualified Crypto.PubKey.Ed25519 as Ed
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base(Base16), convertToBase)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Control.Monad
import System.Exit

hex :: B.ByteString -> String
hex = BC.unpack . convertToBase Base16

bstr :: B.ByteString -> B.ByteString
bstr b = B.append (B.pack (if B.length b < 24 then [0x40 + fromIntegral (B.length b)] else [0x58, fromIntegral (B.length b)])) b

data Wallet = Wallet Ed.SecretKey Ed.PublicKey

wallet :: Int -> Wallet
wallet seed = let sk = throwCryptoError (Ed.secretKey (B.replicate 32 (fromIntegral seed))) in Wallet sk (Ed.toPublic sk)

credential :: Wallet -> B.ByteString
credential (Wallet _ pk) = BA.convert (hash (BA.convert pk :: B.ByteString) :: Digest Blake2b_224)

address :: Wallet -> Int -> String
address w header = hex (B.cons (fromIntegral header) (credential w))

-- what signData answers: (COSE_Sign1, COSE_Key)
signData :: Wallet -> String -> String -> (String, String)
signData (Wallet sk pk) addr text =
  let addrBytes = fromHexUnsafe addr
      protected = B.concat [B.pack [0xa2, 0x01, 0x27, 0x67], "address", bstr addrBytes]
      payload = BC.pack text
      tbs = B.concat [B.pack [0x84, 0x6a], "Signature1", bstr protected, bstr B.empty, bstr payload]
      sig = BA.convert (Ed.sign sk pk tbs) :: B.ByteString
      sign1 = B.concat [B.pack [0x84], bstr protected, B.pack [0xa1, 0x66], "hashed", B.pack [0xf4], bstr payload, bstr sig]
      key = B.concat [B.pack [0xa4, 0x01, 0x01, 0x03, 0x27, 0x20, 0x06, 0x21], bstr (BA.convert pk)]
  in (hex sign1, hex key)

fromHexUnsafe :: String -> B.ByteString
fromHexUnsafe s = B.pack [fromIntegral (read ("0x" ++ [x, y]) :: Int) | (x, y) <- pairs s]
  where pairs (x : y : r) = (x, y) : pairs r
        pairs _ = []

check :: String -> Bool -> IO ()
check name ok = unless ok $ putStrLn ("FAIL: " ++ name) >> exitFailure

main :: IO ()
main = do
  ch <- newChallenges
  let w = wallet 1; other = wallet 2
      stake = address w 0xe0

  text <- issue ch "example.org" stake
  check "the text names domain and address" ("example.org" `elem` words text && stake `elem` words text)
  let (s, k) = signData w stake text
  r1 <- verify ch stake s k
  check "stake address" (r1 == Just ("stake:" ++ hex (credential w)))
  r1' <- verify ch stake s k
  check "used once" (r1' == Nothing)

  let pay = address w 0x00
  t2 <- issue ch "d" pay
  let (s2, k2) = signData w pay t2
  r2 <- verify ch pay s2 k2
  check "payment address" (r2 == Just ("pay:" ++ hex (credential w)))

  let victim = address other 0xe0
  t3 <- issue ch "d" victim
  let (s3, k3) = signData w victim t3
  r3 <- verify ch victim s3 k3
  check "key of another wallet" (r3 == Nothing)

  t4 <- issue ch "d" stake
  let (s4, k4) = signData w stake (replace "Sign in to d" "Sign in to evil" t4)
  r4 <- verify ch stake s4 k4
  check "text changed" (r4 == Nothing)

  t5 <- issue ch "d" stake
  let stake2 = address w 0xe1
      (s5, k5) = signData w stake2 t5
  r5 <- verify ch stake2 s5 k5
  check "challenge of another address" (r5 == Nothing)

  r6 <- verify ch "e0" "zz" "00"
  check "garbage" (r6 == Nothing)
  putStrLn "OK"
  where
  replace from to s | take (length from) s == from = to ++ drop (length from) s
  replace from to (c : s) = c : replace from to s
  replace _ _ [] = []
