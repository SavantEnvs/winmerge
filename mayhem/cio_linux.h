// mayhem/cio_linux.h — force-included (-include) when compiling Src/xdiff_gnudiff_compat.cpp on Linux.
// Src/Common/cio.h only declares cio::ssize_t in its _WIN32 branch, but xdiff_gnudiff_compat.cpp uses it
// unconditionally (diff_2_files_xdiff); give the non-Windows cio namespace the POSIX type.
#pragma once
#include <sys/types.h>
namespace cio { typedef ::ssize_t ssize_t; }
