module;
#include <tests/native.h>

module math:square;
import :api;
import std;

int square(int n) { return multiply(std::max(n, 0), n); }
