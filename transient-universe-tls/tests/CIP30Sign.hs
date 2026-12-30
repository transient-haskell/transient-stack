{-# LANGUAGE OverloadedStrings #-}
-- Plays the wallet for the tests of the endpoints: cip30-sign <seed> <header> [<address hex> <text>]
-- prints the address of that wallet, or the answer of signData: <COSE_Sign1 hex>:<COSE_Key hex>
import Crypto.Error (throwCryptoError)
import Crypto.Hash (Blake2b_224, Digest, hash)
import qualified Crypto.PubKey.Ed25519 as Ed
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base(Base16), convertToBase)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Control.Monad
import System.Environment (getArgs)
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

main :: IO ()
main = do
  args <- getArgs
  case args of
    [seed, header] -> putStrLn $ address (wallet (read seed)) (read header)
    [seed, _, addr, text] -> let (s, k) = signData (wallet (read seed)) addr text in putStrLn (s ++ ":" ++ k)
    _ -> exitFailure
