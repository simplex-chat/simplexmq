{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

module Simplex.Messaging.ServiceScheme
  ( ServiceScheme (..),
    SrvLoc (..),
    simplexChat,
  ) where

import Control.Applicative (optional, (<|>))
import qualified Data.Attoparsec.ByteString.Char8 as A
import Data.Functor (($>))
import Data.String (fromString)
import Network.Socket (ServiceName)
import qualified Simplex.Messaging.Encoding.Builder as BB
import Simplex.Messaging.Encoding.String (StrEncoding (..))
import Simplex.Messaging.Transport.Client (TransportHost (..))

data ServiceScheme = SSSimplex | SSAppServer SrvLoc
  deriving (Eq, Show)

instance StrEncoding ServiceScheme where
  strEncode = \case
    SSSimplex -> "simplex:/"
    SSAppServer srv -> "https://" <> strEncode srv <> "/"
  strP =
    "simplex:" *> optional (A.char '/') $> SSSimplex
      <|> "https://" *> (SSAppServer <$> strP) <* A.char '/'

data SrvLoc = SrvLoc TransportHost ServiceName
  deriving (Eq, Ord, Show)

instance StrEncoding SrvLoc where
  strEncode (SrvLoc host port)
    | null port = strEncode host
    | otherwise = h <> fromString (':' : port)
    where
      h = case host of
        THIPv6 _ -> BB.char '[' <> strEncode host <> BB.char ']'
        _ -> strEncode host
  strP = SrvLoc <$> strP <*> (port <|> pure "")
    where
      port = show <$> (A.char ':' *> (A.decimal :: A.Parser Int))

simplexChat :: ServiceScheme
simplexChat = SSAppServer $ SrvLoc "simplex.chat" ""
