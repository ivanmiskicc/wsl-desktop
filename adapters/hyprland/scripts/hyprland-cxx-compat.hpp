#pragma once
// hyprland-cxx-compat.hpp — toolchain compatibility shim for build-stack.sh.
//
// NOT a Hyprland source patch: this file lives entirely outside
// build/src/Hyprland and is force-included via a compiler flag
// (-include, set by build-stack.sh's cmake_build only for the Hyprland
// project), so the pinned v0.56.2 checkout itself is untouched. It fills
// a real gap in this machine's toolchain, not a Hyprland bug.
//
// src/helpers/MiscFunctions.cpp's truthy() calls
// std::ranges::starts_with(range, range) (two-range overload, P1659R3 —
// voted into C++23). This machine's libstdc++ (GCC 15.2.1) has not
// implemented it yet: __cpp_lib_ranges_starts_ends_with is undefined and
// grepping the installed <bits/ranges_algo.h> finds no starts_with at
// all, confirmed empirically (a standalone reproduction fails identically
// under both g++ and clang++, since clang++ uses the same libstdc++
// headers here — there is no libc++-devel on this box to fall back to).
// ranges::mismatch, the primitive starts_with is defined in terms of in
// the standard, *is* already implemented, so this reimplements
// starts_with on top of it, matching the standard's signatures.
#include <algorithm>
#include <concepts>
#include <functional>
#include <iterator>
#include <ranges>

// __cpp_concepts guard, not just __cpp_lib_ranges_starts_ends_with: this
// header is force-included (-include) into *every* translation unit
// CMake compiles under this flag, including its own internal
// testCXXCompiler.cxx sanity-check probe at the top of `project()`,
// which runs before CMAKE_CXX_STANDARD is ever applied and so compiles
// under the bare default dialect (no concepts, "requires" clauses are a
// syntax error there) — without this guard the probe itself fails,
// which cmake treats as "the compiler doesn't work" and aborts configure
// entirely, before ever reaching Hyprland's own -std=gnu++26.
#if defined(__cpp_concepts) && !defined(__cpp_lib_ranges_starts_ends_with)
namespace std::ranges {
template <std::input_iterator I1, std::sentinel_for<I1> S1, std::input_iterator I2, std::sentinel_for<I2> S2,
          class Pred = std::ranges::equal_to, class Proj1 = std::identity, class Proj2 = std::identity>
  requires std::indirectly_comparable<I1, I2, Pred, Proj1, Proj2>
constexpr bool starts_with(I1 first1, S1 last1, I2 first2, S2 last2, Pred pred = {}, Proj1 proj1 = {}, Proj2 proj2 = {}) {
  return std::ranges::mismatch(std::move(first1), last1, std::move(first2), last2, std::ref(pred), std::ref(proj1), std::ref(proj2)).in2 == last2;
}

template <std::ranges::input_range R1, std::ranges::input_range R2, class Pred = std::ranges::equal_to,
          class Proj1 = std::identity, class Proj2 = std::identity>
  requires std::indirectly_comparable<std::ranges::iterator_t<R1>, std::ranges::iterator_t<R2>, Pred, Proj1, Proj2>
constexpr bool starts_with(R1&& r1, R2&& r2, Pred pred = {}, Proj1 proj1 = {}, Proj2 proj2 = {}) {
  return std::ranges::starts_with(std::ranges::begin(r1), std::ranges::end(r1), std::ranges::begin(r2), std::ranges::end(r2), std::move(pred),
                                   std::move(proj1), std::move(proj2));
}
} // namespace std::ranges
#endif
