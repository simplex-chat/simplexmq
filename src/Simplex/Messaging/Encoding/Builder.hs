{-# LANGUAGE MagicHash #-}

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
    word8Dec,
    word16Dec,
    word32Dec,
    intDec,
    int64Dec,
    fill,
    base64Url,
    joinWith,
  )
where

import Control.Monad (when)
import Data.ByteArray (ByteArrayAccess)
import qualified Data.ByteArray as BA
import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import qualified Data.ByteString.Base64.URL as U
import Data.ByteString.Builder (Builder)
import qualified Data.ByteString.Builder as BLD
import Data.ByteString.Builder.Extra (byteStringCopy, lazyByteStringCopy, toLazyByteStringWith, untrimmedStrategy)
import Data.ByteString.Builder.Internal (BufferRange (..), fillWithBuildStep, runBuilder)
import Data.ByteString.Builder.Prim (cstring, primBounded)
import Data.ByteString.Builder.Prim.Internal (boundedPrim)
import Data.ByteString.Internal (ByteString (BS), c2w, mallocByteString)
import qualified Data.ByteString.Lazy as LB
import Data.ByteString.Short (ShortByteString)
import qualified Data.ByteString.Short as SB
import Data.Functor (($>))
import Data.Int (Int64)
import Data.String (IsString (..))
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8Builder)
import Data.Text.Foreign (lengthWord8)
import Data.Word (Word16, Word32, Word64, Word8)
import Foreign.Marshal.Utils (copyBytes, fillBytes)
import Foreign.Ptr (minusPtr, plusPtr)
import Foreign.Storable (poke)
import GHC.Exts (Int (I#), build, cstringLength#, unpackCString#, unpackFoldrCString#)
import GHC.ForeignPtr (unsafeWithForeignPtr)
import System.IO.Unsafe (unsafeDupablePerformIO)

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

instance IsString SizedBuilder where
  fromString = string8
  {-# INLINE fromString #-}

string8 :: String -> SizedBuilder
string8 s = SizedBuilder (length s) (BLD.string8 s)
{-# INLINE [1] string8 #-}

{-# RULES
"SizedBuilder string8/unpackCString#" [~1] forall a.
  string8 (unpackCString# a) = SizedBuilder (I# (cstringLength# a)) (cstring a)
"SizedBuilder string8/unpackFoldrCString#" [~1] forall a.
  string8 (build (unpackFoldrCString# a)) = SizedBuilder (I# (cstringLength# a)) (cstring a)
  #-}

buildBytes :: SizedBuilder -> ByteString
buildBytes (SizedBuilder 0 _) = B.empty
buildBytes (SizedBuilder n b) = unsafeDupablePerformIO $ do
  fp <- mallocByteString n
  len <- unsafeWithForeignPtr fp $ \p ->
    fillWithBuildStep (runBuilder b) (\op _ -> pure $ op `minusPtr` p) (\_ _ _ -> pure (-1)) (\_ _ _ -> pure (-1)) (BufferRange p (p `plusPtr` n))
  pure $
    if len >= 0
      then BS fp len
      else LB.toStrict $ toLazyByteStringWith (untrimmedStrategy n n) LB.empty b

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
shortBytes s = SizedBuilder (SB.length s) (BLD.shortByteString s)
{-# INLINE shortBytes #-}

char :: Char -> SizedBuilder
char = SizedBuilder 1 . BLD.char8
{-# INLINE char #-}

word8 :: Word8 -> SizedBuilder
word8 = SizedBuilder 1 . BLD.word8
{-# INLINE word8 #-}

word16 :: Word16 -> SizedBuilder
word16 = SizedBuilder 2 . BLD.word16BE
{-# INLINE word16 #-}

word32 :: Word32 -> SizedBuilder
word32 = SizedBuilder 4 . BLD.word32BE
{-# INLINE word32 #-}

int64 :: Int64 -> SizedBuilder
int64 = SizedBuilder 8 . BLD.int64BE
{-# INLINE int64 #-}

word8Dec :: Word8 -> SizedBuilder
word8Dec = word64Dec . fromIntegral
{-# INLINE word8Dec #-}

word16Dec :: Word16 -> SizedBuilder
word16Dec = word64Dec . fromIntegral
{-# INLINE word16Dec #-}

word32Dec :: Word32 -> SizedBuilder
word32Dec = word64Dec . fromIntegral
{-# INLINE word32Dec #-}

intDec :: Int -> SizedBuilder
intDec = int64Dec . fromIntegral
{-# INLINE intDec #-}

int64Dec :: Int64 -> SizedBuilder
int64Dec n
  | n < 0 = char '-' <> word64Dec (fromIntegral (negate (n + 1)) + 1)
  | otherwise = word64Dec (fromIntegral n)

word64Dec :: Word64 -> SizedBuilder
word64Dec n = SizedBuilder len $ primBounded (boundedPrim len write) n
  where
    len = digits 1 n
    digits l x
      | x < 10 = l
      | otherwise = digits (l + 1) (x `quot` 10)
    write x p = writeDigits x (p `plusPtr` (len - 1)) $> p `plusPtr` len
    writeDigits x p = do
      let (q, r) = x `quotRem` 10
      poke p (fromIntegral r + 48 :: Word8)
      when (q /= 0) $ writeDigits q (p `plusPtr` (-1))

fill :: Int -> Char -> SizedBuilder
fill n c = SizedBuilder n' $ primBounded (boundedPrim n' set) (c2w c)
  where
    n' = max 0 n
    set w p = fillBytes p w n' $> p `plusPtr` n'

base64Url :: ByteString -> SizedBuilder
base64Url s = SizedBuilder n $ primBounded (boundedPrim n encode) s
  where
    n = U.encodedLength $ B.length s
    encode x p = (p `plusPtr`) <$> U.encodeInto x p

joinWith :: SizedBuilder -> [SizedBuilder] -> SizedBuilder
joinWith sep xs = foldr add (const mempty) xs True
  where
    add x rest first = (if first then x else sep <> x) <> rest False
{-# INLINE joinWith #-}
