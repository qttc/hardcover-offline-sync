-- Stand-in for KOReader's ffi/posix_h: lua-ljsqlite3 needs only free().
require("ffi").cdef("void free(void *ptr);")
