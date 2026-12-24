module Simplex.Messaging.Encoding.Builder
  ( SizedBuilder,
    builderLength,
    toBuilder,
    buildBytes,
    bytes,
    lazyBytes,
    text,
    byteArray,
    shortBytes,
    char,
    word8,
    word16,
    word32,
    int64,
    fill,
    joinWith,
  )
where

import Data.ByteArray (ByteArrayAccess)
import qualified Data.ByteArray as BA
import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import Data.ByteString.Builder (Builder)
import qualified Data.ByteString.Builder as BB
import Data.ByteString.Builder.Extra (byteStringCopy, lazyByteStringCopy, toLazyByteStringWith, untrimmedStrategy)
import Data.ByteString.Builder.Prim (primBounded)
import Data.ByteString.Builder.Prim.Internal (boundedPrim)
import Data.ByteString.Internal (c2w)
import qualified Data.ByteString.Lazy as LB
import Data.ByteString.Short (ShortByteString)
import qualified Data.ByteString.Short as SB
import Data.Functor (($>))
import Data.Int (Int64)
import Data.List (intersperse)
import Data.String (IsString (..))
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8Builder)
import Data.Text.Foreign (lengthWord8)
import Data.Word (Word16, Word32, Word8)
import Foreign.Marshal.Utils (copyBytes, fillBytes)
import Foreign.Ptr (plusPtr)

data SizedBuilder = SizedBuilder Int Builder

builderLength :: SizedBuilder -> Int
builderLength (SizedBuilder n _) = n
{-# INLINE builderLength #-}

toBuilder :: SizedBuilder -> Builder
toBuilder (SizedBuilder _ b) = b
{-# INLINE toBuilder #-}

instance Semigroup SizedBuilder where
  SizedBuilder l1 b1 <> SizedBuilder l2 b2 = SizedBuilder (l1 + l2) (b1 <> b2)
  {-# INLINE (<>) #-}

instance Monoid SizedBuilder where
  mempty = SizedBuilder 0 mempty
  {-# INLINE mempty #-}

instance Eq SizedBuilder where
  a == b = buildBytes a == buildBytes b

instance Show SizedBuilder where
  show = show . buildBytes

instance IsString SizedBuilder where
  fromString s = SizedBuilder (length s) (BB.string8 s)
  {-# INLINE fromString #-}

buildBytes :: SizedBuilder -> ByteString
buildBytes (SizedBuilder 0 _) = B.empty
buildBytes (SizedBuilder n b) = LB.toStrict $ toLazyByteStringWith (untrimmedStrategy n n) LB.empty b

bytes :: ByteString -> SizedBuilder
bytes s = SizedBuilder (B.length s) (byteStringCopy s)
{-# INLINE bytes #-}

lazyBytes :: LB.ByteString -> SizedBuilder
lazyBytes s = SizedBuilder (fromIntegral $ LB.length s) (lazyByteStringCopy s)
{-# INLINE lazyBytes #-}

text :: Text -> SizedBuilder
text t = SizedBuilder (lengthWord8 t) (encodeUtf8Builder t)
{-# INLINE text #-}

byteArray :: ByteArrayAccess ba => ba -> SizedBuilder
byteArray a = SizedBuilder n $ primBounded (boundedPrim n copy) a
  where
    n = BA.length a
    copy x p = BA.withByteArray x (\s -> copyBytes p s n) $> p `plusPtr` n

shortBytes :: ShortByteString -> SizedBuilder
shortBytes s = SizedBuilder (SB.length s) (BB.shortByteString s)
{-# INLINE shortBytes #-}

char :: Char -> SizedBuilder
char = SizedBuilder 1 . BB.char8
{-# INLINE char #-}

word8 :: Word8 -> SizedBuilder
word8 = SizedBuilder 1 . BB.word8
{-# INLINE word8 #-}

word16 :: Word16 -> SizedBuilder
word16 = SizedBuilder 2 . BB.word16BE
{-# INLINE word16 #-}

word32 :: Word32 -> SizedBuilder
word32 = SizedBuilder 4 . BB.word32BE
{-# INLINE word32 #-}

int64 :: Int64 -> SizedBuilder
int64 = SizedBuilder 8 . BB.int64BE
{-# INLINE int64 #-}

fill :: Int -> Char -> SizedBuilder
fill n c = SizedBuilder n' $ primBounded (boundedPrim n' set) (c2w c)
  where
    n' = max 0 n
    set w p = fillBytes p w n' $> p `plusPtr` n'

joinWith :: SizedBuilder -> [SizedBuilder] -> SizedBuilder
joinWith sep = mconcat . intersperse sep
{-# INLINE joinWith #-}
