// Tracy's server sorts with PPQSort, a parallel sort that Tracy's CMake
// build downloads from GitHub. zui builds Tracy's tools from the one
// tarball it fetches, so they sort on one thread with the pdqsort that
// Tracy ships, as Tracy's own Emscripten build does (server/TracySort.hpp).
#pragma once
#include "tracy_pdqsort.h"

namespace ppqsort {
namespace execution {
struct parallel_policy {};
inline constexpr parallel_policy par{};
}

template <class Iter, class Compare>
void sort(execution::parallel_policy, Iter begin, Iter end, Compare comp) {
    tracy::pdqsort_branchless(begin, end, comp);
}

template <class Iter>
void sort(execution::parallel_policy, Iter begin, Iter end) {
    tracy::pdqsort_branchless(begin, end);
}
}
