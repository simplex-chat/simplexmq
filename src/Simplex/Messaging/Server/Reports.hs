{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

module Simplex.Messaging.Server.Reports
  ( LinkContent (..),
    shortLinkId,
    linkContent,
    maxCommentLength,
  ) where

import Control.Applicative ((<|>))
import Control.Monad
import Data.Aeson ((.!=), (.:), (.:?))
import qualified Data.Aeson as J
import qualified Data.Aeson.Types as JT
import Data.Bifunctor (bimap)
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import Data.Text (Text)
import qualified Data.Text as T
import Simplex.Messaging.Agent.Protocol (AConnShortLink (..), AgentErrorType, ConnLinkData, ConnShortLink (..), ConnectionMode (..), FixedLinkData, linkUserData')
import Simplex.Messaging.Compression (limitDecompress')
import Simplex.Messaging.Crypto.ShortLink (contactShortLinkKdf, decryptLinkData, invShortLinkKdf)
import Simplex.Messaging.Protocol (LinkId, QueueLinkData)

data LinkContent = LinkContent
  { displayName :: Text,
    fullName :: Text,
    description :: Maybe Text,
    image :: Maybe Text,
    message :: Maybe Text
  }
  deriving (Eq, Show)

maxCommentLength :: Int
maxCommentLength = 1000

maxLinkDataLength :: Int
maxLinkDataLength = 262144

shortLinkId :: AConnShortLink -> LinkId
shortLinkId (ACSL _ l) = case l of
  CSLInvitation _ _ lnkId _ -> lnkId
  CSLContact _ _ _ k -> fst $ contactShortLinkKdf k

linkContent :: AConnShortLink -> QueueLinkData -> Either String LinkContent
linkContent (ACSL _ l) d = do
  s <- case l of
    CSLInvitation _ _ _ k -> userData $ decryptLinkData @'CMInvitation k (invShortLinkKdf k) d
    CSLContact _ _ _ k -> userData $ decryptLinkData @'CMContact k (snd $ contactShortLinkKdf k) d
  s' <- case B.uncons s of
    Just ('X', compressed) -> limitDecompress' maxLinkDataLength compressed
    _ -> Right s
  J.eitherDecodeStrict s' >>= JT.parseEither contentP
  where
    userData :: Either AgentErrorType (FixedLinkData c, ConnLinkData c) -> Either String ByteString
    userData = bimap show (linkUserData' . snd)
    contentP = J.withObject "link data" $ \o -> do
      profile <- o .: "profile" <|> o .: "groupProfile" <|> o .: "relayProfile"
      message <- o .:? "message" >>= fmap join . mapM (.:? "text")
      J.withObject "profile" (profileP message) profile
    profileP message p = do
      displayName <- p .: "displayName"
      fullName <- p .:? "fullName" .!= ""
      shortDescr <- p .:? "shortDescr"
      descr <- p .:? "description"
      image <- (>>= imageUri) <$> p .:? "image"
      pure LinkContent {displayName, fullName, description = shortDescr <|> descr, image, message}
    imageUri i = if "data:image/" `T.isPrefixOf` i then Just i else Nothing
