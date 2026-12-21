{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeApplications #-}

module Simplex.Messaging.Server.Reports
  ( LinkContent (..),
    LinkImage (..),
    linkContent,
    maxLinkOwners,
    maxImageSide,
  ) where

import Control.Applicative ((<|>))
import Control.Monad
import Data.Aeson ((.!=), (.:), (.:?))
import qualified Data.Aeson as J
import qualified Data.Aeson.TH as JQ
import qualified Data.Aeson.Types as JT
import Data.Attoparsec.ByteString.Char8 (Parser)
import qualified Data.Attoparsec.ByteString.Char8 as A
import Data.Bifunctor (first)
import qualified Data.ByteString.Base64 as B64
import qualified Data.ByteString.Char8 as B
import Data.Maybe (catMaybes, mapMaybe)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Word (Word16, Word32)
import Simplex.Messaging.Agent.Protocol (ConnShortLink (..), ConnectionMode (..), linkUserData')
import Simplex.Messaging.Compression (limitDecompress')
import Simplex.Messaging.Crypto.ShortLink (contactShortLinkKdf, decryptLinkData, unverifiedOwnersCount)
import Simplex.Messaging.Encoding
import Simplex.Messaging.Parsers (defaultJSON, dropPrefix, taggedObjectJSON)
import Simplex.Messaging.Protocol (QueueLinkData)

data LinkContent = LinkContent
  { displayName :: Text,
    fullName :: Text,
    shortDescr :: Maybe Text,
    description :: Maybe Text,
    image :: Maybe LinkImage,
    message :: Maybe Text
  }
  deriving (Eq, Show)

data LinkImage = LIPicture Text | LINotShown
  deriving (Eq, Show)

maxLinkDataLength :: Int
maxLinkDataLength = 65536

maxLinkOwners :: Int
maxLinkOwners = 10

maxImageSide :: Int
maxImageSide = 2048

linkContent :: ConnShortLink 'CMContact -> QueueLinkData -> Either String LinkContent
linkContent (CSLContact _ _ _ k) d = do
  let sbKey = snd $ contactShortLinkKdf k
  ownersCount <- first show $ unverifiedOwnersCount sbKey d
  when (ownersCount > maxLinkOwners) $ Left $ "the link has more than " <> show maxLinkOwners <> " owners"
  (_, linkData) <- first show $ decryptLinkData @'CMContact k sbKey d
  let s = linkUserData' linkData
  s' <- case B.uncons s of
    Just ('X', compressed) -> limitDecompress' maxLinkDataLength compressed
    _ -> Right s
  J.eitherDecodeStrict s' >>= JT.parseEither contentP
  where
    contentP = J.withObject "link data" $ \o -> do
      profiles <- catMaybes <$> mapM (o .:?) ["profile", "groupProfile", "relayProfile"]
      profile <- case profiles of
        [p] -> pure p
        _ -> fail $ "expected one profile, there are " <> show (length profiles)
      message <- o .:? "message" >>= fmap join . mapM (.:? "text")
      J.withObject "profile" (profileP message) profile
    profileP message p = do
      displayName <- p .: "displayName"
      fullName <- p .:? "fullName" .!= ""
      shortDescr <- p .:? "shortDescr"
      description <- p .:? "description"
      image <- fmap linkImage <$> p .:? "image"
      pure LinkContent {displayName, fullName, shortDescr, description, image, message}

linkImage :: Text -> LinkImage
linkImage uri = case mapMaybe (`T.stripPrefix` uri) ["data:image/png;base64,", "data:image/jpg;base64,"] of
  s : _ | Right (width, height) <- A.parseOnly imageSizeP =<< B64.decode (encodeUtf8 s), max width height <= maxImageSide -> LIPicture uri
  _ -> LINotShown

imageSizeP :: Parser (Int, Int)
imageSizeP = pngSize <|> jpegSize
  where
    pngSize = "\137PNG\r\n\26\n" *> word32 *> "IHDR" *> ((,) <$> word32 <*> word32)
    jpegSize = "\255\216" *> jpegSegment
    jpegSegment = do
      marker <- A.char '\255' *> A.anyChar
      size <- word16
      segment marker size
    segment marker size
      | marker `elem` jpegFrameMarkers = flip (,) <$> (A.anyChar *> word16) <*> word16
      | marker `elem` jpegTableMarkers && size >= 2 = A.take (size - 2) *> jpegSegment
      | otherwise = fail "unexpected JPEG segment"
    word16, word32 :: Parser Int
    word16 = fromIntegral <$> smpP @Word16
    word32 = fromIntegral <$> smpP @Word32

jpegFrameMarkers :: [Char]
jpegFrameMarkers = ['\192', '\193']

jpegTableMarkers :: [Char]
jpegTableMarkers = ['\196', '\219', '\221', '\254'] <> ['\224' .. '\239']

$(JQ.deriveJSON (taggedObjectJSON $ dropPrefix "LI") ''LinkImage)

$(JQ.deriveJSON defaultJSON ''LinkContent)
