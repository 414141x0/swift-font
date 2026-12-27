#pragma once
#include <lifetimebound.h>
#include <ptrcheck.h>
#include <stdint.h>
/// Uses the interface like a program in C. Returns 0, or which of its expectations wasn't met.
int call_from_c(const uint8_t *__counted_by(count) font __noescape, long count);
