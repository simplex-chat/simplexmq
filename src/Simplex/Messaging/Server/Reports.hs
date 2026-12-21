{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeApplications #-}

module Simplex.Messaging.Server.Reports
  ( LinkContent (..),
    linkContent,
    maxCommentLength,
  ) where

import Control.Applicative ((<|>))
import Control.Monad
import Data.Aeson ((.!=), (.:), (.:?))
import qualified Data.Aeson as J
import qualified Data.Aeson.TH as JQ
import qualified Data.Aeson.Types as JT
import Data.Bifunctor (first)
import qualified Data.ByteString.Char8 as B
import Data.Text (Text)
import qualified Data.Text as T
import Simplex.Messaging.Agent.Protocol (ConnShortLink (..), ConnectionMode (..), linkUserData')
import Simplex.Messaging.Compression (limitDecompress')
import Simplex.Messaging.Crypto.ShortLink (contactShortLinkKdf, decryptLinkData)
import Simplex.Messaging.Parsers (defaultJSON)
import Simplex.Messaging.Protocol (QueueLinkData)

data LinkContent = LinkContent
  { displayName :: Text,
    fullName :: Text,
    shortDescr :: Maybe Text,
    description :: Maybe Text,
    image :: Maybe Text,
    message :: Maybe Text
  }
  deriving (Eq, Show)

maxCommentLength :: Int
maxCommentLength = 1000

maxLinkDataLength :: Int
maxLinkDataLength = 65536

linkContent :: ConnShortLink 'CMContact -> QueueLinkData -> Either String LinkContent
linkContent (CSLContact _ _ _ k) d = do
  (_, linkData) <- first show $ decryptLinkData @'CMContact k (snd $ contactShortLinkKdf k) d
  let s = linkUserData' linkData
  s' <- case B.uncons s of
    Just ('X', compressed) -> limitDecompress' maxLinkDataLength compressed
    _ -> Right s
  J.eitherDecodeStrict s' >>= JT.parseEither contentP
  where
    contentP = J.withObject "link data" $ \o -> do
      profile <- o .: "profile" <|> o .: "groupProfile" <|> o .: "relayProfile"
      message <- o .:? "message" >>= fmap join . mapM (.:? "text")
      J.withObject "profile" (profileP message) profile
    profileP message p = do
      displayName <- p .: "displayName"
      fullName <- p .:? "fullName" .!= ""
      shortDescr <- p .:? "shortDescr"
      description <- p .:? "description"
      image <- (>>= imageUri) <$> p .:? "image"
      pure LinkContent {displayName, fullName, shortDescr, description, image, message}
    imageUri i = if any (`T.isPrefixOf` i) ["data:image/png;base64,", "data:image/jpg;base64,"] then Just i else Nothing

$(JQ.deriveJSON defaultJSON ''LinkContent)
