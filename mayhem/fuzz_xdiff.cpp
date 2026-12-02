// mayhem/fuzz_xdiff.cpp — WinMerge's xdiff text-compare path on two untrusted files.
//
// CDiffWrapper (Src/DiffWrapper.cpp) builds its xdiff flags with make_xdl_flags(DiffutilsOptions) and
// diffs the two files' contents with diff_2_buffers_xdiff() (Src/xdiff_gnudiff_compat.cpp, over the
// vendored Externals/xdiff), which it uses whenever the "Diff algorithm" option is not the diffutils
// default. This harness calls those same two functions.
//
// Input: byte 0 and byte 1 pick the compare options a user can set; the rest is the left file's
// contents, then '\0', then the right file's contents (no '\0' → the right file is empty).
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include "pch.h"
#include "CompareOptions.h"
#include "diff.h"
#include "xdiff_gnudiff_compat.h"

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	if (size < 2)
		return -1;
	const uint8_t o0 = data[0], o1 = data[1];
	data += 2; size -= 2;

	DiffutilsOptions options;
	// WinMerge only takes the xdiff path for a non-default algorithm (CDiffWrapper::Diff2Files).
	// o0 bits 0-1: minimal / patience / histogram (3 = histogram too); o1 bit 1: "none".
	int alg = DIFF_ALGORITHM_MINIMAL + (o0 & 3);
	if (alg > DIFF_ALGORITHM_HISTOGRAM) alg = DIFF_ALGORITHM_HISTOGRAM;
	if (o1 & 2) alg = DIFF_ALGORITHM_NONE;
	options.m_diffAlgorithm = static_cast<DiffAlgorithm>(alg);
	options.m_bIgnoreCase = o0 & 4;
	options.m_bIgnoreNumbers = o0 & 8;
	options.m_bIgnoreBlankLines = o0 & 16;
	options.m_bIgnoreEOLDifference = o0 & 32;
	options.m_ignoreWhitespace = static_cast<WhitespaceIgnoreChoices>(((o0 >> 6) & 3) % 3);
	options.m_bIndentHeuristic = o1 & 1;
	const unsigned flags = static_cast<unsigned>(make_xdl_flags(options));

	const uint8_t *nul = static_cast<const uint8_t *>(memchr(data, 0, size));
	const size_t size1 = nul ? static_cast<size_t>(nul - data) : size;
	const size_t size2 = nul ? size - size1 - 1 : 0;
	// Own heap copies, one byte longer than the file and NUL-terminated: every WinMerge caller hands
	// xdiff such a buffer (std::string::c_str() in CDiffWrapper, diffutils' read_files() buffers, which
	// keep slack past the data), and xdiff relies on it (xutils.c is_eol() reads *top at the end of
	// the buffer).
	char *a = static_cast<char *>(malloc(size1 + 1));
	char *b = static_cast<char *>(malloc(size2 + 1));
	memcpy(a, data, size1);
	if (size2) memcpy(b, nul + 1, size2);
	a[size1] = '\0';
	b[size2] = '\0';

	change *script = diff_2_buffers_xdiff(a, size1, b, size2, flags);
	while (script) {
		change *next = script->link;
		free(script);
		script = next;
	}
	free(a);
	free(b);
	return 0;
}
