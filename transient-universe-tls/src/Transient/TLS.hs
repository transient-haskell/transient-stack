-----------------------------------------------------------------------------
--
-- Module      :  Transient.MoveTLS
-- Copyright   :
-- License     :  GPL-3
--
-- Maintainer  :  agocorona@gmail.com
-- Stability   :
-- Portability :
--
-- | see <https://www.fpcomplete.com/user/agocorona/moving-haskell-processes-between-nodes-transient-effects-iv>
-----------------------------------------------------------------------------

{-# LANGUAGE   CPP, OverloadedStrings, BangPatterns, ScopedTypeVariables #-}

module Transient.TLS(initTLS, initTLS', initTLSMutual
#ifndef BROWSER
 , getPeer
#endif
 ) where
#ifndef BROWSER
import           Transient.Internals
import           Transient.Move.Defs
import           Transient.Move.Internals
import           Transient.Backtrack
import           Transient.Parse

import           Network.Socket                     as NSS
import           Network.Socket.ByteString          as NS

import           Network.TLS                        as TLS
import           Network.TLS.Extra                  as TLSExtra


import qualified Network.Socket.ByteString.Lazy     as SBSL

import qualified Data.ByteString.Lazy               as BL
import qualified Data.ByteString.Lazy.Char8         as BL8
import qualified Data.ByteString.Char8              as B
import qualified Data.ByteString                    as BE

import qualified Data.X509                          as X
import qualified Data.X509.CertificateStore         as C
import qualified Data.X509.Validation               as V
import           Data.Default
import           Control.Applicative
import           Control.Exception                  as E hiding (onException)
import           Control.Monad.State
import           Control.Monad
import           Data.IORef
import           Data.Maybe
import           Unsafe.Coerce
import           System.IO.Unsafe
import           System.Directory
import           System.X509 (getSystemCertificateStore)  --to avoid checking certificate. delete
import Debug.Trace




-- | init TLS with the files "cert.pem" and "key.pem"
initTLS :: MonadIO m => m ()
initTLS =  initTLS' "cert.pem" "key.pem"

-- | init TLS using  certificate.pem and a key.pem files
initTLS' :: MonadIO m => FilePath -> FilePath -> m ()
initTLS' = installTLS Nothing

-- | What is needed to verify both ends: the authority of the cluster and the certificate of this node
data Mutual = Mutual { authority :: C.CertificateStore, credential :: TLS.Credential }

-- | Like @initTLS'@, and both ends are verified: the node that is called and the one that calls must show a certificate
-- signed by one of the certificates of the third file, valid for the host that each one says it is. Nothing is served in
-- plain: the browsers have to use https and wss (they do not need a certificate). All the nodes of a cluster have to use it.
--
-- The third file is the authority of your own cluster. With the one of a public authority anybody could get a certificate.
initTLSMutual :: MonadIO m => FilePath -> FilePath -> FilePath -> m ()
initTLSMutual certpath keypath capath = liftIO $ do
  ca   <- C.readCertificateStore capath >>= maybe (error $ "TLS: no certificates in " ++ capath) return
  cred <- either error id <$> TLS.credentialLoadX509 certpath keypath
  installTLS (Just $ Mutual ca cred) certpath keypath
  writeIORef mutualTLS True

installTLS :: MonadIO m => Maybe Mutual -> FilePath -> FilePath -> m ()
installTLS mutual certpath keypath = liftIO $ writeIORef
  tlsHooks
  ( True
  , unsafeCoerce $ (TLS.sendData :: TLS.Context -> BL8.ByteString -> IO ())
  , unsafeCoerce $ (TLS.recvData :: TLS.Context -> IO BE.ByteString)
  , unsafeCoerce $ Transient.TLS.maybeTLSServerHandshake mutual certpath keypath
  , unsafeCoerce $ Transient.TLS.maybeClientTLSHandshake mutual
  , unsafeCoerce $ (Transient.TLS.tlsClose :: TLS.Context -> IO ())
  )

-- | Why a chain of certificates is not accepted. The name is checked apart, by 'certificateNames'
unsigned :: C.CertificateStore -> X.CertificateChain -> IO [V.FailedReason]
unsigned ca = V.validate X.HashSHA256 V.defaultHooks V.defaultChecks{V.checkFQHN = False}
                         ca (V.exceptionValidationCache []) ("", B.empty)

-- | Whether a certificate is valid for a host, given as a name or as an IP address
certificateNames :: X.Certificate -> String -> IO Bool
certificateNames cert host = do
  address <- (Just <$> getAddrInfo (Just defaultHints{addrFlags = [AI_NUMERICHOST]}) (Just host) Nothing)
               `E.catch` \(_ :: IOException) -> return Nothing
  return $ case address of
    Just (info : _) -> bytes (addrAddress info) `elem` addresses
    _               -> null $ V.hookValidateName V.defaultHooks host cert
  where
  addresses = case X.extensionGet (X.certExtensions cert) of
    Just (X.ExtSubjectAltName names) -> [ip | X.AltNameIP ip <- names]
    Nothing                          -> []
  bytes (SockAddrInet _ a) = let (b1,b2,b3,b4) = hostAddressToTuple a in BE.pack [b1,b2,b3,b4]
  bytes (SockAddrInet6 _ _ a _) =
    let (w1,w2,w3,w4,w5,w6,w7,w8) = hostAddress6ToTuple a
    in BE.pack $ concat [[fromIntegral (w `div` 256), fromIntegral (w `mod` 256)] | w <- [w1,w2,w3,w4,w5,w6,w7,w8]]
  bytes _ = BE.empty

leafOf :: X.CertificateChain -> Maybe X.Certificate
leafOf (X.CertificateChain (leaf : _)) = Just $ X.signedObject $ X.getSigned leaf
leafOf _ = Nothing

tlsClose ctx= bye ctx >> contextClose ctx

maybeTLSServerHandshake
  :: Maybe Mutual -> FilePath -> FilePath -> Socket -> BL8.ByteString -> TransIO ()
maybeTLSServerHandshake mutual certpath keypath sock input= do
 c <- liftIO $ doesFileExist certpath
 k <- liftIO $ doesFileExist keypath
 when (not c || not k) $ error $ certpath ++ " and " ++ keypath ++ " must exist"
 if ((not $ BL.null input) && BL.head input  == 0x16)
   then  do
        shown <- liftIO $ newIORef Nothing    -- the certificate of the client, if it shows one
        mctx <- liftIO $ ( do

              let params = maybe id (askCertificate shown) mutual $ ssettings certpath keypath
              ctx <- makeServerContext params sock  input
              TLS.handshake ctx
              return  $ Just ctx )
               `catch` \(e:: SomeException) -> do
                     putStr "maybeTLSServerHandshake: "
                     print e
                     return Nothing               -- !> "after handshake"

        case mctx of
          Nothing -> refuse
          Just ctx -> do
             tr "TLS CONNECTION"
             -- modifyState $ \(Just c) -> Just  c{connData= Just $ TLSNode2Node $ unsafeCoerce ctx}
             conn <- getSData <|> error "TLS: no socket connection"
             liftIO $ writeIORef (connData conn) $  Just $ TLSNode2Node $ unsafeCoerce ctx 
             liftIO $ readIORef shown >>= writeIORef (peerNames conn) . fmap certificateNames
             tctx <- makeParseContextFromStream $ BL8.fromStrict <$> TLS.recvData ctx
             modify $ \s -> s{ parseContext= tctx }
             onException $ \(e:: SomeException) -> liftIO $ TLS.contextClose ctx
   else refuse
 where
 -- with mutual TLS there is nothing to do with a connection that is not a correct TLS one
 refuse = when (isJust mutual) $ do
   conn <- getSData
   mclose conn
   empty

-- | Ask the client for a certificate. A client without it completes the handshake, because it can be a browser: a node
-- without it is refused later, when it says that it is a node. One not signed by the authority fails the handshake
askCertificate :: IORef (Maybe X.Certificate) -> Mutual -> ServerParams -> ServerParams
askCertificate shown mutual params = params
  { TLS.serverWantClientCert = True
  , TLS.serverCACertificates = C.listCertificates $ authority mutual
  , TLS.serverHooks = (TLS.serverHooks params){ TLS.onClientCertificate = check }
  }
  where
  check (X.CertificateChain []) = return TLS.CertificateUsageAccept
  check chain = do
    errors <- unsigned (authority mutual) chain
    if null errors
      then do
        writeIORef shown $ leafOf chain
        return TLS.CertificateUsageAccept
      else return $ TLS.CertificateUsageReject $ TLS.CertificateRejectOther $ show errors

ssettings :: FilePath -> FilePath -> ServerParams
ssettings certpath keypath = unsafePerformIO $ do
      cred <- either error id <$> TLS.credentialLoadX509 certpath keypath
      return $ makeServerSettings    cred


maybeClientTLSHandshake :: Maybe Mutual -> String -> Socket -> BL8.ByteString -> TransIO ()
maybeClientTLSHandshake mutual hostname sock input = do
   WebService external <- getSData <|> return (WebService False)
   let cluster = if external then Nothing else mutual
   shown <- liftIO $ newIORef Nothing         -- the certificate of the node that is called, when it is verified
   mctx <- liftIO $ (do
           global <- getSystemCertificateStore
           let sp= maybe id (verifyServer shown hostname) cluster $ makeClientSettings global hostname
           ctx <- makeClientContext sp sock input
           TLS.handshake ctx
           return $ Just ctx)
              `catch` \(e :: SomeException) -> return Nothing
   case mctx of
     Nothing -> error $ hostname ++": No secure connection"                   --  !> "NO TLS"
     Just ctx -> do
        -- liftIO $ print "TLS connection" >> return ()                           --  !> "TLS"
        --modifyState $ \(Just c) -> Just  c{connData= Just $ TLSNode2Node $ unsafeCoerce ctx}
        conn <- getSData <|> error "TLS: no socket connection"
        liftIO $ writeIORef (connData conn) $  Just $ TLSNode2Node $ unsafeCoerce ctx
        liftIO $ readIORef shown >>= writeIORef (peerNames conn) . fmap certificateNames
        tctx <- makeParseContextFromStream $ TLS.recvData ctx  >>= return . BL.fromChunks . (:[])
        -- let tctx= ParseContext (TLS.recvData ctx >>= return . SMore . BL.fromChunks . (:[]))
        --                        mempty (unsafePerformIO $ newIORef False)
        modify $ \st -> st{parseContext= tctx}
        liftIO $ writeIORef (istream conn) tctx
        onException $ \(_ :: SomeException) ->  liftIO $ TLS.contextClose ctx

-- | Show our certificate, and accept only a node whose certificate the authority signed for the host that is called
verifyServer :: IORef (Maybe X.Certificate) -> String -> Mutual -> ClientParams -> ClientParams
verifyServer shown hostname mutual params = params
  { TLS.clientShared = (TLS.clientShared params)
      { TLS.sharedCAStore = authority mutual, TLS.sharedValidationCache = V.exceptionValidationCache [] }
  , TLS.clientHooks = (TLS.clientHooks params)
      { TLS.onCertificateRequest = \_ -> return $ Just $ credential mutual
      , TLS.onServerCertificate = \_ _ _ chain -> do
          errors <- unsigned (authority mutual) chain
          named <- maybe (return False) (`certificateNames` hostname) $ leafOf chain
          if null errors && named
            then writeIORef shown (leafOf chain) >> return []
            else return $ if null errors then [V.NameMismatch hostname] else errors
      }
  }

makeClientSettings global hostname= ClientParams{
         TLS.clientEarlyData= Nothing
      ,  TLS.clientUseMaxFragmentLength= Nothing
      ,  TLS.clientServerIdentification= (hostname,"")
      ,  TLS.clientUseServerNameIndication = False
      ,  TLS.clientWantSessionResume = Nothing
      ,  TLS.clientShared  = novalidate
      ,  TLS.clientHooks = def
      ,  TLS.clientDebug= def
      ,  TLS.clientSupported = supported
      }
  where
  novalidate    = def
            { TLS.sharedCAStore         = global
            , TLS.sharedValidationCache = validationCache
            -- , TLS.sharedSessionManager  = connectionSessionManager
            }

  validationCache= TLS.ValidationCache (\_ _ _ -> return TLS.ValidationCachePass)
                                    (\_ _ _ -> return ())


makeServerSettings credential = def { -- TLS.ServerParams
        TLS.serverWantClientCert = False
      , TLS.serverCACertificates = []
      , TLS.serverDHEParams      = Nothing
      , TLS.serverHooks          = hooks
      , TLS.serverShared         = shared
      , TLS.serverSupported      = supported
      }
    where
    -- Adding alpn to user's tlsServerHooks.
    hooks =  def
--    TLS.ServerHooks {
--        TLS.onALPNClientSuggest = TLS.onALPNClientSuggest tlsServerHooks <|>
--          (if settingsHTTP2Enabled set then Just alpn else Nothing)
--      }

    shared = def {
        TLS.sharedCredentials = TLS.Credentials [credential]
      }
supported = def { -- TLS.Supported
        TLS.supportedVersions       = [TLS.TLS12,TLS.TLS11,TLS.TLS10]
      , TLS.supportedCiphers        = ciphers
      , TLS.supportedCompressions   = [TLS.nullCompression]
      , TLS.supportedHashSignatures = [
          -- Safari 8 and go tls have bugs on SHA 512 and SHA 384.
          -- So, we don't specify them here at this moment.
          (TLS.HashSHA256, TLS.SignatureRSA)
        , (TLS.HashSHA224, TLS.SignatureRSA)
        , (TLS.HashSHA1,   TLS.SignatureRSA)
        , (TLS.HashSHA1,   TLS.SignatureDSS)
        ]
      , TLS.supportedSecureRenegotiation = True
      , TLS.supportedClientInitiatedRenegotiation = False
      , TLS.supportedSession             = True
      , TLS.supportedFallbackScsv        = True
      }
ciphers :: [TLS.Cipher]
ciphers =
    [ TLSExtra.cipher_ECDHE_RSA_AES128GCM_SHA256
    , TLSExtra.cipher_ECDHE_RSA_AES128CBC_SHA256
    , TLSExtra.cipher_ECDHE_RSA_AES128CBC_SHA
    , TLSExtra.cipher_DHE_RSA_AES128GCM_SHA256
    , TLSExtra.cipher_DHE_RSA_AES256_SHA256
    , TLSExtra.cipher_DHE_RSA_AES128_SHA256
    , TLSExtra.cipher_DHE_RSA_AES256_SHA1
    , TLSExtra.cipher_DHE_RSA_AES128_SHA1
    , TLSExtra.cipher_DHE_DSS_AES128_SHA1
    , TLSExtra.cipher_DHE_DSS_AES256_SHA1
    , TLSExtra.cipher_AES128_SHA1
    , TLSExtra.cipher_AES256_SHA1
    ]

makeClientContext params sock _= do
    input <-  liftIO $ SBSL.getContents sock
    inputBuffer <- newIORef input
    liftIO $ TLS.contextNew (backend inputBuffer) params
    where
    backend inputBuffer= TLS.Backend {
        TLS.backendFlush = return ()
      , TLS.backendClose = NSS.close sock
      , TLS.backendSend  = NS.sendAll sock
      , TLS.backendRecv  =  \n -> do -- \n -> NS.recv sock n >>= \x -> print ("l=",B.length x) >> return x  `catch` \(SomeException _) -> error "EEEEEEERRRRRRRRRRRRRRRRRR"  --do
          input <- readIORef inputBuffer

          let (res,input')= BL.splitAt (fromIntegral n) input

          writeIORef inputBuffer input'
          return $ BL8.toStrict res
      }
--    step !acc 0 = return acc
--    step !acc n = do
--        bs <- NS.recv sock n
--        step (acc `B.append` bs) (n - B.length bs)

-- | Make a server-side TLS 'Context' for the given settings, on top of the
-- given TCP `Socket` connected to the remote end.

makeServerContext :: MonadIO m => TLS.ServerParams -> Socket -> BL.ByteString  -> m Context
makeServerContext params sock input= liftIO $ do
    inputBuffer <- newIORef input
    TLS.contextNew (backend inputBuffer)  params


    where
    backend inputBuffer= TLS.Backend {
        TLS.backendFlush = return ()
      , TLS.backendClose = NSS.close sock
      , TLS.backendSend  = NS.sendAll sock
      , TLS.backendRecv  =  \n -> --NS.recv sock n 
                              do

          input <- readIORef inputBuffer
          let (res,input')= BL.splitAt (fromIntegral n) input

          writeIORef inputBuffer input'
          return $ toStrict res
      }


    toStrict s= BE.concat $ BL.toChunks s :: BE.ByteString

--sendAll' sock bs =  NS.sendAll sock bs   `E.catch` \(SomeException e) -> throwIO e
#else
import Control.Monad.IO.Class

initTLS :: MonadIO m => m ()
initTLS= return ()

initTLS' :: MonadIO m => FilePath -> FilePath -> m ()
initTLS' _ _ = return ()

initTLSMutual :: MonadIO m => FilePath -> FilePath -> FilePath -> m ()
initTLSMutual _ _ _ = return ()
#endif
