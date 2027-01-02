#ifndef params_H
#define params_H

#define p {P}
#define q {Q}

#define q18 {Q18} /* closest integer to 2^18/q */
#define q27 {Q27} /* closest integer to 2^27/q */

#include "crypto_decode_{P}xint16.h"
#define crypto_decode_pxint16 crypto_decode_{P}xint16

#include "crypto_encode_{P}xint16.h"
#define crypto_encode_pxint16 crypto_encode_{P}xint16

#endif
