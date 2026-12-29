{-# LANGUAGE DataKinds #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE KindSignatures #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

module Simplex.Messaging.Encoding.String
  ( TextEncoding (..),
    StrEncoding (..),
    strEncodeBytes,
    Str (..),
    StrJSON (..),
    strP_,
    _strP,
    strToJSON,
    strToJEncoding,
    base64ToJEncoding,
    strParseJSON,
    textToJSON,
    textToEncoding,
    textParseJSON,
    base64urlP,
    strEncodeList,
    strListP,
    SizedBuilder,
    builderLength,
    buildBytes,
    toBuilder,
  )
where

import Control.Applicative (optional)
import Control.Monad ((<$!>))
import Data.Aeson (FromJSON (..), ToJSON (..))
import qualified Data.Aeson as J
import qualified Data.Aeson.Encoding as JE
import qualified Data.Aeson.Types as JT
import Data.Attoparsec.ByteString.Char8 (Parser)
import qualified Data.Attoparsec.ByteString.Char8 as A
import qualified Data.ByteString.Base64.URL as U
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import Data.ByteString.Short (ShortByteString)
import qualified Data.ByteString.Short as SB
import Data.Char (isAlphaNum)
import Data.Int (Int64)
import Data.IntSet (IntSet)
import qualified Data.IntSet as IS
import qualified Data.List.NonEmpty as L
import Data.Proxy (Proxy (..))
import Data.Set (Set)
import qualified Data.Set as S
import Data.String (fromString)
import Data.Text (Text)
import Data.Text.Encoding (decodeLatin1, encodeUtf8)
import Data.Time.Clock (UTCTime)
import Data.Time.Clock.System (SystemTime (..))
import Data.Time.Format.ISO8601
import Data.Word (Word16, Word32)
import qualified Data.X509 as X
import qualified Data.X509.Validation as XV
import GHC.TypeLits (KnownSymbol, Symbol, symbolVal)
import Simplex.Messaging.Encoding
import qualified Simplex.Messaging.Encoding.Builder as BB
import Simplex.Messaging.Parsers (parseAll)
import Simplex.Messaging.Util (safeDecodeUtf8, (<$?>))

class TextEncoding a where
  textEncode :: a -> Text
  textDecode :: Text -> Maybe a

-- | Serializing human-readable and (where possible) URI-friendly strings for SMP and SMP agent protocols
class StrEncoding a where
  {-# MINIMAL strEncode, (strDecode | strP) #-}
  strEncode :: a -> SizedBuilder

  -- Please note - if you only specify strDecode, it will use base64urlP as default parser before decoding the string
  strDecode :: ByteString -> Either String a
  strDecode = parseAll strP
  {-# INLINE strDecode #-}

  strP :: Parser a
  strP = strDecode <$?> base64urlP
  {-# INLINE strP #-}

strEncodeBytes :: StrEncoding a => a -> ByteString
strEncodeBytes = buildBytes . strEncode
{-# INLINE strEncodeBytes #-}

-- base64url encoding/decoding of ByteStrings - the parser only allows non-empty strings
instance StrEncoding ByteString where
  strEncode = BB.base64Url
  {-# INLINE strEncode #-}
  strDecode = U.decode
  {-# INLINE strDecode #-}
  strP = base64urlP
  {-# INLINE strP #-}

instance StrEncoding ShortByteString where
  strEncode = strEncode . SB.fromShort
  {-# INLINE strEncode #-}
  strDecode s = SB.toShort <$!> strDecode s
  {-# INLINE strDecode #-}
  strP = strP >>= \s -> pure $! SB.toShort s
  {-# INLINE strP #-}

base64urlP :: Parser ByteString
base64urlP = do
  str <- A.takeWhile1 (\c -> isAlphaNum c || c == '-' || c == '_')
  pad <- A.takeWhile (== '=')
  either fail pure $ U.decode (str <> pad)

newtype Str = Str {unStr :: ByteString}
  deriving (Eq, Show)

instance StrEncoding Str where
  strEncode = BB.bytes . unStr
  strP = Str <$> A.takeTill (== ' ') <* optional A.space

-- inherited from ByteString, the parser only allows non-empty strings
-- only Char8 elements may round-trip as B.pack truncates unicode
instance StrEncoding String where
  strEncode = strEncode . B.pack
  strP = B.unpack <$> strP

instance StrEncoding Text where
  strEncode = BB.text
  strP = safeDecodeUtf8 <$> A.takeTill (\c -> c == ' ' || c == '\n')

instance ToJSON Str where
  toJSON (Str s) = strToJSON s
  toEncoding (Str s) = base64ToJEncoding s

instance FromJSON Str where
  parseJSON = fmap Str . strParseJSON "Str"

instance StrEncoding a => StrEncoding (Maybe a) where
  strEncode = maybe "" strEncode
  {-# INLINE strEncode #-}
  strP = optional strP
  {-# INLINE strP #-}

instance StrEncoding Word16 where
  strEncode = BB.word16Dec
  {-# INLINE strEncode #-}
  strP = A.decimal
  {-# INLINE strP #-}

instance StrEncoding Word32 where
  strEncode = BB.word32Dec
  {-# INLINE strEncode #-}
  strP = A.decimal
  {-# INLINE strP #-}

instance StrEncoding Char where
  strEncode = smpEncode
  {-# INLINE strEncode #-}
  strP = smpP
  {-# INLINE strP #-}

instance StrEncoding Bool where
  strEncode = smpEncode
  {-# INLINE strEncode #-}
  strP = smpP
  {-# INLINE strP #-}

instance StrEncoding Int where
  strEncode = BB.intDec
  {-# INLINE strEncode #-}
  strP = A.signed A.decimal
  {-# INLINE strP #-}

instance StrEncoding Int64 where
  strEncode = BB.int64Dec
  {-# INLINE strEncode #-}
  strP = A.signed A.decimal
  {-# INLINE strP #-}

instance StrEncoding SystemTime where
  strEncode = strEncode . systemSeconds
  strP = (`MkSystemTime` 0) <$> strP

instance StrEncoding UTCTime where
  strEncode = fromString . iso8601Show
  strP = maybe (Left "bad UTCTime") Right . iso8601ParseM . B.unpack <$?> A.takeTill (\c -> c == ' ' || c == '\n' || c == ',' || c == ';')

instance StrEncoding X.CertificateChain where
  strEncode = (\(X.CertificateChainRaw blobs) -> strEncodeList blobs) . X.encodeCertificateChain
  {-# INLINE strEncode #-}
  strP = either (fail . show) pure . X.decodeCertificateChain . X.CertificateChainRaw =<< strListP
  {-# INLINE strP #-}

instance StrEncoding XV.Fingerprint where
  strEncode (XV.Fingerprint s) = strEncode s
  {-# INLINE strEncode #-}
  strP = XV.Fingerprint <$> strP
  {-# INLINE strP #-}

-- lists encode/parse as comma-separated strings
strEncodeList :: StrEncoding a => [a] -> SizedBuilder
strEncodeList = BB.joinWith ',' . map strEncode

strListP :: StrEncoding a => Parser [a]
strListP = listItem `A.sepBy'` A.char ','

-- relies on sepBy1 never returning an empty list
instance StrEncoding a => StrEncoding (L.NonEmpty a) where
  strEncode = strEncodeList . L.toList
  strP = L.fromList <$> listItem `A.sepBy1'` A.char ','

instance (StrEncoding a, Ord a) => StrEncoding (Set a) where
  strEncode = strEncodeList . S.toList
  strP = S.fromList <$> listItem `A.sepBy'` A.char ','

instance StrEncoding IntSet where
  strEncode = strEncodeList . IS.toList
  strP = IS.fromList <$> listItem `A.sepBy'` A.char ','

listItem :: StrEncoding a => Parser a
listItem = parseAll strP <$?> A.takeTill (\c -> c == ',' || c == ' ' || c == '\n')

instance (StrEncoding a, StrEncoding b) => StrEncoding (a, b) where
  strEncode (a, b) = BB.joinWith ' ' [strEncode a, strEncode b]
  {-# INLINE strEncode #-}
  strP = (,) <$> strP_ <*> strP
  {-# INLINE strP #-}

instance (StrEncoding a, StrEncoding b, StrEncoding c) => StrEncoding (a, b, c) where
  strEncode (a, b, c) = BB.joinWith ' ' [strEncode a, strEncode b, strEncode c]
  {-# INLINE strEncode #-}
  strP = (,,) <$> strP_ <*> strP_ <*> strP
  {-# INLINE strP #-}

instance (StrEncoding a, StrEncoding b, StrEncoding c, StrEncoding d) => StrEncoding (a, b, c, d) where
  strEncode (a, b, c, d) = BB.joinWith ' ' [strEncode a, strEncode b, strEncode c, strEncode d]
  {-# INLINE strEncode #-}
  strP = (,,,) <$> strP_ <*> strP_ <*> strP_ <*> strP
  {-# INLINE strP #-}

instance (StrEncoding a, StrEncoding b, StrEncoding c, StrEncoding d, StrEncoding e) => StrEncoding (a, b, c, d, e) where
  strEncode (a, b, c, d, e) = BB.joinWith ' ' [strEncode a, strEncode b, strEncode c, strEncode d, strEncode e]
  {-# INLINE strEncode #-}
  strP = (,,,,) <$> strP_ <*> strP_ <*> strP_ <*> strP_ <*> strP
  {-# INLINE strP #-}

instance (StrEncoding a, StrEncoding b, StrEncoding c, StrEncoding d, StrEncoding e, StrEncoding f) => StrEncoding (a, b, c, d, e, f) where
  strEncode (a, b, c, d, e, f) = BB.joinWith ' ' [strEncode a, strEncode b, strEncode c, strEncode d, strEncode e, strEncode f]
  {-# INLINE strEncode #-}
  strP = (,,,,,) <$> strP_ <*> strP_ <*> strP_ <*> strP_ <*> strP_ <*> strP
  {-# INLINE strP #-}

instance (StrEncoding a, StrEncoding b, StrEncoding c, StrEncoding d, StrEncoding e, StrEncoding f, StrEncoding g) => StrEncoding (a, b, c, d, e, f, g) where
  strEncode (a, b, c, d, e, f, g) = BB.joinWith ' ' [strEncode a, strEncode b, strEncode c, strEncode d, strEncode e, strEncode f, strEncode g]
  {-# INLINE strEncode #-}
  strP = (,,,,,,) <$> strP_ <*> strP_ <*> strP_ <*> strP_ <*> strP_ <*> strP_ <*> strP
  {-# INLINE strP #-}

strP_ :: StrEncoding a => Parser a
strP_ = strP <* A.space

_strP :: StrEncoding a => Parser a
_strP = A.space *> strP

strToJSON :: StrEncoding a => a -> J.Value
strToJSON = J.String . decodeLatin1 . strEncodeBytes
{-# INLINE strToJSON #-}

strToJEncoding :: StrEncoding a => a -> J.Encoding
strToJEncoding = JE.text . decodeLatin1 . strEncodeBytes
{-# INLINE strToJEncoding #-}

base64ToJEncoding :: ByteString -> J.Encoding
base64ToJEncoding s = JE.unsafeToEncoding . toBuilder $ BB.char '"' <> BB.base64Url s <> BB.char '"'
{-# INLINE base64ToJEncoding #-}

strParseJSON :: StrEncoding a => String -> J.Value -> JT.Parser a
strParseJSON name = J.withText name $ either fail pure . parseAll strP . encodeUtf8

textToJSON :: TextEncoding a => a -> J.Value
textToJSON = J.String . textEncode
{-# INLINE textToJSON #-}

textToEncoding :: TextEncoding a => a -> J.Encoding
textToEncoding = JE.text . textEncode
{-# INLINE textToEncoding #-}

textParseJSON :: TextEncoding a => String -> J.Value -> JT.Parser a
textParseJSON name = J.withText name $ maybe (fail name) pure . textDecode

-- | Derives ToJSON/FromJSON from the wrapped type's own StrEncoding (a base64url
-- string), so any validation that StrEncoding performs (e.g. length) also applies
-- to JSON parsing. The @name@ symbol is the parse error label. The type parameter
-- @a@ is essential: it makes parseJSON resolve at the wrapped type rather than at
-- ByteString. Use via DerivingVia, e.g.:
--
-- > newtype Key = Key ByteString
-- >   deriving (ToJSON, FromJSON) via (StrJSON "Key" Key)
newtype StrJSON (name :: Symbol) a = StrJSON {unStrJSON :: a}
  deriving (Eq, Show)

instance StrEncoding a => ToJSON (StrJSON name a) where
  toJSON (StrJSON a) = strToJSON a
  toEncoding (StrJSON a) = strToJEncoding a

instance forall name a. (KnownSymbol name, StrEncoding a) => FromJSON (StrJSON name a) where
  parseJSON = fmap StrJSON . strParseJSON (symbolVal (Proxy :: Proxy name))
