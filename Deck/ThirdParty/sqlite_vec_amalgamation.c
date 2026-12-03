// Compile sqlite-vec as a static extension.
#define SQLITE_CORE 1
#define SQLITE_VEC_STATIC 1
#define SQLITE_VEC_OMIT_FS 1
#include "sqlite-vec.c"
