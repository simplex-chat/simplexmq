#include <stdio.h>

__attribute__((visibility("default")))
void ntruprime_cpuid(unsigned int *result,long long resultlen)
{
  while (resultlen > 0) { *result++ = 0; --resultlen; }
}
