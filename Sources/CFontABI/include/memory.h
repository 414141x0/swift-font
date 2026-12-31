// CFontABI/include/memory.h
// How `FontCABI` gets at the memory of those who call it.
//
// Nobody but them can know whether an address is right. That trust stays in here: Swift sees addresses as numbers, and copies into and out of spans.

#ifndef SWIFTFONT_MEMORY_H
#define SWIFTFONT_MEMORY_H

#include <stdint.h>
#include <string.h>
#if defined(__APPLE__)
#include <lifetimebound.h>
#include <ptrcheck.h>
#else
#define __sized_by(n)
#define __noescape
#define __unsafe_forge_bidi_indexable(type, address, size) ((type)(address))
#endif

/// Copies as many bytes from the caller as there is room for.
static inline void sf_take(uintptr_t from, void *__sized_by(n) to __noescape, long n) { if (from && n > 0) memcpy(to, __unsafe_forge_bidi_indexable(const void *, from, n), (size_t)n); }
/// Copies all bytes to the caller.
static inline void sf_give(uintptr_t to, const void *__sized_by(n) from __noescape, long n) { if (to && n > 0) memcpy(__unsafe_forge_bidi_indexable(void *, to, n), from, (size_t)n); }

#endif
